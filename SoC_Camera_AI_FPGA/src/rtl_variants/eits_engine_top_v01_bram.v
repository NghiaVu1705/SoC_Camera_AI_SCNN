// eits_engine_top V0 - APB register file + CSR-fed self-test slice on the REAL compute array.
//
// What this is: the first integrated engine top of the EyeInTheSky SoC. It exposes the
// register window of Table 3.5 of the technical report (0x000..0x020, unchanged) plus the
// self-test extension documented in hardware/fpga/soc/ENGINE_CSR_V0.md, and drives the
// frozen eits_compute_array (12 PE x SIMD16 MAC array and 12 RNE requantiser lanes)
// through a small sequencer. The CPU loads bias / requant parameters / activation vectors /
// weight rows through the CSR windows, writes JOB_SUBMIT, and reads the results back.
//
// What this is NOT: the full graph executor. There is no DMA, descriptor reader, weight bank,
// source hub, output store or LIF path here (V0 scope; see docs/hardware/BringUp_V0.md for the
// integration gap list). The frozen RTL under hardware/fpga/rtl is instantiated unmodified.
//
// Memory style (V0.1, 07/11/2026): the SRC / WEIGHT / RESULT windows are block RAM (BSRAM), not flip-flop
// arrays. The first V0 build kept them in about 28 k flip-flops behind 900-sink write enables and
// 1000-fanout read multiplexers; Gowin P&R could not route it (PR0004: 656 unrouted nets at 50 MHz,
// 874 at 100 MHz). GowinSynthesis maps a small memory to flip-flops unless it is marked
// (* syn_ramstyle = "block_ram" *), so every window memory below carries that attribute.
//   SRC    4 banks x 32 words: bank w holds word w of every 128-bit vector; the feed address is
//          {pix_cnt, blk_cur[1:0]}; the BSRAM output registers ARE the activation operand register.
//   WEIGHT 48 banks x 4 words: bank j holds word j (PE*4 + w) of the block selected by blk_cur; the 48
//          output registers ARE the 1536-bit weight operand register of the array.
//   RESULT 1 bank x 256 words, written one word per cycle by the sequencer (33 cycles per pixel), read by CSR.
// The SRC/WEIGHT read port belongs to the sequencer while a job runs: CSR reads of those two windows
// while BUSY are answered with PSLVERR. BIAS / RQ_M / RQ_SH (744 flops, 36 narrow enables) stay in flops.
//
// Clocking: everything runs in clk_neural (100 / 50 / 25 MHz chosen at build time).
// The APB slave port is driven by eits_apb_cdc from the AHB clock domain.
// Reset: rst_n is a synchronous-release, active-low reset for clk_neural.
module eits_engine_top #(
    parameter [15:0] CLK_MHZ = 16'd100
) (
    input  wire        clk_neural,
    input  wire        rst_n,

    input  wire        psel,
    input  wire        penable,
    input  wire        pwrite,
    input  wire [11:0] paddr,
    input  wire [31:0] pwdata,
    output wire [31:0] prdata,
    output wire        pready,
    output wire        pslverr,

    output wire        irq,
    output wire        busy_o,
    output wire        done_o,
    output wire        fault_o
);
    // ------------------------------------------------------------------ constants
    localparam [31:0] ID_VALUE      = 32'h4549_5453;   // "EITS"
    localparam [31:0] VERSION_VALUE = 32'h0000_0001;
    // CAPS: [0] selftest slice=1, [1] dma_seq=0, [2] full_graph=0, [15:8] N_PE=12,
    //       [19:16] K_MAX=4, [27:24] PIX_MAX=8
    localparam [31:0] CAPS_VALUE    = 32'h0804_0C01;

    localparam [3:0] S_IDLE  = 4'd0,
                     S_CTX   = 4'd1,
                     S_FEED  = 4'd2,
                     S_WMAC  = 4'd3,
                     S_RQIN  = 4'd4,
                     S_WRQ   = 4'd5,
                     S_STORE = 4'd6,
                     S_DONE  = 4'd7,
                     S_FAULT = 4'd8;

    localparam [7:0] F_NONE = 8'h00, F_MAC = 8'h01, F_RQ = 8'h02, F_CFG = 8'h03,
                     F_TIMEOUT = 8'h04, F_BUSY = 8'h05;

    // ------------------------------------------------------------------ APB phase decode
    wire setup  = psel & ~penable;
    wire access = psel & penable;

    // address decode (combinational on paddr, stable during the transfer)
    wire a_id    = (paddr == 12'h000);
    wire a_ctrl  = (paddr == 12'h004);
    wire a_stat  = (paddr == 12'h008);
    wire a_irqs  = (paddr == 12'h00C);
    wire a_jdesc = (paddr == 12'h010);
    wire a_jsub  = (paddr == 12'h014);
    wire a_jdone = (paddr == 12'h018);
    wire a_finfo = (paddr == 12'h01C);
    wire a_cyc   = (paddr == 12'h020);
    wire a_ver   = (paddr == 12'h024);
    wire a_caps  = (paddr == 12'h028);
    wire a_clki  = (paddr == 12'h02C);
    wire a_ccnt  = (paddr == 12'h030);
    wire a_stcfg = (paddr == 12'h040);
    wire a_stst  = (paddr == 12'h044);

    wire sel_bias = (paddr[11:8] == 4'h1) && (paddr[7:6] == 2'b00) && (paddr[5:2] < 4'd12) && !paddr[1] && !paddr[0];
    wire sel_rqm  = (paddr[11:8] == 4'h1) && (paddr[7:6] == 2'b01) && (paddr[5:2] < 4'd12) && !paddr[1] && !paddr[0];
    wire sel_rqsh = (paddr[11:8] == 4'h1) && (paddr[7:6] == 2'b10) && (paddr[5:2] < 4'd12) && !paddr[1] && !paddr[0];
    wire sel_src  = (paddr[11:9] == 3'b001) && !paddr[1] && !paddr[0];                 // 0x200..0x3FF
    wire sel_wgt  = (paddr >= 12'h400) && (paddr < 12'h700) && !paddr[1] && !paddr[0]; // 0x400..0x6FF
    wire sel_res  = (paddr[11:10] == 2'b10) && !paddr[1] && !paddr[0];                 // 0x800..0xBFF

    wire sel_reg_rw = a_ctrl | a_jdesc | a_stcfg;
    wire sel_reg_ro = a_id | a_stat | a_jdone | a_finfo | a_cyc | a_ver | a_caps | a_clki | a_ccnt | a_stst;
    wire sel_w1c    = a_irqs;
    wire sel_wo     = a_jsub;
    wire sel_cfgwin = sel_bias | sel_rqm | sel_rqsh | sel_src | sel_wgt | a_stcfg;

    // weight window: block (0..3) and word inside the block (0..47 = PE*4 + w); only meaningful when sel_wgt
    wire [11:0] wofs = paddr - 12'h400;
    wire [1:0]  wblk = (wofs >= 12'h240) ? 2'd3 : (wofs >= 12'h180) ? 2'd2 : (wofs >= 12'h0C0) ? 2'd1 : 2'd0;
    wire [11:0] wrem = (wblk == 2'd3) ? (wofs - 12'h240) :
                       (wblk == 2'd2) ? (wofs - 12'h180) :
                       (wblk == 2'd1) ? (wofs - 12'h0C0) : wofs;
    wire [5:0]  wword = wrem[7:2];                                // 0..47

    // ------------------------------------------------------------------ state
    reg  [3:0]  state;
    reg         ctrl_enable, ctrl_irq_en;
    reg         soft_rst_req;
    reg  [3:0]  soft_rst_cnt;
    reg         arr_rst_n_q;
    reg  [31:0] job_desc_q, job_done_id_q, job_code_q, cycles_q;
    reg  [31:0] cyc_cnt, t0_q;
    reg         irq_done_q, irq_fault_q;
    reg  [7:0]  fault_code_q;
    reg  [2:0]  fault_slot_q;
    reg         fault_sticky_q;
    reg  [3:0]  stcfg_npix;      // N_PIX-1 field (valid 0..7)
    reg  [2:0]  stcfg_kblk;      // K_BLOCKS-1 field (valid 0..3)
    reg         stcfg_relu, stcfg_skiprq;
    reg         st_done_q, st_macerr_q, st_rqerr_q, st_cfgerr_q;
    reg  [7:0]  st_pixdone_q;
    reg  [5:0]  st_idx;          // word counter inside S_STORE (0..32)

    wire busy_w = (state != S_IDLE) && (state != S_FAULT) && (state != S_DONE);
    wire stat_free = !busy_w;

    // ------------------------------------------------------------------ windows
    reg [383:0]  bias_flat;       // 12 x S32
    reg [287:0]  rqm_flat;        // 12 x U24
    reg [71:0]   rqsh_flat;       // 12 x U6
    // SRC / WEIGHT / RESULT are block RAM: see the BSRAM section after the array hookup declarations

    wire wr_acc  = access & pwrite;
    wire win_wr_ok = wr_acc & !busy_w;

    genvar gi;
    generate
        for (gi = 0; gi < 12; gi = gi + 1) begin : g_bias
            localparam [3:0] IDX = gi;
            always @(posedge clk_neural)
                if (win_wr_ok && sel_bias && (paddr[5:2] == IDX)) bias_flat[gi*32 +: 32] <= pwdata;
        end
        for (gi = 0; gi < 12; gi = gi + 1) begin : g_rqm
            localparam [3:0] IDX = gi;
            always @(posedge clk_neural)
                if (win_wr_ok && sel_rqm && (paddr[5:2] == IDX)) rqm_flat[gi*24 +: 24] <= pwdata[23:0];
        end
        for (gi = 0; gi < 12; gi = gi + 1) begin : g_rqsh
            localparam [3:0] IDX = gi;
            always @(posedge clk_neural)
                if (win_wr_ok && sel_rqsh && (paddr[5:2] == IDX)) rqsh_flat[gi*6 +: 6] <= pwdata[5:0];
        end
    endgenerate

    // ------------------------------------------------------------------ array hookup
    reg          mac_ctx_valid_q;
    wire         mac_ctx_ready;
    reg          v_q;
    reg          first_q, last_q;
    reg  [31:0]  tag_q;
    wire         mac_in_ready;
    wire         mac_out_valid;
    wire         mac_out_ready_w = (state == S_WMAC);
    wire [383:0] mac_out_acc;
    wire [11:0]  mac_out_error;
    wire [383:0] mac_out_lane_tag;
    wire [31:0]  mac_out_tag;
    wire         mac_busy, mac_coherence_fault;

    reg          rq_in_valid_q;
    wire         rq_in_ready;
    wire         rq_out_valid;
    wire         rq_out_ready_w = (state == S_WRQ);
    wire [95:0]  rq_out_value;
    wire [11:0]  rq_out_error;
    wire [383:0] rq_out_scaled32;
    wire [11:0]  rq_out_scaled32_error;
    wire [383:0] rq_out_lane_tag;
    wire [31:0]  rq_out_tag;
    wire         rq_coherence_fault;

    reg  [383:0] acc_q;
    reg  [11:0]  macerr_q;
    reg  [95:0]  rq8_q;
    reg  [11:0]  rqerr_q;
    reg  [383:0] sc_q;
    reg  [11:0]  scerr_q;
    reg  [2:0]   pix_cnt;
    reg  [3:0]   blk_cur;     // block being presented for the current pixel (0..K; K = all presented)
    reg          data_ok;     // a_q/w_q have loaded the data of blk_cur
    reg  [15:0]  idle_cnt;

    wire mac_in_fire = v_q & mac_in_ready;

    wire [2:0] k_last  = stcfg_kblk;                 // K-1
    wire [3:0] k_total = {1'b0, stcfg_kblk} + 4'd1;  // K

    // ------------------------------------------------------------------ BSRAM windows (SRC, WEIGHT)
    // One shared read address per window. While a job runs (busy_w) the sequencer owns it; otherwise it
    // follows the CSR address, so a CSR read is served by the same output registers one cycle after the
    // APB setup phase (valid during the access phase). The memory output registers are the operand
    // registers a_q / w_q of the array (loaded every cycle, no clock enable).
    wire [4:0]    src_ra = busy_w ? {pix_cnt, blk_cur[1:0]} : paddr[8:4];
    wire [1:0]    wgt_ra = busy_w ? blk_cur[1:0] : wblk;
    wire [127:0]  a_q;
    wire [1535:0] w_q;

    generate
        // SRC: bank w = word w of the vector; vector v = pix*4 + blk; window word index = 4*v + w
        for (gi = 0; gi < 4; gi = gi + 1) begin : g_src
            localparam [1:0] BK = gi;
            (* syn_ramstyle = "block_ram" *) reg [31:0] mem [0:31];
            reg [31:0] q;
            integer k;
            initial for (k = 0; k < 32; k = k + 1) mem[k] = 32'd0;
            always @(posedge clk_neural) begin
                if (win_wr_ok && sel_src && (paddr[3:2] == BK)) mem[paddr[8:4]] <= pwdata;
                q <= mem[src_ra];
            end
            assign a_q[gi*32 +: 32] = q;
        end
        // WEIGHT: bank j = word j (PE*4 + w) of the block; address = block
        for (gi = 0; gi < 48; gi = gi + 1) begin : g_wgt
            localparam [5:0] BJ = gi;
            (* syn_ramstyle = "block_ram" *) reg [31:0] mem [0:3];
            reg [31:0] q;
            integer k;
            initial for (k = 0; k < 4; k = k + 1) mem[k] = 32'd0;
            always @(posedge clk_neural) begin
                if (win_wr_ok && sel_wgt && (wword == BJ)) mem[wblk] <= pwdata;
                q <= mem[wgt_ra];
            end
            assign w_q[gi*32 +: 32] = q;
        end
    endgenerate

    eits_compute_array u_array (
        .clk(clk_neural), .rst_n(arr_rst_n_q),
        .mac_ctx_valid(mac_ctx_valid_q), .mac_ctx_ready(mac_ctx_ready),
        .mac_ctx_bias(bias_flat),
        .mac_in_valid(v_q), .mac_in_ready(mac_in_ready),
        .mac_in_activation({12{a_q}}), .mac_in_weight(w_q),
        .mac_in_first(first_q), .mac_in_last(last_q), .mac_in_tag(tag_q),
        .mac_out_valid(mac_out_valid), .mac_out_ready(mac_out_ready_w),
        .mac_out_acc(mac_out_acc), .mac_out_error(mac_out_error),
        .mac_out_lane_tag(mac_out_lane_tag), .mac_out_tag(mac_out_tag),
        .mac_busy(mac_busy), .mac_coherence_fault(mac_coherence_fault),
        .rq_in_valid(rq_in_valid_q), .rq_in_ready(rq_in_ready),
        .rq_in_acc(acc_q), .rq_in_multiplier(rqm_flat), .rq_in_shift(rqsh_flat),
        .rq_in_relu({12{stcfg_relu}}), .rq_in_tag(tag_q),
        .rq_out_valid(rq_out_valid), .rq_out_ready(rq_out_ready_w),
        .rq_out_value(rq_out_value), .rq_out_error(rq_out_error),
        .rq_out_scaled32(rq_out_scaled32), .rq_out_scaled32_error(rq_out_scaled32_error),
        .rq_out_lane_tag(rq_out_lane_tag), .rq_out_tag(rq_out_tag),
        .rq_coherence_fault(rq_coherence_fault)
    );

    // ------------------------------------------------------------------ APB register writes
    wire submit_wr   = access & pwrite & a_jsub;
    wire cfg_ok      = (stcfg_npix <= 4'd7) && (stcfg_kblk <= 3'd3);
    wire submit_go   = submit_wr && ctrl_enable && !busy_w && (state != S_FAULT) && (pwdata != 32'd0) && cfg_ok;
    wire submit_busy = submit_wr && busy_w;
    wire submit_bad  = submit_wr && !busy_w && (!ctrl_enable || (pwdata == 32'd0) || !cfg_ok);

    wire rst_pulse_start = access & pwrite & a_ctrl & pwdata[1];

    // reset of the datapath: registered, 8 cycles
    always @(posedge clk_neural) begin
        if (!rst_n) begin
            soft_rst_cnt <= 4'd0;
            arr_rst_n_q  <= 1'b0;
        end else begin
            if (rst_pulse_start) soft_rst_cnt <= 4'd8;
            else if (soft_rst_cnt != 4'd0) soft_rst_cnt <= soft_rst_cnt - 4'd1;
            arr_rst_n_q <= (soft_rst_cnt == 4'd0) && !rst_pulse_start;
        end
    end
    wire soft_rst_active = (soft_rst_cnt != 4'd0) || !arr_rst_n_q;

    // CSR scalar registers
    always @(posedge clk_neural) begin
        if (!rst_n) begin
            ctrl_enable <= 1'b0;
            ctrl_irq_en <= 1'b0;
            job_desc_q  <= 32'd0;
            stcfg_npix  <= 4'd7;
            stcfg_kblk  <= 3'd3;
            stcfg_relu  <= 1'b0;
            stcfg_skiprq<= 1'b0;
            cyc_cnt     <= 32'd0;
        end else begin
            cyc_cnt <= cyc_cnt + 32'd1;
            if (access && pwrite && a_ctrl) begin
                ctrl_enable <= pwdata[0];
                ctrl_irq_en <= pwdata[2];
            end
            if (access && pwrite && a_jdesc) job_desc_q <= {pwdata[31:5], 5'd0};
            if (win_wr_ok && a_stcfg) begin
                stcfg_npix   <= pwdata[3:0];
                stcfg_kblk   <= pwdata[6:4];
                stcfg_relu   <= pwdata[8];
                stcfg_skiprq <= pwdata[9];
            end
        end
    end

    // ------------------------------------------------------------------ sequencer
    wire any_fault_now = mac_coherence_fault | rq_coherence_fault;
    wire progress = mac_in_fire | (state == S_CTX && mac_ctx_ready) | (state == S_WMAC && mac_out_valid)
                  | (state == S_RQIN && rq_in_ready) | (state == S_WRQ && rq_out_valid) | (state == S_STORE);

    wire last_pixel = ({1'b0, pix_cnt} == stcfg_npix[3:0]);

    // operand registers = BSRAM output registers (see above): valid one cycle after blk_cur/pix_cnt settle

    always @(posedge clk_neural) begin
        if (!rst_n || soft_rst_active) begin
            state          <= S_IDLE;
            mac_ctx_valid_q<= 1'b0;
            v_q            <= 1'b0;
            rq_in_valid_q  <= 1'b0;
            pix_cnt        <= 3'd0;
            blk_cur        <= 4'd0;
            data_ok        <= 1'b0;
            idle_cnt       <= 16'd0;
            irq_done_q     <= 1'b0;
            irq_fault_q    <= 1'b0;
            fault_code_q   <= F_NONE;
            fault_slot_q   <= 3'd0;
            fault_sticky_q <= 1'b0;
            st_done_q      <= 1'b0;
            st_macerr_q    <= 1'b0;
            st_rqerr_q     <= 1'b0;
            st_cfgerr_q    <= 1'b0;
            st_pixdone_q   <= 8'd0;
            st_idx         <= 6'd0;
            job_done_id_q  <= 32'd0;
            job_code_q     <= 32'd0;
            cycles_q       <= 32'd0;
            t0_q           <= 32'd0;
            first_q        <= 1'b0;
            last_q         <= 1'b0;
            tag_q          <= 32'd0;
        end else begin
            // W1C of IRQ_STATUS
            if (access && pwrite && a_irqs) begin
                if (pwdata[0]) begin irq_done_q <= 1'b0; st_done_q <= 1'b0; end
                if (pwdata[1]) irq_fault_q <= 1'b0;
            end

            // submit-time faults (first fault wins)
            if ((submit_bad || submit_busy) && !fault_sticky_q) begin
                fault_sticky_q <= 1'b1;
                irq_fault_q    <= 1'b1;
                fault_code_q   <= submit_busy ? F_BUSY : F_CFG;
                fault_slot_q   <= 3'd5;
                st_cfgerr_q    <= 1'b1;
            end

            // idle watchdog while a job runs
            if (busy_w) begin
                if (progress) idle_cnt <= 16'd0;
                else idle_cnt <= idle_cnt + 16'd1;
            end else idle_cnt <= 16'd0;

            case (state)
                S_IDLE: begin
                    if (submit_go) begin
                        job_code_q   <= pwdata;
                        t0_q         <= cyc_cnt;
                        pix_cnt      <= 3'd0;
                        blk_cur      <= 4'd0;
                        data_ok      <= 1'b0;
                        st_done_q    <= 1'b0;
                        st_macerr_q  <= 1'b0;
                        st_rqerr_q   <= 1'b0;
                        st_pixdone_q <= 8'd0;
                        irq_done_q   <= 1'b0;
                        mac_ctx_valid_q <= 1'b1;
                        state        <= S_CTX;
                    end
                end
                S_CTX: begin
                    if (mac_ctx_valid_q && mac_ctx_ready) begin
                        mac_ctx_valid_q <= 1'b0;
                        state <= S_FEED;
                    end
                end
                S_FEED: begin
                    // one block per 3 cycles: advance blk_cur on fire, let a_q/w_q load, then present
                    data_ok <= !(v_q && mac_in_ready);
                    if (v_q) begin
                        if (mac_in_ready) begin
                            v_q     <= 1'b0;
                            blk_cur <= blk_cur + 4'd1;
                        end
                    end else if (data_ok && (blk_cur < k_total)) begin
                        first_q <= (blk_cur == 4'd0);
                        last_q  <= (blk_cur == {1'b0, k_last});
                        tag_q   <= {24'h5EED00, 5'd0, pix_cnt};
                        v_q     <= 1'b1;
                    end
                    if ((blk_cur == k_total) && !v_q) state <= S_WMAC;
                end
                S_WMAC: begin
                    if (mac_out_valid) begin
                        acc_q    <= mac_out_acc;
                        macerr_q <= mac_out_error;
                        if (stcfg_skiprq) state <= S_STORE;
                        else begin rq_in_valid_q <= 1'b1; state <= S_RQIN; end
                    end
                end
                S_RQIN: begin
                    if (rq_in_valid_q && rq_in_ready) begin
                        rq_in_valid_q <= 1'b0;
                        state <= S_WRQ;
                    end
                end
                S_WRQ: begin
                    if (rq_out_valid) begin
                        rq8_q   <= rq_out_value;
                        rqerr_q <= rq_out_error;
                        sc_q    <= rq_out_scaled32;
                        scerr_q <= rq_out_scaled32_error;
                        state   <= S_STORE;
                    end
                end
                S_STORE: begin
                    // the 32 words of this pixel go into the RESULT RAM one per cycle (st_idx 0..31, pipeline
                    // register in front of the RAM); st_idx = 32 drains the last write, then the pixel is done
                    if (st_idx == 6'd0) begin
                        if (|macerr_q) st_macerr_q <= 1'b1;
                        if (!stcfg_skiprq && (|rqerr_q || |scerr_q)) st_rqerr_q <= 1'b1;
                    end
                    if (st_idx != 6'd32) st_idx <= st_idx + 6'd1;
                    else begin
                        st_idx <= 6'd0;
                        st_pixdone_q[pix_cnt] <= 1'b1;
                        if (last_pixel) state <= S_DONE;
                        else begin
                            pix_cnt    <= pix_cnt + 3'd1;
                            blk_cur    <= 4'd0;
                            data_ok    <= 1'b0;
                            state      <= S_FEED;
                        end
                    end
                end
                S_DONE: begin
                    cycles_q      <= cyc_cnt - t0_q + 32'd1;
                    job_done_id_q <= job_code_q;
                    st_done_q     <= 1'b1;
                    irq_done_q    <= 1'b1;
                    state         <= S_IDLE;
                end
                S_FAULT: begin
                    // sticky until SOFT_RESET / reset
                end
                default: state <= S_IDLE;
            endcase

            // fault detection (priority: coherence, then timeout)
            if (busy_w && !fault_sticky_q) begin
                if (mac_coherence_fault) begin
                    fault_sticky_q <= 1'b1; irq_fault_q <= 1'b1; fault_code_q <= F_MAC; fault_slot_q <= 3'd0;
                    state <= S_FAULT; v_q <= 1'b0; mac_ctx_valid_q <= 1'b0; rq_in_valid_q <= 1'b0;
                end else if (rq_coherence_fault) begin
                    fault_sticky_q <= 1'b1; irq_fault_q <= 1'b1; fault_code_q <= F_RQ; fault_slot_q <= 3'd1;
                    state <= S_FAULT; v_q <= 1'b0; mac_ctx_valid_q <= 1'b0; rq_in_valid_q <= 1'b0;
                end else if (idle_cnt >= 16'd4095) begin
                    fault_sticky_q <= 1'b1; irq_fault_q <= 1'b1; fault_code_q <= F_TIMEOUT; fault_slot_q <= 3'd5;
                    state <= S_FAULT; v_q <= 1'b0; mac_ctx_valid_q <= 1'b0; rq_in_valid_q <= 1'b0;
                end
            end
        end
    end

    // ------------------------------------------------------------------ RESULT RAM (256 x 32, pixel p at words 32p..32p+31)
    // Word layout of one pixel (identical to the CSR map in ENGINE_CSR_V0.md section 2):
    //   0..11 ACC[i] | 12..14 RQ8 packed (lane 4j at byte 0) | 15 reserved 0 | 16..27 SCALED32[i]
    //   28 FLAGS_A = {4'd0, rq_error[11:0], 4'd0, mac_error[11:0]} | 29 FLAGS_B = {20'd0, scaled32_error[11:0]} | 30..31 0
    // SKIP_RQ forces the RQ8 / SCALED32 / FLAGS_B / rq_error fields to 0. The memory has no reset: words of pixels
    // that no job has written yet read 0 (RAM initial value).
    reg [31:0] st_word;
    always @* begin
        case (st_idx[4:0])
            5'd0 : st_word = acc_q[  0 +: 32];
            5'd1 : st_word = acc_q[ 32 +: 32];
            5'd2 : st_word = acc_q[ 64 +: 32];
            5'd3 : st_word = acc_q[ 96 +: 32];
            5'd4 : st_word = acc_q[128 +: 32];
            5'd5 : st_word = acc_q[160 +: 32];
            5'd6 : st_word = acc_q[192 +: 32];
            5'd7 : st_word = acc_q[224 +: 32];
            5'd8 : st_word = acc_q[256 +: 32];
            5'd9 : st_word = acc_q[288 +: 32];
            5'd10: st_word = acc_q[320 +: 32];
            5'd11: st_word = acc_q[352 +: 32];
            5'd12: st_word = stcfg_skiprq ? 32'd0 : rq8_q[ 0 +: 32];
            5'd13: st_word = stcfg_skiprq ? 32'd0 : rq8_q[32 +: 32];
            5'd14: st_word = stcfg_skiprq ? 32'd0 : rq8_q[64 +: 32];
            5'd16: st_word = stcfg_skiprq ? 32'd0 : sc_q[  0 +: 32];
            5'd17: st_word = stcfg_skiprq ? 32'd0 : sc_q[ 32 +: 32];
            5'd18: st_word = stcfg_skiprq ? 32'd0 : sc_q[ 64 +: 32];
            5'd19: st_word = stcfg_skiprq ? 32'd0 : sc_q[ 96 +: 32];
            5'd20: st_word = stcfg_skiprq ? 32'd0 : sc_q[128 +: 32];
            5'd21: st_word = stcfg_skiprq ? 32'd0 : sc_q[160 +: 32];
            5'd22: st_word = stcfg_skiprq ? 32'd0 : sc_q[192 +: 32];
            5'd23: st_word = stcfg_skiprq ? 32'd0 : sc_q[224 +: 32];
            5'd24: st_word = stcfg_skiprq ? 32'd0 : sc_q[256 +: 32];
            5'd25: st_word = stcfg_skiprq ? 32'd0 : sc_q[288 +: 32];
            5'd26: st_word = stcfg_skiprq ? 32'd0 : sc_q[320 +: 32];
            5'd27: st_word = stcfg_skiprq ? 32'd0 : sc_q[352 +: 32];
            5'd28: st_word = {4'd0, (stcfg_skiprq ? 12'd0 : rqerr_q), 4'd0, macerr_q};
            5'd29: st_word = {20'd0, (stcfg_skiprq ? 12'd0 : scerr_q)};
            default: st_word = 32'd0;           // 15, 30, 31
        endcase
    end

    // registered write port: one word per cycle during S_STORE, st_idx 0..31 (32 = drain)
    reg        res_we_q;
    reg [7:0]  res_wa_q;
    reg [31:0] res_wd_q;
    always @(posedge clk_neural) begin
        res_we_q <= (state == S_STORE) && (st_idx[5] == 1'b0);
        res_wa_q <= {pix_cnt, st_idx[4:0]};
        res_wd_q <= st_word;
    end

    (* syn_ramstyle = "block_ram" *) reg [31:0] res_mem [0:255];
    reg [31:0] res_q;                       // CSR read data: valid in the APB access phase
    integer res_k;
    initial for (res_k = 0; res_k < 256; res_k = res_k + 1) res_mem[res_k] = 32'd0;
    always @(posedge clk_neural) begin
        if (res_we_q) res_mem[res_wa_q] <= res_wd_q;
        res_q <= res_mem[paddr[9:2]];
    end

    // ------------------------------------------------------------------ read mux (registered in APB setup phase; BSRAM windows read in the access phase)
    wire [31:0] status_word = {24'd0, irq_done_q, ctrl_enable, fault_sticky_q,
                               stat_free, stat_free, stat_free,
                               (stat_free && !mac_busy), busy_w};
    // FAULT_INFO layout: [7:0] code, [9:8] origin(1), [12:10] slot, [14:13] type (0 parent)
    wire [31:0] finfo_w = {17'd0, 2'b00, fault_slot_q, 2'b01, fault_code_q};
    wire [31:0] stst_word = {16'd0, st_pixdone_q, 4'd0, st_cfgerr_q, st_rqerr_q, st_macerr_q, st_done_q};
    wire [31:0] stcfg_word = {22'd0, stcfg_skiprq, stcfg_relu, 1'b0, stcfg_kblk, stcfg_npix};

    reg [31:0] rd_q;
    reg        err_q;
    // SRC / WEIGHT / RESULT reads are served from the BSRAM output registers, which hold the addressed word
    // one cycle after the setup phase, i.e. during the access phase in which the master samples PRDATA.
    reg [1:0]  rdw_sel_q;       // 0 = rd_q, 1 = SRC word, 2 = WEIGHT word, 3 = RESULT word
    reg [5:0]  rdw_idx_q;       // word inside the 128-bit SRC vector (0..3) / inside the WEIGHT block (0..47)
    always @(posedge clk_neural) begin
        if (setup) begin
            rd_q      <= 32'd0;
            err_q     <= 1'b0;
            rdw_sel_q <= 2'd0;
            rdw_idx_q <= 6'd0;
            if (pwrite) begin
                // legal writes: CTRL, IRQ_STATUS (W1C), JOB_DESC, JOB_SUBMIT, ST_CFG, windows (BIAS/RQ/SRC/WEIGHT)
                // while not busy; reject others
                if (!(a_ctrl | a_irqs | a_jdesc | a_jsub |
                      (sel_cfgwin & !busy_w)))
                    err_q <= 1'b1;
            end else begin
                if      (a_id)    rd_q <= ID_VALUE;
                else if (a_ctrl)  rd_q <= {29'd0, ctrl_irq_en, 1'b0, ctrl_enable};
                else if (a_stat)  rd_q <= status_word;
                else if (a_irqs)  rd_q <= {30'd0, irq_fault_q, irq_done_q};
                else if (a_jdesc) rd_q <= job_desc_q;
                else if (a_jdone) rd_q <= job_done_id_q;
                else if (a_finfo) rd_q <= finfo_w;
                else if (a_cyc)   rd_q <= cycles_q;
                else if (a_ver)   rd_q <= VERSION_VALUE;
                else if (a_caps)  rd_q <= CAPS_VALUE;
                else if (a_clki)  rd_q <= {16'd0, CLK_MHZ};
                else if (a_ccnt)  rd_q <= cyc_cnt;
                else if (a_stcfg) rd_q <= stcfg_word;
                else if (a_stst)  rd_q <= stst_word;
                else if (sel_bias) rd_q <= bias_flat[paddr[5:2]*32 +: 32];
                else if (sel_rqm)  rd_q <= {8'd0, rqm_flat[paddr[5:2]*24 +: 24]};
                else if (sel_rqsh) rd_q <= {26'd0, rqsh_flat[paddr[5:2]*6 +: 6]};
                else if (sel_src) begin
                    // the SRC/WEIGHT read port belongs to the sequencer while a job runs
                    if (busy_w) err_q <= 1'b1;
                    else begin rdw_sel_q <= 2'd1; rdw_idx_q <= {4'd0, paddr[3:2]}; end
                end
                else if (sel_wgt) begin
                    if (busy_w) err_q <= 1'b1;
                    else begin rdw_sel_q <= 2'd2; rdw_idx_q <= wword; end
                end
                else if (sel_res)  rdw_sel_q <= 2'd3;
                else err_q <= 1'b1;
                // JOB_SUBMIT is write-only; reading it is an error
                if (a_jsub) err_q <= 1'b1;
            end
        end
    end

    reg [31:0] win_word;
    always @* begin
        case (rdw_sel_q)
            2'd1:    win_word = a_q[rdw_idx_q[1:0]*32 +: 32];
            2'd2:    win_word = w_q[rdw_idx_q*32 +: 32];
            2'd3:    win_word = res_q;
            default: win_word = rd_q;
        endcase
    end

    assign prdata  = win_word;
    assign pready  = 1'b1;
    assign pslverr = err_q;

    assign irq     = ctrl_irq_en & (irq_done_q | irq_fault_q);
    assign busy_o  = busy_w;
    assign done_o  = irq_done_q;
    assign fault_o = fault_sticky_q;

endmodule
