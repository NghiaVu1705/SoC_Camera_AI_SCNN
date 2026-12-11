// eits_cam_seq - camera power / reset sequencer + OV5640 SCCB configuration (hclk = 50 MHz AHB clock).
//
// Reproduces the proven sequence of the predecessor project (Hardware/FPGA/src/top.v, lines 199-336),
// which ran on this Tang Mega 138K Pro Dock:
//   PW_PWDN   pwdn=1 rst_n=0, 250_001 clocks (counter 0..250_000)
//   PW_RESET  pwdn=0 rst_n=0, 1_000_001 clocks
//   PW_SETTLE pwdn=0 rst_n=1, 1_000_001 clocks
//   PW_RUN    pwdn=0 rst_n=1, start=1: ov5640_cfg walks lut_ov5640_rgb565 (251 table rows, SCCB 16-bit
//             register addresses, clk_div_cnt = 99 -> SCL = 50 MHz / (4*100) = 125 kHz). When the table
//             has been walked with an error flagged (a byte not ACKed or a watchdog abort) the sequence is
//             retried from PW_PWDN after 50_000_000 clocks (1 s).
//   ov5640_cfg is held in reset (rst = 1) in every state except PW_RUN, exactly as in the predecessor.
// Differences from the predecessor (all in the gating only):
//   * the sequencer starts only while xclk_ok (24 MHz XCLK stable) and CTRL.CAM_EN are both 1, and
//     returns to PW_PWDN (pwdn=1, rst_n=0) as soon as either drops or CTRL.RESTART is written;
//   * counters are 26 bit (the predecessor used two 32-bit counters; the states are mutually exclusive
//     so one counter serves PWDN/RESET/SETTLE and the RUN-state retry delay);
//   * SIM_FAST=1 divides all four delays by 1000 and uses SCCB divider 19 instead of 99 (simulation only;
//     hardware builds use SIM_FAST=0, i.e. exactly the predecessor's timing).
//
// power_state encoding (STATUS.POWER_STATE): 0 PWDN, 1 RESET, 2 SETTLE, 3 RUN.
// run is a flip-flop copy of (power_state == 3): it is the "camera in RUN" level used by the CSR block
// and as the (glitch-free) reset of ov5640_cfg.
module eits_cam_seq #(
    parameter integer SIM_FAST = 0
) (
    input  wire        hclk,
    input  wire        hresetn,       // active low, synchronous release in hclk
    input  wire        xclk_ok,       // level, already synchronised to hclk
    input  wire        cam_en,        // CTRL.CAM_EN
    input  wire        restart,       // 1-cycle pulse (CTRL.RESTART)
    output wire [1:0]  power_state,
    output wire        run,
    output wire        cmos_rst_n,
    output wire        cmos_pwdn,
    output wire        cfg_done,      // table walked (with or without error)
    output wire        cfg_error,     // a byte was not ACKed / a watchdog abort happened (sticky until restart)
    inout  wire        cmos_scl,
    inout  wire        cmos_sda
);
    localparam [1:0] PW_PWDN   = 2'd0;
    localparam [1:0] PW_RESET  = 2'd1;
    localparam [1:0] PW_SETTLE = 2'd2;
    localparam [1:0] PW_RUN    = 2'd3;

    localparam [25:0] D_PWDN   = (SIM_FAST != 0) ? 26'd250    : 26'd250_000;
    localparam [25:0] D_RESET  = (SIM_FAST != 0) ? 26'd1_000  : 26'd1_000_000;
    localparam [25:0] D_SETTLE = (SIM_FAST != 0) ? 26'd1_000  : 26'd1_000_000;
    localparam [25:0] D_RETRY  = (SIM_FAST != 0) ? 26'd50_000 : 26'd50_000_000;

    // all state power-up values = "camera held in power-down + reset"
    // SCCB clock divider: SCL = hclk / (4 * (SCCB_DIV + 1)); 99 -> 125 kHz (the proven value). SIM_FAST=1 uses 19
    // (625 kHz) so a simulated configuration (251 table rows) takes 5x fewer cycles; the define
    // EITS_CAM_SIM_SCCB_FULL keeps 99 in a SIM_FAST=1 simulation (sim/run_cam_sim.sh ... cfg99).
