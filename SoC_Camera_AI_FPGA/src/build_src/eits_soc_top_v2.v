// eits_soc_top_v2 - EyeInTheSky SoC top level, ảnh V2 mang đi demo (V2A: HAS_ENGINE = 0, V2B: HAS_ENGINE = 1).
//
// Phần cứng demo: Tang Mega 138K Pro Dock (GW5AST-LV138FPG676AC1/I0, device version B) + Sipeed PMOD DVP camera (OV5640) + MỘT màn HDMI 1280x720p60.
// Nội dung: lõi AE350 (UART2, GPIO, XIP) -> EXTS -> eits_exts_ahb_slave { ENGINE (engine thật hoặc stub, qua eits_apb_cdc), SYS, CAM, VID }
//           + camera V1-lite (eits_cam_sub, chụp snapshot vào BSRAM cho CPU)
//           + chuỗi video: camera -> eits_vid_cam_tap -> eits_camera_vfb_line_bridge -> Gowin VFB -> Gowin DDR3 (native UI nối 1:1)
//             -> vga_timing 1650x750 -> nguồn HDMI (VFB | thanh màu) -> eits_dvi_tx_wrapper -> Gowin DVI TX (TLVDS, bank 2).
// Thiết kế: ipwf/ARCH_fast.md, v2/BRIEF.md; kiến trúc ở dạng ngắn trong hardware/fpga/soc/V2_ARCH.md; thanh ghi VID trong VID_CSR_V2.md.
//
// Tham số (luồng build vá các giá trị mặc định bằng biểu thức chính quy, nên GIỮ NGUYÊN dạng khai báo):
//   ENGINE_MHZ   tần số clk_neural (100 | 80 | 67 | 50 | 25); V2A dùng 25 cho stub, V2B dùng 80 (ảnh e80) hoặc 50 (ảnh e50)
//   BUILD_ID     số hiệu bản build (SYS.BUILD)
//   HAS_ENGINE   0: eits_engine_stub (rtl_bisect) sau eits_apb_cdc (slot ENGINE trả AHB ERROR ngoài ID 0x000 và ba thanh ghi nháp 0x100/0x104/0x108 của stub); 1: eits_engine_top
//   SEQ_MIN      0: bộ tuần tự DDR3 SHELL (rtl/vid/seq_shell); 1: MIN (rtl/vid/seq_min); chỉ báo cáo qua VID.CAPS[1], tệp được chọn bởi luồng
//   LED_ACTIVE_LOW, CAM_SIM_FAST (1: trễ của bộ tuần tự nguồn camera chia 1000, chỉ mô phỏng)
//   UART_RX_SEL (1 | 2 | 3), UART_TX_USB (0 | 1): chọn nguồn RX và bật/tắt bản lặp TX của UART tee; cả hai cổng USB LUÔN còn trong top (vẫn có IO_LOC trong khối UART_TEE
//     của CST), nên biến thể "không dùng USB-C" là EITS_TOP_PARAMS="UART_RX_SEL=1 UART_TX_USB=0" chứ KHÔNG phải bỏ khối UART_TEE (cổng không IO_LOC bị đặt tự động)
//
// Clock (miền): clk 50 MHz (oscillator) | exts_hclk 50 MHz (AE350) | ddr_hclk 50 MHz | neural_clk | dma_clk = clk_out của DDR3 IP (100 MHz) |
//   video_clk 74,1667 MHz + serial_clk 370,8333 MHz (PLL TMDS) | cmos_pclk (camera, tới ~84 MHz) | XCLK 24 MHz (PLL chính trong vỏ DDR3, chỉ ra chân).
// Tên instance phẳng mà CST/SDC dùng (KHÔNG đổi): u_clk_rst, u_ae350, u_eits_ddr3_shell (bên trong u_main_pll, u_ddr3_exact), u_tmds_pll. (u_cam không được CST/SDC gọi tên: CST camera dùng tên mạng cmos_pclk_d, cmos_xclk_d và tên cổng; V2_ARCH.md mục 6.)
// Tên mạng mà SDC dùng: exts_hclk, ddr_hclk, rtc_clk_32k; tên cổng clk, cmos_pclk.
module eits_soc_top_v2 #(
    parameter integer ENGINE_MHZ     = 50,
    parameter [31:0]  BUILD_ID       = 32'd20261110,
    parameter integer HAS_ENGINE     = 1,
    parameter integer SEQ_MIN        = 0,
    parameter         LED_ACTIVE_LOW = 1'b1,
    parameter integer CAM_SIM_FAST   = 0,
    parameter integer UART_RX_SEL    = 3,     // RX của UART2 lõi AE350: 1 = chỉ uart2_rxd (V16), 2 = chỉ uart2_rxd_usb (N16), 3 = AND của hai chân (cả hai phải idle cao)
    parameter integer UART_TX_USB    = 1      // 1: uart2_txd_usb (P15) lặp lại uart2_txd; 0: P15 giữ mức cao (UART idle), không lái bởi AE350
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
    eits_clk_rst #(.ENGINE_MHZ(ENGINE_MHZ)) u_clk_rst (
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
    wire [2:0]  ddr_hburst, ddr_hsize;     // cổng DDR_H chỉ để lõi không treo: burst, size, dữ liệu ghi bị bỏ qua (eits_ddr_h_term trả ERROR)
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

    wire        eng_irq;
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
    /* verilator lint_on PINCONNECTEMPTY */

    // UART tee: TX trên cả U16 và P15 (cặp nào tới máy tính chưa biết; CST UART_TEE), RX của lõi mặc định là AND của V16 và N16 (cả hai idle cao;
    // một chân bị kéo thấp bởi BL616 hoặc đầu nối SDRAM làm RX kẹt ở mức thấp: chọn UART_RX_SEL = 1 hoặc 2 để dùng một chân)
    assign uart2_txd     = uart2_tx_w;
    assign uart2_txd_usb = (UART_TX_USB != 0) ? uart2_tx_w : 1'b1;

    // cổng dữ liệu DDR_H của lõi: V2 không có đường CPU -> DDR3, mọi truy cập trả AHB ERROR (fail closed)
    eits_ddr_h_term u_ddr_h_term (
        .hclk(ddr_hclk), .hresetn(ddr_hrstn),
        .haddr(ddr_haddr), .htrans(ddr_htrans),
        .hrdata(ddr_hrdata), .hready(ddr_hready), .hresp(ddr_hresp)
    );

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
    reg [1:0] alive_s;
    always @(posedge exts_hclk) alive_s <= {alive_s[0], neural_rst_n};
    wire eng_alive = alive_s[1];

    // =================================================================== EXTS slave, CDC, engine hoặc stub, SYS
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
    wire        eng_irq_n;

    eits_apb_cdc u_cdc (
        .s_clk(exts_hclk), .s_rst_n(ahb_rst_n),
        .s_req(eng_req), .s_write(eng_write), .s_addr(eng_addr), .s_wdata(eng_wdata),
        .s_busy(eng_busy), .s_done(eng_done), .s_rdata(eng_rdata), .s_err(eng_err),
        .d_clk(neural_clk), .d_rst_n(neural_rst_n),
        .psel(psel), .penable(penable), .pwrite(pwrite), .paddr(paddr), .pwdata(pwdata),
        .prdata(prdata), .pready(pready), .pslverr(pslverr)
    );

    /* verilator lint_off PINCONNECTEMPTY */
    generate
        if (HAS_ENGINE != 0) begin : g_engine
            eits_engine_top #(.CLK_MHZ(ENGINE_MHZ)) u_eng (
                .clk_neural(neural_clk), .rst_n(neural_rst_n),
                .psel(psel), .penable(penable), .pwrite(pwrite), .paddr(paddr), .pwdata(pwdata),
                .prdata(prdata), .pready(pready), .pslverr(pslverr),
                .irq(eng_irq_n), .busy_o(), .done_o(), .fault_o()
            );
        end else begin : g_stub
            eits_engine_stub u_eng (
                .clk_neural(neural_clk), .rst_n(neural_rst_n),
                .psel(psel), .penable(penable), .pwrite(pwrite), .paddr(paddr), .pwdata(pwdata),
                .prdata(prdata), .pready(pready), .pslverr(pslverr),
                .irq(eng_irq_n), .busy_o(), .done_o(), .fault_o()
            );
        end
    endgenerate
    /* verilator lint_on PINCONNECTEMPTY */

    // IRQ của engine là mức ở clk_neural; đưa sang miền AHB (PLIC lấy mẫu theo clock bus)
    reg [1:0] irq_s;
    always @(posedge exts_hclk) irq_s <= {irq_s[0], eng_irq_n};
    assign eng_irq = irq_s[1];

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

    // =================================================================== vỏ DDR3 (PLL chính + bộ tuần tự + lõi DDR3) và native UI nối 1:1 với VFB
    wire         dma_clk;                      // clk_out của lõi DDR3 = dma_clk của VFB (100 MHz)
    wire         ddr_resetn, fresh_calib;
    wire         raw_pll_lock, qualified_pll_lock;
    wire [3:0]   shell_state;
    wire [3:0]   shell_diag_cause;
    wire [7:0]   shell_diag_detail;
    wire         gen_pll_stop, gen_ddr_rst, gen_calib_complete, gen_core_resetn;
    wire         xclk_24;

    wire         mi_cmd_ready, mi_cmd_en, mi_wr_data_rdy, mi_wr_data_en, mi_wr_data_end;
    wire [2:0]   mi_cmd;
    wire [28:0]  mi_addr;
    wire [255:0] mi_wr_data, mi_rd_data;
    wire [31:0]  mi_wr_data_mask;
    wire         mi_rd_data_valid, mi_rd_data_end;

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
        .mi_burst(1'b1), .mi_sr_req(1'b0), .mi_sr_ack(), .mi_ref_req(1'b0), .mi_ref_ack(),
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
    reg [1:0] vfb_rst_a = 2'b00;
    reg       vfb_rst_q = 1'b0;
    /* verilator lint_on PROCASSINIT */
    always @(posedge dma_clk or negedge vfb_rst_raw_n) begin
        if (!vfb_rst_raw_n) vfb_rst_a <= 2'b00;
        else                vfb_rst_a <= {vfb_rst_a[0], 1'b1};
    end
    always @(posedge dma_clk or negedge vfb_rst_a[1]) begin
        if (!vfb_rst_a[1])  vfb_rst_q <= 1'b0;
        else                vfb_rst_q <= 1'b1;
    end
    wire vfb_rst_n = vfb_rst_q;

    // =================================================================== camera: thanh ghi chân, eits_cam_sub, tap + cầu sang VFB
    // Thanh ghi chân DVP ngay sau pad (BRIEF 3.11): KHÔNG reset, KHÔNG enable, KHÔNG logic giữa pad và flip-flop; chỉ các bản đã đăng ký này
    // đi tới eits_cam_sub và eits_vid_cam_tap (cả hai thấy thêm +1 PCLK, quan hệ tương đối giữ nguyên). Chân thô không đi đâu khác.
    reg [7:0] cmos_db_r;
    reg       cmos_href_r;
    reg       cmos_vsync_r;
    always @(posedge cmos_pclk) begin
        cmos_db_r    <= cmos_db;
        cmos_href_r  <= cmos_href;
        cmos_vsync_r <= cmos_vsync;
    end

    eits_cam_sub #(.SIM_FAST(CAM_SIM_FAST), .I2C_SEL(3'b101)) u_cam (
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

    wire        tap_fs, tap_href, tap_pv;
    wire [15:0] tap_px;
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

    // =================================================================== Gowin VFB (native UI nối 1:1 với DDR3)
    wire        vin_full, vout_empty, vfb_den;
    wire [15:0] vfb_data;
    eits_vfb_rgb565_wrapper u_vfb_rgb565 (
        .rst_n(vfb_rst_n), .dma_clk(dma_clk),
        .vin_clk(video_clk), .vin_vs(fb_vin_vs), .vin_de(fb_vin_de), .vin_rgb565(fb_vin_data),
        .vin_fifo_full(vin_full),
        .vout_clk(video_clk), .vout_vs(syn_vs), .vout_de(out_de), .vout_den(vfb_den),
        .vout_rgb565(vfb_data), .vout_fifo_empty(vout_empty),
        .cmd_ready(mi_cmd_ready), .cmd(mi_cmd), .cmd_en(mi_cmd_en), .addr(mi_addr),
        .wr_data_rdy(mi_wr_data_rdy), .wr_data_en(mi_wr_data_en), .wr_data_end(mi_wr_data_end),
        .wr_data(mi_wr_data), .wr_data_mask(mi_wr_data_mask),
        .rd_data_valid(mi_rd_data_valid), .rd_data_end(mi_rd_data_end), .rd_data(mi_rd_data),
        .init_calib_complete(fresh_calib)
    );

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
    wire shell_run_h, vid_err_any_h, dvi_rel_v;
    eits_vid_csr #(
        .CAP_ENGINE(HAS_ENGINE != 0), .CAP_SEQ_MIN(SEQ_MIN != 0), .CAP_PERF(1'b1), .CAP_CASCADE(1'b0),
        .WIN_LOG2(26), .IGN_FRAMES(4)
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
        .ui_cmd(mi_cmd), .ui_cmd_en(mi_cmd_en), .ui_addr(mi_addr), .ui_cmd_ready(mi_cmd_ready),
        .ui_wr_en(mi_wr_data_en), .ui_wr_rdy(mi_wr_data_rdy), .ui_wr_end(mi_wr_data_end), .ui_wr_mask(mi_wr_data_mask),
        .ui_rd_valid(mi_rd_data_valid), .ui_rd_end(mi_rd_data_end),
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
    // SYS.FEATURES: [0] engine, [1] DDR3, [2] camera, [3] HDMI  ->  V2B 4'b1111, V2A 4'b1110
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
