// eits_p10_preprocess - P8-04 streaming preprocess/ROI engine.
//
// Freeze: src/rtl_p10/INTEGRATION_ADDENDUM.md section 17.
//
// Source: 1280x720 RGB565 camera raw ring (16 pixels per 256-bit beat), read
// through the WDMA client-2 read port as 8-beat row bursts.  Destination:
// S8 CHW tensor through the ODMA client-3 32-byte write port.
//
// Models:
//   coarse : RGB565->RGB888, letterbox bilinear half-pixel Q0.8, one RNE,
//            pad 128, S8 = U8-128, 3x384x640
//   helmet : ROI -> 96x96 nearest at the pixel centre, pad 128, 3x96x96
//   plate  : ROI -> 192x128 intermediate nearest + pad, then Q16.16 homography
//            nearest, 3x128x192 (pass 1 writes 32 bytes per intermediate pixel)
//   OCR    : RGB -> gray (77R+150G+29B+128)>>8, 160x32 nearest, pad 128, 1x32x160
//
// The PRE_* APB block is decoded by the P10 top at CSR_BASE + 0x100.
// One clock: no internal CDC here.  All arithmetic is integer and matches the
// oracle in Verification/oracle/preprocess_ref.py exactly.
module eits_p10_preprocess (
    input  wire         clk,
    input  wire         rst_n,

    // ---------------- PRE_* APB register block (top decodes +0x100)
    input  wire         psel,
    input  wire         penable,
    input  wire         pwrite,
    input  wire [7:0]   paddr,
    input  wire [31:0]  pwdata,
    output reg  [31:0]  prdata,
    output wire         pready,
    output wire         pslverr,

    // ---------------- WDMA client 2 (read master)
    output wire         src_req_valid,
    input  wire         src_req_ready,
    output reg  [31:0]  src_req_addr,
    output reg  [7:0]   src_req_beats,
    output wire [7:0]   src_req_tag,
    input  wire         src_rdata_valid,
    input  wire [255:0] src_rdata,
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire         src_rdata_last,
    /* verilator lint_on UNUSEDSIGNAL */
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire [7:0]   src_rdata_tag,
    /* verilator lint_on UNUSEDSIGNAL */
    input  wire         src_rsp_done,

    // ---------------- ODMA client 3 (write master)
    output wire         dst_req_valid,
    input  wire         dst_req_ready,
    output wire [31:0]  dst_req_addr,
    output wire [7:0]   dst_req_beats,
    output wire [7:0]   dst_req_tag,
    output wire         dst_wdata_valid,
    input  wire         dst_wdata_ready,
    output wire [255:0] dst_wdata,
    output wire [31:0]  dst_wmask,
    input  wire         dst_rsp_done,

    // ---------------- status
    output wire         busy,
    output wire         done,
    output wire         error,
    output reg          done_pulse,
    output reg          error_pulse
);

    // ================================================================ constants
    localparam [31:0] SRC_ROW_B   = 32'd2560;   // 1280 RGB565 = 80 beats
    localparam integer SRC_BEATS  = 80;
    localparam [31:0] ARENA_BYTES = 32'h0010_0000;
    localparam [31:0] SCRATCH_OFF = 32'h0002_0000;

    localparam [3:0] M_COARSE = 4'd0, M_HELMET = 4'd1, M_PLATE = 4'd2,
                     M_OCR    = 4'd3;

    localparam [2:0] PH_COARSE = 3'd0, PH_NEAREST = 3'd1,
                     PH_SCRATCH = 3'd2, PH_RECT = 3'd3;

    // main FSM
    localparam [4:0] S_IDLE       = 5'd0,
                     S_CFG_CW     = 5'd1,
                     S_CFG_CH     = 5'd2,
                     S_LUT        = 5'd3,
                     S_ROW_SETUP  = 5'd4,
                     S_ROW_FETCH  = 5'd5,
                     S_ROW_WAIT   = 5'd6,
                     S_PIX_SETUP  = 5'd7,
                     S_CACHE_REQ  = 5'd8,
                     S_CACHE_LO   = 5'd9,
                     S_CACHE_HI   = 5'd10,
                     S_PIX_CALC   = 5'd11,
                     S_FLUSH      = 5'd12,
                     S_PIX_NEXT   = 5'd13,
                     S_SCRATCH_WAIT = 5'd14,
                     S_RECT_ROW   = 5'd15,
                     S_RECT_PIX   = 5'd16,
                     S_RECT_DIVX  = 5'd17,
                     S_RECT_DIVY  = 5'd18,
                     S_RECT_VALID = 5'd19,
                     S_RECT_READ  = 5'd20,
                     S_FINISH     = 5'd22,
                     S_ERROR      = 5'd23,
                     S_CACHE_LO2  = 5'd24,
                     S_CACHE_HI2  = 5'd25,
                     S_PIX_EXTRACT= 5'd26,
                     S_PIX_ACC    = 5'd27,
                     S_PIX_SETUP2 = 5'd28,
                     // 100 MHz remediation: registered sx_lut read + one
                     // setup stage for the nearest/OCR models.
                     S_LUT_RD     = 5'd21,
                     S_LUT_SETUP  = 5'd29,
                     S_RECT_ROW2  = 5'd30,
                     S_ROW_END    = 5'd31;

    // read sub-FSM
    localparam [2:0] R_IDLE = 3'd0, R_REQ = 3'd1, R_DATA = 3'd2,
                     R_WAIT = 3'd3;

    // write sub-FSM
    localparam [1:0] W_IDLE = 2'd0, W_REQ = 2'd1, W_DATA = 2'd2,
                     W_RSP = 2'd3;

    // ================================================================ APB config
    reg [31:0] cfg_ctrl, cfg_src, cfg_dst, cfg_shape, cfg_crop_xy,
               cfg_crop_wh, cfg_scale;
    (* syn_ramstyle = "registers" *) reg [31:0] cfg_homo [0:7];
    reg        start_req;
    reg        clear_status_req;

    reg [4:0]  state;
    reg        busy_r, done_r, error_r, src_fault_r, dst_fault_r, cfg_error_r;

    assign pready  = 1'b1;
    assign pslverr = 1'b0;
    assign busy    = busy_r;
    assign done    = done_r;
    assign error   = error_r;
    assign src_req_tag = 8'd0;

    // ================================================================ job config
    reg [3:0]  job_model;
    reg [31:0] job_src;
    reg [31:0] job_dst_base;
    reg [31:0] job_scratch;
    reg [15:0] job_dst_w, job_dst_h;
    reg [15:0] job_crop_w_m1, job_crop_h_m1;
    reg [15:0] job_crop_x, job_crop_y, job_crop_w, job_crop_h;
    reg [15:0] job_sx, job_sy;
    reg [15:0] job_cw, job_ch;
    reg [31:0] job_cw32;
    reg [15:0] job_left, job_top;
    reg [15:0] left_edge, right_edge;
    reg [31:0] job_plane;

    // ================================================================ dividers
    // 32-bit unsigned sequential divider (32 cycles).
    reg         div32_start, div32_busy, div32_done, div32_go;
    reg  [31:0] div32_num, div32_den, div32_q;
    /* verilator lint_off UNUSEDSIGNAL */
    reg  [31:0] d32_r;
    reg  [5:0]  d32_cnt;
    reg  [63:0] d32_sr;
    reg  [31:0] d32_r_n;
    reg  [63:0] d32_sr_n;

    // 64-bit signed sequential divider (64 cycles, magnitude + sign).
    reg         hd_start, hd_busy, hd_done;
    reg  signed [63:0] hd_a, hd_b, hd_q;
    reg  [47:0] hd_ub, hd_r;
    /* verilator lint_on UNUSEDSIGNAL */
    reg  [95:0] hd_sr;
    reg  [5:0]  hd_cnt;
    reg         hd_neg;
    reg         hd_fin;
    reg         hd_neg_q;

    // ================================================================ line buffers
    (* syn_ramstyle = "block_ram" *) reg [255:0] lb0 [0:SRC_BEATS-1];
    (* syn_ramstyle = "block_ram" *) reg [255:0] lb1 [0:SRC_BEATS-1];
    reg         lb_wr_en, lb_wr_sel;
    reg  [6:0]  lb_wr_addr;
    reg  [255:0] lb_wr_data;
    reg         lb0_ren, lb1_ren;
    reg  [6:0]  lb0_raddr, lb1_raddr;
    reg  [255:0] lb0_rdata, lb1_rdata;

    // pixel cache
    reg  [255:0] c0_lo, c1_lo;
    reg  [15:0]  c0_hi, c1_hi;
    reg  [6:0]   cache_bi;
    reg          cache_valid;

    // ================================================================ source read FSM
    reg  [2:0]  rstate;
    reg  [7:0]  r_beats;
    reg  [7:0]  r_count;
    reg  [6:0]  r_beatbase;
    reg         r_mode;         // 0 = row, 1 = one scratch beat
    reg         r_sel;          // row buffer select
    reg  [23:0]  r_scratch;
    reg         r_start, r_done, r_timeout;
    reg  [13:0] r_timeout_cnt;

    assign src_req_valid = (rstate == R_REQ);

    // request registers driven by the main FSM
    reg  [31:0] rq_addr;
    reg  [7:0]  rq_beats;
    reg  [6:0]  rq_beatbase;
    reg         rq_mode, rq_sel, r_start_pending;

    // ================================================================ write FIFO / writer
    (* syn_ramstyle = "registers" *) reg  [287:0] wf_mem [0:7];
    reg  [2:0]   wf_wp, wf_rp;
    reg  [3:0]   wf_count;
    wire [287:0] wf_head = wf_mem[wf_rp];
    reg          wf_push;
    reg  [287:0] wf_push_data;

    reg  [1:0]   wstate;
    reg  [31:0]  w_addr;
    reg  [255:0] w_data;
    reg  [13:0]  w_timeout_cnt;

    assign dst_req_valid   = (wstate == W_REQ);
    assign dst_req_addr    = w_addr;
    assign dst_req_beats   = 8'd1;
    assign dst_req_tag     = 8'd0;
    assign dst_wdata_valid = (wstate == W_DATA);
    assign dst_wdata       = w_data;
    assign dst_wmask       = 32'hFFFF_FFFF;

    // ================================================================ main datapath registers
    reg  [2:0]  phase;
    reg  [15:0] y, x;
    reg         fetch_pad_row, fetch_two;
    reg  [1:0]  fetch_step;
    reg         row_pad;

    reg  [15:0] pix_ix;
    reg  [8:0]  pix_fx, pix_fy;
    reg         pix_pad;
    reg  [3:0]  pix_lane;

    // pixel pipeline: register the selected source words, then the 18-bit
    // weighted accumulator, before RNE/packing.  This breaks the long
    // line-buffer-mux -> DSP -> RNE -> packer path.
    reg  [15:0] q00_0, q00_1, q01_0, q01_1;
    reg         q_pad;
    reg  [7:0]  q_scr0, q_scr1, q_scr2;
    reg  [31:0] accq_r, accq_g, accq_b;
    reg  [19:0] qw00_q, qw10_q, qw01_q, qw11_q;
    reg  [7:0]  nearq_r, nearq_g, nearq_b, nearq_gray;
    reg  [15:0] p_ix;
    reg  [8:0]  p_fx;
    reg  [3:0]  p_lane;
    reg  [6:0]  p_beat;
    reg         p_pad;
    reg  signed [31:0] cx_cur;

    // packers
    /* verilator lint_off UNUSEDSIGNAL */
    reg  [255:0] pack0, pack1, pack2;
    /* verilator lint_on UNUSEDSIGNAL */
    reg  [5:0]   pcount;
    reg  [31:0]  row_addr0, row_addr1, row_addr2;
    reg  [287:0] pend0, pend1, pend2;
    reg  [2:0]   pend_cnt;

    // LUTs
    (* syn_ramstyle = "block_ram" *) reg  [10:0] sx_lut [0:1023];
    (* syn_ramstyle = "block_ram" *) reg  [10:0] sy_lut [0:1023];
    reg  [15:0] lut_i;
    reg         lut_phase;   // 0 = x, 1 = y
    // Registered LUT read ports (100 MHz remediation).  The LUT index is
    // registered in one state and the data is consumed in the next, which
    // keeps the 1024-entry read mux out of the pixel setup path.
    reg  [9:0]  sx_lut_addr;
    reg  [10:0] sx_lut_r;
    reg  [9:0]  sy_lut_addr;
    reg  [10:0] sy_lut_r;

    // homography
    (* syn_ramstyle = "registers" *) reg  signed [63:0] homo [0:7];
    reg  signed [63:0] xn_cur, yn_cur, den_cur;
    reg  signed [63:0] pix_hx, pix_hy;
    reg  signed [63:0] row_xn_p, row_yn_p, row_den_p;
    reg         row_last_q;
    reg         x_end_q;
    reg         rect_check_q;
    reg         rect_invalid_q;
    reg         start_phase;
    reg         start_ok;
    reg         cfg_phase;
    reg         cfg_ch_ok;
    reg         cfg_scratch_ok;
    reg  [15:0] job_ch_q;
    reg         setup_phase;
    reg  signed [31:0] cx_use_q;
    reg  signed [31:0] ix_use_q;
    reg  [8:0]  fx_use_q;
    reg         hd_req;

    // ================================================================ APB registers
    integer k;
    always @(posedge clk) begin
        if (!rst_n) begin
            cfg_ctrl     <= 32'd0;
            cfg_src      <= 32'd0;
            cfg_dst      <= 32'd0;
            cfg_shape    <= 32'd0;
            cfg_crop_xy  <= 32'd0;
            cfg_crop_wh  <= 32'd0;
            cfg_scale    <= 32'd0;
            for (k = 0; k < 8; k = k + 1)
                cfg_homo[k] <= 32'd0;
            cfg_homo[0] <= 32'd65536;
            cfg_homo[4] <= 32'd65536;
            start_req   <= 1'b0;
            clear_status_req <= 1'b0;
        end else begin
            start_req <= 1'b0;
            clear_status_req <= 1'b0;
            if (psel && penable && pwrite) begin
                case (paddr)
                    8'h00: begin
                        cfg_ctrl <= {pwdata[31:1], 1'b0};
                        if (pwdata[0] && state == S_IDLE)
                            start_req <= 1'b1;
                    end
                    8'h04: cfg_src     <= pwdata;
                    8'h08: cfg_dst     <= pwdata;
                    8'h0C: cfg_shape   <= pwdata;
                    8'h10: cfg_crop_xy <= pwdata;
                    8'h14: cfg_crop_wh <= pwdata;
                    8'h18: cfg_scale   <= pwdata;
                    8'h20: cfg_homo[0] <= pwdata;
                    8'h24: cfg_homo[1] <= pwdata;
                    8'h28: cfg_homo[2] <= pwdata;
                    8'h2C: cfg_homo[3] <= pwdata;
                    8'h30: cfg_homo[4] <= pwdata;
                    8'h34: cfg_homo[5] <= pwdata;
                    8'h38: cfg_homo[6] <= pwdata;
                    8'h3C: cfg_homo[7] <= pwdata;
                    8'h44: if (pwdata[0])
                               clear_status_req <= 1'b1;
                    default: ;
                endcase
            end
        end
    end

    always @(*) begin
        case (paddr)
            8'h00: prdata = cfg_ctrl;
            8'h04: prdata = cfg_src;
            8'h08: prdata = cfg_dst;
            8'h0C: prdata = cfg_shape;
            8'h10: prdata = cfg_crop_xy;
            8'h14: prdata = cfg_crop_wh;
            8'h18: prdata = cfg_scale;
            8'h20: prdata = cfg_homo[0];
            8'h24: prdata = cfg_homo[1];
            8'h28: prdata = cfg_homo[2];
            8'h2C: prdata = cfg_homo[3];
            8'h30: prdata = cfg_homo[4];
            8'h34: prdata = cfg_homo[5];
            8'h38: prdata = cfg_homo[6];
            8'h3C: prdata = cfg_homo[7];
            8'h40: prdata = {16'd0, state[3:0], job_model, 2'd0, cfg_error_r,
                             dst_fault_r, src_fault_r, error_r, done_r, busy_r};
            8'h44: prdata = {29'd0, busy_r, error_r, done_r};
            default: prdata = 32'd0;
        endcase
    end

    wire [31:0] d32_r_shift = {d32_r[30:0], d32_sr[63]};
    wire        d32_ge      = (d32_r_shift >= div32_den);
    wire [31:0] d32_r_next  = d32_ge ? (d32_r_shift - div32_den) : d32_r_shift;
    wire [63:0] d32_sr_next = {d32_sr[62:0], d32_ge};

    // ================================================================ 32-bit divider
    always @(posedge clk) begin
        if (!rst_n) begin
            div32_busy <= 1'b0;
            div32_done <= 1'b0;
            div32_q    <= 32'd0;
            d32_r      <= 32'd0;
            d32_sr     <= 64'd0;
            d32_cnt    <= 6'd0;
        end else begin
            div32_done <= 1'b0;
            if (div32_start && !div32_busy) begin
                d32_r      <= 32'd0;
                d32_sr     <= {div32_num, 32'd0};
                d32_cnt    <= 6'd32;
                div32_busy <= 1'b1;
            end else if (div32_busy) begin
                d32_r  <= d32_r_next;
                d32_sr <= d32_sr_next;
                if (d32_cnt == 6'd1) begin
                    div32_q    <= d32_sr_next[31:0];
                    div32_done <= 1'b1;
                    div32_busy <= 1'b0;
                end else begin
                    d32_cnt <= d32_cnt - 6'd1;
                end
            end
        end
    end

    // The P10 homography operands fit in 41 signed bits (h <= 2^31, x/y <= 191);
    // a 48-bit magnitude datapath keeps the restoring step at 48 bits instead of
    // 64 and raises the synthesis Fmax without changing the oracle result.
    wire [47:0] hd_a_mag = hd_a[63] ? (~hd_a[47:0] + 48'd1) : hd_a[47:0];
    wire [47:0] hd_b_mag = hd_b[63] ? (~hd_b[47:0] + 48'd1) : hd_b[47:0];
    wire [47:0] hd_r_shift = {hd_r[46:0], hd_sr[95]};
    // Split compare/subtract: the 48-bit difference is registered in phase 0
    // and selected in phase 1.  One extra cycle per quotient bit (48 -> 96)
    // removes the 48-bit compare/subtract mux from the loop path.
    wire        hd_ge      = (hd_r_shift >= hd_ub);
    wire [47:0] hd_r_diff  = hd_r_shift - hd_ub;
    wire [47:0] hd_r_next  = hd_ge ? hd_r_diff : hd_r_shift;
    wire [95:0] hd_sr_next = {hd_sr[94:0], hd_ge};
    reg         hd_phase;
    reg  [47:0] hd_r_next_q;
    reg  [95:0] hd_sr_next_q;
    // Final rounding is pipelined: the tie comparator is evaluated in the
    // last restoring step, then the +1 add and the sign negation get their
    // own stages.  This removes the 49-bit comparator from the hd_q path.
    reg         hd_round_up_q;
    reg  [47:0] hd_q_raw_r;
    reg         hd_neg_r;
    reg         hd_fin2;
    reg  [63:0] hd_q_mag_q;
    wire [49:0] hd_2r_r = {1'b0, hd_r_next_q, 1'b0};
    wire [49:0] hd_ub_r = {2'b00, hd_ub};
    wire        hd_round_up_next = (hd_2r_r >= hd_ub_r);

    // ================================================================ 64-bit signed divider
    always @(posedge clk) begin
        if (!rst_n) begin
            hd_busy <= 1'b0;
            hd_done <= 1'b0;
            hd_q    <= 64'sd0;
            hd_r    <= 48'd0;
            hd_sr   <= 96'd0;
            hd_cnt  <= 6'd0;
            hd_neg  <= 1'b0;
            hd_ub   <= 48'd0;
            hd_fin  <= 1'b0;
            hd_neg_q <= 1'b0;
            hd_phase <= 1'b0;
            hd_r_next_q <= 48'd0;
            hd_sr_next_q <= 96'd0;
            hd_round_up_q <= 1'b0;
            hd_q_raw_r <= 48'd0;
            hd_neg_r <= 1'b0;
            hd_fin2 <= 1'b0;
            hd_q_mag_q <= 64'd0;
        end else begin
            hd_done <= 1'b0;
            if (hd_start && !hd_busy) begin
                hd_ub   <= hd_b_mag;
                hd_neg  <= hd_a[63] ^ hd_b[63];
                hd_r    <= 48'd0;
                hd_sr   <= {hd_a_mag, 48'd0};
                hd_cnt  <= 6'd48;
                hd_busy <= 1'b1;
                hd_fin  <= 1'b0;
                hd_phase<= 1'b0;
            end else if (hd_busy) begin
                if (hd_ub == 48'd0) begin
                    hd_q    <= 64'sd0;
                    hd_done <= 1'b1;
                    hd_busy <= 1'b0;
                end else if (hd_fin2) begin
                    hd_q    <= hd_neg_q ? -hd_q_mag_q : hd_q_mag_q;
                    hd_done <= 1'b1;
                    hd_busy <= 1'b0;
                    hd_fin2 <= 1'b0;
                end else if (hd_fin) begin
                    hd_q_mag_q <= {16'd0, hd_q_raw_r} +
                                  {63'd0, hd_round_up_q};
                    hd_neg_q   <= hd_neg_r;
                    hd_fin2    <= 1'b1;
                    hd_fin     <= 1'b0;
                end else if (hd_phase == 1'b0) begin
                    // phase 0: evaluate compare/subtract and the shifted
                    // dividend bit, register the result.
                    hd_r_next_q <= hd_r_next;
                    hd_sr_next_q<= hd_sr_next;
                    hd_phase    <= 1'b1;
                end else begin
                    // phase 1: apply the registered restoring step.
                    hd_r  <= hd_r_next_q;
                    hd_sr <= hd_sr_next_q;
                    if (hd_cnt == 6'd1) begin
                        hd_q_raw_r    <= hd_sr_next_q[47:0];
                        hd_round_up_q <= hd_round_up_next;
                        hd_neg_r      <= hd_neg;
                        hd_fin        <= 1'b1;
                    end else begin
                        hd_cnt <= hd_cnt - 6'd1;
                    end
                    hd_phase <= 1'b0;
                end
            end
        end
    end

    // Registered LUT read ports.  Index is captured in one cycle, data is
    // available at the end of the next cycle (block-RAM synchronous read).
    always @(posedge clk) begin
        if (!rst_n) begin
            sx_lut_r <= 11'd0;
            sy_lut_r <= 11'd0;
        end else begin
            sx_lut_r <= sx_lut[sx_lut_addr];
            sy_lut_r <= sy_lut[sy_lut_addr];
        end
    end

    // ================================================================ line buffer memories
    always @(posedge clk) begin
        if (lb_wr_en) begin
            if (lb_wr_sel)
                lb1[lb_wr_addr] <= lb_wr_data;
            else
                lb0[lb_wr_addr] <= lb_wr_data;
        end
    end

    always @(posedge clk) begin
        if (lb0_ren) lb0_rdata <= lb0[lb0_raddr];
        if (lb1_ren) lb1_rdata <= lb1[lb1_raddr];
    end

    // ================================================================ source read FSM
    always @(posedge clk) begin
        if (!rst_n) begin
            rstate        <= R_IDLE;
            src_req_addr  <= 32'd0;
            src_req_beats <= 8'd0;
            r_beats       <= 8'd0;
            r_count       <= 8'd0;
            r_beatbase    <= 7'd0;
            r_mode        <= 1'b0;
            r_sel         <= 1'b0;
            r_scratch     <= 24'd0;
            r_done        <= 1'b0;
            r_timeout     <= 1'b0;
            r_timeout_cnt <= 14'd0;
            lb_wr_en      <= 1'b0;
            lb_wr_sel     <= 1'b0;
            lb_wr_addr    <= 7'd0;
            lb_wr_data    <= 256'd0;
        end else begin
            r_done   <= 1'b0;
            lb_wr_en <= 1'b0;

            case (rstate)
                R_IDLE: begin
                            if (r_start) begin
                        r_beats    <= rq_beats;
                        src_req_addr  <= rq_addr;
                        src_req_beats <= rq_beats;
                        r_beatbase <= rq_beatbase;
                        r_mode     <= rq_mode;
                        r_sel      <= rq_sel;
                        r_count    <= 8'd0;
                        r_timeout  <= 1'b0;
                        r_timeout_cnt <= 14'd0;
                        rstate     <= R_REQ;
                    end
                end
                R_REQ: begin
                    // address/beats were latched in R_IDLE; valid is a
                    // combinational decode of R_REQ so a ready client sees it.
                    if (r_timeout_cnt >= 14'd4096) begin
                                    r_timeout <= 1'b1;
                        rstate    <= R_IDLE;
                    end else begin
                        r_timeout_cnt <= r_timeout_cnt + 14'd1;
                        if (src_req_ready) begin
                                            rstate        <= R_DATA;
                        end
                    end
                end
                R_DATA: begin
                            if (r_timeout_cnt >= 14'd8192) begin
                        r_timeout <= 1'b1;
                        rstate    <= R_IDLE;
                    end else begin
                        r_timeout_cnt <= r_timeout_cnt + 14'd1;
                        if (src_rdata_valid) begin
                            if (r_mode == 1'b0) begin
                                lb_wr_en   <= 1'b1;
                                lb_wr_sel  <= r_sel;
                                lb_wr_addr <= r_beatbase + r_count[6:0];
                                lb_wr_data <= src_rdata;
                            end else begin
                                r_scratch <= src_rdata[23:0];
                            end
                            r_count <= r_count + 8'd1;
                            if (r_count + 8'd1 == r_beats)
                                rstate <= R_WAIT;
                        end
                    end
                end
                R_WAIT: begin
                            if (r_timeout_cnt >= 14'd8192) begin
                        r_timeout <= 1'b1;
                        rstate    <= R_IDLE;
                    end else begin
                        r_timeout_cnt <= r_timeout_cnt + 14'd1;
                        if (src_rsp_done) begin
                            r_done <= 1'b1;
                            rstate <= R_IDLE;
                        end
                    end
                end
                default: rstate <= R_IDLE;
            endcase
        end
    end

    // ================================================================ write FIFO / writer
    wire do_push = wf_push && (wf_count != 4'd8);
    wire w_timeout = (w_timeout_cnt >= 14'd8192);
    wire w_finish = ((wstate == W_REQ) && w_timeout) ||
                    ((wstate == W_DATA) && (w_timeout ||
                     (dst_wdata_ready && dst_rsp_done))) ||
                    ((wstate == W_RSP) && (dst_rsp_done || w_timeout));
    wire do_pop = w_finish && (wf_count != 4'd0);

    always @(posedge clk) begin
        if (!rst_n) begin
            wf_wp     <= 3'd0;
            wf_rp     <= 3'd0;
            wf_count  <= 4'd0;
            wstate    <= W_IDLE;
            w_addr    <= 32'd0;
            w_data    <= 256'd0;
            w_timeout_cnt <= 14'd0;
        end else begin
            if (do_push)
                wf_mem[wf_wp] <= wf_push_data;
            if (do_push)
                wf_wp <= wf_wp + 3'd1;
            if (do_pop)
                wf_rp <= wf_rp + 3'd1;
            case ({do_push, do_pop})
                2'b10: wf_count <= wf_count + 4'd1;
                2'b01: wf_count <= wf_count - 4'd1;
                default: wf_count <= wf_count;
            endcase

            case (wstate)
                W_IDLE: begin
                    w_timeout_cnt <= 14'd0;
                    if (wf_count != 4'd0) begin
                        w_addr <= wf_head[287:256];
                        w_data <= wf_head[255:0];
                        wstate <= W_REQ;
                    end
                end
                W_REQ: begin
                    w_timeout_cnt <= w_timeout_cnt + 14'd1;
                    if (w_timeout)
                        wstate <= W_IDLE;
                    else if (dst_req_ready)
                        wstate <= W_DATA;
                end
                W_DATA: begin
                    w_timeout_cnt <= w_timeout_cnt + 14'd1;
                    if (w_timeout)
                        wstate <= W_IDLE;
                    else if (dst_wdata_ready)
                        wstate <= dst_rsp_done ? W_IDLE : W_RSP;
                end
                W_RSP: begin
                    w_timeout_cnt <= w_timeout_cnt + 14'd1;
                    if (dst_rsp_done || w_timeout)
                        wstate <= W_IDLE;
                end
                default: wstate <= W_IDLE;
            endcase
        end
    end

    // ================================================================ helpers
    function [7:0] exp_r5(input [4:0] v); begin exp_r5 = {v, v[4:2]}; end endfunction
    function [7:0] exp_g6(input [5:0] v); begin exp_g6 = {v, v[5:4]}; end endfunction
    function [7:0] exp_b5(input [4:0] v); begin exp_b5 = {v, v[4:2]}; end endfunction

    /* verilator lint_off UNUSEDSIGNAL */
    function [7:0] gray8(input [7:0] r, input [7:0] g, input [7:0] b);
        reg [15:0] s;
        begin
            s = 16'd77 * {8'd0, r} + 16'd150 * {8'd0, g} +
                16'd29 * {8'd0, b} + 16'd128;
            gray8 = s[15:8];
        end
    endfunction

    function [6:0] beat7(input [15:0] a);
        begin beat7 = a[10:4]; end
    endfunction

    function [3:0] lane_of(input [15:0] a);
        begin lane_of = a[3:0]; end
    endfunction
    /* verilator lint_on UNUSEDSIGNAL */

    function [7:0] rne18(input [31:0] acc);
        reg [31:0] q;
        reg [17:0] rem;
        begin
            q   = acc >> 18;
            rem = acc[17:0];
            if (rem > 18'd131072 || (rem == 18'd131072 && q[0]))
                q = q + 32'd1;
            rne18 = q[7:0];
        end
    endfunction

    function signed [63:0] smul64(input signed [63:0] a, input signed [63:0] b);
        begin smul64 = a * b; end
    endfunction

    // ================================================================ pixel wires
    wire [3:0] lane0 = pix_lane;
    wire [3:0] lane1 = lane0 + 4'd1;
    wire       ix_last = (pix_ix >= (job_crop_w - 16'd1));

    wire [15:0] p00_0 = c0_lo[16*lane0 +: 16];
    wire [15:0] p00_1 = ix_last ? p00_0 :
                        ((lane0 == 4'd15) ? c0_hi[15:0] :
                                           c0_lo[16*lane1 +: 16]);
    wire [15:0] p01_0 = c1_lo[16*lane0 +: 16];
    wire [15:0] p01_1 = ix_last ? p01_0 :
                        ((lane0 == 4'd15) ? c1_hi[15:0] :
                                           c1_lo[16*lane1 +: 16]);

    // registered pixel words and weights
    wire [7:0] q00_r = exp_r5(q00_0[15:11]);
    wire [7:0] q00_g = exp_g6(q00_0[10:5]);
    wire [7:0] q00_b = exp_b5(q00_0[4:0]);
    wire [7:0] q10_r = exp_r5(q00_1[15:11]);
    wire [7:0] q10_g = exp_g6(q00_1[10:5]);
    wire [7:0] q10_b = exp_b5(q00_1[4:0]);
    wire [7:0] q01_r = exp_r5(q01_0[15:11]);
    wire [7:0] q01_g = exp_g6(q01_0[10:5]);
    wire [7:0] q01_b = exp_b5(q01_0[4:0]);
    wire [7:0] q11_r = exp_r5(q01_1[15:11]);
    wire [7:0] q11_g = exp_g6(q01_1[10:5]);
    wire [7:0] q11_b = exp_b5(q01_1[4:0]);

    wire [9:0] qwf0_w = 10'd512 - {1'b0, pix_fx};
    wire [9:0] qwf1_w = {1'b0, pix_fx};
    wire [9:0] qwg0_w = 10'd512 - {1'b0, pix_fy};
    wire [9:0] qwg1_w = {1'b0, pix_fy};
    wire [31:0] qacc_r = q00_r * qw00_q + q10_r * qw10_q +
                         q01_r * qw01_q + q11_r * qw11_q;
    wire [31:0] qacc_g = q00_g * qw00_q + q10_g * qw10_q +
                         q01_g * qw01_q + q11_g * qw11_q;
    wire [31:0] qacc_b = q00_b * qw00_q + q10_b * qw10_q +
                         q01_b * qw01_q + q11_b * qw11_q;

    wire [7:0]  bil_r = rne18(accq_r);
    wire [7:0]  bil_g = rne18(accq_g);
    wire [7:0]  bil_b = rne18(accq_b);

    wire [7:0] sample_r = (phase == PH_COARSE) ? bil_r :
                          (job_model == M_OCR) ? nearq_gray : nearq_r;
    wire [7:0] sample_g = (phase == PH_COARSE) ? bil_g : nearq_g;
    wire [7:0] sample_b = (phase == PH_COARSE) ? bil_b : nearq_b;

    wire [7:0] out_s8_r = (q_pad ? 8'd128 : sample_r) ^ 8'h80;
    wire [7:0] out_s8_g = (q_pad ? 8'd128 : sample_g) ^ 8'h80;
    wire [7:0] out_s8_b = (q_pad ? 8'd128 : sample_b) ^ 8'h80;

    wire [7:0] push_r = (phase == PH_RECT) ? (q_pad ? 8'h00 : q_scr0) : out_s8_r;
    wire [7:0] push_g = (phase == PH_RECT) ? (q_pad ? 8'h00 : q_scr1) : out_s8_g;
    wire [7:0] push_b = (phase == PH_RECT) ? (q_pad ? 8'h00 : q_scr2) : out_s8_b;

    wire [1:0]  out_chan = (job_model == M_OCR) ? 2'd1 : 2'd3;
    wire        pack_last = (pcount == 6'd31);
    wire        fifo_room3 = (wf_count <= 4'd5);
    wire        fifo_room1 = (wf_count != 4'd8);

    wire [255:0] pack0_next = {push_r, pack0[255:8]};
    wire [255:0] pack1_next = {push_g, pack1[255:8]};
    wire [255:0] pack2_next = {push_b, pack2[255:8]};

    wire [15:0] beat_idx = x >> 5;
    wire [31:0] beat_off = {16'd0, beat_idx} << 5;
    wire [31:0] pix_scratch_idx = {16'd0, y} * job_dst_w + {16'd0, x};
    wire [31:0] scratch_addr = job_scratch + (pix_scratch_idx << 5);
    wire [31:0] rect_pix_idx = pix_hy[31:0] * job_dst_w + pix_hx[31:0];
    wire [31:0] rect_scratch_addr = job_scratch + (rect_pix_idx << 5);

    // ================================================================ row setup pipeline
    // Stage 0: dy = y - top.  Stage 1: cy = (2*dy+1)*sy - 256 (or the nearest
    // LUT).  Stage 2: ix-equivalent clamp/valid.  Stage 3: row byte addresses.
    // Splitting this once-per-row arithmetic keeps the address multiply off the
    // clock critical path.
    reg  [2:0]  row_stage;
    reg  [15:0] dy_q;
    reg  signed [31:0] cy_q;
    reg  [8:0]  fy_q;
    reg  [15:0] src_row0_q, src_row1_q;
    reg  [15:0] iy1_use_q;
    reg  [15:0] iy_use_q;
    reg  [8:0]  fy_use_q;
    reg         row_pad_q, fetch_two_q;
    reg  [31:0] row1_base_r;

    wire signed [31:0] crop_h_s = $signed({16'd0, job_crop_h});
    wire signed [31:0] cy_calc = ($signed({16'd0, dy_q}) * 32'sd2 + 32'sd1) *
                                 $signed({16'd0, job_sy}) - 32'sd256;
    wire signed [31:0] iy_raw = cy_q >>> 9;
    wire signed [31:0] crop_h_m1_s = $signed({16'd0, job_crop_h_m1});
    wire [15:0] iy_clamp_val = ((iy_raw >= crop_h_m1_s) && (fy_q != 9'd0)) ?
                               job_crop_h_m1 : iy_raw[15:0];
    wire [8:0]  fy_clamp_val = ((iy_raw >= crop_h_m1_s) && (fy_q != 9'd0)) ?
                               9'd0 : fy_q;
    wire [31:0] row0_base_q = job_src +
        ({16'd0, src_row0_q} * SRC_ROW_B);
    wire [31:0] row1_base_q = job_src +
        ({16'd0, src_row1_q} * SRC_ROW_B);

    // ================================================================ pixel setup combinational
    wire signed [31:0] crop_w_s = $signed({16'd0, job_crop_w});
    wire [9:0]  dx_now = x[9:0] - job_left[9:0];
    wire [15:0] sx_now = {5'd0, sx_lut_r};
    wire signed [31:0] ix_use = ix_use_q;
    wire [8:0] fx_use = fx_use_q;
    wire signed [31:0] crop_w_m1_s = $signed({16'd0, job_crop_w_m1});
    wire [15:0] ix_clamped_use = ((ix_use >= crop_w_m1_s) &&
                                  (fx_use != 9'd0)) ?
                                 job_crop_w_m1 : ix_use[15:0];
    wire [6:0] beat_coarse = beat7(job_crop_x + ix_clamped_use);
    wire [6:0] beat_nearest = beat7(job_crop_x + sx_now);

    // ================================================================ model request decode
    wire [3:0] req_model = {1'b0, cfg_ctrl[3:1]};
    wire [15:0] req_dw = (req_model == M_COARSE) ? 16'd640 :
                         (req_model == M_HELMET) ? 16'd96  :
                         (req_model == M_PLATE)  ? 16'd192 :
                                                   16'd160;
    wire [15:0] req_dh = (req_model == M_COARSE) ? 16'd384 :
                         (req_model == M_HELMET) ? 16'd96  :
                         (req_model == M_PLATE)  ? 16'd128 :
                                                   16'd32;

    wire row_in_content = (y >= job_top) && (y < (job_top + job_ch));

    // ================================================================ main FSM
    integer m;
    always @(posedge clk) begin
        if (!rst_n) begin
            state        <= S_IDLE;
            busy_r       <= 1'b0;
            done_r       <= 1'b0;
            error_r      <= 1'b0;
            src_fault_r  <= 1'b0;
            dst_fault_r  <= 1'b0;
            cfg_error_r  <= 1'b0;
            job_model    <= M_COARSE;
            done_pulse   <= 1'b0;
            error_pulse  <= 1'b0;
            phase        <= PH_COARSE;
            y            <= 16'd0;
            x            <= 16'd0;
            fetch_pad_row<= 1'b0;
            fetch_two    <= 1'b0;
            fetch_step   <= 2'd0;
            row_pad      <= 1'b0;
            pix_ix       <= 16'd0;
            pix_fx       <= 9'd0;
            pix_fy       <= 9'd0;
            pix_pad      <= 1'b1;
            pix_lane     <= 4'd0;
            cx_cur       <= 32'sd0;
            pack0        <= 256'd0;
            pack1        <= 256'd0;
            pack2        <= 256'd0;
            pcount       <= 6'd0;
            pend0        <= 288'd0;
            pend1        <= 288'd0;
            pend2        <= 288'd0;
            pend_cnt     <= 3'd0;
            row1_base_r  <= 32'd0;
            cache_valid  <= 1'b0;
            cache_bi     <= 7'd0;
            c0_lo        <= 256'd0;
            c0_hi        <= 16'd0;
            c1_lo        <= 256'd0;
            c1_hi        <= 16'd0;
            lut_i        <= 16'd0;
            row_stage    <= 3'd0;
            src_row0_q   <= 16'd0;
            src_row1_q   <= 16'd0;
            dy_q         <= 16'd0;
            cy_q         <= 32'sd0;
            fy_q         <= 9'd0;
            iy_use_q     <= 16'd0;
            fy_use_q     <= 9'd0;
            row_pad_q    <= 1'b0;
            p_ix         <= 16'd0;
            p_fx         <= 9'd0;
            p_lane       <= 4'd0;
            p_beat       <= 7'd0;
            p_pad        <= 1'b0;
            fetch_two_q  <= 1'b0;
            lut_phase    <= 1'b0;
            job_cw32     <= 32'd0;
            left_edge    <= 16'd0;
            right_edge   <= 16'd0;
            xn_cur       <= 64'sd0;
            yn_cur       <= 64'sd0;
            den_cur      <= 64'sd0;
            pix_hx       <= 64'sd0;
            pix_hy       <= 64'sd0;
            hd_req       <= 1'b0;
            row_xn_p     <= 64'sd0;
            row_yn_p     <= 64'sd0;
            row_den_p    <= 64'sd0;
            row_last_q   <= 1'b0;
            x_end_q      <= 1'b0;
            rect_check_q <= 1'b0;
            rect_invalid_q <= 1'b0;
            start_phase <= 1'b0;
            start_ok <= 1'b0;
            cfg_phase <= 1'b0;
            cfg_ch_ok <= 1'b0;
            cfg_scratch_ok <= 1'b0;
            job_ch_q <= 16'd0;
            setup_phase  <= 1'b0;
            qw00_q <= 20'd0; qw10_q <= 20'd0; qw01_q <= 20'd0; qw11_q <= 20'd0;
            cx_use_q     <= 32'sd0;
            ix_use_q     <= 32'sd0;
            fx_use_q     <= 9'd0;
            wf_push      <= 1'b0;
            wf_push_data <= 288'd0;
            r_start      <= 1'b0;
            rq_addr      <= 32'd0;
            rq_beats     <= 8'd8;
            rq_beatbase  <= 7'd0;
            rq_mode      <= 1'b0;
            rq_sel       <= 1'b0;
            r_start_pending <= 1'b0;
            div32_start  <= 1'b0;
            div32_go     <= 1'b0;
            hd_start     <= 1'b0;
            lb0_ren      <= 1'b0;
            lb1_ren      <= 1'b0;
            lb0_raddr    <= 7'd0;
            lb1_raddr    <= 7'd0;
        end else begin
            done_pulse  <= 1'b0;
            error_pulse <= 1'b0;
            wf_push     <= 1'b0;
            r_start     <= 1'b0;
            div32_start <= 1'b0;
            hd_start    <= 1'b0;
            lb0_ren     <= 1'b0;
            lb1_ren     <= 1'b0;

            if (clear_status_req) begin
                done_r      <= 1'b0;
                error_r     <= 1'b0;
                src_fault_r <= 1'b0;
                dst_fault_r <= 1'b0;
                cfg_error_r <= 1'b0;
            end

            // Latched bus faults force the job into ERROR.
            if ((r_timeout || (w_timeout && wstate != W_IDLE)) &&
                (state != S_IDLE) && (state != S_ERROR)) begin
                if (r_timeout) src_fault_r <= 1'b1; else dst_fault_r <= 1'b1;
                error_r     <= 1'b1;
                error_pulse <= 1'b1;
                state       <= S_ERROR;
            end

            case (state)
                S_IDLE: begin
                    if (start_phase) begin
                        // Stage 2: decide on the registered config check.
                        start_phase <= 1'b0;
                        if (!start_ok) begin
                            cfg_error_r <= 1'b1;
                            error_r     <= 1'b1;
                            error_pulse <= 1'b1;
                            state       <= S_ERROR;
                        end else begin
                            phase <= (req_model == M_COARSE) ? PH_COARSE :
                                     (req_model == M_OCR)    ? PH_NEAREST :
                                     (req_model == M_HELMET) ? PH_NEAREST :
                                                               PH_SCRATCH;
                            div32_num   <= {8'd0, cfg_crop_wh[15:0], 8'd0} +
                                           {17'd0, cfg_scale[15:1]};
                            div32_den   <= {16'd0, cfg_scale[15:0]};
                            div32_go    <= 1'b1;
                            state       <= S_CFG_CW;
                        end
                    end else begin
                    busy_r <= 1'b0;
                    if (start_req) begin
                        busy_r      <= 1'b1;
                        done_r      <= 1'b0;
                        error_r     <= 1'b0;
                        src_fault_r <= 1'b0;
                        dst_fault_r <= 1'b0;
                        cfg_error_r <= 1'b0;
                        job_model   <= req_model;
                        job_src     <= cfg_src;
                        job_dst_base<= cfg_dst + (cfg_ctrl[4] ? ARENA_BYTES : 32'd0);
                        job_dst_w   <= cfg_shape[15:0];
                        job_dst_h   <= cfg_shape[31:16];
                        job_crop_x  <= cfg_crop_xy[15:0];
                        job_crop_y  <= cfg_crop_xy[31:16];
                        job_crop_w  <= cfg_crop_wh[15:0];
                        job_crop_h  <= cfg_crop_wh[31:16];
                        job_crop_w_m1 <= cfg_crop_wh[15:0] - 16'd1;
                        job_crop_h_m1 <= cfg_crop_wh[31:16] - 16'd1;
                        job_sx      <= cfg_scale[15:0];
                        job_sy      <= cfg_scale[31:16];
                        cx_cur      <= 32'sd0;
                        for (m = 0; m < 8; m = m + 1)
                            homo[m] <= {{32{cfg_homo[m][31]}}, cfg_homo[m]};

                        start_ok <= !((req_model > M_OCR) ||
                            (cfg_shape[15:0] != req_dw) ||
                            (cfg_shape[31:16] != req_dh) ||
                            (cfg_crop_wh[15:0] == 16'd0) ||
                            (cfg_crop_wh[31:16] == 16'd0) ||
                            (cfg_scale[15:0] == 16'd0) ||
                            (cfg_scale[31:16] == 16'd0) ||
                            (({16'd0, cfg_crop_xy[15:0]} + {16'd0, cfg_crop_wh[15:0]}) > 32'd1280) ||
                            (({16'd0, cfg_crop_xy[31:16]} + {16'd0, cfg_crop_wh[31:16]}) > 32'd720) ||
                            (cfg_src[4:0] != 5'd0) ||
                            (cfg_dst[4:0] != 5'd0) ||
                            (cfg_shape[4:0] != 5'd0));
                        start_phase <= 1'b1;
                    end
                    end
                end

                S_CFG_CW: begin
                    if (div32_go) begin
                        div32_start <= 1'b1;
                        div32_go    <= 1'b0;
                    end else if (div32_done) begin
                        job_cw      <= div32_q[15:0];
                        job_cw32    <= div32_q;
                        div32_num   <= {8'd0, cfg_crop_wh[31:16], 8'd0} +
                                       {17'd0, cfg_scale[31:17]};
                        div32_den   <= {16'd0, cfg_scale[31:16]};
                        div32_go    <= 1'b1;
                        state       <= S_CFG_CH;
                    end
                end

                S_CFG_CH: begin
                    if (div32_go) begin
                        div32_start <= 1'b1;
                        div32_go    <= 1'b0;
                    end else if (div32_done) begin
                        // Stage 1: register the fit checks so the compare
                        // tree is not in the CFG state/divider cone.
                        job_ch      <= div32_q[15:0];
                        job_ch_q    <= div32_q[15:0];
                        cfg_ch_ok   <= (div32_q != 32'd0) &&
                                       (job_cw32 != 32'd0) &&
                                       (job_cw32 <= {16'd0, job_dst_w}) &&
                                       (div32_q <= {16'd0, job_dst_h});
                        cfg_scratch_ok <= !((req_model == M_PLATE) &&
                                            ((SCRATCH_OFF +
                                              32'd32 * {16'd0, job_dst_w} *
                                              {16'd0, job_dst_h}) > ARENA_BYTES));
                        cfg_phase   <= 1'b1;
                    end else if (cfg_phase) begin
                        start_phase <= 1'b0;
            start_ok <= 1'b0;
            cfg_phase <= 1'b0;
                        if (!cfg_ch_ok) begin
                            cfg_error_r <= 1'b1;
                            error_r     <= 1'b1;
                            error_pulse <= 1'b1;
                            state       <= S_ERROR;
                        end else begin
                            job_left    <= (job_dst_w - job_cw) >> 1;
                            job_top     <= (job_dst_h - job_ch_q) >> 1;
                            left_edge   <= (job_dst_w - job_cw) >> 1;
                            right_edge  <= ((job_dst_w - job_cw) >> 1) + job_cw;
                            job_plane   <= {16'd0, job_dst_w} * {16'd0, job_dst_h};
                            job_scratch <= job_dst_base + SCRATCH_OFF;
                            lut_i       <= 16'd0;
                            lut_phase   <= 1'b0;
                            if (!cfg_scratch_ok) begin
                                cfg_error_r <= 1'b1;
                                error_r     <= 1'b1;
                                error_pulse <= 1'b1;
                                state       <= S_ERROR;
                            end else if (req_model == M_COARSE) begin
                                y <= 16'd0;
                                x <= 16'd0;
                                state <= S_ROW_SETUP;
                            end else begin
                                div32_num <= {16'd0, job_crop_w};
                                div32_den <= {15'd0, job_cw} << 1;
                                div32_go  <= 1'b1;
                                state     <= S_LUT;
                            end
                        end
                    end
                end

                S_LUT: begin
                    if (div32_go) begin
                        div32_start <= 1'b1;
                        div32_go    <= 1'b0;
                    end else if (div32_done) begin
                        if (lut_phase == 1'b0)
                            sx_lut[lut_i[9:0]] <= div32_q[10:0];
                        else
                            sy_lut[lut_i[9:0]] <= div32_q[10:0];
                        if (lut_i + 16'd1 ==
                            ((lut_phase == 1'b0) ? job_cw : job_ch)) begin
                            if (lut_phase == 1'b1) begin
                                y <= 16'd0;
                                x <= 16'd0;
                                state <= S_ROW_SETUP;
                            end else begin
                                lut_phase <= 1'b1;
                                lut_i     <= 16'd0;
                                div32_num <= {16'd0, job_crop_h};
                                div32_den <= {15'd0, job_ch} << 1;
                                div32_go  <= 1'b1;
                            end
                        end else begin
                            lut_i <= lut_i + 16'd1;
                            if (lut_phase == 1'b0)
                                div32_num <= ((({16'd0, lut_i} + 32'd1) << 1) + 32'd1) *
                                             {16'd0, job_crop_w};
                            else
                                div32_num <= ((({16'd0, lut_i} + 32'd1) << 1) + 32'd1) *
                                             {16'd0, job_crop_h};
                            div32_den <= (lut_phase == 1'b0) ?
                                         ({15'd0, job_cw} << 1) :
                                         ({15'd0, job_ch} << 1);
                            div32_go  <= 1'b1;
                        end
                    end
                end

                S_ROW_SETUP: begin
                    if (phase == PH_RECT) begin
                        state <= S_RECT_ROW;
                    end else begin
                        case (row_stage)
                            3'd0: begin
                                cache_valid <= 1'b0;
                                x <= 16'd0;
                                x_end_q <= (16'd1 >= job_dst_w);
                                dy_q <= y - job_top;
                                fetch_two_q <= (phase == PH_COARSE);
                                if (phase == PH_COARSE)
                                    cx_cur <= $signed({16'd0, job_sx}) - 32'sd256 -
                                              (($signed({16'd0, job_left}) *
                                                $signed({16'd0, job_sx})) <<< 1);
                                row_stage <= 3'd1;
                            end
                            3'd1: begin
                                if (phase == PH_COARSE) begin
                                    cy_q <= cy_calc;
                                    fy_q <= cy_calc[8:0];
                                end else begin
                                    sy_lut_addr <= dy_q[9:0];
                                end
                                row_stage <= 3'd2;
                            end
                            3'd2: begin
                                if (phase == PH_COARSE) begin
                                    iy_use_q <= iy_clamp_val;
                                    fy_use_q <= fy_clamp_val;
                                    row_pad_q <= !row_in_content ||
                                                 (iy_raw < 32'sd0) ||
                                                 (iy_raw >= crop_h_s);
                                    row_stage <= 3'd3;
                                end else begin
                                    // sy_lut_r is loaded at this edge; consume
                                    // it in row_stage 3.
                                    row_stage <= 3'd3;
                                end
                            end
                            3'd3: begin
                                if (phase != PH_COARSE) begin
                                    iy_use_q <= {5'd0, sy_lut_r};
                                    fy_use_q <= 9'd0;
                                    row_pad_q <= !row_in_content;
                                end
                                row_stage <= 3'd4;
                            end
                            3'd4: begin
                                src_row0_q <= job_crop_y + iy_use_q;
                                iy1_use_q <= (iy_use_q + 16'd1 >= job_crop_h) ?
                                             job_crop_h_m1 : (iy_use_q + 16'd1);
                                row_stage <= 3'd5;
                            end
                            3'd5: begin
                                src_row1_q <= job_crop_y + iy1_use_q;
                                row_stage <= 3'd6;
                            end
                            default: begin
                                row_stage <= 3'd0;
                                pix_fy <= fy_use_q;
                                fetch_two <= fetch_two_q;
                                row1_base_r <= row1_base_q;
                                if (row_pad_q) begin
                                    row_pad       <= 1'b1;
                                    fetch_pad_row <= 1'b1;
                                    state         <= S_ROW_WAIT;
                                end else begin
                                    row_pad       <= 1'b0;
                                    fetch_pad_row <= 1'b0;
                                    fetch_step    <= 2'd0;
                                    rq_mode       <= 1'b0;
                                    rq_sel        <= 1'b0;
                                    rq_beatbase   <= 7'd0;
                                    rq_addr       <= row0_base_q;
                                    rq_beats      <= 8'd8;
                                    r_start_pending <= 1'b1;
                                    state         <= S_ROW_FETCH;
                                end
                            end
                        endcase
                    end
                end

                S_ROW_FETCH: begin
                    if (r_start_pending) begin
                        r_start <= 1'b1;
                        r_start_pending <= 1'b0;
                    end
                    state <= S_ROW_WAIT;
                end

                S_ROW_WAIT: begin
                    if (fetch_pad_row) begin
                        row_pad <= 1'b1;
                        state   <= S_PIX_SETUP;
                    end else if (r_done) begin
                        if (rq_beatbase < 7'd72) begin
                            rq_beatbase <= rq_beatbase + 7'd8;
                            rq_addr     <= rq_addr + 32'd256;
                            r_start_pending <= 1'b1;
                            state       <= S_ROW_FETCH;
                        end else if ((fetch_step == 2'd0) && fetch_two) begin
                            fetch_step  <= 2'd1;
                            rq_sel      <= 1'b1;
                            rq_addr     <= row1_base_r;
                            rq_beatbase <= 7'd0;
                            r_start_pending <= 1'b1;
                            state       <= S_ROW_FETCH;
                        end else begin
                            cache_valid <= 1'b0;
                            state       <= S_PIX_SETUP;
                        end
                    end
                end

                S_PIX_SETUP: begin
                    if (x_end_q) begin
                        y <= y + 16'd1;
                        row_last_q <= (y + 16'd1 >= job_dst_h);
                        state <= S_ROW_END;
                    end else begin
                        p_pad <= 1'b0;
                                    p_ix <= 16'd0;
                        p_fx <= 9'd0;
                        p_lane <= 4'd0;
                        p_beat <= 7'd0;
                        if (!setup_phase) begin
                            if (row_pad || (x < left_edge) ||
                                (x >= right_edge)) begin
                                p_pad <= 1'b1;
                                state <= S_PIX_SETUP2;
                            end else if (phase == PH_COARSE) begin
                                // Stage 1: capture cx_cur.  The address,
                                // beat and cache compare are formed in the
                                // next cycle from this register.
                                cx_use_q   <= cx_cur;
                                ix_use_q   <= cx_cur >>> 9;
                                fx_use_q   <= cx_cur[8:0];
                                setup_phase<= 1'b1;
                            end else begin
                                // Nearest/OCR: register the sx LUT index,
                                // read the LUT, then form the pixel address
                                // in S_LUT_SETUP.
                                sx_lut_addr <= dx_now[9:0];
                                state       <= S_LUT_RD;
                            end
                        end else begin
                            setup_phase <= 1'b0;
                            if ((cx_use_q < 0) || (ix_use >= crop_w_s)) begin
                                p_pad <= 1'b1;
                            end else begin
                                p_ix <= ix_clamped_use;
                                p_lane <= lane_of(job_crop_x + ix_clamped_use);
                                p_fx <= (ix_use >= crop_w_m1_s) ?
                                        9'd0 : fx_use;
                                p_beat <= beat_coarse;
                            end
                            state <= S_PIX_SETUP2;
                        end
                    end
                end

                S_LUT_RD: begin
                    // sx_lut_r is loaded at the end of this cycle.
                    state <= S_LUT_SETUP;
                end

                S_LUT_SETUP: begin
                    p_ix   <= sx_now;
                    p_lane <= lane_of(job_crop_x + sx_now);
                    p_fx   <= 9'd0;
                    p_beat <= beat_nearest;
                    state  <= S_PIX_SETUP2;
                end

                S_ROW_END: begin
                    if (row_last_q) begin
                        if (phase == PH_SCRATCH)
                            state <= S_SCRATCH_WAIT;
                        else
                            state <= S_FINISH;
                    end else if (phase == PH_RECT) begin
                        state <= S_RECT_ROW;
                    end else begin
                        state <= S_ROW_SETUP;
                    end
                end

                S_PIX_SETUP2: begin
                    pix_ix   <= p_ix;
                    pix_fx   <= p_fx;
                    pix_lane <= p_lane;
                    pix_pad  <= p_pad;
                    if (p_pad) begin
                        state <= S_PIX_EXTRACT;
                    end else if ((!cache_valid) || (p_beat != cache_bi)) begin
                        cache_bi <= p_beat;
                        state    <= S_CACHE_REQ;
                    end else begin
                        state <= S_PIX_EXTRACT;
                    end
                end

                S_CACHE_REQ: begin
                    lb0_ren   <= 1'b1;
                    lb1_ren   <= fetch_two;
                    lb0_raddr <= cache_bi;
                    lb1_raddr <= cache_bi;
                    state     <= S_CACHE_LO;
                end

                S_CACHE_LO: begin
                    // The synchronous line-buffer read lands in lb*_rdata at
                    // the end of this cycle; capture it in S_CACHE_LO2.
                    state <= S_CACHE_LO2;
                end

                S_CACHE_LO2: begin
                    c0_lo <= lb0_rdata;
                    if (fetch_two) c1_lo <= lb1_rdata;
                    if (cache_bi < 7'd79) begin
                        lb0_raddr <= cache_bi + 7'd1;
                        lb1_raddr <= cache_bi + 7'd1;
                        lb0_ren   <= 1'b1;
                        lb1_ren   <= fetch_two;
                        state     <= S_CACHE_HI;
                    end else begin
                        c0_hi <= 16'd0;
                        c1_hi <= 16'd0;
                        cache_valid <= 1'b1;
                        state <= S_PIX_EXTRACT;
                    end
                end

                S_CACHE_HI: begin
                    state <= S_CACHE_HI2;
                end

                S_CACHE_HI2: begin
                    c0_hi <= lb0_rdata[15:0];
                    if (fetch_two) c1_hi <= lb1_rdata[15:0];
                    cache_valid <= 1'b1;
                    state <= S_PIX_EXTRACT;
                end

                S_PIX_EXTRACT: begin
                    q00_0 <= p00_0;
                    q00_1 <= p00_1;
                    q01_0 <= p01_0;
                    q01_1 <= p01_1;
                    qw00_q <= qwf0_w * qwg0_w;
                    qw10_q <= qwf1_w * qwg0_w;
                    qw01_q <= qwf0_w * qwg1_w;
                    qw11_q <= qwf1_w * qwg1_w;
                    q_pad <= pix_pad;
                    q_scr0 <= r_scratch[7:0];
                    q_scr1 <= r_scratch[15:8];
                    q_scr2 <= r_scratch[23:16];
                    state <= S_PIX_ACC;
                end

                S_PIX_ACC: begin
                    if (phase == PH_COARSE) begin
                        accq_r <= qacc_r;
                        accq_g <= qacc_g;
                        accq_b <= qacc_b;
                    end else begin
                        nearq_r <= q00_r;
                        nearq_g <= q00_g;
                        nearq_b <= q00_b;
                        nearq_gray <= gray8(q00_r, q00_g, q00_b);
                    end
                    state <= S_PIX_CALC;
                end

                S_PIX_CALC: begin
                    if (phase == PH_SCRATCH) begin
                        if (wf_count < 4'd8) begin
                            wf_push <= 1'b1;
                            wf_push_data <= {scratch_addr,
                                             {232'd0, push_b, push_g, push_r}};
                            x <= x + 16'd1;
                            x_end_q <= (x + 16'd1 >= job_dst_w);
                            state <= S_PIX_NEXT;
                        end
                    end else if (pend_cnt == 3'd0) begin
                        if (!pack_last) begin
                            pack0 <= pack0_next;
                            pack1 <= pack1_next;
                            pack2 <= pack2_next;
                            pcount <= pcount + 6'd1;
                            x <= x + 16'd1;
                            x_end_q <= (x + 16'd1 >= job_dst_w);
                            state <= S_PIX_NEXT;
                        end else if ((out_chan == 2'd1 && fifo_room1) ||
                                     (out_chan == 2'd3 && fifo_room3)) begin
                            pend0 <= {row_addr0 + beat_off, pack0_next};
                            pend1 <= {row_addr1 + beat_off, pack1_next};
                            pend2 <= {row_addr2 + beat_off, pack2_next};
                            pend_cnt <= (out_chan == 2'd1) ? 3'd1 : 3'd3;
                            pack0 <= 256'd0;
                            pack1 <= 256'd0;
                            pack2 <= 256'd0;
                            pcount <= 6'd0;
                            state <= S_FLUSH;
                        end
                    end
                end

                S_FLUSH: begin
                    if ((pend_cnt != 3'd0) && (wf_count != 4'd8)) begin
                        wf_push <= 1'b1;
                        wf_push_data <= pend0;
                        if (pend_cnt == 3'd1) begin
                            pend_cnt <= 3'd0;
                            x <= x + 16'd1;
                            x_end_q <= (x + 16'd1 >= job_dst_w);
                            if (phase == PH_RECT) begin
                                xn_cur  <= xn_cur + homo[0];
                                yn_cur  <= yn_cur + homo[3];
                                den_cur <= den_cur + homo[6];
                                state   <= S_RECT_PIX;
                            end else begin
                                if (phase == PH_COARSE)
                                    cx_cur <= cx_cur +
                                              ($signed({16'd0, job_sx}) <<< 1);
                                state <= S_PIX_SETUP;
                            end
                        end else begin
                            pend0 <= pend1;
                            pend1 <= pend2;
                            pend_cnt <= pend_cnt - 3'd1;
                        end
                    end
                end

                S_PIX_NEXT: begin
                    if (phase == PH_RECT) begin
                        xn_cur  <= xn_cur + homo[0];
                        yn_cur  <= yn_cur + homo[3];
                        den_cur <= den_cur + homo[6];
                        state   <= S_RECT_PIX;
                    end else begin
                        if (phase == PH_COARSE)
                            cx_cur <= cx_cur + ($signed({16'd0, job_sx}) <<< 1);
                        state <= S_PIX_SETUP;
                    end
                end

                S_SCRATCH_WAIT: begin
                    if ((wf_count == 4'd0) && (wstate == W_IDLE)) begin
                        phase <= PH_RECT;
                        y <= 16'd0;
                        x <= 16'd0;
                        x_end_q <= (16'd1 >= job_dst_w);
                        state <= S_RECT_ROW;
                    end
                end

                S_RECT_ROW: begin
                    row_xn_p  <= smul64(homo[1], {{48'd0, y}});
                    row_yn_p  <= smul64(homo[4], {{48'd0, y}});
                    row_den_p <= smul64(homo[7], {{48'd0, y}});
                    x <= 16'd0;
                    x_end_q <= (16'd1 >= job_dst_w);
                    state <= S_RECT_ROW2;
                end

                S_RECT_ROW2: begin
                    // Register the multiplier outputs, then add the row
                    // constants in a separate stage so the 32x16 DSP product
                    // no longer shares a path with the 64-bit accumulate.
                    xn_cur  <= row_xn_p + homo[2];
                    yn_cur  <= row_yn_p + homo[5];
                    den_cur <= row_den_p + 64'sd65536;
                    state   <= S_RECT_PIX;
                end

                S_RECT_PIX: begin
                    if (x_end_q) begin
                        y <= y + 16'd1;
                        row_last_q <= (y + 16'd1 >= job_dst_h);
                        state <= S_ROW_END;
                    end else if (den_cur == 64'sd0) begin
                        pix_pad <= 1'b1;
                        state   <= S_PIX_EXTRACT;
                    end else if (den_cur == 64'sd65536) begin
                        pix_hx <= xn_cur[63] ?
                                  -(((-xn_cur) + 64'sd32768) >> 16) :
                                   ((xn_cur + 64'sd32768) >> 16);
                        pix_hy <= yn_cur[63] ?
                                  -(((-yn_cur) + 64'sd32768) >> 16) :
                                   ((yn_cur + 64'sd32768) >> 16);
                        state <= S_RECT_VALID;
                    end else begin
                        hd_a   <= xn_cur;
                        hd_b   <= den_cur;
                        hd_req <= 1'b1;
                        state  <= S_RECT_DIVX;
                    end
                end

                S_RECT_DIVX: begin
                    if (hd_req) begin
                        hd_start <= 1'b1;
                        hd_req   <= 1'b0;
                    end else if (hd_done) begin
                        pix_hx <= hd_q;
                        hd_a   <= yn_cur;
                        hd_b   <= den_cur;
                        hd_req <= 1'b1;
                        state  <= S_RECT_DIVY;
                    end
                end

                S_RECT_DIVY: begin
                    if (hd_req) begin
                        hd_start <= 1'b1;
                        hd_req   <= 1'b0;
                    end else if (hd_done) begin
                        pix_hy <= hd_q;
                        state  <= S_RECT_VALID;
                    end
                end

                S_RECT_VALID: begin
                    if (!rect_check_q) begin
                        // Register the 64-bit rectangle bounds compare; the
                        // next cycle only looks at one flag.
                        rect_invalid_q <= (pix_hx < 64'sd0) ||
                                          (pix_hy < 64'sd0) ||
                                          (pix_hx >= $signed({48'd0, job_dst_w})) ||
                                          (pix_hy >= $signed({48'd0, job_dst_h}));
                        rect_check_q <= 1'b1;
                    end else begin
                        rect_check_q <= 1'b0;
                        if (rect_invalid_q) begin
                            pix_pad <= 1'b1;
                            state   <= S_PIX_EXTRACT;
                        end else begin
                            pix_pad <= 1'b0;
                            rq_addr <= rect_scratch_addr;
                            rq_beats     <= 8'd1;
                            rq_mode      <= 1'b1;
                            rq_beatbase  <= 7'd0;
                            rq_sel       <= 1'b0;
                            r_start_pending <= 1'b1;
                            state        <= S_RECT_READ;
                        end
                    end
                end

                S_RECT_READ: begin
                    if (r_start_pending) begin
                        r_start <= 1'b1;
                        r_start_pending <= 1'b0;
                    end else if (r_done) begin
                        state <= S_PIX_EXTRACT;
                    end
                end

                S_FINISH: begin
                    if ((wf_count == 4'd0) && (wstate == W_IDLE)) begin
                        done_r     <= 1'b1;
                        done_pulse <= 1'b1;
                        busy_r     <= 1'b0;
                        state      <= S_IDLE;
                    end
                end

                S_ERROR: begin
                    if ((wf_count == 4'd0) && (wstate == W_IDLE)) begin
                        busy_r <= 1'b0;
                        state  <= S_IDLE;
                    end
                end

                default: state <= S_IDLE;
            endcase
        end
    end

    // ================================================================ row addresses
    always @(posedge clk) begin
        if (!rst_n) begin
            row_addr0 <= 32'd0;
            row_addr1 <= 32'd0;
            row_addr2 <= 32'd0;
        end else if ((state == S_ROW_SETUP) && (phase != PH_RECT)) begin
            row_addr0 <= job_dst_base + ({16'd0, y} * {16'd0, job_dst_w});
            row_addr1 <= job_dst_base + job_plane +
                         ({16'd0, y} * {16'd0, job_dst_w});
            row_addr2 <= job_dst_base + (job_plane << 1) +
                         ({16'd0, y} * {16'd0, job_dst_w});
        end else if (state == S_RECT_ROW) begin
            row_addr0 <= job_dst_base + ({16'd0, y} * {16'd0, job_dst_w});
            row_addr1 <= job_dst_base + job_plane +
                         ({16'd0, y} * {16'd0, job_dst_w});
            row_addr2 <= job_dst_base + (job_plane << 1) +
                         ({16'd0, y} * {16'd0, job_dst_w});
        end
    end

endmodule



