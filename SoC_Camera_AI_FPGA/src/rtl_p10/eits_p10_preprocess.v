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
module eits_p10_preprocess #(parameter PRIVATE_INPUTS = 0) (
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
    output reg          error_pulse,
    input wire [1:0] private_slot_free,
    output wire [1:0] private_slot_start,
    output wire legacy_input_start
);

    // ================================================================ constants
    localparam [31:0] SRC_ROW_B   = 32'd2560;   // 1280 RGB565 = 80 beats
    localparam integer SRC_BEATS  = 80;
    localparam [31:0] ARENA_BYTES = 32'h0010_0000;
    localparam [31:0] SCRATCH_OFF = 32'h0002_0000;

    localparam [2:0] M_COARSE = 3'd0, M_HELMET = 3'd1, M_PLATE = 3'd2,
                     M_OCR    = 3'd3;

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
                     S_COARSE_2X  = 5'd10,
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
    localparam [2:0] W_IDLE = 3'd0, W_REQ = 3'd1, W_DATA = 3'd2,
                     W_RSP = 3'd3;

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
    reg [10:0] job_crop_w_m1, job_crop_x, job_crop_w;
    reg [9:0]  job_crop_h_m1, job_crop_y, job_crop_h;
    reg [15:0] job_sx, job_sy;
    reg [9:0]  job_cw, job_left, right_edge;
    reg [8:0]  job_ch, job_top;

    // Decoded output frame dimensions & planar strides from job_model[1:0] (validated by start_ok).
    wire [9:0] job_dst_w_w    = (job_model[1:0] == 2'd0) ? 10'd640 :
                                (job_model[1:0] == 2'd1) ? 10'd96  :
                                (job_model[1:0] == 2'd2) ? 10'd192 : 10'd160;
    wire [8:0] job_dst_h_w    = (job_model[1:0] == 2'd0) ? 9'd384  :
                                (job_model[1:0] == 2'd1) ? 9'd96   :
                                (job_model[1:0] == 2'd2) ? 9'd128  : 9'd32;
    wire [9:0] job_dst_w_m1_w = (job_model[1:0] == 2'd0) ? 10'd639 :
                                (job_model[1:0] == 2'd1) ? 10'd95  :
                                (job_model[1:0] == 2'd2) ? 10'd191 : 10'd159;
    wire [8:0] job_dst_h_m1_w = (job_model[1:0] == 2'd0) ? 9'd383  :
                                (job_model[1:0] == 2'd1) ? 9'd95   :
                                (job_model[1:0] == 2'd2) ? 9'd127  : 9'd31;
    // plane_bytes >> 5: 640*384/32=7680, 96*96/32=288, 192*128/32=768, 160*32/32=160.
    wire [12:0] job_plane_dw_w = (job_model[1:0] == 2'd0) ? 13'd7680 :
                                 (job_model[1:0] == 2'd1) ? 13'd288  :
                                 (job_model[1:0] == 2'd2) ? 13'd768  : 13'd160;

    // ================================================================ shared sequential divider (41-bit signed + 32-bit unsigned)
    reg         hd_start, hd_busy, hd_done, hd_go;
    /* verilator lint_off UNUSEDSIGNAL */
    reg  signed [40:0] hd_a, hd_b, hd_q;
    reg  [40:0] hd_ub, hd_r;
    /* verilator lint_on UNUSEDSIGNAL */
    reg  [81:0] hd_sr;
    reg  [5:0]  hd_cnt;
    reg         hd_neg;
    reg         hd_fin;
    reg         hd_neg_q;

    // ================================================================ line buffers (64b x 320 -> 4 BSRAMs total)
    (* syn_ramstyle = "block_ram" *) reg [63:0] lb0 [0:SRC_BEATS*4-1];
    (* syn_ramstyle = "block_ram" *) reg [63:0] lb1 [0:SRC_BEATS*4-1];
    reg         lb_wr_en, lb_wr_sel;
    reg  [8:0]  lb_wr_addr;
    reg  [63:0] lb_wr_data;
    reg  [8:0]  lb0_raddr, lb1_raddr;
    reg  [63:0] lb0_rdata, lb1_rdata;
    (* syn_ramstyle = "block_ram" *) reg [255:0] r_stg_mem [0:127];
    reg  [6:0]  r_stg_wp, r_stg_rp;
    reg  [7:0]  r_stg_cnt;
    reg  [1:0]  r_stg_chunk;
    reg  [255:0] r_stg_rdata_q;
    reg         r_stg_hold_v_q;
    reg  [8:0]  lb_waddr_q;
    reg         lb_wsel_q;
    reg         r_rsp_seen_q;

    // pixel cache (64-bit 1-chunk cache + 1-pixel lookahead for bilinear x+1)
    reg  [63:0]  c0_lo, c1_lo;
    reg  [15:0]  c0_hi, c1_hi;
    reg  [8:0]   cache_ci;
    reg          cache_valid;

    // ================================================================ source read FSM
    reg  [2:0]  rstate;
    reg  [7:0]  r_beats;
    reg  [7:0]  r_count;
    reg         r_mode;         // 0 = row, 1 = one scratch beat
    reg  [23:0]  r_scratch;
    reg         r_start, r_done, r_timeout;
    reg  [13:0] r_timeout_cnt;

    assign src_req_valid = (rstate == R_REQ);

    // request registers driven by the main FSM
    reg  [31:0] rq_addr;
    reg  [7:0]  rq_beats;
    reg  [6:0]  rq_beatbase;
    reg         rq_mode, rq_sel, r_start_pending;

    // ================================================================ write FIFO / writer (1-entry holding reg: 289 FFs total, 0 BSRAMs)
    reg  [287:0] wf_buf0;
    reg          wf_v_q;

    reg  [2:0]   wstate;
    reg  [13:0]  w_timeout_cnt;

    assign dst_req_valid   = (wstate == W_REQ);
    assign dst_req_addr    = wf_buf0[287:256];
    assign dst_req_beats   = 8'd1;
    assign dst_req_tag     = 8'd0;
    assign dst_wdata_valid = (wstate == W_DATA);
    assign dst_wdata       = wf_buf0[255:0];
    assign dst_wmask       = 32'hFFFF_FFFF;

    // ================================================================ main datapath registers
    reg  [2:0]  phase;
    reg  [8:0]  y;
    reg  [9:0]  x;
    reg         fetch_pad_row, fetch_two;
    reg  [1:0]  fetch_step;
    reg         row_pad;

    reg  [10:0] pix_ix;
    reg  [8:0]  pix_fx, pix_fy;
    reg         pix_pad;
    reg  [1:0]  pix_lane;

    // pixel pipeline: register the selected source words, then the 18-bit
    // weighted accumulator, before RNE/packing.  This breaks the long
    // line-buffer-mux -> DSP -> RNE -> packer path.
    reg  [15:0] q00_0, q00_1, q01_0, q01_1;
    reg         q_pad;
    reg  [7:0]  q_scr0, q_scr1, q_scr2;
    reg  [25:0] bil_acc_q;
    reg  [1:0]  bil_ch_q;
    reg  [18:0] qw00_q, qw10_q, qw01_q, qw11_q;
    reg  [7:0]  nearq_r, nearq_g, nearq_b, nearq_gray;
    reg  [10:0] p_ix;
    reg  [8:0]  p_fx;
    reg  [3:0]  p_lane;
    reg  [6:0]  p_beat;
    reg         p_pad;
    reg  signed [31:0] cx_cur;

    // 32 pixels per plane stored in 3x 16-bit single-port BSRAMs (16 words x 16b each)
    // instead of 768 FFs + 256-bit 3:1 mux (native 16-bit SP, safe under convert_sdp=1).
    (* syn_ramstyle = "block_ram" *) reg [15:0] pack_r_ram [0:15];
    (* syn_ramstyle = "block_ram" *) reg [15:0] pack_g_ram [0:15];
    (* syn_ramstyle = "block_ram" *) reg [15:0] pack_b_ram [0:15];
    reg  [7:0]   pack_ev_r_q, pack_ev_g_q, pack_ev_b_q;
    reg  [15:0]  pack_r_rd_q, pack_g_rd_q, pack_b_rd_q;
    reg  [4:0]   flush_step_q;
    reg  [5:0]   pcount;
    reg  [26:0]  row_addr0, row_addr1, row_addr2;
    reg  [1:0]   pend_idx_q;
    reg  [2:0]   pend_cnt;
    (* syn_preserve = 1 *) reg [3:0] wf_en_mask_q;

    // LUTs
    (* syn_ramstyle = "block_ram" *) reg  [10:0] sx_lut [0:1023];
    (* syn_ramstyle = "block_ram" *) reg  [10:0] sy_lut [0:1023];
    reg  [9:0]  lut_i;
    reg         lut_phase;   // 0 = x, 1 = y
    // Registered LUT read ports (100 MHz remediation).  The LUT index is
    // registered in one state and the data is consumed in the next, which
    // keeps the 1024-entry read mux out of the pixel setup path.
    reg  [9:0]  sx_lut_addr;
    reg  [10:0] sx_lut_r;
    reg  [9:0]  sy_lut_addr;
    reg  [9:0]  sy_lut_r;

    // homography (alias to cfg_homo registers, sign-extended to 41 bits)
    wire signed [40:0] homo [0:7];
    genvar hg;
    generate
        for (hg = 0; hg < 8; hg = hg + 1) begin : g_homo
            assign homo[hg] = {{9{cfg_homo[hg][31]}}, cfg_homo[hg]};
        end
    endgenerate
    reg  signed [40:0] xn_cur, yn_cur, den_cur;
    reg  [7:0]  pix_hx;
    reg  [6:0]  pix_hy;
    reg         row_last_q;
    reg         x_end_q;
    reg  [1:0]  rect_row_step;
    reg         rect_invalid_q;
    reg         start_phase;
    reg         start_ok;
    reg         cfg_phase;
    reg         cfg_cw_ok_q;
    reg         cfg_ch_ok;
    reg         setup_phase;
    reg  signed [22:0] ix_use_q;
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

    // The P10 homography operands fit in 41 signed bits (|h| <= 2^31, x <= 192, y <= 128);
    // a 41-bit magnitude datapath keeps the restoring step at 41 bits and shares
    // the engine with the 32-bit unsigned setup/LUT divider (when outside PH_RECT div states).
    wire        hd_u32_mode = (state != S_RECT_DIVX) && (state != S_RECT_DIVY);
    wire [40:0] hd_a_mag = (!hd_u32_mode && hd_a[40]) ? (~hd_a[40:0] + 41'd1) : hd_a[40:0];
    wire [40:0] hd_b_mag = (!hd_u32_mode && hd_b[40]) ? (~hd_b[40:0] + 41'd1) : hd_b[40:0];
    wire [40:0] hd_r_shift = {hd_r[39:0], hd_sr[81]};
    wire [41:0] hd_sub     = {1'b0, hd_r_shift} - {1'b0, hd_ub};
    wire        hd_ge      = !hd_sub[41];
    wire [40:0] hd_r_next  = hd_ge ? hd_sub[40:0] : hd_r_shift;
    reg         hd_phase;
    reg  [40:0] hd_r_next_q;
    reg         hd_ge_q;
    // Final rounding is pipelined: the tie comparator is evaluated in the
    // last restoring step, then the +1 add and the sign negation get their
    // own stages.  This removes the comparator from the hd_q path.
    reg         hd_round_up_q;
    reg         hd_neg_r;
    reg         hd_fin2;
    wire [42:0] hd_2r_r = {1'b0, hd_r_next_q, 1'b0};
    wire [42:0] hd_ub_r = {2'b00, hd_ub};
    wire        hd_round_up_next = !hd_u32_mode && (hd_2r_r >= hd_ub_r);

    // ================================================================ 41-bit shared sequential divider
    always @(posedge clk) begin
        if (!rst_n) begin
            hd_busy <= 1'b0;
            hd_done <= 1'b0;
            hd_cnt  <= 6'd0;
            hd_fin  <= 1'b0;
            hd_phase <= 1'b0;
            hd_fin2 <= 1'b0;
        end else begin
            hd_done <= 1'b0;
            if (hd_start && !hd_busy) begin
                hd_ub   <= hd_b_mag;
                hd_neg  <= hd_u32_mode ? 1'b0 : (hd_a[40] ^ hd_b[40]);
                hd_r    <= 41'd0;
                hd_sr   <= hd_u32_mode ? {hd_a_mag[31:0], 50'd0} : {hd_a_mag, 41'd0};
                hd_cnt  <= hd_u32_mode ? 6'd32 : 6'd41;
                hd_busy <= 1'b1;
                hd_fin  <= 1'b0;
                hd_phase<= 1'b0;
            end else if (hd_busy) begin
                if (hd_ub == 41'd0) begin
                    hd_q    <= 41'sd0;
                    hd_done <= 1'b1;
                    hd_busy <= 1'b0;
                end else if (hd_fin2) begin
                    if (hd_neg_q)
                        hd_q <= 41'sd0 - hd_q;
                    hd_done <= 1'b1;
                    hd_busy <= 1'b0;
                    hd_fin2 <= 1'b0;
                end else if (hd_fin) begin
                    hd_q     <= hd_sr[40:0] + {40'd0, hd_round_up_q};
                    hd_neg_q <= hd_neg_r;
                    hd_fin2  <= 1'b1;
                    hd_fin   <= 1'b0;
                end else if (hd_phase == 1'b0) begin
                    // phase 0: evaluate compare/subtract and the quotient
                    // bit, register the result.
                    hd_r_next_q <= hd_r_next;
                    hd_ge_q     <= hd_ge;
                    hd_phase    <= 1'b1;
                end else begin
                    // phase 1: apply the registered restoring step.
                    hd_r  <= hd_r_next_q;
                    hd_sr <= {hd_sr[80:0], hd_ge_q};
                    if (hd_cnt == 6'd1) begin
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

    // Registered LUT read ports (clock-enable gated to save BSRAM dynamic power).
    always @(posedge clk) begin
        if (!rst_n) begin
            sx_lut_r <= 11'd0;
            sy_lut_r <= 10'd0;
        end else begin
            if (state == S_LUT_RD)    sx_lut_r <= sx_lut[sx_lut_addr];
            if (state == S_ROW_SETUP) sy_lut_r <= sy_lut[sy_lut_addr][9:0];
        end
    end

    // ================================================================ line buffer memories (Single-Port SP)
    wire       lb0_we   = lb_wr_en && !lb_wr_sel;
    wire       lb1_we   = lb_wr_en &&  lb_wr_sel;
    wire [8:0] lb0_addr = lb0_we ? lb_wr_addr : lb0_raddr;
    wire [8:0] lb1_addr = lb1_we ? lb_wr_addr : lb1_raddr;
    always @(posedge clk) begin
        if (lb0_we) lb0[lb0_addr] <= lb_wr_data;
        else        lb0_rdata     <= lb0[lb0_addr];
    end
    always @(posedge clk) begin
        if (lb1_we) lb1[lb1_addr] <= lb_wr_data;
        else        lb1_rdata     <= lb1[lb1_addr];
    end

    // ================================================================ source read FSM (stages 256b beats -> 64b LB writes via Single-Port SP)
    wire stg_push_w    = (rstate == R_DATA) && !(r_timeout_cnt >= 14'd8192) && src_rdata_valid && (r_mode == 1'b0);
    wire stg_pop_w     = (r_stg_cnt != 8'd0) && r_stg_hold_v_q && (r_stg_chunk == 2'd3);
    wire [6:0] r_stg_addr_w = stg_push_w ? r_stg_wp : r_stg_rp;

    always @(posedge clk) begin
        if (stg_push_w)
            r_stg_mem[r_stg_addr_w] <= src_rdata;
        else
            r_stg_rdata_q <= r_stg_mem[r_stg_addr_w];
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            rstate         <= R_IDLE;
            src_req_beats  <= 8'd0;
            r_beats        <= 8'd0;
            r_count        <= 8'd0;
            r_mode         <= 1'b0;
            r_done         <= 1'b0;
            r_timeout      <= 1'b0;
            r_timeout_cnt  <= 14'd0;
            lb_wr_en       <= 1'b0;
            lb_wr_sel      <= 1'b0;
            lb_wr_addr     <= 9'd0;
            r_stg_wp       <= 7'd0;
            r_stg_rp       <= 7'd0;
            r_stg_cnt      <= 8'd0;
            r_stg_chunk    <= 2'd0;
            r_stg_hold_v_q <= 1'b0;
            lb_waddr_q     <= 9'd0;
            lb_wsel_q      <= 1'b0;
            r_rsp_seen_q   <= 1'b0;
        end else begin
            r_done   <= 1'b0;
            lb_wr_en <= 1'b0;

            if (stg_push_w) begin
                r_stg_wp <= r_stg_wp + 7'd1;
            end
            if (!r_stg_hold_v_q) begin
                if (!stg_push_w && (r_stg_cnt != 8'd0))
                    r_stg_hold_v_q <= 1'b1;
            end else if (r_stg_cnt != 8'd0) begin
                lb_wr_en    <= 1'b1;
                lb_wr_sel   <= lb_wsel_q;
                lb_wr_addr  <= lb_waddr_q;
                lb_wr_data  <= r_stg_rdata_q[{r_stg_chunk, 6'd0} +: 64];
                lb_waddr_q  <= lb_waddr_q + 9'd1;
                r_stg_chunk <= r_stg_chunk + 2'd1;
                if (r_stg_chunk == 2'd3) begin
                    r_stg_rp       <= r_stg_rp + 7'd1;
                    r_stg_hold_v_q <= 1'b0;
                end
            end
            case ({stg_push_w, stg_pop_w})
                2'b10:   r_stg_cnt <= r_stg_cnt + 8'd1;
                2'b01:   r_stg_cnt <= r_stg_cnt - 8'd1;
                default: r_stg_cnt <= r_stg_cnt;
            endcase

            case (rstate)
                R_IDLE: begin
                    if (r_start) begin
                        r_beats        <= rq_beats;
                        src_req_addr   <= rq_addr;
                        src_req_beats  <= rq_beats;
                        r_mode         <= rq_mode;
                        lb_waddr_q     <= {rq_beatbase, 2'd0};
                        lb_wsel_q      <= rq_sel;
                        r_stg_wp       <= 7'd0;
                        r_stg_rp       <= 7'd0;
                        r_stg_cnt      <= 8'd0;
                        r_stg_chunk    <= 2'd0;
                        r_stg_hold_v_q <= 1'b0;
                        r_rsp_seen_q  <= 1'b0;
                        r_count       <= 8'd0;
                        r_timeout     <= 1'b0;
                        r_timeout_cnt <= 14'd0;
                        rstate        <= R_REQ;
                    end
                end
                R_REQ: begin
                    if (r_timeout_cnt >= 14'd4096) begin
                        r_timeout <= 1'b1;
                        rstate    <= R_IDLE;
                    end else begin
                        r_timeout_cnt <= r_timeout_cnt + 14'd1;
                        if (src_req_ready) begin
                            rstate <= R_DATA;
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
                            if (r_mode != 1'b0) begin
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
                        if (src_rsp_done)
                            r_rsp_seen_q <= 1'b1;
                        if ((src_rsp_done || r_rsp_seen_q) && (r_stg_cnt == 8'd0) && !lb_wr_en) begin
                            r_done <= 1'b1;
                            rstate <= R_IDLE;
                        end
                    end
                end
                default: rstate <= R_IDLE;
            endcase
        end
    end

    // ================================================================ write FSM
    wire w_timeout = (w_timeout_cnt >= 14'd8192);
    wire w_finish = ((wstate == W_REQ) && w_timeout) ||
                    ((wstate == W_DATA) && (w_timeout ||
                     (dst_wdata_ready && dst_rsp_done))) ||
                    ((wstate == W_RSP) && (dst_rsp_done || w_timeout));

    always @(posedge clk) begin
        if (!rst_n) begin
            wstate        <= W_IDLE;
            w_timeout_cnt <= 14'd0;
        end else begin
            case (wstate)
                W_IDLE: begin
                    w_timeout_cnt <= 14'd0;
                    if (wf_v_q)
                        wstate <= W_REQ;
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

    /* verilator lint_off UNUSEDSIGNAL */
    function [6:0] beat7(input [10:0] a);
        begin beat7 = a[10:4]; end
    endfunction

    function [3:0] lane_of(input [10:0] a);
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

    wire signed [31:0] rect_homo_sel_w = (rect_row_step == 2'd0) ? homo[1][31:0] :
                                         (rect_row_step == 2'd1) ? homo[4][31:0] :
                                                                   homo[7][31:0];
    (* syn_multstyle = "dsp" *) wire signed [40:0] rect_mul_ext_w = rect_homo_sel_w * $signed({1'b0, y});

    // Exact Q16.16 round-half-away-from-zero for 41-bit signed X:
    // floor(X/2^16) + round_bit where round_bit = X[15] && (!X[40] || |X[14:0]).
    wire signed [24:0] rect_xn_rnd_w =
        $signed(xn_cur[40:16]) + $signed({24'd0, xn_cur[15] && (!xn_cur[40] || (|xn_cur[14:0]))});
    wire signed [24:0] rect_yn_rnd_w =
        $signed(yn_cur[40:16]) + $signed({24'd0, yn_cur[15] && (!yn_cur[40] || (|yn_cur[14:0]))});

    // Shared 41-bit step adders for PH_RECT row initialization (S_RECT_ROW2) and pixel stepping.
    wire signed [40:0] rect_dx_w  = (state == S_RECT_ROW2) ? homo[2]    : homo[0];
    wire signed [40:0] rect_dy_w  = (state == S_RECT_ROW2) ? homo[5]    : homo[3];
    wire signed [40:0] rect_dd_w  = (state == S_RECT_ROW2) ? 41'sd65536 : homo[6];
    wire signed [40:0] xn_add_w   = xn_cur  + rect_dx_w;
    wire signed [40:0] yn_add_w   = yn_cur  + rect_dy_w;
    wire signed [40:0] den_add_w  = den_cur + rect_dd_w;

    // ================================================================ pixel wires
    wire [1:0] lane0 = pix_lane;
    wire [1:0] lane1 = lane0 + 2'd1;
    wire [1:0] lane_sel = bil_ch_q[0] ? lane1 : lane0;
    wire       ix_last = (pix_ix >= job_crop_w_m1);

    (* syn_keep = 1 *) wire [15:0] c0_lane_w = c0_lo[{lane_sel, 4'd0} +: 16];
    (* syn_keep = 1 *) wire [15:0] c1_lane_w = c1_lo[{lane_sel, 4'd0} +: 16];
    wire [15:0] p00_0 = c0_lane_w;
    wire [15:0] p00_1 = ix_last ? q00_0 : ((lane0 == 2'd3) ? c0_hi[15:0] : c0_lane_w);
    wire [15:0] p01_0 = c1_lane_w;
    wire [15:0] p01_1 = ix_last ? q01_0 : ((lane0 == 2'd3) ? c1_hi[15:0] : c1_lane_w);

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
    wire [7:0] bil_in00 = (bil_ch_q == 2'd0) ? q00_r : (bil_ch_q == 2'd1) ? q00_g : q00_b;
    wire [7:0] bil_in10 = (bil_ch_q == 2'd0) ? q10_r : (bil_ch_q == 2'd1) ? q10_g : q10_b;
    wire [7:0] bil_in01 = (bil_ch_q == 2'd0) ? q01_r : (bil_ch_q == 2'd1) ? q01_g : q01_b;
    wire [7:0] bil_in11 = (bil_ch_q == 2'd0) ? q11_r : (bil_ch_q == 2'd1) ? q11_g : q11_b;
    (* syn_multstyle = "dsp" *) wire [25:0] qacc_one = bil_in00 * qw00_q + bil_in10 * qw10_q +
                                                         bil_in01 * qw01_q + bil_in11 * qw11_q;

    wire [7:0]  bil_rne_w = rne18({6'd0, bil_acc_q});

    wire [7:0] sample_r = ((phase != PH_COARSE) && (job_model[2:0] == M_OCR)) ? nearq_gray : nearq_r;
    wire [7:0] sample_g = nearq_g;
    wire [7:0] sample_b = nearq_b;

    wire [7:0] out_s8_r = (q_pad ? 8'd128 : sample_r) ^ 8'h80;
    wire [7:0] out_s8_g = (q_pad ? 8'd128 : sample_g) ^ 8'h80;
    wire [7:0] out_s8_b = (q_pad ? 8'd128 : sample_b) ^ 8'h80;

    wire [7:0] push_r = (phase == PH_RECT) ? (q_pad ? 8'h00 : q_scr0) : out_s8_r;
    wire [7:0] push_g = (phase == PH_RECT) ? (q_pad ? 8'h00 : q_scr1) : out_s8_g;
    wire [7:0] push_b = (phase == PH_RECT) ? (q_pad ? 8'h00 : q_scr2) : out_s8_b;

    // The full 1280x720 crop at scale 512 maps each output to an aligned
    // 2x2 source square with fx=fy=256. Each bilinear weight is exactly
    // 2^16, so one RNE on the four expanded RGB888 values divided by four
    // is identical to the generic Q18 interpolation.
    reg        coarse_2x_q;
    reg  [5:0] coarse_issue_q;
    reg        coarse_read_v_q, coarse_lane_q, coarse_sum_v_q;
    reg  [8:0] coarse_r0_q, coarse_r1_q, coarse_g0_q, coarse_g1_q, coarse_b0_q, coarse_b1_q;
    wire       coarse_issue_w = (state == S_COARSE_2X) && (coarse_issue_q < 6'd32);
    wire [31:0] coarse_top_w = coarse_lane_q ? lb0_rdata[63:32] : lb0_rdata[31:0];
    wire [31:0] coarse_bot_w = coarse_lane_q ? lb1_rdata[63:32] : lb1_rdata[31:0];

    function [7:0] coarse_rne4(input [8:0] row0, input [8:0] row1);
        reg [9:0] sum;
        begin
            sum = {1'b0, row0} + {1'b0, row1};
            coarse_rne4 = sum[9:2] + {7'd0, sum[1] && (sum[0] || sum[2])};
        end
    endfunction

    always @(posedge clk) begin
        if (!rst_n || state != S_COARSE_2X) begin
            coarse_issue_q <= 6'd0;
            coarse_read_v_q <= 1'b0;
            coarse_sum_v_q <= 1'b0;
        end else begin
            if (coarse_issue_w) begin
                coarse_issue_q <= coarse_issue_q + 6'd1;
                coarse_lane_q <= coarse_issue_q[0];
            end
            coarse_read_v_q <= coarse_issue_w;
            coarse_sum_v_q <= coarse_read_v_q;
        end
        if (coarse_read_v_q) begin
            coarse_r0_q <= {1'b0, exp_r5(coarse_top_w[15:11])} + {1'b0, exp_r5(coarse_top_w[31:27])};
            coarse_r1_q <= {1'b0, exp_r5(coarse_bot_w[15:11])} + {1'b0, exp_r5(coarse_bot_w[31:27])};
            coarse_g0_q <= {1'b0, exp_g6(coarse_top_w[10:5])}  + {1'b0, exp_g6(coarse_top_w[26:21])};
            coarse_g1_q <= {1'b0, exp_g6(coarse_bot_w[10:5])}  + {1'b0, exp_g6(coarse_bot_w[26:21])};
            coarse_b0_q <= {1'b0, exp_b5(coarse_top_w[4:0])}   + {1'b0, exp_b5(coarse_top_w[20:16])};
            coarse_b1_q <= {1'b0, exp_b5(coarse_bot_w[4:0])}   + {1'b0, exp_b5(coarse_bot_w[20:16])};
        end
    end

    wire [1:0]  out_chan = (job_model[2:0] == M_OCR) ? 2'd1 : 2'd3;
    wire        pack_last = (pcount == 6'd31);

    // Share one 10x10 DSP multiplier and 27-bit address adder across row setup,
    // scratch write (y, x), and bounded rectangle read (pix_hy, pix_hx).
    wire        scr_rect_sel_w = (state == S_RECT_VALID);
    wire [9:0]  scr_y_sel_w    = scr_rect_sel_w ? {3'd0, pix_hy} : {1'b0, y};
    wire [9:0]  scr_x_sel_w    = scr_rect_sel_w ? {2'd0, pix_hx} : x;
    (* syn_multstyle = "dsp" *) wire [19:0] y_row_off_w = scr_y_sel_w * job_dst_w_w;
    wire [19:0] scr_pix_idx_w  = y_row_off_w + {10'd0, scr_x_sel_w};
    wire [31:0] scratch_addr   = {job_scratch[31:5] + {7'd0, scr_pix_idx_w}, job_scratch[4:0]};
    wire [26:0] pend_row_addr_w = (pend_idx_q == 2'd0) ? row_addr0 :
                                   (pend_idx_q == 2'd1) ? row_addr1 : row_addr2;
    wire [15:0] pack_rd_sel_w   = (pend_idx_q == 2'd0) ? pack_r_rd_q :
                                   (pend_idx_q == 2'd1) ? pack_g_rd_q : pack_b_rd_q;

    // ================================================================ row setup pipeline
    // Stage 0: dy = y - top.  Stage 1: cy = (2*dy+1)*sy - 256 (or the nearest
    // LUT).  Stage 2: ix-equivalent clamp/valid.  Stage 3: row byte addresses.
    // Splitting this once-per-row arithmetic keeps the address multiply off the
    // clock critical path.
    reg  [2:0]  row_stage;
    reg  [8:0]  dy_q;
    reg  signed [22:0] iy_raw;
    reg  [8:0]  fy_q;
    reg  [9:0]  src_row0_q, src_row1_q;
    reg  [9:0]  iy1_use_q;
    reg  [9:0]  iy_use_q;
    reg  [8:0]  fy_use_q;
    reg         row_pad_q, fetch_two_q;
    reg  [31:0] row1_base_r;

    wire signed [22:0] crop_h_s = $signed({13'd0, job_crop_h});
    (* syn_multstyle = "dsp" *) wire signed [31:0] cy_calc = ($signed({23'd0, dy_q}) * 32'sd2 + 32'sd1) *
                                 $signed({16'd0, job_sy}) - 32'sd256;
    wire signed [22:0] crop_h_m1_s = $signed({13'd0, job_crop_h_m1});
    wire [9:0]  iy_clamp_val = ((iy_raw >= crop_h_m1_s) && (fy_q != 9'd0)) ?
                               job_crop_h_m1 : iy_raw[9:0];
    wire [8:0]  fy_clamp_val = ((iy_raw >= crop_h_m1_s) && (fy_q != 9'd0)) ?
                               9'd0 : fy_q;
    (* syn_multstyle = "dsp" *) wire [31:0] row0_off_w = {22'd0, src_row0_q} * SRC_ROW_B;
    (* syn_multstyle = "dsp" *) wire [31:0] row1_off_w = {22'd0, src_row1_q} * SRC_ROW_B;
    wire [31:0] row0_base_q = job_src + row0_off_w;
    wire [31:0] row1_base_q = job_src + row1_off_w;

    // ================================================================ pixel setup combinational
    wire signed [22:0] crop_w_s = $signed({12'd0, job_crop_w});
    wire [9:0]  dx_now = x - job_left;
    wire [10:0] sx_now = sx_lut_r;
    wire signed [22:0] ix_use = ix_use_q;
    wire [8:0]  fx_use = fx_use_q;
    wire signed [22:0] crop_w_m1_s = $signed({12'd0, job_crop_w_m1});
    wire [10:0] ix_clamped_use = ((ix_use >= crop_w_m1_s) &&
                                  (fx_use != 9'd0)) ?
                                 job_crop_w_m1 : ix_use[10:0];
    wire [6:0] beat_coarse = beat7(job_crop_x + ix_clamped_use);
    wire [6:0] beat_nearest = beat7(job_crop_x + sx_now);

    // ================================================================ model request decode
    wire [2:0] req_model = cfg_ctrl[3:1];
    // A slot is a complete 640 x 384 x 3 input. Only the exact job
    // addresses opt in. Other models retain their existing heap ABI.
    wire [31:0] pre_effective_dst = cfg_dst + (cfg_ctrl[4] ? ARENA_BYTES : 32'd0);
    wire [1:0] slot_select = {pre_effective_dst == 32'h1070_0000,
                              pre_effective_dst == 32'h1060_0000};
    wire coarse_offer = (state == S_IDLE) && !start_phase && start_req && req_model == M_COARSE;
    wire private_address = |slot_select;
    wire reject_slot = PRIVATE_INPUTS && private_address &&
                       (req_model != M_COARSE || !(|(private_slot_free & slot_select)));
    assign private_slot_start = PRIVATE_INPUTS && coarse_offer && !reject_slot ? slot_select : 2'b00;
    assign legacy_input_start = PRIVATE_INPUTS && coarse_offer && pre_effective_dst == 32'h1000_0000;
    wire [15:0] req_dw = (req_model == M_COARSE) ? 16'd640 :
                         (req_model == M_HELMET) ? 16'd96 :
                         (req_model == M_PLATE)  ? 16'd192 :
                                               16'd160;
    wire [15:0] req_dh = (req_model == 3'd0) ? 16'd384 :
                         (req_model == 3'd1) ? 16'd96  :
                         (req_model == 3'd2) ? 16'd128 :
                                               16'd32;

    wire row_in_content = (y >= job_top) && ({1'b0, y} < ({1'b0, job_top} + {1'b0, job_ch}));

    // ================================================================ main FSM
    always @(posedge clk) begin
        if (!rst_n) begin
            state        <= S_IDLE;
            busy_r       <= 1'b0;
            done_r       <= 1'b0;
            error_r      <= 1'b0;
            src_fault_r  <= 1'b0;
            dst_fault_r  <= 1'b0;
            cfg_error_r  <= 1'b0;
            job_model    <= 4'd0;
            done_pulse   <= 1'b0;
            error_pulse  <= 1'b0;
            phase        <= PH_COARSE;
            y            <= 9'd0;
            x            <= 10'd0;
            fetch_pad_row<= 1'b0;
            fetch_two    <= 1'b0;
            fetch_step   <= 2'd0;
            row_pad      <= 1'b0;
            pix_ix       <= 11'd0;
            pix_fx       <= 9'd0;
            pix_fy       <= 9'd0;
            pix_pad      <= 1'b1;
            pix_lane     <= 2'd0;
            cx_cur       <= 32'sd0;
            coarse_2x_q  <= 1'b0;
            pcount       <= 6'd0;
            pend_idx_q   <= 2'd0;
            pend_cnt     <= 3'd0;
            wf_en_mask_q <= 4'b0000;
            flush_step_q <= 5'd0;
            cache_valid  <= 1'b0;
            cache_ci     <= 9'd0;
            bil_ch_q     <= 2'd0;
            lut_i        <= 10'd0;
            row_stage    <= 3'd0;
            row_pad_q    <= 1'b0;
            p_pad        <= 1'b0;
            fetch_two_q  <= 1'b0;
            lut_phase    <= 1'b0;
            hd_req       <= 1'b0;
            row_last_q   <= 1'b0;
            x_end_q      <= 1'b0;
            rect_row_step<= 2'd0;
            rect_invalid_q <= 1'b0;
            start_phase <= 1'b0;
            start_ok <= 1'b0;
            cfg_phase <= 1'b0;
            cfg_cw_ok_q <= 1'b0;
            cfg_ch_ok <= 1'b0;
            setup_phase  <= 1'b0;
            wf_v_q       <= 1'b0;
            r_start      <= 1'b0;
            rq_addr      <= 32'd0;
            rq_beats     <= 8'd8;
            rq_beatbase  <= 7'd0;
            rq_mode      <= 1'b0;
            rq_sel       <= 1'b0;
            r_start_pending <= 1'b0;
            hd_go        <= 1'b0;
            hd_start     <= 1'b0;
            lb0_raddr    <= 9'd0;
            lb1_raddr    <= 9'd0;
        end else begin
            wf_en_mask_q <= 4'b1111;
            done_pulse  <= 1'b0;
            error_pulse <= 1'b0;
            if (w_finish) wf_v_q <= 1'b0;
            r_start     <= 1'b0;
            hd_start    <= 1'b0;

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
                            phase <= (req_model == 3'd0) ? PH_COARSE :
                                     (req_model == 3'd3) ? PH_NEAREST :
                                     (req_model == 3'd1) ? PH_NEAREST :
                                                           PH_SCRATCH;
                            hd_a        <= {17'd0, cfg_crop_wh[15:0], 8'd0} +
                                           {26'd0, cfg_scale[15:1]};
                            hd_b        <= {25'd0, cfg_scale[15:0]};
                            hd_go       <= 1'b1;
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
                        job_model   <= {1'b0, req_model};
                        job_src     <= cfg_src;
                        job_dst_base<= cfg_dst + (cfg_ctrl[4] ? ARENA_BYTES : 32'd0);
                        job_crop_x  <= cfg_crop_xy[10:0];
                        job_crop_y  <= cfg_crop_xy[25:16];
                        job_crop_w  <= cfg_crop_wh[10:0];
                        job_crop_h  <= cfg_crop_wh[25:16];
                        job_crop_w_m1 <= cfg_crop_wh[10:0] - 11'd1;
                        job_crop_h_m1 <= cfg_crop_wh[25:16] - 10'd1;
                        job_sx      <= cfg_scale[15:0];
                        job_sy      <= cfg_scale[31:16];
                        pcount      <= 6'd0;
                        pend_cnt    <= 3'd0;
                        coarse_2x_q <= (req_model == M_COARSE) && (cfg_crop_xy == 32'd0) &&
                                       (cfg_crop_wh == {16'd720, 16'd1280}) &&
                                       (cfg_scale == {16'd512, 16'd512});
                        cx_cur      <= 32'sd0;

                        start_ok <= !(reject_slot || (req_model > 3'd3) ||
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
                    if (hd_go) begin
                        hd_start <= 1'b1;
                        hd_go    <= 1'b0;
                    end else if (hd_done) begin
                        job_cw      <= hd_q[9:0];
                        cfg_cw_ok_q <= (hd_q[31:0] != 32'd0) &&
                                       (hd_q[31:10] == 22'd0) &&
                                       (hd_q[9:0] <= job_dst_w_w);
                        hd_a        <= {17'd0, cfg_crop_wh[31:16], 8'd0} +
                                       {26'd0, cfg_scale[31:17]};
                        hd_b        <= {25'd0, cfg_scale[31:16]};
                        hd_go       <= 1'b1;
                        state       <= S_CFG_CH;
                    end
                end

                S_CFG_CH: begin
                    if (hd_go) begin
                        hd_start <= 1'b1;
                        hd_go    <= 1'b0;
                    end else if (hd_done) begin
                        // Stage 1: register the fit checks so the compare
                        // tree is not in the CFG state/divider cone.
                        job_ch      <= hd_q[8:0];
                        cfg_ch_ok   <= cfg_cw_ok_q &&
                                       (hd_q[31:0] != 32'd0) &&
                                       (hd_q[31:9] == 23'd0) &&
                                       (hd_q[8:0] <= job_dst_h_w);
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
                            job_left    <= (job_dst_w_w - job_cw) >> 1;
                            job_top     <= (job_dst_h_w - job_ch) >> 1;
                            right_edge  <= ((job_dst_w_w - job_cw) >> 1) + job_cw;
                            job_scratch <= job_dst_base + SCRATCH_OFF;
                            lut_i       <= 10'd0;
                            lut_phase   <= 1'b0;
                            if (req_model == 3'd0) begin
                                y <= 9'd0;
                                x <= 10'd0;
                                state <= S_ROW_SETUP;
                            end else begin
                                hd_a  <= {30'd0, job_crop_w};
                                hd_b  <= {30'd0, job_cw, 1'b0};
                                hd_go <= 1'b1;
                                state <= S_LUT;
                            end
                        end
                    end
                end

                S_LUT: begin
                    if (hd_go) begin
                        hd_start <= 1'b1;
                        hd_go    <= 1'b0;
                    end else if (hd_done) begin
                        if (lut_phase == 1'b0)
                            sx_lut[lut_i] <= hd_q[10:0];
                        else
                            sy_lut[lut_i] <= hd_q[10:0];
                        if (({1'b0, lut_i} + 11'd1) ==
                            ((lut_phase == 1'b0) ? {1'b0, job_cw} : {2'd0, job_ch})) begin
                            if (lut_phase == 1'b1) begin
                                y <= 9'd0;
                                x <= 10'd0;
                                state <= S_ROW_SETUP;
                            end else begin
                                lut_phase <= 1'b1;
                                lut_i     <= 10'd0;
                                hd_a      <= {31'd0, job_crop_h};
                                hd_b      <= {31'd0, job_ch, 1'b0};
                                hd_go     <= 1'b1;
                            end
                        end else begin
                            lut_i <= lut_i + 10'd1;
                            hd_a  <= {9'd0, hd_a[31:0] + {20'd0, (lut_phase == 1'b0) ? job_crop_w : {1'b0, job_crop_h}, 1'b0}};
                            hd_b  <= (lut_phase == 1'b0) ?
                                     {30'd0, job_cw, 1'b0} :
                                     {31'd0, job_ch, 1'b0};
                            hd_go <= 1'b1;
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
                                x <= 10'd0;
                                x_end_q <= 1'b0;
                                dy_q <= y - job_top;
                                fetch_two_q <= (phase == PH_COARSE);
                                if (phase == PH_COARSE)
                                    cx_cur <= $signed({16'd0, job_sx}) - 32'sd256 -
                                              (($signed({22'd0, job_left}) *
                                                $signed({16'd0, job_sx})) <<< 1);
                                row_stage <= 3'd1;
                            end
                            3'd1: begin
                                if (phase == PH_COARSE) begin
                                    iy_raw <= $signed(cy_calc[31:9]);
                                    fy_q <= cy_calc[8:0];
                                end else begin
                                    sy_lut_addr <= {1'b0, dy_q};
                                end
                                row_stage <= 3'd2;
                            end
                            3'd2: begin
                                if (phase == PH_COARSE) begin
                                    iy_use_q <= iy_clamp_val;
                                    fy_use_q <= fy_clamp_val;
                                    row_pad_q <= !row_in_content ||
                                                 (iy_raw < 23'sd0) ||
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
                                    iy_use_q <= sy_lut_r;
                                    fy_use_q <= 9'd0;
                                    row_pad_q <= !row_in_content;
                                end
                                row_stage <= 3'd4;
                            end
                            3'd4: begin
                                src_row0_q <= job_crop_y + iy_use_q;
                                iy1_use_q <= ({1'b0, iy_use_q} + 11'd1 >= {1'b0, job_crop_h}) ?
                                             job_crop_h_m1 : (iy_use_q + 10'd1);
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
                        lb0_raddr <= 9'd0;
                        lb1_raddr <= 9'd0;
                        state <= coarse_2x_q ? S_COARSE_2X : S_PIX_SETUP;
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
                            lb0_raddr <= 9'd0;
                            lb1_raddr <= 9'd0;
                            state <= coarse_2x_q ? S_COARSE_2X : S_PIX_SETUP;
                        end
                    end
                end

                S_PIX_SETUP: begin
                    if (x_end_q) begin
                        y <= y + 9'd1;
                        row_last_q <= (y >= job_dst_h_m1_w);
                        state <= S_ROW_END;
                    end else begin
                        p_pad <= 1'b0;
                        p_ix <= 11'd0;
                        p_fx <= 9'd0;
                        p_lane <= 4'd0;
                        p_beat <= 7'd0;
                        if (!setup_phase) begin
                            if (row_pad || (x < job_left) ||
                                (x >= right_edge)) begin
                                p_pad <= 1'b1;
                                state <= S_PIX_SETUP2;
                            end else if (phase == PH_COARSE) begin
                                // Stage 1: capture cx_cur>>>9 and fractional bits.
                                ix_use_q   <= $signed(cx_cur[31:9]);
                                fx_use_q   <= cx_cur[8:0];
                                setup_phase<= 1'b1;
                            end else begin
                                // Nearest/OCR: register the sx LUT index,
                                // read the LUT, then form the pixel address
                                // in S_LUT_SETUP.
                                sx_lut_addr <= dx_now;
                                state       <= S_LUT_RD;
                            end
                        end else begin
                            setup_phase <= 1'b0;
                            if ((ix_use < 23'sd0) || (ix_use >= crop_w_s)) begin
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
                    pix_lane <= p_lane[1:0];
                    pix_pad  <= p_pad;
                    if (p_pad) begin
                        state <= S_PIX_EXTRACT;
                    end else if ((!cache_valid) || ({p_beat, p_lane[3:2]} != cache_ci)) begin
                        cache_ci <= {p_beat, p_lane[3:2]};
                        state    <= S_CACHE_REQ;
                    end else begin
                        state <= S_PIX_EXTRACT;
                    end
                end

                S_CACHE_REQ: begin
                    lb0_raddr     <= cache_ci;
                    lb1_raddr     <= cache_ci;
                    state         <= S_CACHE_LO;
                end

                S_CACHE_LO: begin
                    // Chunk cache_ci lands in lb*_rdata at end of this cycle; pipeline next chunk for bilinear x+1.
                    if (cache_ci < 9'd319) begin
                        lb0_raddr <= cache_ci + 9'd1;
                        lb1_raddr <= cache_ci + 9'd1;
                    end
                    state         <= S_CACHE_LO2;
                end

                S_CACHE_LO2: begin
                    c0_lo <= lb0_rdata;
                    if (fetch_two) c1_lo <= lb1_rdata;
                    if (cache_ci < 9'd319) begin
                        state     <= S_CACHE_HI2;
                    end else begin
                        c0_hi <= 16'd0;
                        c1_hi <= 16'd0;
                        cache_valid <= 1'b1;
                        state <= S_PIX_EXTRACT;
                    end
                end

                S_COARSE_2X: begin
                    // The registered RAM read is one cycle behind issue.
                    // Read each 64-bit word for two consecutive 2x2 squares.
                    if (coarse_issue_w && coarse_issue_q[0]) begin
                        lb0_raddr <= lb0_raddr + 9'd1;
                        lb1_raddr <= lb1_raddr + 9'd1;
                    end
                    if (coarse_sum_v_q) begin
                        if (pack_last) begin
                            pend_idx_q   <= 2'd0;
                            pend_cnt     <= 3'd3;
                            flush_step_q <= 5'd0;
                            pcount       <= 6'd0;
                            state        <= S_FLUSH;
                        end else begin
                            pcount <= pcount + 6'd1;
                        end
                    end
                end

                S_CACHE_HI2: begin
                    c0_hi <= lb0_rdata[15:0];
                    if (fetch_two) c1_hi <= lb1_rdata[15:0];
                    cache_valid <= 1'b1;
                    state <= S_PIX_EXTRACT;
                end

                S_PIX_EXTRACT: begin
                    if (!bil_ch_q[0]) begin
                        q00_0 <= p00_0;
                        q01_0 <= p01_0;
                        qw00_q <= qwf0_w[9:0] * qwg0_w[9:0];
                        qw10_q <= qwf1_w[9:0] * qwg0_w[9:0];
                        qw01_q <= qwf0_w[9:0] * qwg1_w[9:0];
                        qw11_q <= qwf1_w[9:0] * qwg1_w[9:0];
                        q_pad <= pix_pad;
                        q_scr0 <= r_scratch[7:0];
                        q_scr1 <= r_scratch[15:8];
                        q_scr2 <= r_scratch[23:16];
                        if (phase == PH_COARSE) begin
                            bil_ch_q <= 2'd1;
                        end else begin
                            bil_ch_q <= 2'd0;
                            state    <= S_PIX_ACC;
                        end
                    end else begin
                        q00_1    <= p00_1;
                        q01_1    <= p01_1;
                        bil_ch_q <= 2'd0;
                        state    <= S_PIX_ACC;
                    end
                end

                S_PIX_ACC: begin
                    if (phase == PH_COARSE) begin
                        case (bil_ch_q)
                            2'd0: begin
                                bil_acc_q <= qacc_one;
                                bil_ch_q  <= 2'd1;
                            end
                            2'd1: begin
                                nearq_r   <= bil_rne_w;
                                bil_acc_q <= qacc_one;
                                bil_ch_q  <= 2'd2;
                            end
                            2'd2: begin
                                nearq_g   <= bil_rne_w;
                                bil_acc_q <= qacc_one;
                                bil_ch_q  <= 2'd3;
                            end
                            default: begin
                                nearq_b  <= bil_rne_w;
                                bil_ch_q <= 2'd0;
                                state    <= S_PIX_CALC;
                            end
                        endcase
                    end else begin
                        nearq_r <= q00_r;
                        nearq_g <= q00_g;
                        nearq_b <= q00_b;
                        nearq_gray <= gray8(q00_r, q00_g, q00_b);
                        state <= S_PIX_CALC;
                    end
                end

                S_PIX_CALC: begin
                    if (phase == PH_SCRATCH) begin
                        if (!wf_v_q) begin
                            wf_v_q  <= 1'b1;
                            x <= x + 10'd1;
                            x_end_q <= (x >= job_dst_w_m1_w);
                            state <= S_PIX_NEXT;
                        end
                    end else if (pend_cnt == 3'd0) begin
                        if (!pack_last) begin
                            pcount <= pcount + 6'd1;
                            x <= x + 10'd1;
                            x_end_q <= (x >= job_dst_w_m1_w);
                            state <= S_PIX_NEXT;
                        end else begin
                            pend_idx_q   <= 2'd0;
                            pend_cnt     <= (out_chan == 2'd1) ? 3'd1 : 3'd3;
                            flush_step_q <= 5'd0;
                            pcount       <= 6'd0;
                            state        <= S_FLUSH;
                        end
                    end
                end

                S_FLUSH: begin
                    if ((pend_cnt != 3'd0) && !wf_v_q) begin
                        if (flush_step_q < 5'd16) begin
                            flush_step_q <= flush_step_q + 5'd1;
                        end else begin
                            flush_step_q <= 5'd0;
                            wf_v_q <= 1'b1;
                            pend_cnt <= pend_cnt - 3'd1;
                            if (pend_cnt != 3'd1) begin
                                pend_idx_q <= pend_idx_q + 2'd1;
                            end else if (coarse_2x_q) begin
                                // x is the first pixel of the just-packed beat.
                                if (x[9:5] == 5'd19) begin
                                    y <= y + 9'd1;
                                    row_last_q <= (y >= job_dst_h_m1_w);
                                    state <= S_ROW_END;
                                end else begin
                                    x <= x + 10'd32;
                                    state <= S_COARSE_2X;
                                end
                            end else begin
                                x <= x + 10'd1;
                                x_end_q <= (x >= job_dst_w_m1_w);
                                if (phase == PH_RECT) begin
                                    xn_cur  <= xn_add_w;
                                    yn_cur  <= yn_add_w;
                                    den_cur <= den_add_w;
                                    state   <= S_RECT_PIX;
                                end else begin
                                    if (phase == PH_COARSE)
                                        cx_cur <= cx_cur + ($signed({16'd0, job_sx}) <<< 1);
                                    state <= S_PIX_SETUP;
                                end
                            end
                        end
                    end
                end

                S_PIX_NEXT: begin
                    if (phase == PH_RECT) begin
                        xn_cur  <= xn_add_w;
                        yn_cur  <= yn_add_w;
                        den_cur <= den_add_w;
                        state   <= S_RECT_PIX;
                    end else begin
                        if (phase == PH_COARSE)
                            cx_cur <= cx_cur + ($signed({16'd0, job_sx}) <<< 1);
                        state <= S_PIX_SETUP;
                    end
                end

                S_SCRATCH_WAIT: begin
                    if (!wf_v_q && (wstate == W_IDLE)) begin
                        phase <= PH_RECT;
                        y <= 9'd0;
                        x <= 10'd0;
                        x_end_q <= 1'b0;
                        rect_row_step <= 2'd0;
                        state <= S_RECT_ROW;
                    end
                end

                S_RECT_ROW: begin
                    case (rect_row_step)
                        2'd0: begin
                            xn_cur <= rect_mul_ext_w;
                            rect_row_step <= 2'd1;
                        end
                        2'd1: begin
                            yn_cur <= rect_mul_ext_w;
                            rect_row_step <= 2'd2;
                        end
                        default: begin
                            den_cur <= rect_mul_ext_w;
                            rect_row_step <= 2'd0;
                            x <= 10'd0;
                            x_end_q <= 1'b0;
                            state <= S_RECT_ROW2;
                        end
                    endcase
                end

                S_RECT_ROW2: begin
                    // Register the multiplier outputs, then add the row
                    // constants in a separate stage so the 32x16 DSP product
                    // no longer shares a path with the accumulate.
                    xn_cur  <= xn_add_w;
                    yn_cur  <= yn_add_w;
                    den_cur <= den_add_w;
                    rect_invalid_q <= 1'b0;
                    state   <= S_RECT_PIX;
                end

                S_RECT_PIX: begin
                    if (x_end_q) begin
                        y <= y + 9'd1;
                        row_last_q <= (y >= job_dst_h_m1_w);
                        state <= S_ROW_END;
                    end else if (den_cur == 41'sd0) begin
                        pix_pad <= 1'b1;
                        state   <= S_PIX_EXTRACT;
                    end else if (den_cur == 41'sd65536) begin
                        pix_hx <= rect_xn_rnd_w[7:0];
                        pix_hy <= rect_yn_rnd_w[6:0];
                        rect_invalid_q <= rect_xn_rnd_w[24] ||
                                          (rect_xn_rnd_w[23:0] >= {14'd0, job_dst_w_w}) ||
                                          rect_yn_rnd_w[24] ||
                                          (rect_yn_rnd_w[23:0] >= {15'd0, job_dst_h_w});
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
                        pix_hx <= hd_q[7:0];
                        rect_invalid_q <= hd_q[40] || (hd_q[39:10] != 30'd0) ||
                                          (hd_q[9:0] >= job_dst_w_w);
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
                        pix_hy <= hd_q[6:0];
                        rect_invalid_q <= rect_invalid_q || hd_q[40] ||
                                          (hd_q[39:9] != 31'd0) ||
                                          (hd_q[8:0] >= job_dst_h_w);
                        state  <= S_RECT_VALID;
                    end
                end

                S_RECT_VALID: begin
                    if (rect_invalid_q) begin
                        pix_pad <= 1'b1;
                        state   <= S_PIX_EXTRACT;
                    end else begin
                        pix_pad <= 1'b0;
                            rq_addr <= scratch_addr;
                            rq_beats     <= 8'd1;
                            rq_mode      <= 1'b1;
                            rq_beatbase  <= 7'd0;
                            rq_sel       <= 1'b0;
                            r_start_pending <= 1'b1;
                            state        <= S_RECT_READ;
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
                    if (!wf_v_q && (wstate == W_IDLE)) begin
                        done_r     <= 1'b1;
                        done_pulse <= 1'b1;
                        busy_r     <= 1'b0;
                        state      <= S_IDLE;
                    end
                end

                S_ERROR: begin
                    if (!wf_v_q && (wstate == W_IDLE)) begin
                        busy_r <= 1'b0;
                        state  <= S_IDLE;
                    end
                end

                default: state <= S_IDLE;
            endcase
        end
    end

    // Store 32 packed pixels/plane into 3x 16-bit SP BSRAMs (2 pixels per 16-bit word),
    // then stream 16 words/plane into wf_buf0 during S_FLUSH.
    wire       pack_fast_w  = (state == S_COARSE_2X) && coarse_sum_v_q;
    wire       pack_we_w    = rst_n && (pack_fast_w ||
                               ((state == S_PIX_CALC) && (phase != PH_SCRATCH) && (pend_cnt == 3'd0)));
    wire [7:0] pack_r_w     = pack_fast_w ? (row_pad ? 8'd0 : coarse_rne4(coarse_r0_q, coarse_r1_q) ^ 8'h80) : push_r;
    wire [7:0] pack_g_w     = pack_fast_w ? (row_pad ? 8'd0 : coarse_rne4(coarse_g0_q, coarse_g1_q) ^ 8'h80) : push_g;
    wire [7:0] pack_b_w     = pack_fast_w ? (row_pad ? 8'd0 : coarse_rne4(coarse_b0_q, coarse_b1_q) ^ 8'h80) : push_b;
    wire       pack_ram_we  = pack_we_w && pcount[0];
    wire [3:0] pack_ram_ad  = pack_ram_we ? pcount[4:1] : flush_step_q[3:0];
    always @(posedge clk) begin
        if (pack_we_w && !pcount[0]) begin
            pack_ev_r_q <= pack_r_w;
            pack_ev_g_q <= pack_g_w;
            pack_ev_b_q <= pack_b_w;
        end
        if (pack_ram_we) begin
            pack_r_ram[pack_ram_ad] <= {pack_r_w, pack_ev_r_q};
            pack_g_ram[pack_ram_ad] <= {pack_g_w, pack_ev_g_q};
            pack_b_ram[pack_ram_ad] <= {pack_b_w, pack_ev_b_q};
        end else begin
            pack_r_rd_q <= pack_r_ram[pack_ram_ad];
            pack_g_rd_q <= pack_g_ram[pack_ram_ad];
            pack_b_rd_q <= pack_b_ram[pack_ram_ad];
        end
    end

    // Partition 288-bit wf_buf0 write-enable into 4x <=72-FF groups so it never hits LW.
    wire         wf_scr_w     = (state == S_PIX_CALC) && (phase == PH_SCRATCH) && !wf_v_q;
    wire         wf_sh_w      = (state == S_FLUSH) && (pend_cnt != 3'd0) && !wf_v_q && (flush_step_q != 5'd0);
    wire         wf_data_en_w = wf_scr_w || wf_sh_w;
    wire         wf_addr_en_w = wf_scr_w || ((state == S_FLUSH) && (pend_cnt != 3'd0) && !wf_v_q && (flush_step_q == 5'd16));
    wire [255:0] wf_data_nx_w = wf_scr_w ? {232'd0, push_b, push_g, push_r} : {pack_rd_sel_w, wf_buf0[255:16]};
    wire [31:0]  wf_addr_nx_w = wf_scr_w ? scratch_addr : {pend_row_addr_w + {22'd0, x[9:5]}, 5'd0};
    always @(posedge clk) begin
        if (wf_data_en_w && wf_en_mask_q[0]) wf_buf0[ 63:  0] <= wf_data_nx_w[ 63:  0];
        if (wf_data_en_w && wf_en_mask_q[1]) wf_buf0[127: 64] <= wf_data_nx_w[127: 64];
        if (wf_data_en_w && wf_en_mask_q[2]) wf_buf0[191:128] <= wf_data_nx_w[191:128];
        if (wf_data_en_w && wf_en_mask_q[3]) wf_buf0[255:192] <= wf_data_nx_w[255:192];
        if (wf_addr_en_w && wf_en_mask_q[3]) wf_buf0[287:256] <= wf_addr_nx_w;
    end

    // ================================================================ row addresses
    // Compute row_addr0/1/2 (bits [31:5]) sequentially on setup/rect row cycles (3 steps each)
    // using a single shared 27-bit adder instead of 3 parallel adders.
    wire row_addr_s0 = ((state == S_ROW_SETUP) && (phase != PH_RECT) && (row_stage == 3'd0)) ||
                       ((state == S_RECT_ROW)  && (rect_row_step == 2'd0));
    wire row_addr_s1 = ((state == S_ROW_SETUP) && (phase != PH_RECT) && (row_stage == 3'd1)) ||
                       ((state == S_RECT_ROW)  && (rect_row_step == 2'd1));
    wire row_addr_s2 = ((state == S_ROW_SETUP) && (phase != PH_RECT) && (row_stage == 3'd2)) ||
                       ((state == S_RECT_ROW)  && (rect_row_step == 2'd2));
    wire [26:0] row_addr_lhs_w = row_addr_s0 ? job_dst_base[31:5] : (row_addr_s1 ? row_addr0 : row_addr1);
    wire [26:0] row_addr_rhs_w = row_addr_s0 ? {14'd0, y_row_off_w[17:5]} : {14'd0, job_plane_dw_w};
    wire [26:0] row_addr_sum_w = row_addr_lhs_w + row_addr_rhs_w;

    always @(posedge clk) begin
        if (row_addr_s0)      row_addr0 <= row_addr_sum_w;
        else if (row_addr_s1) row_addr1 <= row_addr_sum_w;
        else if (row_addr_s2) row_addr2 <= row_addr_sum_w;
    end

endmodule