`ifdef EITS_CAM_SIM_SCCB_FULL
    localparam [15:0] SCCB_DIV = 16'd99;
`else
    localparam [15:0] SCCB_DIV = (SIM_FAST != 0) ? 16'd19 : 16'd99;
`endif

    reg [25:0] dcnt       = 26'd0;
    reg        start_cfg  = 1'b0;
    reg [1:0]  pstate_q   = PW_PWDN;
    reg        run_q      = 1'b0;
    reg        rst_n_q    = 1'b0;
    reg        pwdn_q     = 1'b1;

    assign power_state = pstate_q;
    assign run         = run_q;
    assign cmos_rst_n  = rst_n_q;
    assign cmos_pwdn   = pwdn_q;

    wire go = xclk_ok & cam_en & ~restart;

    always @(posedge hclk) begin
        if (!hresetn || !go) begin
            pstate_q  <= PW_PWDN;
            dcnt      <= 26'd0;
            pwdn_q    <= 1'b1;
            rst_n_q   <= 1'b0;
            start_cfg <= 1'b0;
            run_q     <= 1'b0;
        end else begin
            case (pstate_q)
                PW_PWDN: begin
                    pwdn_q    <= 1'b1;
                    rst_n_q   <= 1'b0;
                    start_cfg <= 1'b0;
                    if (dcnt == D_PWDN) begin
                        dcnt     <= 26'd0;
                        pstate_q <= PW_RESET;
                    end else begin
                        dcnt <= dcnt + 26'd1;
                    end
                end

                PW_RESET: begin
                    pwdn_q  <= 1'b0;
                    rst_n_q <= 1'b0;
                    if (dcnt == D_RESET) begin
                        dcnt     <= 26'd0;
                        pstate_q <= PW_SETTLE;
                    end else begin
                        dcnt <= dcnt + 26'd1;
                    end
                end

                PW_SETTLE: begin
                    pwdn_q  <= 1'b0;
                    rst_n_q <= 1'b1;
                    if (dcnt == D_SETTLE) begin
                        dcnt     <= 26'd0;
                        pstate_q <= PW_RUN;
                        run_q    <= 1'b1;
                    end else begin
                        dcnt <= dcnt + 26'd1;
                    end
                end

                default: begin   // PW_RUN
                    pwdn_q    <= 1'b0;
                    rst_n_q   <= 1'b1;
                    start_cfg <= 1'b1;
                    if (cfg_done && cfg_error) begin
                        if (dcnt == D_RETRY) begin
                            dcnt     <= 26'd0;
                            pstate_q <= PW_PWDN;
                            run_q    <= 1'b0;
                        end else begin
                            dcnt <= dcnt + 26'd1;
                        end
                    end else begin
                        dcnt <= 26'd0;
                    end
                end
            endcase
        end
    end

    // ------------------------------------------------------------------ SCCB table writer
    wire [9:0]  lut_index;
    wire [31:0] lut_data;

    // OV5640 RGB565 1280 x 720 table of the predecessor (HTotal 1892, VTotal 740, no colour bar, no 4:3 crop)
    lut_ov5640_rgb565 #(
        .HActive        (12'd1280),
        .VActive        (12'd720),
        .HTotal         (13'd1892),
        .VTotal         (13'd740),
        .LUT_AW         (4'd10),
        .USE_colour_bar (0),
        .USE_4vs3_frame (1'b0)
    ) u_lut (
        .lut_index (lut_index),
        .lut_data  (lut_data)
    );

    // exact controller and 50 MHz SCCB divider used by the known-good build
    ov5640_cfg #(
        .LUT_AW    (10),
        .DELAY_IDX (10'd1023),
        .DELAY_CYC (0),
        .WDT_CYC   (125_000)
    ) u_cfg (
        .rst          (~run_q),
        .start        (start_cfg),
        .clk          (hclk),
        .clk_div_cnt  (SCCB_DIV),
        .lut_index    (lut_index),
        .lut_dev_addr (lut_data[31:24]),
        .lut_reg_addr (lut_data[23:8]),
        .lut_reg_data (lut_data[7:0]),
        .error        (cfg_error),
        .done         (cfg_done),
        .i2c_scl      (cmos_scl),
        .i2c_sda      (cmos_sda)
    );
endmodule
