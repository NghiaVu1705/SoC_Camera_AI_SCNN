// eits_cam_sub - EyeInTheSky camera front-end subsystem "V1-lite": OV5640 DVP capture of ONE decimated
// frame into BSRAM, read back by the CPU through the CAM slot registers (0xE802_0000, CAM_CSR_V1.md).
//
//   eits_cam_sub
//     |- eits_cam_sync2  u_xok   2-FF synchroniser of xclk_ok
//     |- eits_cam_seq    u_seq   power / reset sequencer + OV5640 SCCB table writer     (hclk)
//     |     |- lut_ov5640_rgb565, ov5640_cfg (-> i2c_master_top -> byte/bit controllers)  verbatim copies
//     |- eits_cam_csr    u_csr   registers, bus protocol, capture control, buffer read     (hclk)
//     |- eits_cam_pmeas  u_pm    PCLK kHz measurement + alive                              (hclk)
//     |- eits_cam_cap    u_cap   pixel assembly (cmos_8_16bit), capture FSM, 2 x BSRAM     (cmos_pclk)
//           |- eits_cam_ram x 2   8192 x 16 dual-clock RAM (write = cmos_pclk, read = hclk)
//
// Clock domains: hclk (exts_hclk, 50 MHz AHB: control, SCCB, CSR) and cmos_pclk (camera pixel clock, up
// to ~84 MHz: capture). Every crossing is a 2-FF synchronised level / toggle, or a Gray-coded counter,
// or a multi-bit value published behind a valid flag (see eits_cam_cap / eits_cam_csr headers).
// XCLK itself is NOT generated here: the SoC top wires the 24 MHz PLL output to the cmos_xclk pin and
// reports its lock on xclk_ok.
module eits_p10_cam_sub #(
    parameter integer SIM_FAST = 0,                 // 1: power-sequencer delays / 1000 (simulation only)
    parameter [2:0]   I2C_SEL  = 3'b101,            // TWI mux channel of the Pro dock J17 header
    parameter integer SNAP_AW  = 4                  // P10 copy: V1 snapshot RAM address width (13 = V2, product 4, D-14)
) (
    input  wire        hclk,        // exts_hclk: 50 MHz AHB clock. Camera control, SCCB and CSR run in this domain (ov5640_cfg needs 50 MHz)
    /* verilator lint_off SYNCASYNCNET */
    input  wire        hresetn,     // active-low, synchronous release in hclk (also the asynchronous input of the PCLK reset synchronisers)
    /* verilator lint_on SYNCASYNCNET */
    input  wire        xclk_ok,     // camera XCLK (24 MHz PLL output) is stable; level from another domain: 2-FF synchronise inside

    input  wire        cam_wr,
    input  wire        cam_rd,
    input  wire [15:0] cam_addr,
    input  wire [31:0] cam_wdata,
    output wire [31:0] cam_rdata,
    output wire        cam_ready,
    output wire        cam_err,

    input  wire        cmos_pclk,
    input  wire        cmos_vsync,
    input  wire        cmos_href,
    input  wire [7:0]  cmos_db,

    output wire        cmos_rst_n,
    output wire        cmos_pwdn,
    inout  wire        cmos_scl,
    inout  wire        cmos_sda,
    output wire [2:0]  i2c_sel,

    output wire        cam_cfg_done,    // levels in hclk domain, for LEDs / SYS.STATUS
    output wire        cam_pclk_alive
);
    // ------------------------------------------------------------------ xclk_ok -> hclk
    wire xok_s;
    eits_cam_sync2 u_xok (.clk(hclk), .d(xclk_ok), .q(xok_s));

    // ------------------------------------------------------------------ sequencer + SCCB
    wire        cam_en, restart;
    wire [1:0]  power_state;
    wire        run;
    wire        cfg_done, cfg_error;
    wire [19:0] pclk_khz;
    wire        pclk_alive;

    eits_cam_seq #(.SIM_FAST(SIM_FAST)) u_seq (
        .hclk(hclk), .hresetn(hresetn),
        .xclk_ok(xok_s), .cam_en(cam_en), .restart(restart),
        .power_state(power_state), .run(run),
        .cmos_rst_n(cmos_rst_n), .cmos_pwdn(cmos_pwdn),
        .cfg_done(cfg_done), .cfg_error(cfg_error),
        .cmos_scl(cmos_scl), .cmos_sda(cmos_sda)
    );

    assign i2c_sel        = I2C_SEL;
    assign cam_cfg_done   = cfg_done & ~cfg_error;     // configured AND every byte was ACKed
    assign cam_pclk_alive = pclk_alive;

    // ------------------------------------------------------------------ capture engine reset (hclk flop)
    // PCLK-domain capture logic is held in reset (asynchronously, even without PCLK) whenever the camera is
    // not in the RUN power state; see eits_cam_cap.
    reg cap_arst_n = 1'b0;
    always @(posedge hclk) cap_arst_n <= hresetn & run;

    // ------------------------------------------------------------------ PCLK domain
    wire [19:0] pclk_gray;
    wire        vs_tog, res_valid, arm_tog;
    wire [15:0] res_maxpix, res_lines, res_count;
    wire [31:0] res_sum;
    wire [12:0] buf_addr;
    wire [31:0] buf_data;

    eits_p10_cam_cap #(.SNAP_AW(SNAP_AW)) u_cap (
        .cmos_pclk(cmos_pclk), .hresetn(hresetn), .cap_arst_n(cap_arst_n),
        .cmos_vsync(cmos_vsync), .cmos_href(cmos_href), .cmos_db(cmos_db),
        .arm_tog(arm_tog),
        .pclk_gray(pclk_gray), .vs_tog(vs_tog), .res_valid(res_valid),
        .res_maxpix(res_maxpix), .res_lines(res_lines), .res_count(res_count), .res_sum(res_sum),
        .rd_clk(hclk), .rd_addr(buf_addr), .rd_data(buf_data)
    );

    // ------------------------------------------------------------------ PCLK measurement
    eits_cam_pmeas #(.WINDOW(50_000), .ALIVE_MIN_KHZ(20'd100)) u_pm (
        .hclk(hclk), .hresetn(hresetn), .pclk_gray(pclk_gray),
        .khz(pclk_khz), .alive(pclk_alive)
    );

    // ------------------------------------------------------------------ registers
    eits_cam_csr u_csr (
        .hclk(hclk), .hresetn(hresetn),
        .cam_wr(cam_wr), .cam_rd(cam_rd), .cam_addr(cam_addr), .cam_wdata(cam_wdata),
        .cam_rdata(cam_rdata), .cam_ready(cam_ready), .cam_err(cam_err),
        .cam_en(cam_en), .restart(restart), .run(run), .power_state(power_state),
        .cfg_done(cfg_done), .cfg_error(cfg_error),
        .pclk_khz(pclk_khz), .pclk_alive(pclk_alive),
        .vs_tog(vs_tog), .res_valid(res_valid),
        .res_maxpix(res_maxpix), .res_lines(res_lines), .res_count(res_count), .res_sum(res_sum),
        .arm_tog(arm_tog),
        .buf_addr(buf_addr), .buf_data(buf_data)
    );
endmodule
