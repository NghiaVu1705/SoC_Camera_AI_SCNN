// eits_soc_top_v1 - EyeInTheSky SoC top level, V1-lite profile: V0 + OV5640 DVP camera capture into BSRAM
// (CAM slot 0xE802_0000, CAM_CSR_V1.md). Generated from eits_soc_top.v by hand-merge; keep the two in step.
// Added: main PLL (24 MHz camera XCLK, from the vendor Gowin_PLL), eits_cam_sub, camera pins.
// (Original V0 header follows.)
// eits_soc_top - EyeInTheSky SoC top level (V0 "bring-up" profile).
//
// Target : Sipeed Tang Mega 138K Pro Dock, GW5AST-LV138FPG676AC1/I0 (device version B).
// Content: RISC-V AE350 hard core (+ UART2, GPIO, flash XIP) -> Extended AHB slave (EXTS) ->
//          eits_exts_ahb_slave -> { engine CSR through eits_apb_cdc into clk_neural, SYS CSR }.
//          eits_engine_top = APB CSR + CSR-fed self-test slice on the frozen compute array.
//          DDR_H* data port is terminated (ERROR) in V0: there is no DDR3 / camera / HDMI yet.
// Clocks : 50 MHz osc -> PLL_AE (800/50/50 for the CPU) and PLL_NEU (100/50/25, ENGINE_MHZ picks one).
//
// Interrupt: EXT_INT[0] (PLIC source 4) = engine IRQ.
module eits_soc_top_v1 #(
    parameter integer ENGINE_MHZ     = 50,            // 100 (product) | 80 | 67 (66.67) | 50 (prototype) | 25 (fallback)
    parameter [31:0]  BUILD_ID       = 32'd20261107,
    parameter         LED_ACTIVE_LOW = 1'b1,           // Pro Dock USR_LED are active low
    parameter integer CAM_SIM_FAST   = 0,               // 1: camera power-sequencer delays / 1000 (simulation only)
    parameter integer CAM_PIN_REG    = 0                // 1: one flop stage on the raw DVP pins (PMOD camera, PCLK on a plain pad)
) (
    input  wire        clk,            // 50 MHz oscillator (P16)
    input  wire        rst_n,          // push button, active low (K16)

    output wire        uart2_txd,      // U16
    input  wire        uart2_rxd,      // V16

    inout  wire        flash_spi_clk,  // XIP flash (MSPI configuration pins)
    inout  wire        flash_spi_csn,
    inout  wire        flash_spi_mosi,
    inout  wire        flash_spi_miso,
    inout  wire        flash_spi_wpn,
    inout  wire        flash_spi_holdn,

    inout  wire [4:0]  mcu_gpio,       // AE350 GPIO[4:0] on the LCD connector of the Dock (K17, J18, H18, G25, J19), not on J23 (the SDRAM connector)
    output wire [4:0]  state_led,      // Dock USR_LED.0..4

    // OV5640 DVP camera (J17 header or PMOD DVP, see constraints/eits_cam_*.cst)
    input  wire        cmos_pclk,
    input  wire        cmos_vsync,
    input  wire        cmos_href,
    input  wire [7:0]  cmos_db,
    output wire        cmos_xclk,      // 24 MHz from the main PLL
    output wire        cmos_rst_n,
    output wire        cmos_pwdn,
    inout  wire        cmos_scl,
    inout  wire        cmos_sda,
    output wire [2:0]  i2c_sel
);
    // ------------------------------------------------------------------ clocks and resets
    wire ae_core_clk, ae_ddr_clk, ae_ahb_clk, ae_por_rstn;
    wire neural_clk, neural_rst_n;
    wire ae_lock, neu_lock;
    wire rtc_clk_32k;
    wire clk50_rst_n;
    wire por_ok;

    eits_clk_rst #(.ENGINE_MHZ(ENGINE_MHZ)) u_clk_rst (
        .clk50(clk), .rst_n_pin(rst_n),
        .ae_core_clk(ae_core_clk), .ae_ddr_clk(ae_ddr_clk), .ae_ahb_clk(ae_ahb_clk),
        .ae_por_rstn(ae_por_rstn),
        .neural_clk(neural_clk), .neural_rst_n(neural_rst_n),
        .ae_lock(ae_lock), .neu_lock(neu_lock),
        .rtc_clk_32k(rtc_clk_32k), .clk50_rst_n(clk50_rst_n), .por_ok(por_ok)
    );

    // main PLL (vendor Gowin_PLL, 50 -> 24 / 40 / 400 MHz): only the 24 MHz camera XCLK is used in V1-lite;
    // the 400 MHz output is reserved for the DDR3 memory clock of V1b.
    wire xclk_24, main_pll_lock;
    Gowin_PLL u_pll_main (
        .clkin(clk), .init_clk(clk), .enclk0(1'b1), .enclk1(1'b1), .enclk2(1'b1),
        .clkout0(xclk_24), .clkout1(), .clkout2(), .lock(main_pll_lock), .reset(~por_ok)
    );
    assign cmos_xclk = xclk_24;

    // ------------------------------------------------------------------ AE350
    wire        ddr_hclk, ddr_hrstn;
    wire [31:0] ddr_haddr;
    wire [1:0]  ddr_htrans;
    wire [2:0]  ddr_hburst, ddr_hsize;
    wire [63:0] ddr_hwdata, ddr_hrdata;
    wire        ddr_hwrite, ddr_hready, ddr_hresp;

    wire        exts_hclk, exts_hrstn;
    wire        exts_hsel, exts_hwrite;
    wire [31:0] exts_haddr, exts_hwdata, exts_hrdata;
    wire [2:0]  exts_hburst, exts_hsize;
    wire [3:0]  exts_hprot;
    wire [1:0]  exts_htrans;
    wire        exts_hready, exts_hresp;

    wire        eng_irq;
    wire [26:0] ae350_gpio_nc;      // GPIO[31:5]: no pad, IOBUFs swept on purpose

    RiscV_AE350_SOC_Top u_ae350 (
        .FLASH_SPI_CSN   (flash_spi_csn),
        .FLASH_SPI_MISO  (flash_spi_miso),
        .FLASH_SPI_MOSI  (flash_spi_mosi),
        .FLASH_SPI_CLK   (flash_spi_clk),
        .FLASH_SPI_HOLDN (flash_spi_holdn),
        .FLASH_SPI_WPN   (flash_spi_wpn),
        .DDR_HRDATA (ddr_hrdata),
        .DDR_HREADY (ddr_hready),
        .DDR_HRESP  (ddr_hresp),
        .DDR_HADDR  (ddr_haddr),
        .DDR_HBURST (ddr_hburst),
        .DDR_HPROT  (),
        .DDR_HSIZE  (ddr_hsize),
        .DDR_HTRANS (ddr_htrans),
        .DDR_HWDATA (ddr_hwdata),
        .DDR_HWRITE (ddr_hwrite),
        .DDR_HCLK   (ddr_hclk),
        .DDR_HRSTN  (ddr_hrstn),
        // JTAG TAP held in reset (no pin allocated, same as the predecessor top)
        .TCK_IN  (1'b0),
        .TMS_IN  (1'b1),
        .TRST_IN (1'b0),
        .TDI_IN  (1'b1),
        .TDO_OUT (),
        .TDO_OE  (),
        .UART2_TXD   (uart2_txd),
        .UART2_RTSN  (),
        .UART2_RXD   (uart2_rxd),
        .UART2_CTSN  (1'b0),
        .UART2_DCDN  (1'b0),
        .UART2_DSRN  (1'b0),
        .UART2_RIN   (1'b1),
        .UART2_DTRN  (),
        .UART2_OUT1N (),
        .UART2_OUT2N (),
        .GPIO ({ae350_gpio_nc, mcu_gpio}),
        .CORE_CLK (ae_core_clk),
        .DDR_CLK  (ae_ddr_clk),
        .AHB_CLK  (ae_ahb_clk),
        .APB_CLK  (ae_ahb_clk),
        .RTC_CLK  (rtc_clk_32k),
        .POR_RSTN (ae_por_rstn),
        .HW_RSTN  (ae_por_rstn),
        .EXT_INT  ({15'd0, eng_irq}),
        .EXTS_HRDATA   (exts_hrdata),
        .EXTS_HREADYIN (exts_hready),
        .EXTS_HRESP    (exts_hresp),
        .EXTS_HADDR    (exts_haddr),
        .EXTS_HBURST   (exts_hburst),
        .EXTS_HPROT    (exts_hprot),
        .EXTS_HSEL     (exts_hsel),
        .EXTS_HSIZE    (exts_hsize),
        .EXTS_HTRANS   (exts_htrans),
        .EXTS_HWDATA   (exts_hwdata),
        .EXTS_HWRITE   (exts_hwrite),
        .EXTS_HCLK     (exts_hclk),
        .EXTS_HRSTN    (exts_hrstn),
        .DMA_REQ (8'h00),
        .DMA_ACK (),
        .I2C_SCL_IN  (1'b1),
        .I2C_SDA_IN  (1'b1),
        .I2C_SCL_OUT (),
        .I2C_SDA_OUT ()
    );

    // V0: no DDR3 behind the customised data port
    eits_ddr_h_term u_ddr_h_term (
        .hclk(ddr_hclk), .hresetn(ddr_hrstn),
        .haddr(ddr_haddr), .htrans(ddr_htrans),
        .hrdata(ddr_hrdata), .hready(ddr_hready), .hresp(ddr_hresp)
    );

    // ------------------------------------------------------------------ AHB-domain reset
    reg [1:0] ahb_rs;
    always @(posedge exts_hclk or negedge exts_hrstn) begin
        if (!exts_hrstn) ahb_rs <= 2'b00;
        else             ahb_rs <= {ahb_rs[0], 1'b1};
    end
    wire ahb_rst_n = ahb_rs[1];

    // neural domain "alive" seen from the AHB clock
    reg [1:0] alive_s;
    always @(posedge exts_hclk) alive_s <= {alive_s[0], neural_rst_n};
    wire eng_alive = alive_s[1];

    // ------------------------------------------------------------------ EXTS slave, CDC, engine, SYS
    wire        eng_req, eng_write, eng_busy, eng_done, eng_err;
    wire [11:0] eng_addr;
    wire [31:0] eng_wdata, eng_rdata;
    wire        sys_wr, sys_err;
    wire [7:0]  sys_addr;
    wire [31:0] sys_wdata, sys_rdata;
    wire [4:0]  sys_led_value;
    wire        sys_led_override;

    wire        cam_wr, cam_rd, cam_ready, cam_err;
    wire [15:0] cam_addr;
    wire [31:0] cam_wdata, cam_rdata;
    wire        cam_cfg_done, cam_pclk_alive;

    eits_exts_ahb_slave #(.HAS_CAM(1'b1)) u_exts (
        .hclk(exts_hclk), .hresetn(ahb_rst_n),
        .hsel(exts_hsel), .haddr(exts_haddr), .htrans(exts_htrans), .hwrite(exts_hwrite),
        .hsize(exts_hsize), .hburst(exts_hburst), .hprot(exts_hprot), .hwdata(exts_hwdata),
        .hrdata(exts_hrdata), .hready(exts_hready), .hresp(exts_hresp),
        .eng_alive(eng_alive), .eng_req(eng_req), .eng_write(eng_write), .eng_addr(eng_addr),
        .eng_wdata(eng_wdata), .eng_busy(eng_busy), .eng_done(eng_done),
        .eng_rdata(eng_rdata), .eng_err(eng_err),
        .sys_wr(sys_wr), .sys_addr(sys_addr), .sys_wdata(sys_wdata),
        .sys_rdata(sys_rdata), .sys_err(sys_err),
        .cam_wr(cam_wr), .cam_rd(cam_rd), .cam_addr(cam_addr), .cam_wdata(cam_wdata),
        .cam_rdata(cam_rdata), .cam_ready(cam_ready), .cam_err(cam_err),
        .vid_wr(), .vid_rd(), .vid_addr(), .vid_wdata(), .vid_rdata(32'd0), .vid_ready(1'b1), .vid_err(1'b0)
    );

    // DVP pin register stage (CAM_PIN_REG = 1, build with the PMOD camera): the PCLK of the PMOD wiring is on a plain pad and reaches the clock
    // tree through generic routing with ~6 ns insertion delay, so the raw pins must meet a flop first (no logic between pad and flop; measured:
    // without it 8 setup violations, WNS -0.614 ns [soc_v1o_pmod_e80], with it 0 / 0 and cmos_pclk Fmax 143.8 MHz [soc_v1p_inreg_e80]: two 80 MHz-engine builds, neither archived in the repo;
    // the archived run soc_v1pmod_e50_20261107T082958Z (50 MHz engine, image eits_soc_v1_camera_pmod_e50) has cmos_pclk Fmax 114.9 MHz). CAM_PIN_REG = 0 (default, J17 with its dedicated clock pad) feeds the pads straight into eits_cam_sub as before: the camera path of the V1 J17 image is wired as before (that image was not rebuilt after this parameter was added).
    wire [7:0] cam_db_i;
    wire       cam_href_i, cam_vsync_i;
    generate
        if (CAM_PIN_REG != 0) begin : g_pinreg
            reg [7:0] db_r;
            reg       href_r, vsync_r;
            always @(posedge cmos_pclk) begin
                db_r    <= cmos_db;
                href_r  <= cmos_href;
                vsync_r <= cmos_vsync;
            end
            assign cam_db_i    = db_r;
            assign cam_href_i  = href_r;
            assign cam_vsync_i = vsync_r;
        end else begin : g_nopinreg
            assign cam_db_i    = cmos_db;
            assign cam_href_i  = cmos_href;
            assign cam_vsync_i = cmos_vsync;
        end
    endgenerate

    eits_cam_sub #(.SIM_FAST(CAM_SIM_FAST), .I2C_SEL(3'b101)) u_cam (
        .hclk(exts_hclk), .hresetn(ahb_rst_n), .xclk_ok(main_pll_lock),
        .cam_wr(cam_wr), .cam_rd(cam_rd), .cam_addr(cam_addr), .cam_wdata(cam_wdata),
        .cam_rdata(cam_rdata), .cam_ready(cam_ready), .cam_err(cam_err),
        .cmos_pclk(cmos_pclk), .cmos_vsync(cam_vsync_i), .cmos_href(cam_href_i), .cmos_db(cam_db_i),
        .cmos_rst_n(cmos_rst_n), .cmos_pwdn(cmos_pwdn), .cmos_scl(cmos_scl), .cmos_sda(cmos_sda),
        .i2c_sel(i2c_sel), .cam_cfg_done(cam_cfg_done), .cam_pclk_alive(cam_pclk_alive)
    );

    wire        psel, penable, pwrite, pready, pslverr;
    wire [11:0] paddr;
    wire [31:0] pwdata, prdata;
    wire        eng_busy_n, eng_done_n, eng_fault_n, eng_irq_n;

    eits_apb_cdc u_cdc (
        .s_clk(exts_hclk), .s_rst_n(ahb_rst_n),
        .s_req(eng_req), .s_write(eng_write), .s_addr(eng_addr), .s_wdata(eng_wdata),
        .s_busy(eng_busy), .s_done(eng_done), .s_rdata(eng_rdata), .s_err(eng_err),
        .d_clk(neural_clk), .d_rst_n(neural_rst_n),
        .psel(psel), .penable(penable), .pwrite(pwrite), .paddr(paddr), .pwdata(pwdata),
        .prdata(prdata), .pready(pready), .pslverr(pslverr)
    );

    eits_engine_top #(.CLK_MHZ(ENGINE_MHZ)) u_eng (
        .clk_neural(neural_clk), .rst_n(neural_rst_n),
        .psel(psel), .penable(penable), .pwrite(pwrite), .paddr(paddr), .pwdata(pwdata),
        .prdata(prdata), .pready(pready), .pslverr(pslverr),
        .irq(eng_irq_n), .busy_o(eng_busy_n), .done_o(eng_done_n), .fault_o(eng_fault_n)
    );

    // engine IRQ is a level in clk_neural; bring it into the AHB domain (PLIC samples on the bus clock)
    reg [1:0] irq_s;
    always @(posedge exts_hclk) irq_s <= {irq_s[0], eng_irq_n};
    assign eng_irq = irq_s[1];

    localparam [15:0] ENGINE_MHZ16 = ENGINE_MHZ;
    wire [3:0] sys_status = {cam_pclk_alive, 1'b0, neu_lock, ae_lock};
    eits_sys_csr #(
        .BUILD_ID(BUILD_ID), .NEURAL_MHZ(ENGINE_MHZ16), .AHB_MHZ(16'd50), .FEATURES(4'b0101)
    ) u_sys (
        .hclk(exts_hclk), .hresetn(ahb_rst_n),
        .sys_wr(sys_wr), .sys_addr(sys_addr), .sys_wdata(sys_wdata),
        .sys_rdata(sys_rdata), .sys_err(sys_err),
        .status_in(sys_status), .led_value(sys_led_value), .led_override(sys_led_override)
    );

    // ------------------------------------------------------------------ LEDs (clk50 domain)
    reg [24:0] hb_cnt = 25'd0;
    always @(posedge clk) hb_cnt <= hb_cnt + 25'd1;       // bit 24 toggles at ~1.5 Hz
    reg [1:0] busy_s, done_s, fault_s;
    always @(posedge clk) begin
        busy_s  <= {busy_s[0],  eng_busy_n};
        done_s  <= {done_s[0],  eng_done_n};
        fault_s <= {fault_s[0], eng_fault_n};
    end
    reg [4:0] led_diag;
    always @(posedge clk) begin
        led_diag[0] <= (ae_lock & neu_lock) ? hb_cnt[24] : 1'b0;   // alive: both PLLs locked
        led_diag[1] <= busy_s[1];
        led_diag[2] <= done_s[1];
        led_diag[3] <= fault_s[1];
        led_diag[4] <= ae_lock;
    end
    // SYS.LED override is written in the AHB domain; it is a quasi-static level, 2-FF synchronised
    reg [5:0] ovr_s1, ovr_s2;
    always @(posedge clk) begin
        ovr_s1 <= {sys_led_override, sys_led_value};
        ovr_s2 <= ovr_s1;
    end
    wire [4:0] led_final = ovr_s2[5] ? ovr_s2[4:0] : led_diag;
    assign state_led = LED_ACTIVE_LOW ? ~led_final : led_final;
endmodule
