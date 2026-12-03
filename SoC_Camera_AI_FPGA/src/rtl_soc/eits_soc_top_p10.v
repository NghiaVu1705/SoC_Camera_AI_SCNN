// eits_soc_top_p10 - EyeInTheSky SoC top level, P10 image (WP-TOP, P10 SoC contract S1/S2/S4/S5/S6, CR-P0-04).
//
// Copy-and-modify of eits_soc_top_v2 (D-17): every V2 instance, net and parameter name that tb_soc_top_v2, the SDC and the CST use is kept, the V2
// comments of the unchanged parts are kept verbatim (Vietnamese); the P10 changes carry English comments. Contents: AE350 core (UART2, GPIO, XIP) ->
// EXTS -> eits_exts_ahb_slave { ENGINE (P10 engine island, or the V2A register stub), SYS, CAM, VID } + camera V1-lite (eits_p10_cam_sub) + video
// chain camera -> eits_vid_cam_tap -> eits_camera_vfb_line_bridge -> Gowin VFB -> [P10 DDR hub] -> Gowin DDR3 (native UI) -> vga_timing -> HDMI.
//
// What changes with respect to eits_soc_top_v2 (contract S1.6; the ports are unchanged, D4: no new pin):
//   1. DDR_H (CPU window): eits_ddr_h_term only in generate g_term (HUB_BYPASS = 1, the V2 netlist); with the hub (generate g_hub) the AE350 DDR_H port goes
//      through ddrh_rst_n (2-FF release in ddr_hclk), u_ddrh_guard (haddr[31:30] != 0 -> AHB ERROR) and the CPU bridge inside u_ddr_hub.
//   2. VFB side of the native UI = NEW nets v_* (u_vfb_rgb565 and the ui_* monitor ports of u_vid_csr, S4.2 / D-06); mi_* stay the DDR3 shell nets.
//      u_ddr_hub joins v_* and mi_* (it arbitrates VFB read/write, engine/preprocess/camera clients 2/3 and the CPU client 4); with HUB_BYPASS = 1 they are
//      assigned 1:1 (V2 behaviour, VI-14a).
//   3. dma_rst_n root = vfb_rst_a[1]; hub, xing, camera ring-DMA / FIFO read half take registered replicas (u_rst_rep, S2.3, R-RST-3), never the root.
//   4. EXT_INT[7:0] = the eight engine interrupt levels, one source flop in neural_clk and eits_vid_sync1 per bit on exts_hclk (V2 lines 298..300
//      generalised); EXT_INT[15:8] = 0. vid_err_any_h goes to the island (2-FF inside) for IRQ_STATUS[5].
//   5. camera: u_tap outputs (tap_fs, tap_pv, tap_px) feed u_camera_vfb_line_bridge (unchanged) and u_camring; cam_be_rst_n / cam_fe_rst_n are
//      snn_reset_sync(3) of the dma reset root (and bridge_arst_raw_n for the front end).
//   6. SYS_FEATURES stays {3'b111, HAS_ENGINE != 0}; eits_sys_csr and eits_vid_csr are unchanged.
//   7. u_cam = eits_p10_cam_sub (SNAP_AW on the two V1 snapshot RAMs: 13 = V2 window, 4 = product, D-14).
//
// Parameters (the build flow patches the default values with regular expressions: keep the declaration form):
//   ENGINE_MHZ   neural_clk (PLL_NEU CLKOUT1): 50 (build), 25 (fallback), 100 (STA what-if only); passed to the island (CLK_MHZ of eits_engine_top_full)
//   BUILD_ID     SYS.BUILD
//   HAS_ENGINE   1: g_p10.u_isl (eits_p10_engine_island) + g_hub.u_xing/u_camring; 0: g_stub.u_eng (eits_engine_stub, as V2A)
//   HUB_BYPASS   0: guard + hub; 1: VFB wired 1:1 to the DDR3 shell and DDR_H terminated (V2); HAS_ENGINE != 0 with HUB_BYPASS != 0 is an elaboration error
//   SEQ_MIN      0: DDR3 SHELL sequencer, 1: MIN (VID.CAPS[1] only; the file is chosen by the flow)
//   LED_ACTIVE_LOW, CAM_SIM_FAST (1: camera source sequencer delays / 1000, simulation only), UART_RX_SEL, UART_TX_USB: as V2
//   CAM_W, CAM_H camera ring writer geometry (product 1280 x 720; the SMALL simulations use 64 x 16)
//   SNAP_AW      address width of the camera V1 snapshot RAMs (13 = V2, product 4)
//   HAS_DMA      reserved, must be 0 (the descriptor DMA is not instantiated, D-01)
// Configurations: p10a = HAS_ENGINE 0, HUB_BYPASS 1, SNAP_AW 13 | p10b = HAS_ENGINE 0, HUB_BYPASS 0, SNAP_AW 13 | p10c (product) = HAS_ENGINE 1, HUB_BYPASS 0, SNAP_AW 4.
//
// Clock (miền): clk 50 MHz (oscillator) | exts_hclk 50 MHz (AE350) | ddr_hclk 50 MHz | neural_clk | dma_clk = clk_out của DDR3 IP (100 MHz) |
//   video_clk 74,1667 MHz + serial_clk 370,8333 MHz (PLL TMDS) | cmos_pclk (camera, tới ~84 MHz) | XCLK 24 MHz (PLL chính trong vỏ DDR3, chỉ ra chân).
// Tên instance phẳng mà CST/SDC dùng (KHÔNG đổi): u_clk_rst, u_ae350, u_eits_ddr3_shell (bên trong u_main_pll, u_ddr3_exact), u_tmds_pll. (u_cam không được CST/SDC gọi tên: CST camera dùng tên mạng cmos_pclk_d, cmos_xclk_d và tên cổng; V2_ARCH.md mục 6.)
// Tên mạng mà SDC dùng: exts_hclk, ddr_hclk, rtc_clk_32k; tên cổng clk, cmos_pclk.
// P10 instance names (contract S1.2): g_p10.u_isl, g_stub.u_eng, g_hub.{u_ddrh_guard, u_ddr_hub, u_rst_rep, u_xing, u_camring}, g_term.u_ddr_h_term.
module eits_soc_top_p10 #(
    parameter integer ENGINE_MHZ     = 50,
    parameter [31:0]  BUILD_ID       = 32'd20261111,
    parameter integer HAS_ENGINE     = 1,
    parameter integer HUB_BYPASS     = 0,
    parameter integer SEQ_MIN        = 0,
    parameter         LED_ACTIVE_LOW = 1'b1,
    parameter integer CAM_SIM_FAST   = 0,
    parameter integer UART_RX_SEL    = 3,     // RX của UART2 lõi AE350: 1 = chỉ uart2_rxd (V16), 2 = chỉ uart2_rxd_usb (N16), 3 = AND của hai chân (cả hai phải idle cao)
    parameter integer UART_TX_USB    = 1,     // 1: uart2_txd_usb (P15) lặp lại uart2_txd; 0: P15 giữ mức cao (UART idle), không lái bởi AE350
    parameter integer CAM_W          = 1280,
    parameter integer CAM_H          = 720,
    parameter integer SNAP_AW        = 4,
    parameter integer HAS_DMA        = 0
) (
    input  wire        clk,             // 50 MHz oscillator (P16)
    input  wire        rst_n,           // nút nhấn, tích cực thấp (K16)

    output wire        uart2_txd,       // U16
    input  wire        uart2_rxd,       // V16
    output wire        uart2_txd_usb,   // P15 (UART tee: cùng dữ liệu với U16 khi UART_TX_USB = 1, mặc định; UART_TX_USB = 0: giữ mức cao)
    input  wire        uart2_rxd_usb,   // N16 (RX của lõi = uart2_rxd & uart2_rxd_usb khi UART_RX_SEL = 3, mặc định; xem UART_RX_SEL; cả hai kéo lên)

    inout  wire        flash_spi_clk,   // flash XIP (chân cấu hình MSPI)
    inout  wire        flash_spi_csn,
    inout  wire        flash_spi_mosi,
    inout  wire        flash_spi_miso,
    inout  wire        flash_spi_wpn,
    inout  wire        flash_spi_holdn,

    inout  wire [4:0]  mcu_gpio,        // AE350 GPIO[4:0] trên đầu nối LCD MIPI-DPI J20, chân 7-11 (K17, J18, H18, G25, J19 = MIPI_DPI.D12..D16); J23 là đầu nối SDRAM
    output wire [4:0]  state_led,       // Dock USR_LED.0..4

    // camera OV5640 DVP (PMOD hoặc J17, constraints/eits_cam_*.cst)
    input  wire        cmos_pclk,
    input  wire        cmos_vsync,
    input  wire        cmos_href,
    input  wire [7:0]  cmos_db,
    output wire        cmos_xclk,       // 24 MHz từ PLL chính trong vỏ DDR3
    output wire        cmos_rst_n,
    output wire        cmos_pwdn,
    inout  wire        cmos_scl,
    inout  wire        cmos_sda,
    output wire [2:0]  i2c_sel,

    // HDMI (Dock DVI): phía N phải tồn tại làm cổng và được nối (TLVDS_OBUF), nhưng không có IO_LOC (lấy từ chân thứ hai của IO_LOC phía P)
    output wire [2:0]  tmds_d_p_0,
    output wire [2:0]  tmds_d_n_0,
    output wire        tmds_clk_p_0,
    output wire        tmds_clk_n_0,

    // DDR3: tên cổng theo CST của tiền nhiệm (khác tên cổng của vỏ DDR3: ddr_bank, ddr_cs, ddr_ras, ddr_cas, ddr_we, ddr_ck, ddr_dqs)
    output wire [15:0] ddr_addr,
    output wire [2:0]  ddr_bank,
    output wire        ddr_cs,
    output wire        ddr_ras,
    output wire        ddr_cas,
    output wire        ddr_we,
    output wire        ddr_ck,
    output wire        ddr_ck_n,
    output wire        ddr_cke,
    output wire        ddr_odt,
    output wire        ddr_reset_n,
    output wire [3:0]  ddr_dm,
    inout  wire [31:0] ddr_dq,
    inout  wire [3:0]  ddr_dqs,
    inout  wire [3:0]  ddr_dqs_n
);
    // =================================================================== P10: legality of the parameter set
    // $error stops iverilog, Verilator and Yosys at elaboration; GowinSynthesis only warns (EX2488), so g_cfg_error also instantiates a module that does not
    // exist: every tool stops. Both are dead code for the three legal configurations.
    localparam CFG_BAD = ((HAS_ENGINE != 0) && (HUB_BYPASS != 0)) || (HAS_DMA != 0) ||
                         ((ENGINE_MHZ != 25) && (ENGINE_MHZ != 50) && (ENGINE_MHZ != 100)) ||
                         (SNAP_AW < 1) || (SNAP_AW > 13) || (CAM_W < 1) || (CAM_H < 1);
    generate
        if ((HAS_ENGINE != 0) && (HUB_BYPASS != 0)) begin : g_chk_engine_hub
            $error("eits_soc_top_p10: HAS_ENGINE != 0 requires HUB_BYPASS = 0 (the engine reaches the DDR3 only through the hub, contract S1.2)");
        end
        if (HAS_DMA != 0) begin : g_chk_dma
            $error("eits_soc_top_p10: HAS_DMA must be 0 (the descriptor DMA is not instantiated, D-01)");
        end
        if ((ENGINE_MHZ != 25) && (ENGINE_MHZ != 50) && (ENGINE_MHZ != 100)) begin : g_chk_mhz
            $error("eits_soc_top_p10: ENGINE_MHZ must be 50 (build), 25 (fallback) or 100 (STA what-if), contract S1.4");
        end
        if ((SNAP_AW < 1) || (SNAP_AW > 13)) begin : g_chk_snap
            $error("eits_soc_top_p10: SNAP_AW must be 1..13 (13 = V2 window, product 4)");
        end
        if ((CAM_W < 1) || (CAM_H < 1)) begin : g_chk_cam
            $error("eits_soc_top_p10: CAM_W and CAM_H must be positive");
        end
        if (CFG_BAD) begin : g_cfg_error
            eits_p10_top_illegal_parameter_set u_cfg_error ();    // intentionally undefined (see above)
        end
    endgenerate

    // =================================================================== clock và reset
    wire ae_core_clk, ae_ddr_clk, ae_ahb_clk;
    /* verilator lint_off SYNCASYNCNET */
    wire ae_por_rstn;                      // reset POR/HW của lõi: flop clk50 ở eits_clk_rst, dùng bất đồng bộ trong macro AE350
    /* verilator lint_on SYNCASYNCNET */
    wire neural_clk, neural_rst_n;
    wire ae_lock, neu_lock;
    wire rtc_clk_32k;
    wire por_ok;

    /* verilator lint_off PINCONNECTEMPTY */
    eits_p10_clk_rst #(.ENGINE_MHZ(ENGINE_MHZ)) u_clk_rst (
        .clk50(clk), .rst_n_pin(rst_n),
        .ae_core_clk(ae_core_clk), .ae_ddr_clk(ae_ddr_clk), .ae_ahb_clk(ae_ahb_clk),
        .ae_por_rstn(ae_por_rstn),
        .neural_clk(neural_clk), .neural_rst_n(neural_rst_n),
        .ae_lock(ae_lock), .neu_lock(neu_lock),
        .rtc_clk_32k(rtc_clk_32k), .clk50_rst_n(), .por_ok(por_ok)
    );
    /* verilator lint_on PINCONNECTEMPTY */

    // =================================================================== AE350
    wire        ddr_hclk, ddr_hrstn;
    wire [31:0] ddr_haddr;
    wire [1:0]  ddr_htrans;
    wire [63:0] ddr_hrdata;
    wire        ddr_hready, ddr_hresp;
    /* verilator lint_off UNUSEDSIGNAL */
    wire [2:0]  ddr_hburst, ddr_hsize;     // P10: used by the CPU bridge of the hub (g_hub); with HUB_BYPASS = 1 they are ignored (eits_ddr_h_term trả ERROR)
    wire [63:0] ddr_hwdata;
    wire        ddr_hwrite;
    /* verilator lint_on UNUSEDSIGNAL */

    wire        exts_hclk, exts_hrstn;
    wire        exts_hsel, exts_hwrite;
    wire [31:0] exts_haddr, exts_hwdata, exts_hrdata;
    wire [2:0]  exts_hburst, exts_hsize;
    wire [3:0]  exts_hprot;
    wire [1:0]  exts_htrans;
    wire        exts_hready, exts_hresp;

    wire [7:0]  ext_int;                   // P10: EXT_INT[7:0] levels in exts_hclk (8 x eits_vid_sync1 below); EXT_INT[15:8] = 0
    wire        uart2_tx_w;                // TX của lõi, đi ra cả U16 và P15
    wire        uart2_rx_w = (UART_RX_SEL == 1) ? uart2_rxd :
                             (UART_RX_SEL == 2) ? uart2_rxd_usb : (uart2_rxd & uart2_rxd_usb);   // RX của lõi (xem UART_RX_SEL)
    wire [26:0] ae350_gpio_nc;             // GPIO[31:5]: không có chân, IOBUF bị quét chủ ý

    /* verilator lint_off PINCONNECTEMPTY */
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
        // JTAG TAP giữ ở reset (không có chân, như top của tiền nhiệm)
        .TCK_IN  (1'b0),
        .TMS_IN  (1'b1),
        .TRST_IN (1'b0),
        .TDI_IN  (1'b1),
        .TDO_OUT (),
        .TDO_OE  (),
        .UART2_TXD   (uart2_tx_w),
        .UART2_RTSN  (),
        .UART2_RXD   (uart2_rx_w),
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
        .EXT_INT  ({8'd0, ext_int}),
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
    /* verilator lint_on PINCONNECTEMPTY */

    // UART tee: TX trên cả U16 và P15 (cặp nào tới máy tính chưa biết; CST UART_TEE), RX của lõi mặc định là AND của V16 và N16 (cả hai idle cao;
    // một chân bị kéo thấp bởi BL616 hoặc đầu nối SDRAM làm RX kẹt ở mức thấp: chọn UART_RX_SEL = 1 hoặc 2 để dùng một chân)
    assign uart2_txd     = uart2_tx_w;
    assign uart2_txd_usb = (UART_TX_USB != 0) ? uart2_tx_w : 1'b1;

    // =================================================================== reset miền AHB
    /* verilator lint_off SYNCASYNCNET */
    reg [1:0] ahb_rs;
    always @(posedge exts_hclk or negedge exts_hrstn) begin
        if (!exts_hrstn) ahb_rs <= 2'b00;
        else             ahb_rs <= {ahb_rs[0], 1'b1};
    end
    /* verilator lint_on SYNCASYNCNET */
    wire ahb_rst_n = ahb_rs[1];

    // miền neural "còn sống" nhìn từ clock AHB
    (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg [1:0] alive_s;
    always @(posedge exts_hclk) alive_s <= {alive_s[0], neural_rst_n};
    wire eng_alive = alive_s[1];

    // =================================================================== EXTS slave, CDC, SYS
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

    wire        vid_wr, vid_rd, vid_ready, vid_err;
    wire [15:0] vid_addr;
    wire [31:0] vid_wdata, vid_rdata;

    eits_exts_ahb_slave #(.HAS_CAM(1'b1), .HAS_VID(1'b1)) u_exts (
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
        .vid_wr(vid_wr), .vid_rd(vid_rd), .vid_addr(vid_addr), .vid_wdata(vid_wdata),
        .vid_rdata(vid_rdata), .vid_ready(vid_ready), .vid_err(vid_err)
    );

    wire        psel, penable, pwrite, pready, pslverr;
    wire [11:0] paddr;
    wire [31:0] pwdata, prdata;

    eits_apb_cdc u_cdc (
        .s_clk(exts_hclk), .s_rst_n(ahb_rst_n),
        .s_req(eng_req), .s_write(eng_write), .s_addr(eng_addr), .s_wdata(eng_wdata),
        .s_busy(eng_busy), .s_done(eng_done), .s_rdata(eng_rdata), .s_err(eng_err),
        .d_clk(neural_clk), .d_rst_n(neural_rst_n),
        .psel(psel), .penable(penable), .pwrite(pwrite), .paddr(paddr), .pwdata(pwdata),
        .prdata(prdata), .pready(pready), .pslverr(pslverr)
    );

    // =================================================================== PLL TMDS + bộ lọc khoá 2 ms, reset của chuỗi video
    wire serial_clk, video_clk, tmds_lock_raw, tmds_lock_q;
    EITS_TMDS_PLL1 u_tmds_pll (
        .clkin(clk), .init_clk(clk), .reset(~por_ok),
        .clkout0(serial_clk), .clkout1(video_clk), .lock(tmds_lock_raw)
    );
    eits_lock_qual u_tmds_lockq (.clk(clk), .raw_lock(tmds_lock_raw), .lock_q(tmds_lock_q));

    // yêu cầu chạy bất đồng bộ của DVI TX và của bộ định thời video (cùng điều kiện: por_ok & khoá TMDS đạt chuẩn)
    wire dvi_rst_n = por_ok & tmds_lock_q;
    wire video_timing_resetn;
    snn_reset_sync #(.STAGES(3)) u_video_timing_reset_sync (
        .clk(video_clk), .arst_n(dvi_rst_n), .srst_n(video_timing_resetn));

    // =================================================================== vỏ DDR3 (PLL chính + bộ tuần tự + lõi DDR3); VFB nối với vỏ qua P10 DDR hub (hoặc 1:1 khi HUB_BYPASS = 1)
    wire         dma_clk;                      // clk_out của lõi DDR3 = dma_clk của VFB (100 MHz)
    wire         ddr_resetn, fresh_calib;
    /* verilator lint_off SYNCASYNCNET */
    wire         raw_pll_lock, qualified_pll_lock;      // raw_pll_lock: reset of the DDR3 core and data of the VID block, on purpose (as V2)
    /* verilator lint_on SYNCASYNCNET */
    wire [3:0]   shell_state;
    wire [3:0]   shell_diag_cause;
    wire [7:0]   shell_diag_detail;
    wire         gen_pll_stop, gen_ddr_rst, gen_calib_complete, gen_core_resetn;
    wire         xclk_24;

    // DDR side of the native UI (shell nets, hub = master)
    wire         mi_cmd_ready, mi_cmd_en, mi_wr_data_rdy, mi_wr_data_en, mi_wr_data_end;
    wire [2:0]   mi_cmd;
    wire [28:0]  mi_addr;
    wire [255:0] mi_wr_data, mi_rd_data;
    wire [31:0]  mi_wr_data_mask;
    wire         mi_rd_data_valid, mi_rd_data_end;
    wire         mi_burst;
    // P10: VFB side of the native UI (VFB + VID monitor, S4.1/S4.2), distinct from mi_*
    wire         v_cmd_ready, v_cmd_en, v_wr_data_rdy, v_wr_data_en, v_wr_data_end, v_rd_data_valid, v_rd_data_end;
    wire [2:0]   v_cmd;
    wire [28:0]  v_addr;
    wire [255:0] v_wr_data, v_rd_data;
    wire [31:0]  v_wr_data_mask;

    /* verilator lint_off PINCONNECTEMPTY */
    eits_ddr3_exact_shell u_eits_ddr3_shell (
        .ref_clk_50m(clk), .system_resetn(por_ok),
        .restart_req_valid_ref(1'b0), .restart_req_ready_ref(),
        .diag_w1c_ref(1'b0), .diag_w1c_ddr(1'b0),
        .adapter_fault(1'b0), .adapter_fault_code(8'h00),
        .fabric_watchdog_fault(1'b0), .fabric_watchdog_code(8'h00),
        .camera_clk_24m(xclk_24), .snn_clk_40m(), .memory_clk(), .ddr_clk(dma_clk),
        .pll_reset(), .pll_enclk2(), .generated_core_resetn(gen_core_resetn),
        .ddr_resetn(ddr_resetn), .fresh_calib_valid_ddr(fresh_calib),
        .ddr_fabric_epoch_resetn_src(), .main_pll_epoch_resetn_src(), .cnn_common_resetn_src(), .cnn_resetn(),
        .shell_ready(), .shell_state(shell_state),
        .raw_pll_lock(raw_pll_lock), .qualified_pll_lock(qualified_pll_lock),
        .generated_pll_stop(gen_pll_stop), .generated_ddr_rst(gen_ddr_rst),
        .generated_calib_complete(gen_calib_complete), .vendor_fault_armed(),
        .adapter_diag_sticky_ddr(), .adapter_diag_code_ddr(), .shell_diag_sticky_ref(),
        .shell_diag_cause_ref(shell_diag_cause), .shell_diag_detail_ref(shell_diag_detail),
        .mi_cmd_ready(mi_cmd_ready), .mi_cmd(mi_cmd), .mi_cmd_en(mi_cmd_en), .mi_addr(mi_addr),
        .mi_wr_data_rdy(mi_wr_data_rdy), .mi_wr_data(mi_wr_data), .mi_wr_data_en(mi_wr_data_en),
        .mi_wr_data_end(mi_wr_data_end), .mi_wr_data_mask(mi_wr_data_mask),
        .mi_rd_data(mi_rd_data), .mi_rd_data_valid(mi_rd_data_valid), .mi_rd_data_end(mi_rd_data_end),
        .mi_burst(mi_burst), .mi_sr_req(1'b0), .mi_sr_ack(), .mi_ref_req(1'b0), .mi_ref_ack(),
        .ddr_addr(ddr_addr), .ddr_ba(ddr_bank), .ddr_cs_n(ddr_cs), .ddr_ras_n(ddr_ras), .ddr_cas_n(ddr_cas),
        .ddr_we_n(ddr_we), .ddr_ck_p(ddr_ck), .ddr_ck_n(ddr_ck_n), .ddr_cke(ddr_cke), .ddr_odt(ddr_odt),
        .ddr_reset_n(ddr_reset_n), .ddr_dm(ddr_dm), .ddr_dq(ddr_dq), .ddr_dqs_p(ddr_dqs), .ddr_dqs_n(ddr_dqs_n)
    );
    /* verilator lint_on PINCONNECTEMPTY */
    assign cmos_xclk = xclk_24;

    // shell RUN (clk): tín hiệu đã đăng ký, dùng cho reset của cầu camera, cho LED và cho khối VID
    /* verilator lint_off PROCASSINIT */
    reg shell_run_q = 1'b0;
    /* verilator lint_on PROCASSINIT */
    always @(posedge clk) shell_run_q <= por_ok && (shell_state == 4'h7);

    // VFB reset = reset vải đã qua nhịp DDR3 và epoch hiệu chuẩn mới. ddr_resetn là đầu ra flip-flop của bộ tuần tự (SHELL: ddr_release_pipe_reg[2]; MIN: rel_pipe[2];
    // xoá bất đồng bộ); fresh_calib là đầu ra TỔ HỢP ở SHELL (flip-flop AND !core_epoch_kill_async) và là flip-flop rel_pipe[2] ở MIN. Mạng AND vfb_rst_raw_n = ddr_resetn & fresh_calib
    // mới là mạng tổ hợp (SHELL: chuỗi 4 LUT bắt đầu ở ddr_restart_pending_storage_reg, fanout 263 ở mạng AND này trước khi đăng ký; nay mạng thô chỉ có fanout 2) và VFB của hãng dùng rst_n trong logic tổ hợp của nó
    // (next-state, CE): mạng thô nằm ở ĐẦU của các đường tệ nhất của clk_x1 (đo 08/11: -0,07 ... -0,02 ns trong V2B, các đường ddr_restart_pending -> vfb_rst_n -> VFB ->
    // bộ giám sát / wr_buf_din).
    // Đăng ký nó thành ba flip-flop: vfb_rst_a[1:0] hạ bất đồng bộ NGAY từ mạng thô và nhả đồng bộ sau hai nhịp dma_clk (fanout 2, nên công cụ đặt chúng sát chuỗi
    // LUT của bộ tuần tự: đường recovery từ mạng thô chỉ tới đây); vfb_rst_q (fanout 406 trong các lần chạy cuối, đặt gần VFB) hạ bất đồng bộ từ vfb_rst_a[1] (một flip-flop, đường cục bộ)
    // và lên ở nhịp kế tiếp. Bản hai flip-flop (cả hai nối clear với mạng thô) đưa chuỗi 4 LUT thành đường recovery 10,6 ns tới flip-flop fanout 406 ở V2B 50 MHz
    // (-0,92 ns), nên flip-flop fanout lớn KHÔNG được nối clear với mạng thô. Hạ reset vẫn bất đồng bộ (không cần dma_clk chạy); nhả trễ ba nhịp (30 ns), init_calib_complete
    // = fresh_calib vẫn lên trước; bộ giám sát native UI còn chờ thêm 16 nhịp (hold-off trong eits_vid_dctl).
    wire vfb_rst_raw_n = ddr_resetn & fresh_calib;
    /* verilator lint_off PROCASSINIT */
    /* verilator lint_off SYNCASYNCNET */
    reg [1:0] vfb_rst_a = 2'b00;        // vfb_rst_a[1] / vfb_rst_q: asynchronous reset of the next stage and data of the stage itself, on purpose (as V2)
    (* syn_preserve = 1, syn_keep = 1 *) reg vfb_rst_q     = 1'b0;
    (* syn_preserve = 1, syn_keep = 1 *) reg vfb_rst_vfb_q = 1'b0;
    /* verilator lint_on SYNCASYNCNET */
    /* verilator lint_on PROCASSINIT */
    always @(posedge dma_clk or negedge vfb_rst_raw_n) begin
        if (!vfb_rst_raw_n) vfb_rst_a <= 2'b00;
        else                vfb_rst_a <= {vfb_rst_a[0], 1'b1};
    end
    always @(posedge dma_clk or negedge vfb_rst_a[1]) begin
        if (!vfb_rst_a[1]) begin
            vfb_rst_q     <= 1'b0;
            vfb_rst_vfb_q <= 1'b0;
        end else begin
            vfb_rst_q     <= 1'b1;
            vfb_rst_vfb_q <= 1'b1;
        end
    end
    wire vfb_rst_n = vfb_rst_q;

    // P10 (S2.3): dma_rst_n root = vfb_rst_a[1]. Its only loads are asynchronous-clear flops: the replicas of g_hub.u_rst_rep, vfb_rst_q (above), the reset
    // synchronisers of the camera resets (cmos_pclk, below), the one inside g_hub.u_xing (neural_clk) and the cal_ok flop of g_hub; no data pin (R-RST-3).
    // Unused with HUB_BYPASS = 1.
    /* verilator lint_off UNUSEDSIGNAL */
    wire dma_rst_n = vfb_rst_a[1];
    /* verilator lint_on UNUSEDSIGNAL */

    // =================================================================== camera: thanh ghi chân, eits_p10_cam_sub, tap + cầu sang VFB
    // Thanh ghi chân DVP ngay sau pad (BRIEF 3.11): KHÔNG reset, KHÔNG enable, KHÔNG logic giữa pad và flip-flop; chỉ các bản đã đăng ký này
    // đi tới eits_p10_cam_sub và eits_vid_cam_tap (cả hai thấy thêm +1 PCLK, quan hệ tương đối giữ nguyên). Chân thô không đi đâu khác.
    (* syn_useioff = 1 *) reg [7:0] cmos_db_r;
    (* syn_useioff = 1 *) reg       cmos_href_r;
    (* syn_useioff = 1 *) reg       cmos_vsync_r;
    always @(posedge cmos_pclk) begin
        cmos_db_r    <= cmos_db;
        cmos_href_r  <= cmos_href;
        cmos_vsync_r <= cmos_vsync;
    end

    eits_p10_cam_sub #(.SIM_FAST(CAM_SIM_FAST), .I2C_SEL(3'b101), .SNAP_AW(SNAP_AW)) u_cam (
        .hclk(exts_hclk), .hresetn(ahb_rst_n), .xclk_ok(qualified_pll_lock),
        .cam_wr(cam_wr), .cam_rd(cam_rd), .cam_addr(cam_addr), .cam_wdata(cam_wdata),
        .cam_rdata(cam_rdata), .cam_ready(cam_ready), .cam_err(cam_err),
        .cmos_pclk(cmos_pclk), .cmos_vsync(cmos_vsync_r), .cmos_href(cmos_href_r), .cmos_db(cmos_db_r),
        .cmos_rst_n(cmos_rst_n), .cmos_pwdn(cmos_pwdn), .cmos_scl(cmos_scl), .cmos_sda(cmos_sda),
        .i2c_sel(i2c_sel), .cam_cfg_done(cam_cfg_done), .cam_pclk_alive(cam_pclk_alive)
    );

    // camera đã cấu hình (mức miền AHB, đăng ký trước khi qua 2-FF) sang miền clk cho reset của cầu và cho LED
    /* verilator lint_off PROCASSINIT */
    reg cam_cfg_q   = 1'b0;
    reg cam_alive_q = 1'b0;
    /* verilator lint_on PROCASSINIT */
    always @(posedge exts_hclk) begin
        cam_cfg_q   <= cam_cfg_done;
        cam_alive_q <= cam_pclk_alive;
    end
    wire cam_cfg_c, cam_alive_c;
    eits_vid_sync1 u_s_camcfg_c   (.clk(clk), .d(cam_cfg_q),   .q(cam_cfg_c));
    eits_vid_sync1 u_s_camalive_c (.clk(clk), .d(cam_alive_q), .q(cam_alive_c));

    // reset của tap và cầu: bất đồng bộ hạ, mỗi miền tự nhả đồng bộ; cam_cfg_done nghĩa là bảng SCCB đã đi hết và mọi byte được ACK.
    // Nhả chỉ ở khoảng HREF thấp (REV D1): nếu cầu thoát reset giữa một dòng camera thì dòng đầu là dòng cụt và cầu đặt cam_line_bad
    // (STICKY[2], LED4) ở hầu hết các lần khởi động khi cảm biến đã chạy trước RUN. bridge_arst_raw_n hạ là hạ ngay (không đợi clock); khi nó
    // lên, hai flip-flop đồng bộ vào miền cmos_pclk rồi br_rel_q chỉ lên ở nhịp đầu tiên thấy cmos_href_r = 0. HREF kẹt ở mức cao thì cầu
    // không bao giờ nhả (camera hỏng; cam_pclk_alive vẫn báo PCLK, STICKY không có cờ riêng cho trường hợp này).
    wire bridge_arst_raw_n = por_ok & tmds_lock_q & shell_run_q & cam_cfg_c;
    /* verilator lint_off PROCASSINIT */
    reg [1:0] br_rel_sync = 2'b00;
    reg       br_rel_q    = 1'b0;
    /* verilator lint_on PROCASSINIT */
    always @(posedge cmos_pclk or negedge bridge_arst_raw_n) begin
        if (!bridge_arst_raw_n) begin
            br_rel_sync <= 2'b00;
            br_rel_q    <= 1'b0;
        end else begin
            br_rel_sync <= {br_rel_sync[0], 1'b1};
            if (br_rel_sync[1] && !cmos_href_r) br_rel_q <= 1'b1;
        end
    end
    wire bridge_arst_n = bridge_arst_raw_n & br_rel_q;

    // tap_fs/tap_pv/tap_px (S6.1) also feed g_hub.u_camring (the raw-frame ring writer); unused without it
    /* verilator lint_off UNUSEDSIGNAL */
    wire        tap_fs, tap_href, tap_pv;
    wire [15:0] tap_px;
    /* verilator lint_on UNUSEDSIGNAL */
    wire        br_vs, br_de;
    wire [15:0] br_rgb;
    wire        br_line_bad, br_overflow;

    eits_vid_cam_tap u_tap (
        .cmos_pclk(cmos_pclk), .arst_n(bridge_arst_n), .cmos_db(cmos_db_r), .cmos_href(cmos_href_r),
        .cmos_vsync(cmos_vsync_r), .cam_frame_start(tap_fs), .cam_href(tap_href),
        .cam_pixel_valid(tap_pv), .cam_rgb565(tap_px)
    );
    eits_camera_vfb_line_bridge #(.LINE_PIXELS(1280), .VS_PULSE_CYCLES(4)) u_camera_vfb_line_bridge (
        .arst_n(bridge_arst_n), .cam_clk(cmos_pclk), .cam_frame_start(tap_fs), .cam_href(tap_href),
        .cam_pixel_valid(tap_pv), .cam_rgb565(tap_px),
        .vfb_clk(video_clk), .vfb_vs(br_vs), .vfb_de(br_de), .vfb_rgb565(br_rgb),
        .cam_line_bad_pulse(br_line_bad), .cam_overflow_pulse(br_overflow)
    );

    // =================================================================== định thời 720p60, nguồn PRBS và thanh màu
    wire syn_vs, syn_hs, out_de;
    /* verilator lint_off PINCONNECTEMPTY */
    vga_timing #(.H_ACTIVE(16'd1280), .H_FP(16'd110), .H_SYNC(16'd40), .H_BP(16'd220),
                 .V_ACTIVE(16'd720),  .V_FP(16'd5),   .V_SYNC(16'd5),  .V_BP(16'd20),
                 .HS_POL(1'b1), .VS_POL(1'b1)) vga_timing_m0 (
        .clk(video_clk), .rst(~video_timing_resetn),
        .active_x(), .active_y(), .hs(syn_hs), .vs(syn_vs), .de(out_de)
    );
    /* verilator lint_on PINCONNECTEMPTY */

    wire [15:0] prbs_rgb, bars_rgb;
    eits_vid_pat u_vid_pat (
        .clk(video_clk), .rst_n(video_timing_resetn), .vs(syn_vs), .de(out_de),
        .prbs_rgb565(prbs_rgb), .bars_rgb565(bars_rgb)
    );

    // bộ chọn nguồn (sel_bars / sel_cam là flip-flop của eits_vid_vctl, lấy mẫu một lần mỗi khung ở cạnh lên vs)
    wire sel_bars, sel_cam;

    // (1) đầu vào VFB: cầu camera khi nguồn đang dùng là CAMERA, ngược lại PRBS (cùng vs/de của bộ định thời, độ trễ 0).
    // sel_cam (chính sách, lấy mẫu ở cạnh lên vs của bộ định thời) chỉ được áp vào bộ chọn khi CẢ HAI vs ứng viên đang thấp (REV-CDC #3):
    // đổi ngay ở cạnh lên vs làm VFB thấy một xung vs 1 nhịp (xung cụt) rồi không có dòng nào khi chuyển PRBS -> CAMERA. Với điều kiện này mọi
    // xung vs tới VFB là một xung đầy đủ của một trong hai nguồn (xung nguồn kia ở mức thấp, hoặc bị bỏ nguyên xung nếu rơi đúng nhịp đổi).
    // Độ trễ áp dụng: từ cạnh lên vs của bộ định thời tới hết xung vs của nó (5 dòng = 8.250 nhịp pixel), cộng tối đa 4 nhịp nếu vs của cầu
    // đang cao; vẫn trước dòng hoạt động đầu tiên của khung (V_BP = 20 dòng sau xung vs).
    /* verilator lint_off PROCASSINIT */
    reg sel_cam_m = 1'b0;
    /* verilator lint_on PROCASSINIT */
    always @(posedge video_clk or negedge video_timing_resetn) begin
        if (!video_timing_resetn)     sel_cam_m <= 1'b0;
        else if (!syn_vs && !br_vs)   sel_cam_m <= sel_cam;
    end
    wire        fb_vin_vs   = sel_cam_m ? br_vs  : syn_vs;
    wire        fb_vin_de   = sel_cam_m ? br_de  : out_de;
    wire [15:0] fb_vin_data = sel_cam_m ? br_rgb : prbs_rgb;

    // =================================================================== Gowin VFB (native UI phía VFB = v_*; hub hoặc nối 1:1 tới mi_*)
    wire        vin_full, vout_empty, vfb_den;
    wire [15:0] vfb_data;
    eits_vfb_rgb565_wrapper u_vfb_rgb565 (
        .rst_n(vfb_rst_vfb_q), .dma_clk(dma_clk),
        .vin_clk(video_clk), .vin_vs(fb_vin_vs), .vin_de(fb_vin_de), .vin_rgb565(fb_vin_data),
        .vin_fifo_full(vin_full),
        .vout_clk(video_clk), .vout_vs(syn_vs), .vout_de(out_de), .vout_den(vfb_den),
        .vout_rgb565(vfb_data), .vout_fifo_empty(vout_empty),
        .cmd_ready(v_cmd_ready), .cmd(v_cmd), .cmd_en(v_cmd_en), .addr(v_addr),
        .wr_data_rdy(v_wr_data_rdy), .wr_data_en(v_wr_data_en), .wr_data_end(v_wr_data_end),
        .wr_data(v_wr_data), .wr_data_mask(v_wr_data_mask),
        .rd_data_valid(v_rd_data_valid), .rd_data_end(v_rd_data_end), .rd_data(v_rd_data),
        .init_calib_complete(fresh_calib)
    );

    // =================================================================== P10: interconnect of the engine variant (declared here, driven and used inside the generate blocks below)
    // Only g_p10 (HAS_ENGINE != 0) and g_hub with the engine use these nets: with HAS_ENGINE = 0 they have neither driver nor load.
    wire        shell_run_h, vid_err_any_h, dvi_rel_v;
    wire [7:0]  plic_irq;                            // neural_clk levels: island plic_irq_o, or {7'd0, stub irq} (S1.5)
    /* verilator lint_off UNUSEDSIGNAL */
    // engine DDR master and preprocess masters (neural_clk): island <-> g_hub.u_xing (S1.7 / S3.3)
    wire         e_rd_req_valid, e_rd_req_ready;
    wire [31:0]  e_rd_req_addr;
    wire [15:0]  e_rd_req_beats;
    wire         e_rd_data_valid, e_rd_data_ready, e_rd_data_last, e_rd_data_error;
    wire [255:0] e_rd_data;
    wire         e_wr_valid, e_wr_ready, e_wr_last, e_wr_rsp_done, e_wr_rsp_error;
    wire [31:0]  e_wr_addr, e_wr_mask;
    wire [255:0] e_wr_data;
    wire         p_src_req_valid, p_src_req_ready, p_src_rdata_valid, p_src_rdata_last, p_src_rsp_done;
    wire [31:0]  p_src_req_addr;
    wire [7:0]   p_src_req_beats;
    wire [255:0] p_src_rdata;
    wire         p_dst_req_valid, p_dst_req_ready, p_dst_wdata_valid, p_dst_wdata_ready, p_dst_rsp_done;
    wire [31:0]  p_dst_req_addr, p_dst_wmask;
    wire [7:0]   p_dst_req_beats;
    wire [255:0] p_dst_wdata;
    // glue status towards the island (all in neural_clk): xing status, hub flags and cal_ok through eits_vid_sync1, guard counter through eits_vid_snap
    wire         x_link_ok, x_flush_rd, x_flush_wr, x_oob, x_drain, x_errinc;
    wire [6:0]   x_rd_out, x_wr_out;
    wire [4:0]   hub_busy_n, hub_err_n;
    wire         cal_ok_n;
    wire [7:0]   win_err_cnt_n;
    wire         ddrx_rc_en, ddrx_rd_ahead;          // DDRX_CTRL[2] / [0] (neural_clk, quasi-static) -> u_ddr_hub rc_en / rd_ahead
    // camera ring bundle: island (CAMR registers) <-> g_hub.u_camring (S1.7, S2.6 #10..#13)
    wire [31:5]  cr_ring_base;
    wire         cr_enable;
    wire [7:0]   cr_reset_epoch;
    wire [23:0]  cr_ack_total;
    wire [31:0]  cr_frame_seq, cr_bad_seq, cr_done_seq;
    wire [22:0]  cr_wr_off, cr_rd_off;
    wire [23:0]  cr_free, cr_ack_applied;
    wire [9:0]   cr_flags;
    wire         cr_evt_ovf, cr_evt_short, cr_evt_pixloss, cr_evt_ackdrop, cr_evt_restart, cr_rdma_err_evt, cr_rdma_busy;
    /* verilator lint_on UNUSEDSIGNAL */

    // =================================================================== P10 DDR path: DDR_H guard + hub (+ engine crossing and camera ring) between the VFB and the DDR3 shell
    // HUB_BYPASS = 0, HAS_ENGINE != 0 : g_hub = guard, hub, rst_rep, xing, camring, status crossings          (p10c, product)
    // HUB_BYPASS = 0, HAS_ENGINE == 0 : g_hub = guard, hub, rst_rep, clients 2/3 idle (S1.5)                  (p10b)
    // HUB_BYPASS != 0                 : g_term = V2 netlist (VFB wired 1:1, DDR_H terminated by eits_ddr_h_term) (p10a)
    // The two g_hub variants carry the same label so that the instance paths g_hub.u_* of the contract exist in both. Keep the text between the
    // "hub-common" markers identical in the two variants (run_p10_top_elab.sh checks it).
    genvar gi;
    generate
        if ((HUB_BYPASS == 0) && (HAS_ENGINE != 0)) begin : g_hub
            // ---- hub-common begin
            // DDR_H reset (S2.3 ddrh_rst_n): asynchronous assert from DDR_HRSTN, 2-FF release in ddr_hclk
            /* verilator lint_off SYNCASYNCNET */
            reg [1:0] ddrh_rs;
            always @(posedge ddr_hclk or negedge ddr_hrstn) begin
                if (!ddr_hrstn) ddrh_rs <= 2'b00;
                else            ddrh_rs <= {ddrh_rs[0], 1'b1};
            end
            /* verilator lint_on SYNCASYNCNET */
            wire ddrh_rst_n = ddrh_rs[1];

            // registered replicas of dma_rst_n (S2.3): [0..2] hub, [3] xing dma half (drst_n; its neural-side dma_rst_n takes the root), [4] camera ring-DMA +
            // FIFO read half, [5] spare.
            // The hub has the single port rst_n (S3.3), so only [0] is connected; [1], [2] stay reserved for a hub with a split reset.
            /* verilator lint_off UNUSEDSIGNAL */
            wire [5:0] dma_rst_rep;
            /* verilator lint_on UNUSEDSIGNAL */
            eits_p10_rst_rep #(.N_REP(6)) u_rst_rep (.clk(dma_clk), .arst_n(dma_rst_n), .rst_n_rep(dma_rst_rep));

            // AHB window guard in front of the CPU bridge (D-07): haddr[31:30] != 0 -> two-cycle AHB ERROR, never forwarded
            wire [1:0]  gd_htrans;
            wire [63:0] gd_hrdata;
            wire        gd_hready, gd_hresp;
            /* verilator lint_off UNUSEDSIGNAL */
            wire        gd_window_err;
            /* verilator lint_on UNUSEDSIGNAL */
            eits_p10_ddr_h_guard u_ddrh_guard (
                .hclk(ddr_hclk), .hresetn(ddrh_rst_n), .haddr(ddr_haddr), .htrans(ddr_htrans),
                .hrdata(ddr_hrdata), .hready(ddr_hready), .hresp(ddr_hresp),
                .b_htrans(gd_htrans), .b_hrdata(gd_hrdata), .b_hready(gd_hready), .b_hresp(gd_hresp),
                .st_window_err(gd_window_err)
            );

            // clients 2/3 (engine + preprocess through u_xing, camera ring-DMA tag 1) and the quasi-static DDRX controls of the hub
            // (the response nets of the raw clients are unused in the hub-only variant, where the clients are idle)
            /* verilator lint_off UNUSEDSIGNAL */
            wire         c2_req_valid, c2_req_ready, c2_rdata_valid, c2_rdata_ready;
            wire [31:0]  c2_req_addr;
            wire [7:0]   c2_req_beats;
            wire [255:0] c2_rdata;
            wire         c3_req_valid, c3_req_ready, c3_wdata_valid, c3_wdata_ready, c3_rsp_done;
            wire [31:0]  c3_req_addr, c3_wmask;
            wire [7:0]   c3_req_beats, c3_req_tag, c3_rsp_tag;
            wire [255:0] c3_wdata;
            /* verilator lint_on UNUSEDSIGNAL */
            wire         hub_rc_en, hub_rd_ahead;
            /* verilator lint_off UNUSEDSIGNAL */
            wire [4:0]   hub_busy, hub_err;
            /* verilator lint_on UNUSEDSIGNAL */

            /* verilator lint_off PINCONNECTEMPTY */
            eits_p10_ddr_hub u_ddr_hub (
                .clk(dma_clk), .rst_n(dma_rst_rep[0]),
                .vfb_cmd_en(v_cmd_en), .vfb_cmd_ready(v_cmd_ready), .vfb_cmd(v_cmd), .vfb_addr(v_addr),
                .vfb_wr_data_en(v_wr_data_en), .vfb_wr_data_rdy(v_wr_data_rdy), .vfb_wr_data(v_wr_data), .vfb_wr_data_mask(v_wr_data_mask),
                .vfb_rd_data_valid(v_rd_data_valid), .vfb_rd_data(v_rd_data), .vfb_rd_data_end(v_rd_data_end),
                .c2_req_valid(c2_req_valid), .c2_req_ready(c2_req_ready), .c2_req_addr(c2_req_addr), .c2_req_beats(c2_req_beats),
                .c2_rdata_valid(c2_rdata_valid), .c2_rdata_ready(c2_rdata_ready), .c2_rdata(c2_rdata),
                .c3_req_valid(c3_req_valid), .c3_req_ready(c3_req_ready), .c3_req_addr(c3_req_addr), .c3_req_beats(c3_req_beats), .c3_req_tag(c3_req_tag),
                .c3_wdata_valid(c3_wdata_valid), .c3_wdata_ready(c3_wdata_ready), .c3_wdata(c3_wdata), .c3_wmask(c3_wmask),
                .c3_rsp_done(c3_rsp_done), .c3_rsp_tag(c3_rsp_tag),
                .hclk(ddr_hclk), .hresetn(ddrh_rst_n), .hsel(1'b1), .haddr(ddr_haddr), .htrans(gd_htrans), .hwrite(ddr_hwrite),
                .hsize(ddr_hsize), .hburst(ddr_hburst), .hprot(4'd0), .hwdata(ddr_hwdata),
                .hrdata(gd_hrdata), .hready(gd_hready), .hresp(gd_hresp),
                .rc_en(hub_rc_en), .rd_ahead(hub_rd_ahead),
                .mi_cmd(mi_cmd), .mi_cmd_en(mi_cmd_en), .mi_addr(mi_addr), .mi_cmd_ready(mi_cmd_ready),
                .mi_wr_data_rdy(mi_wr_data_rdy), .mi_wr_data(mi_wr_data), .mi_wr_data_en(mi_wr_data_en),
                .mi_wr_data_end(mi_wr_data_end), .mi_wr_data_mask(mi_wr_data_mask),
                .mi_rd_data(mi_rd_data), .mi_rd_data_valid(mi_rd_data_valid), .mi_rd_data_end(mi_rd_data_end), .mi_burst(mi_burst),
                .client_busy(hub_busy), .client_credit(), .err(hub_err)
            );
            /* verilator lint_on PINCONNECTEMPTY */
            // ---- hub-common end

            // DDRX_CTRL[2] RC_EN and [0] RD_AHEAD come from the island (neural_clk, synchronised inside the hub)
            assign hub_rc_en    = ddrx_rc_en;
            assign hub_rd_ahead = ddrx_rd_ahead;

            // ---- engine/preprocess crossing neural_clk <-> dma_clk (D-03, S3.2): baseline dimensions of S3.1 item 5
            wire         ring_req_valid, ring_req_ready, ring_wdata_valid, ring_wdata_ready, ring_rsp_done;   // camera ring-DMA <-> u_xing camera source
            wire [31:0]  ring_req_addr;
            wire [7:0]   ring_req_beats;
            wire [255:0] ring_wdata;
            eits_p10_eng_xing #(.FAW_RQ(3), .FAW_RD(2), .FAW_WR(5), .TRK_AW(5), .QUIET(16), .RD_STYLE(0), .WR_STYLE(1)) u_xing (
                .nclk(neural_clk), .nrst_n(neural_rst_n), .dma_rst_n(dma_rst_n), .link_ok(x_link_ok),
                .e_rd_req_valid(e_rd_req_valid), .e_rd_req_ready(e_rd_req_ready), .e_rd_req_addr(e_rd_req_addr), .e_rd_req_beats(e_rd_req_beats),
                .e_rd_data_valid(e_rd_data_valid), .e_rd_data_ready(e_rd_data_ready), .e_rd_data(e_rd_data),
                .e_rd_data_last(e_rd_data_last), .e_rd_data_error(e_rd_data_error),
                .e_wr_valid(e_wr_valid), .e_wr_ready(e_wr_ready), .e_wr_addr(e_wr_addr), .e_wr_data(e_wr_data), .e_wr_mask(e_wr_mask),
                .e_wr_last(e_wr_last), .e_wr_rsp_done(e_wr_rsp_done), .e_wr_rsp_error(e_wr_rsp_error),
                .p_src_req_valid(p_src_req_valid), .p_src_req_ready(p_src_req_ready), .p_src_req_addr(p_src_req_addr), .p_src_req_beats(p_src_req_beats),
                .p_src_rdata_valid(p_src_rdata_valid), .p_src_rdata(p_src_rdata), .p_src_rdata_last(p_src_rdata_last), .p_src_rsp_done(p_src_rsp_done),
                .p_dst_req_valid(p_dst_req_valid), .p_dst_req_ready(p_dst_req_ready), .p_dst_req_addr(p_dst_req_addr), .p_dst_req_beats(p_dst_req_beats),
                .p_dst_wdata_valid(p_dst_wdata_valid), .p_dst_wdata_ready(p_dst_wdata_ready), .p_dst_wdata(p_dst_wdata), .p_dst_wmask(p_dst_wmask),
                .p_dst_rsp_done(p_dst_rsp_done),
                .n_rd_out(x_rd_out), .n_wr_out(x_wr_out), .st_flush_rd(x_flush_rd), .st_flush_wr(x_flush_wr), .st_oob(x_oob),
                .st_drain(x_drain), .st_errinc(x_errinc),
                .dclk(dma_clk), .drst_n(dma_rst_rep[3]),
                .c2_req_valid(c2_req_valid), .c2_req_ready(c2_req_ready), .c2_req_addr(c2_req_addr), .c2_req_beats(c2_req_beats),
                .c2_rdata_valid(c2_rdata_valid), .c2_rdata_ready(c2_rdata_ready), .c2_rdata(c2_rdata),
                .c3_req_valid(c3_req_valid), .c3_req_ready(c3_req_ready), .c3_req_addr(c3_req_addr), .c3_req_beats(c3_req_beats), .c3_req_tag(c3_req_tag),
                .c3_wdata_valid(c3_wdata_valid), .c3_wdata_ready(c3_wdata_ready), .c3_wdata(c3_wdata), .c3_wmask(c3_wmask),
                .c3_rsp_done(c3_rsp_done), .c3_rsp_tag(c3_rsp_tag),
                .cam_req_valid(ring_req_valid), .cam_req_ready(ring_req_ready), .cam_req_addr(ring_req_addr), .cam_req_beats(ring_req_beats),
                .cam_wdata_valid(ring_wdata_valid), .cam_wdata_ready(ring_wdata_ready), .cam_wdata(ring_wdata), .cam_rsp_done(ring_rsp_done)
            );

            // ---- camera ring (S6.1..S6.3): resets of the cmos_pclk side (S2.3, R-RST-1, R-CW-9) and the ring itself.
            // cam_be_rst_n: FIFO write half and frame tracking, from the dma reset root only; cam_fe_rst_n: writer front end, also falls with the camera
            // bridge reset (CAM_EN = 0, CAM_CTRL.RESTART, TMDS unlock) and is released at the same time or after cam_be_rst_n.
            wire cam_be_rst_n, cam_fe_rst_n;
            snn_reset_sync #(.STAGES(3)) u_cam_be_rst_sync (.clk(cmos_pclk), .arst_n(dma_rst_n), .srst_n(cam_be_rst_n));
            snn_reset_sync #(.STAGES(3)) u_cam_fe_rst_sync (.clk(cmos_pclk), .arst_n(bridge_arst_raw_n & dma_rst_n), .srst_n(cam_fe_rst_n));
            eits_p10_camring #(.CAM_W(CAM_W), .CAM_H(CAM_H)) u_camring (
                .cmos_pclk(cmos_pclk), .cam_fe_rst_n(cam_fe_rst_n), .cam_be_rst_n(cam_be_rst_n),
                .tap_fs(tap_fs), .tap_pv(tap_pv), .tap_px(tap_px),
                .nclk(neural_clk), .nrst_n(neural_rst_n),
                .cr_ring_base(cr_ring_base), .cr_enable(cr_enable), .cr_reset_epoch(cr_reset_epoch), .cr_ack_total(cr_ack_total),
                .cr_frame_seq(cr_frame_seq), .cr_wr_off(cr_wr_off), .cr_rd_off(cr_rd_off), .cr_free(cr_free), .cr_ack_applied(cr_ack_applied),
                .cr_flags(cr_flags), .cr_bad_seq(cr_bad_seq), .cr_done_seq(cr_done_seq),
                .cr_evt_ovf(cr_evt_ovf), .cr_evt_short(cr_evt_short), .cr_evt_pixloss(cr_evt_pixloss), .cr_evt_ackdrop(cr_evt_ackdrop),
                .cr_evt_restart(cr_evt_restart), .cr_rdma_err_evt(cr_rdma_err_evt), .cr_rdma_busy(cr_rdma_busy),
                .dclk(dma_clk), .drst_n(dma_rst_rep[4]),
                .cam_req_valid(ring_req_valid), .cam_req_ready(ring_req_ready), .cam_req_addr(ring_req_addr), .cam_req_beats(ring_req_beats),
                .cam_wdata_valid(ring_wdata_valid), .cam_wdata_ready(ring_wdata_ready), .cam_wdata(ring_wdata), .cam_rsp_done(ring_rsp_done)
            );

            // ---- status crossings towards the neural domain (S2.6 #13, #14; every source is a flop output)
            // hub_busy/hub_err are combinational functions of several arbiter flops: one register stage in dma_clk first (A9b), then eits_vid_sync1 per bit.
            // cal_ok (DDRX_STATUS.CAL_OK) = the dma reset root seen in neural_clk: a replica-type flop of the root (asynchronous clear, D = 1, so it also falls
            // without dma_clk; power-up 0, so it is 0 and not X before dma_clk starts in simulation) feeds the 2-FF. It rises one dma_clk after the root.
            /* verilator lint_off PROCASSINIT */
            reg [9:0] hubst_q = 10'd0;
            /* verilator lint_on PROCASSINIT */
            always @(posedge dma_clk) hubst_q <= {hub_err, hub_busy};
            for (gi = 0; gi < 5; gi = gi + 1) begin : g_hs
                eits_vid_sync1 u_s_busy (.clk(neural_clk), .d(hubst_q[gi]),     .q(hub_busy_n[gi]));
                eits_vid_sync1 u_s_err  (.clk(neural_clk), .d(hubst_q[5 + gi]), .q(hub_err_n[gi]));
            end
            /* verilator lint_off PROCASSINIT */
            /* verilator lint_off SYNCASYNCNET */
            reg cal_ok_q = 1'b0;
            /* verilator lint_on SYNCASYNCNET */
            /* verilator lint_on PROCASSINIT */
            always @(posedge dma_clk or negedge dma_rst_n) begin
                if (!dma_rst_n) cal_ok_q <= 1'b0;
                else            cal_ok_q <= 1'b1;
            end
            eits_vid_sync1 u_s_calok (.clk(neural_clk), .d(cal_ok_q), .q(cal_ok_n));
            // guard window-error events: wrapping 8-bit counter in ddr_hclk carried by eits_vid_snap (pulses never cross, D-27)
            reg [7:0] win_err_cnt_h;
            always @(posedge ddr_hclk) begin
                if (!ddrh_rst_n)        win_err_cnt_h <= 8'd0;
                else if (gd_window_err) win_err_cnt_h <= win_err_cnt_h + 8'd1;
            end
            /* verilator lint_off PINCONNECTEMPTY */
            eits_vid_snap #(.WIDTH(8)) u_snap_win (
                .src_clk(ddr_hclk), .src_data(win_err_cnt_h), .dst_clk(neural_clk), .dst_data(win_err_cnt_n), .dst_valid()
            );
            /* verilator lint_on PINCONNECTEMPTY */
        end else if (HUB_BYPASS == 0) begin : g_hub
            // ---- hub-common begin
            // DDR_H reset (S2.3 ddrh_rst_n): asynchronous assert from DDR_HRSTN, 2-FF release in ddr_hclk
            /* verilator lint_off SYNCASYNCNET */
            reg [1:0] ddrh_rs;
            always @(posedge ddr_hclk or negedge ddr_hrstn) begin
                if (!ddr_hrstn) ddrh_rs <= 2'b00;
                else            ddrh_rs <= {ddrh_rs[0], 1'b1};
            end
            /* verilator lint_on SYNCASYNCNET */
            wire ddrh_rst_n = ddrh_rs[1];

            // registered replicas of dma_rst_n (S2.3): [0..2] hub, [3] xing dma half (drst_n; its neural-side dma_rst_n takes the root), [4] camera ring-DMA +
            // FIFO read half, [5] spare.
            // The hub has the single port rst_n (S3.3), so only [0] is connected; [1], [2] stay reserved for a hub with a split reset.
            /* verilator lint_off UNUSEDSIGNAL */
            wire [5:0] dma_rst_rep;
            /* verilator lint_on UNUSEDSIGNAL */
            eits_p10_rst_rep #(.N_REP(6)) u_rst_rep (.clk(dma_clk), .arst_n(dma_rst_n), .rst_n_rep(dma_rst_rep));

            // AHB window guard in front of the CPU bridge (D-07): haddr[31:30] != 0 -> two-cycle AHB ERROR, never forwarded
            wire [1:0]  gd_htrans;
            wire [63:0] gd_hrdata;
            wire        gd_hready, gd_hresp;
            /* verilator lint_off UNUSEDSIGNAL */
            wire        gd_window_err;
            /* verilator lint_on UNUSEDSIGNAL */
            eits_p10_ddr_h_guard u_ddrh_guard (
                .hclk(ddr_hclk), .hresetn(ddrh_rst_n), .haddr(ddr_haddr), .htrans(ddr_htrans),
                .hrdata(ddr_hrdata), .hready(ddr_hready), .hresp(ddr_hresp),
                .b_htrans(gd_htrans), .b_hrdata(gd_hrdata), .b_hready(gd_hready), .b_hresp(gd_hresp),
                .st_window_err(gd_window_err)
            );

            // clients 2/3 (engine + preprocess through u_xing, camera ring-DMA tag 1) and the quasi-static DDRX controls of the hub
            // (the response nets of the raw clients are unused in the hub-only variant, where the clients are idle)
            /* verilator lint_off UNUSEDSIGNAL */
            wire         c2_req_valid, c2_req_ready, c2_rdata_valid, c2_rdata_ready;
            wire [31:0]  c2_req_addr;
            wire [7:0]   c2_req_beats;
            wire [255:0] c2_rdata;
            wire         c3_req_valid, c3_req_ready, c3_wdata_valid, c3_wdata_ready, c3_rsp_done;
            wire [31:0]  c3_req_addr, c3_wmask;
            wire [7:0]   c3_req_beats, c3_req_tag, c3_rsp_tag;
            wire [255:0] c3_wdata;
            /* verilator lint_on UNUSEDSIGNAL */
            wire         hub_rc_en, hub_rd_ahead;
            /* verilator lint_off UNUSEDSIGNAL */
            wire [4:0]   hub_busy, hub_err;
            /* verilator lint_on UNUSEDSIGNAL */

            /* verilator lint_off PINCONNECTEMPTY */
            eits_p10_ddr_hub u_ddr_hub (
                .clk(dma_clk), .rst_n(dma_rst_rep[0]),
                .vfb_cmd_en(v_cmd_en), .vfb_cmd_ready(v_cmd_ready), .vfb_cmd(v_cmd), .vfb_addr(v_addr),
                .vfb_wr_data_en(v_wr_data_en), .vfb_wr_data_rdy(v_wr_data_rdy), .vfb_wr_data(v_wr_data), .vfb_wr_data_mask(v_wr_data_mask),
                .vfb_rd_data_valid(v_rd_data_valid), .vfb_rd_data(v_rd_data), .vfb_rd_data_end(v_rd_data_end),
                .c2_req_valid(c2_req_valid), .c2_req_ready(c2_req_ready), .c2_req_addr(c2_req_addr), .c2_req_beats(c2_req_beats),
                .c2_rdata_valid(c2_rdata_valid), .c2_rdata_ready(c2_rdata_ready), .c2_rdata(c2_rdata),
                .c3_req_valid(c3_req_valid), .c3_req_ready(c3_req_ready), .c3_req_addr(c3_req_addr), .c3_req_beats(c3_req_beats), .c3_req_tag(c3_req_tag),
                .c3_wdata_valid(c3_wdata_valid), .c3_wdata_ready(c3_wdata_ready), .c3_wdata(c3_wdata), .c3_wmask(c3_wmask),
                .c3_rsp_done(c3_rsp_done), .c3_rsp_tag(c3_rsp_tag),
                .hclk(ddr_hclk), .hresetn(ddrh_rst_n), .hsel(1'b1), .haddr(ddr_haddr), .htrans(gd_htrans), .hwrite(ddr_hwrite),
                .hsize(ddr_hsize), .hburst(ddr_hburst), .hprot(4'd0), .hwdata(ddr_hwdata),
                .hrdata(gd_hrdata), .hready(gd_hready), .hresp(gd_hresp),
                .rc_en(hub_rc_en), .rd_ahead(hub_rd_ahead),
                .mi_cmd(mi_cmd), .mi_cmd_en(mi_cmd_en), .mi_addr(mi_addr), .mi_cmd_ready(mi_cmd_ready),
                .mi_wr_data_rdy(mi_wr_data_rdy), .mi_wr_data(mi_wr_data), .mi_wr_data_en(mi_wr_data_en),
                .mi_wr_data_end(mi_wr_data_end), .mi_wr_data_mask(mi_wr_data_mask),
                .mi_rd_data(mi_rd_data), .mi_rd_data_valid(mi_rd_data_valid), .mi_rd_data_end(mi_rd_data_end), .mi_burst(mi_burst),
                .client_busy(hub_busy), .client_credit(), .err(hub_err)
            );
            /* verilator lint_on PINCONNECTEMPTY */
            // ---- hub-common end

            // HAS_ENGINE = 0 (p10b, S1.5): no xing and no camera ring; the hub's raw clients 2/3 are idle and DDRX_CTRL is at its reset value
            assign hub_rc_en       = 1'b1;
            assign hub_rd_ahead    = 1'b0;
            assign c2_req_valid    = 1'b0;
            assign c2_req_addr     = 32'd0;
            assign c2_req_beats    = 8'd0;
            assign c2_rdata_ready  = 1'b1;
            assign c3_req_valid    = 1'b0;
            assign c3_req_addr     = 32'd0;
            assign c3_req_beats    = 8'd0;
            assign c3_req_tag      = 8'd0;
            assign c3_wdata_valid  = 1'b0;
            assign c3_wdata        = 256'd0;
            assign c3_wmask        = 32'd0;
        end else begin : g_term
            // HUB_BYPASS = 1 (p10a, VI-14a): the V2 netlist. VFB and VID monitor are wired 1:1 to the DDR3 shell and the CPU window is terminated (AHB ERROR).
            assign mi_cmd          = v_cmd;
            assign mi_cmd_en       = v_cmd_en;
            assign mi_addr         = v_addr;
            assign v_cmd_ready     = mi_cmd_ready;
            assign v_wr_data_rdy   = mi_wr_data_rdy;
            assign mi_wr_data      = v_wr_data;
            assign mi_wr_data_en   = v_wr_data_en;
            assign mi_wr_data_end  = v_wr_data_end;
            assign mi_wr_data_mask = v_wr_data_mask;
            assign v_rd_data       = mi_rd_data;
            assign v_rd_data_valid = mi_rd_data_valid;
            assign v_rd_data_end   = mi_rd_data_end;
            assign mi_burst        = 1'b1;
            // cổng dữ liệu DDR_H của lõi: không có đường CPU -> DDR3, mọi truy cập trả AHB ERROR (fail closed)
            eits_ddr_h_term u_ddr_h_term (
                .hclk(ddr_hclk), .hresetn(ddr_hrstn),
                .haddr(ddr_haddr), .htrans(ddr_htrans),
                .hrdata(ddr_hrdata), .hready(ddr_hready), .hresp(ddr_hresp)
            );
        end
    endgenerate

    // =================================================================== ENGINE slot: P10 engine island (HAS_ENGINE != 0) or the register-only V2A stub
    /* verilator lint_off PINCONNECTEMPTY */
    generate
        if (HAS_ENGINE != 0) begin : g_p10
            // neural_clk cluster, wiring only (S1.7): APB decode, eits_engine_top_full, preprocess, CAMR/OUTR/TRAF/DDRX/IRQX register blocks, traffic core
            eits_p10_engine_island #(.ENGINE_MHZ(ENGINE_MHZ)) u_isl (
                .clk(neural_clk), .rst_n(neural_rst_n),
                .psel(psel), .penable(penable), .pwrite(pwrite), .paddr(paddr), .pwdata(pwdata),
                .prdata(prdata), .pready(pready), .pslverr(pslverr),
                .e_rd_req_valid(e_rd_req_valid), .e_rd_req_ready(e_rd_req_ready), .e_rd_req_addr(e_rd_req_addr), .e_rd_req_beats(e_rd_req_beats),
                .e_rd_data_valid(e_rd_data_valid), .e_rd_data_ready(e_rd_data_ready), .e_rd_data(e_rd_data),
                .e_rd_data_last(e_rd_data_last), .e_rd_data_error(e_rd_data_error),
                .e_wr_valid(e_wr_valid), .e_wr_ready(e_wr_ready), .e_wr_addr(e_wr_addr), .e_wr_data(e_wr_data), .e_wr_mask(e_wr_mask),
                .e_wr_last(e_wr_last), .e_wr_rsp_done(e_wr_rsp_done), .e_wr_rsp_error(e_wr_rsp_error),
                .src_req_valid(p_src_req_valid), .src_req_ready(p_src_req_ready), .src_req_addr(p_src_req_addr), .src_req_beats(p_src_req_beats),
                .src_rdata_valid(p_src_rdata_valid), .src_rdata(p_src_rdata), .src_rdata_last(p_src_rdata_last), .src_rsp_done(p_src_rsp_done),
                .dst_req_valid(p_dst_req_valid), .dst_req_ready(p_dst_req_ready), .dst_req_addr(p_dst_req_addr), .dst_req_beats(p_dst_req_beats),
                .dst_wdata_valid(p_dst_wdata_valid), .dst_wdata_ready(p_dst_wdata_ready), .dst_wdata(p_dst_wdata), .dst_wmask(p_dst_wmask),
                .dst_rsp_done(p_dst_rsp_done),
                .x_link_ok(x_link_ok), .x_rd_out(x_rd_out), .x_wr_out(x_wr_out), .x_flush_rd(x_flush_rd), .x_flush_wr(x_flush_wr),
                .x_oob(x_oob), .x_drain(x_drain), .x_errinc(x_errinc),
                .hub_busy(hub_busy_n), .hub_err(hub_err_n), .cal_ok(cal_ok_n), .win_err_cnt(win_err_cnt_n),
                .ddrx_rc_en(ddrx_rc_en), .ddrx_rd_ahead(ddrx_rd_ahead),
                .cr_ring_base(cr_ring_base), .cr_enable(cr_enable), .cr_reset_epoch(cr_reset_epoch), .cr_ack_total(cr_ack_total),
                .cr_frame_seq(cr_frame_seq), .cr_wr_off(cr_wr_off), .cr_rd_off(cr_rd_off), .cr_free(cr_free), .cr_ack_applied(cr_ack_applied),
                .cr_flags(cr_flags), .cr_bad_seq(cr_bad_seq), .cr_done_seq(cr_done_seq),
                .cr_evt_ovf(cr_evt_ovf), .cr_evt_short(cr_evt_short), .cr_evt_pixloss(cr_evt_pixloss), .cr_evt_ackdrop(cr_evt_ackdrop),
                .cr_evt_restart(cr_evt_restart), .cr_rdma_err_evt(cr_rdma_err_evt), .cr_rdma_busy(cr_rdma_busy),
                .plic_irq_o(plic_irq), .vid_err_in(vid_err_any_h)
            );
        end else begin : g_stub
            wire eng_irq_n;
            eits_engine_stub u_eng (
                .clk_neural(neural_clk), .rst_n(neural_rst_n),
                .psel(psel), .penable(penable), .pwrite(pwrite), .paddr(paddr), .pwdata(pwdata),
                .prdata(prdata), .pready(pready), .pslverr(pslverr),
                .irq(eng_irq_n), .busy_o(), .done_o(), .fault_o()
            );
            assign plic_irq = {7'd0, eng_irq_n};
        end
    endgenerate
    /* verilator lint_on PINCONNECTEMPTY */

    // IRQ của engine là mức ở clk_neural; đưa sang miền AHB (PLIC lấy mẫu theo clock bus). P10: tám mức, mỗi bit một flip-flop nguồn ở neural_clk
    // (nguồn của mọi giao cắt là đầu ra flip-flop, S2.6) rồi eits_vid_sync1 trên exts_hclk (S5.5); EXT_INT[15:8] = 0.
    /* verilator lint_off PROCASSINIT */
    reg [7:0] plic_irq_q = 8'd0;
    /* verilator lint_on PROCASSINIT */
    always @(posedge neural_clk) plic_irq_q <= plic_irq;
    generate
        for (gi = 0; gi < 8; gi = gi + 1) begin : g_irq
            eits_vid_sync1 u_s_irq (.clk(exts_hclk), .d(plic_irq_q[gi]), .q(ext_int[gi]));
        end
    endgenerate

    // =================================================================== ra HDMI: căn hs/vs/de với độ trễ của VFB, chọn nguồn, RGB565 -> RGB888
    reg [1:0] Pout_hs_dn, Pout_vs_dn, Pout_de_dn;     // hai thanh ghi như tiền nhiệm (độ trễ VFB), giữ nguyên
    always @(posedge video_clk or negedge video_timing_resetn) begin
        if (!video_timing_resetn) begin
            Pout_hs_dn <= 2'b11;
            Pout_vs_dn <= 2'b11;
            Pout_de_dn <= 2'b00;
        end else begin
            Pout_hs_dn <= {Pout_hs_dn[0], syn_hs};
            Pout_vs_dn <= {Pout_vs_dn[0], syn_vs};
            Pout_de_dn <= {Pout_de_dn[0], out_de};
        end
    end

    // (2) nguồn HDMI: thanh màu trực tiếp (độ trễ 2 nhịp, khớp Pout_*[1]) hoặc đầu ra VFB (den ? dữ liệu : 0)
    wire [15:0] vfb_pix  = vfb_den ? vfb_data : 16'h0000;
    wire [15:0] hdmi_pix = sel_bars ? bars_rgb : vfb_pix;

    // RGB565 -> RGB888 bằng nhân bản MSB (trắng = 0xFF); thứ tự R/B như tiền nhiệm
    wire [7:0] hdmi_r = {hdmi_pix[15:11], hdmi_pix[15:13]};
    wire [7:0] hdmi_g = {hdmi_pix[10:5],  hdmi_pix[10:9]};
    wire [7:0] hdmi_b = {hdmi_pix[4:0],   hdmi_pix[4:2]};

    eits_dvi_tx_wrapper u_dvi_tx0 (
        .I_rst_n(dvi_rst_n), .I_serial_clk(serial_clk), .I_rgb_clk(video_clk),
        .I_rgb_vs(Pout_vs_dn[1]), .I_rgb_hs(Pout_hs_dn[1]), .I_rgb_de(Pout_de_dn[1]),
        .I_rgb_r(hdmi_r), .I_rgb_g(hdmi_g), .I_rgb_b(hdmi_b),
        .O_tmds_clk_p(tmds_clk_p_0), .O_tmds_clk_n(tmds_clk_n_0),
        .O_tmds_data_p(tmds_d_p_0), .O_tmds_data_n(tmds_d_n_0)
    );

    // =================================================================== khối VID (thanh ghi, đo, vòng kiểm DDR3 bằng CRC, bộ giám sát native UI)
    // P10 (S4.2, D-06): the monitor taps stay on the VFB side of the hub (ui_* = v_*); with HUB_BYPASS = 1 v_* = mi_* (the V2 connection).
    // Uniform 1-cycle dma_clk register stage on passive VFB monitor taps (breaks R13->R104 91-row wire; preserves exact relative skew/latency/protocol checks).
    reg  [2:0]  mon_v_cmd_q;
    reg         mon_v_cmd_en_q, mon_v_cmd_ready_q;
    reg  [28:0] mon_v_addr_q;
    reg         mon_v_wr_en_q, mon_v_wr_rdy_q, mon_v_wr_end_q;
    reg  [31:0] mon_v_wr_mask_q;
    reg         mon_v_rd_valid_q, mon_v_rd_end_q;
    always @(posedge dma_clk) begin
        if (!vfb_rst_n) begin
            mon_v_cmd_q       <= 3'd0;
            mon_v_cmd_en_q    <= 1'b0;
            mon_v_addr_q      <= 29'd0;
            mon_v_cmd_ready_q <= 1'b0;
            mon_v_wr_en_q     <= 1'b0;
            mon_v_wr_rdy_q    <= 1'b0;
            mon_v_wr_end_q    <= 1'b0;
            mon_v_wr_mask_q   <= 32'd0;
            mon_v_rd_valid_q  <= 1'b0;
            mon_v_rd_end_q    <= 1'b0;
        end else begin
            mon_v_cmd_q       <= v_cmd;
            mon_v_cmd_en_q    <= v_cmd_en;
            mon_v_addr_q      <= v_addr;
            mon_v_cmd_ready_q <= v_cmd_ready;
            mon_v_wr_en_q     <= v_wr_data_en;
            mon_v_wr_rdy_q    <= v_wr_data_rdy;
            mon_v_wr_end_q    <= v_wr_data_end;
            mon_v_wr_mask_q   <= v_wr_data_mask;
            mon_v_rd_valid_q  <= v_rd_data_valid;
            mon_v_rd_end_q    <= v_rd_data_end;
        end
    end

    eits_vid_csr #(
        .CAP_ENGINE(HAS_ENGINE != 0), .CAP_SEQ_MIN(SEQ_MIN != 0), .CAP_PERF(1'b1), .CAP_CASCADE(1'b0),
        .WIN_LOG2(26), .IGN_FRAMES(4), .TRIM_DIAG(HAS_ENGINE != 0)
    ) u_vid_csr (
        .hclk(exts_hclk), .hresetn(ahb_rst_n),
        .vid_wr(vid_wr), .vid_rd(vid_rd), .vid_addr(vid_addr), .vid_wdata(vid_wdata),
        .vid_rdata(vid_rdata), .vid_ready(vid_ready), .vid_err(vid_err),
        .cam_cfg_done(cam_cfg_done), .cam_pclk_alive(cam_pclk_alive),
        .shell_run_h(shell_run_h), .err_any_h(vid_err_any_h),
        .clk50(clk), .por_ok(por_ok),
        .raw_pll_lock(raw_pll_lock), .qualified_pll_lock(qualified_pll_lock),
        .shell_state(shell_state), .shell_diag_cause(shell_diag_cause), .shell_diag_detail(shell_diag_detail),
        .shell_run(shell_run_q), .tmds_lock_q(tmds_lock_q), .generated_pll_stop(gen_pll_stop),
        .cmos_pclk(cmos_pclk), .bridge_line_bad(br_line_bad), .bridge_overflow(br_overflow),
        .dma_clk(dma_clk), .ddr_resetn(vfb_rst_n), .fresh_calib(fresh_calib),
        .generated_core_resetn(gen_core_resetn), .generated_ddr_rst(gen_ddr_rst),
        .ui_cmd(mon_v_cmd_q), .ui_cmd_en(mon_v_cmd_en_q), .ui_addr(mon_v_addr_q), .ui_cmd_ready(mon_v_cmd_ready_q),
        .ui_wr_en(mon_v_wr_en_q), .ui_wr_rdy(mon_v_wr_rdy_q), .ui_wr_end(mon_v_wr_end_q), .ui_wr_mask(mon_v_wr_mask_q),
        .ui_rd_valid(mon_v_rd_valid_q), .ui_rd_end(mon_v_rd_end_q),
        .video_clk(video_clk), .video_rst_n(video_timing_resetn), .vs(syn_vs), .de(out_de),
        .vin_vs(fb_vin_vs), .vin_de(fb_vin_de), .vin_data(fb_vin_data), .vin_fifo_full(vin_full),
        .vout_vs(Pout_vs_dn[1]), .vout_den(vfb_den), .vout_data(vfb_data), .vout_fifo_empty(vout_empty),
        .dvi_rst_n(dvi_rst_n), .dvi_de(Pout_de_dn[1]),
        .sel_bars(sel_bars), .sel_cam(sel_cam), .dvi_rel_v(dvi_rel_v)
    );

    /* verilator lint_off UNUSEDSIGNAL */
    wire gen_calib_complete_nc = gen_calib_complete;     // quan sát thô, chưa dùng (khối VID dùng fresh_calib)
    /* verilator lint_on UNUSEDSIGNAL */

    // =================================================================== SYS
    wire ae_lock_h, neu_lock_h;
    eits_vid_sync1 u_s_ae  (.clk(exts_hclk), .d(ae_lock),  .q(ae_lock_h));
    eits_vid_sync1 u_s_neu (.clk(exts_hclk), .d(neu_lock), .q(neu_lock_h));

    localparam [15:0] ENGINE_MHZ16 = ENGINE_MHZ[15:0];
    // SYS.STATUS: [0] PLL AE350, [1] PLL neural, [2] DDR3 shell RUN, [3] camera PCLK sống
    wire [3:0] sys_status = {cam_pclk_alive, shell_run_h, neu_lock_h, ae_lock_h};
    // SYS.FEATURES: [0] engine, [1] DDR3, [2] camera, [3] HDMI  ->  P10 (HAS_ENGINE = 1) 4'b1111, HAS_ENGINE = 0: 4'b1110
    localparam [3:0] SYS_FEATURES = {3'b111, (HAS_ENGINE != 0)};
    eits_sys_csr #(
        .BUILD_ID(BUILD_ID), .NEURAL_MHZ(ENGINE_MHZ16), .AHB_MHZ(16'd50), .FEATURES(SYS_FEATURES)
    ) u_sys (
        .hclk(exts_hclk), .hresetn(ahb_rst_n),
        .sys_wr(sys_wr), .sys_addr(sys_addr), .sys_wdata(sys_wdata),
        .sys_rdata(sys_rdata), .sys_err(sys_err),
        .status_in(sys_status), .led_value(sys_led_value), .led_override(sys_led_override)
    );

    // =================================================================== LED (miền clk, tích cực thấp)
    // Bản đồ phần cứng mặc định (SYS.LED override = 0): LED0 nhịp tim khi cả hai PLL CPU/neural khoá, LED1 DDR3 shell RUN,
    // LED2 HDMI (khoá TMDS đạt chuẩn và DVI đã nhả), LED3 camera đã cấu hình và PCLK sống, LED4 có cờ dính lỗi (STICKY[7:0]).
    wire dvi_rel_c, err_c;
    eits_vid_sync1 u_s_dvirel_c (.clk(clk), .d(dvi_rel_v),     .q(dvi_rel_c));
    eits_vid_sync1 u_s_err_c    (.clk(clk), .d(vid_err_any_h), .q(err_c));

    /* verilator lint_off PROCASSINIT */
    reg [24:0] hb_cnt = 25'd0;
    /* verilator lint_on PROCASSINIT */
    always @(posedge clk) hb_cnt <= hb_cnt + 25'd1;       // bit 24 đổi ~1,5 Hz
    reg [4:0] led_diag;
    always @(posedge clk) begin
        led_diag[0] <= (ae_lock & neu_lock) ? hb_cnt[24] : 1'b0;
        led_diag[1] <= shell_run_q;
        led_diag[2] <= tmds_lock_q & dvi_rel_c;
        led_diag[3] <= cam_cfg_c & cam_alive_c;
        led_diag[4] <= err_c;
    end
    // SYS.LED override do miền AHB ghi, là mức gần tĩnh, 2-FF đồng bộ
    reg [5:0] ovr_s1, ovr_s2;
    always @(posedge clk) begin
        ovr_s1 <= {sys_led_override, sys_led_value};
        ovr_s2 <= ovr_s1;
    end
    wire [4:0] led_final = ovr_s2[5] ? ovr_s2[4:0] : led_diag;
    assign state_led = LED_ACTIVE_LOW ? ~led_final : led_final;
endmodule
