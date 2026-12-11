// eits_cam_csr - CAM slot registers (0xE802_0000, 16-bit offsets) and buffer window, hclk (50 MHz) domain.
// Register map: hardware/fpga/soc/CAM_CSR_V1.md.
//
// Bus protocol (the CAM branch of eits_exts_ahb_slave): cam_wr / cam_rd are 1-cycle pulses with cam_addr /
// cam_wdata valid in the pulse cycle P. This block keeps cam_ready LOW in cycle P (also when it was high
// from the previous access: cam_ready is gated with the pulse), low in P+1, and raises it in P+2 with
// cam_rdata / cam_err valid; both are held until the next pulse. Reads of the buffer window use the
// synchronous RAM read port: address in P (combinational from cam_addr), RAM output in P+1, registered
// into cam_rdata at the end of P+1.
//
// Responses with cam_err = 1 (cam_ready = 1 in the same cycle):
//   * read of an offset that is not in the table, or of a window word k >= 7200 (offsets 0x8080..0x8FFC);
//   * any write to an offset other than CTRL (read-only registers, the window, unmapped offsets);
//   * (the AHB slave already rejects sub-word / unaligned accesses; cam_addr[1:0] != 0 is also an error here)
//
// CTRL writes: bit0 CAM_EN (stored), bit1 ARM (self-clearing), bit2 RESTART (self-clearing, 1-cycle pulse).
//   ARM is accepted only when it is written together with CAM_EN = 1 and RESTART = 0, the camera is in the
//   RUN power state, and no capture is busy. An accepted ARM clears CAP_DONE, sets CAP_BUSY and sends a
//   toggle to the PCLK domain. CAP_BUSY is also cleared (capture aborted) whenever the camera leaves the
//   RUN state (RESTART, CAM_EN = 0, xclk lost) - CAP_DONE and the published results are left untouched.
//
// Crossing from the PCLK domain (all inputs named vs_tog / res_* are asynchronous):
//   vs_tog     toggle per VSYNC rise: 2-FF synchronised, edge detected, counted here (FRAME_CNT)
//   res_valid  level: 2-FF synchronised; when its rising edge is seen while CAP_BUSY=1 the multi-bit results
//              (stable by construction, see eits_cam_cap) are copied into hclk registers, CAP_BUSY is
//              cleared and CAP_DONE set. MEAS / CAP_SUM / CAP_COUNT read the hclk copies.
module eits_cam_csr #(
    parameter [31:0] ID_VALUE = 32'h4341_4D31       // "CAM1"
) (
    input  wire        hclk,
    input  wire        hresetn,

    // CAM slot bus
    input  wire        cam_wr,
    input  wire        cam_rd,
    input  wire [15:0] cam_addr,
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire [31:0] cam_wdata,          // only bits [2:0] (CTRL) are used
    /* verilator lint_on UNUSEDSIGNAL */
    output wire [31:0] cam_rdata,
    output wire        cam_ready,
    output wire        cam_err,

    // sequencer
    output wire        cam_en,
    output wire        restart,
    input  wire        run,
    input  wire [1:0]  power_state,
    input  wire        cfg_done,
    input  wire        cfg_error,

    // PCLK measurement (hclk domain)
    input  wire [19:0] pclk_khz,
    input  wire        pclk_alive,

    // PCLK domain (asynchronous)
    input  wire        vs_tog,
    input  wire        res_valid,
    input  wire [15:0] res_maxpix,
    input  wire [15:0] res_lines,
    input  wire [15:0] res_count,
    input  wire [31:0] res_sum,

    // capture control towards the PCLK domain
    output wire        arm_tog,

    // buffer read port (hclk)
    output wire [12:0] buf_addr,
    input  wire [31:0] buf_data
);
    // ------------------------------------------------------------------ address decode (pulse cycle P)
    wire a_id   = (cam_addr == 16'h0000);
    wire a_ctrl = (cam_addr == 16'h0004);
    wire a_stat = (cam_addr == 16'h0008);
    wire a_frm  = (cam_addr == 16'h000C);
    wire a_meas = (cam_addr == 16'h0010);
    wire a_sum  = (cam_addr == 16'h0014);
    wire a_dim  = (cam_addr == 16'h0018);
    wire a_khz  = (cam_addr == 16'h001C);
    wire a_cnt  = (cam_addr == 16'h0020);

    // window: word k at 0x1000 + 4k, k = 0..7199
    wire [13:0] wofs   = cam_addr[15:2] - 14'h0400;
    wire        in_win = (cam_addr[1:0] == 2'b00) && (cam_addr[15:2] >= 14'h0400) && (wofs < 14'd7200);
    assign buf_addr = wofs[12:0];

    wire rd_ok = a_id | a_ctrl | a_stat | a_frm | a_meas | a_sum | a_dim | a_khz | a_cnt | in_win;

    wire pulse   = cam_wr | cam_rd;
    wire wr_ctrl = cam_wr & a_ctrl;

    // ------------------------------------------------------------------ control / capture state
    reg        cam_en_q    = 1'b1;
    reg        restart_q   = 1'b0;
    reg        arm_tog_q   = 1'b0;
    reg        busy_q      = 1'b0;
    reg        done_q      = 1'b0;
    reg        vsync_seen  = 1'b0;
    reg [31:0] frame_cnt   = 32'd0;
    reg [31:0] meas_q      = 32'd0;
    reg [31:0] sum_q       = 32'd0;
    reg [15:0] count_q     = 16'd0;
    reg        t1 = 1'b0, t2 = 1'b0, t3 = 1'b0;     // vs_tog synchroniser + previous value
    reg        v1 = 1'b0, v2 = 1'b0, v3 = 1'b0;     // res_valid synchroniser + previous value

    wire vs_evt     = t2 ^ t3;
    wire valid_rise = v2 & ~v3;
    wire arm_ok     = wr_ctrl & cam_wdata[1] & cam_wdata[0] & ~cam_wdata[2] & run & ~busy_q;

    always @(posedge hclk) begin
        if (!hresetn) begin
            cam_en_q   <= 1'b1;
            restart_q  <= 1'b0;
            arm_tog_q  <= 1'b0;
            busy_q     <= 1'b0;
            done_q     <= 1'b0;
            vsync_seen <= 1'b0;
            frame_cnt  <= 32'd0;
            meas_q     <= 32'd0;
            sum_q      <= 32'd0;
            count_q    <= 16'd0;
            t1 <= 1'b0; t2 <= 1'b0; t3 <= 1'b0;
            v1 <= 1'b0; v2 <= 1'b0; v3 <= 1'b0;
        end else begin
            t1 <= vs_tog;  t2 <= t1; t3 <= t2;
            v1 <= res_valid; v2 <= v1; v3 <= v2;

            restart_q <= wr_ctrl & cam_wdata[2];
            if (wr_ctrl) cam_en_q <= cam_wdata[0];

            if (vs_evt) frame_cnt <= frame_cnt + 32'd1;
            if (!run)         vsync_seen <= 1'b0;
            else if (vs_evt)  vsync_seen <= 1'b1;

            if (!run) begin
                // camera not in RUN: no capture can be armed or running (the PCLK side is held in reset)
                busy_q    <= 1'b0;
                arm_tog_q <= 1'b0;
            end else if (arm_ok) begin
                busy_q    <= 1'b1;
                done_q    <= 1'b0;
                arm_tog_q <= ~arm_tog_q;
            end else if (busy_q && valid_rise) begin
                busy_q  <= 1'b0;
                done_q  <= 1'b1;
                meas_q  <= {res_lines, res_maxpix};
                sum_q   <= res_sum;
                count_q <= res_count;
            end
        end
    end

    assign cam_en  = cam_en_q;
    assign restart = restart_q;
    assign arm_tog = arm_tog_q;

    // ------------------------------------------------------------------ register values (read in P+1)
    wire [31:0] status_w = {14'd0, done_q, busy_q, 6'd0, vsync_seen, pclk_alive,
                            4'd0, power_state, cfg_error, cfg_done};

    reg  [9:0]  sel_q;          // one-hot read source, registered in P
    reg         err_d1;
    reg         s1;
    reg         ready_q;
    reg         err_q;
    reg  [31:0] rdata_q;

    reg  [31:0] rdata_mux;
    always @* begin
        rdata_mux = 32'd0;
        if (sel_q[0]) rdata_mux = rdata_mux | ID_VALUE;
        if (sel_q[1]) rdata_mux = rdata_mux | {29'd0, 1'b0, 1'b0, cam_en_q};
        if (sel_q[2]) rdata_mux = rdata_mux | status_w;
        if (sel_q[3]) rdata_mux = rdata_mux | frame_cnt;
        if (sel_q[4]) rdata_mux = rdata_mux | meas_q;
        if (sel_q[5]) rdata_mux = rdata_mux | sum_q;
        if (sel_q[6]) rdata_mux = rdata_mux | {16'd90, 16'd160};
        if (sel_q[7]) rdata_mux = rdata_mux | {12'd0, pclk_khz};
        if (sel_q[8]) rdata_mux = rdata_mux | {16'd0, count_q};
        if (sel_q[9]) rdata_mux = rdata_mux | buf_data;
    end

    always @(posedge hclk) begin
        if (!hresetn) begin
            sel_q   <= 10'd0;
            err_d1  <= 1'b0;
            s1      <= 1'b0;
            ready_q <= 1'b0;
            err_q   <= 1'b0;
            rdata_q <= 32'd0;
        end else begin
            s1     <= pulse;
            sel_q  <= cam_rd ? {in_win, a_cnt, a_khz, a_dim, a_sum, a_meas, a_frm, a_stat, a_ctrl, a_id} : 10'd0;
            err_d1 <= cam_wr ? ~a_ctrl : ~rd_ok;
            // pulse in P -> s1 in P+1 -> ready_q set at the end of P+1 (visible P+2), held until the next pulse
            // (the pulse cycle itself is masked by the gating below, ready_q is cleared at the end of it)
            if (pulse)   ready_q <= 1'b0;
            else if (s1) ready_q <= 1'b1;
            if (s1) begin
                rdata_q <= rdata_mux;
                err_q   <= err_d1;
            end
        end
    end

    assign cam_ready = ready_q & ~pulse;
    assign cam_err   = err_q & ~pulse;
    assign cam_rdata = rdata_q;
endmodule
