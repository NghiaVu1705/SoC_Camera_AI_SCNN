`timescale 1ns/1ps
// tb_soc_top_v2 - mô phỏng cấp hệ thống của eits_soc_top_v2 (ảnh V2A: HAS_ENGINE = 0, V2B: HAS_ENGINE = 1) với mô hình thay thế của IP hãng
// (sim/models: ddr3_ip_stub + ddr3_native_model, vfb_behav_model, dvi_tx_stub, tmds_pll_stub, v2_pll_stubs, v2_camera_line_sdp) và AE350 giả
// (models/ae350_stub.v) đóng vai firmware qua đường AHB thật của eits_exts_ahb_slave. Chạy bằng sim/run_v2_sim.sh.
//
// Một lần chạy = một kịch bản (+SCEN=<tên>) trên một cấu hình biên dịch (HAS_ENGINE, bộ tuần tự DDR3 SHELL hay MIN theo TỆP, hình học SMALL).
// Khung hình LUÔN là 1280 x 720 (định thời 1650 x 750, 74,16 MHz) trừ khi SMALL = 1 (chỉ để phát triển testbench và thử đột biến nhanh: 64 x 16);
// chi phí CPU của iverilog khoảng 9 s cho mỗi ms mô phỏng khi chuỗi video chạy (khoảng 150 s cho một khung 16,7 ms), nên mỗi kịch bản chỉ chạy vài khung
// và các định thời dài được co bằng tham số (chỉ ở mô hình thay thế của IP hãng và ở các tham số mô phỏng của RTL), xem bảng ở run_v2_sim.sh.
//
// Kịch bản (mỗi kịch bản kiểm các mục ghi sau dấu hai chấm):
//   boot    : reset -> khoá PLL -> chuỗi shell tới RUN (thứ tự trạng thái, 2 ms khoá, T_LOCK/T_CALIB), AUTO hiện THANH MÀU tới khi RUN rồi PRBS,
//             thanh ghi VID/SYS/CAM/ENGINE qua AHB thật, định thời HDMI (1650 x 750, độ dài khung/dòng), UART tee, bản đồ LED, ống DDR3 ra chân, mux nguồn đổi đúng lúc;
//             cuối kịch bản: PLL neural mất khoá -> LED0 tắt dù nhịp tim cao, SYS.STATUS[1:0] = {neural 0, AE350 1}
//   loop    : PRBS qua VFB+DDR3: CRC vào = CRC ra = CRC tham chiếu tính trong testbench, số từ, số khung, LOOP_CNT khớp tăng, sai lệch 0; lần so sánh đầu tiên
//             tới đúng IGN_FRAMES + 1..2 cạnh vs của màn hình sau RUN (đếm độc lập, không dùng bộ đếm của RTL)
//   fault   : tiêm lỗi 1 bit trong VFB: LOOP_CNT lệch, STICKY[6], LED4; cờ FIFO của VFB (STICKY[0], [1]); CLR xoá hết; hết lỗi thì khớp trở lại;
//             sau đó từng cờ FIFO đơn lẻ chỉ đặt đúng bit STICKY của nó (STICKY[6] không lẫn với cờ FIFO)
//   perf    : chế độ sẵn sàng của DDR3 (ngẫu nhiên, trùng nhịp, dữ liệu trước/sau lệnh, lệch 3): bộ đếm skew/độ trễ/cửa sổ của PERF; MON_EN; đường cờ giao thức
//             (ép mask != 0 -> MON_FLAGS = 08, STICKY[7], LED4; ép dữ liệu đọc không có lệnh -> MON_OBS = 02); lưu lượng không đối xứng (WIN_WR >> WIN_RD)
//   cam     : camera thật (SCCB đầy đủ CAM_SIM_FAST, DVP model): camera sẵn sàng mà chưa RUN vẫn là thanh màu; AUTO -> CAMERA; VIN/VOUT (VOUT_FRAMES khớp số cạnh vs
//             của màn hình); CRC vào; điểm ảnh tới HDMI
//   nordy   : DDR3 không bao giờ sẵn sàng: HDMI luôn có thanh màu (không màn hình đen), shell kẹt ở CALIB_WAIT
//   nordy_to: bộ tuần tự MIN với hết giờ co lại (-DEITS_MIN_SCALE; DDR3 không bao giờ sẵn sàng hoặc PLL chính khoá quá chậm): vòng khởi động lại,
//             SHELL_DIAG.cause = 5 (CALIB_TO) hoặc 2 (LOCK_TO), HDMI vẫn thanh màu, XCLK dừng ở mỗi lần reset PLL (SHELL không co được: hết giờ là localparam)
//   faults  : lỗi phía DDR3 (pll_stop thấp, ddr_rst, mất hiệu chỉnh) và mất khoá PLL (DDR3, TMDS): STICKY, SHELL_DIAG, quay về thanh màu, phục hồi
//   stall   : DDR3 ngừng nhận lệnh giữa khung: cờ FIFO của VFB, bộ đếm bỏ beat; phục hồi
//   csr     : giao thức bus của slot VID: offset không ánh xạ (đọc), CTRL chỉ giữ bit [4] và [2:0] và CLR đọc lại 0, truy cập sang slot khác, đọc khi bốn miền clock chết (ghi vào thanh ghi RO và
//             truy cập sai định dạng: check_registers_early của boot, pll_real); RUN tới khi camera còn đang cấu hình (cam_cfg_done = 0, sensor đã phát hình): cầu camera còn reset (STICKY[3:2] = 0) và LED3 tắt
//   reset   : nút reset giữa chừng (K16, tích cực thấp): mọi LED tắt, shell về HOLD, CTRL/STICKY/T_LOCK/T_CALIB và khối CAM về giá trị reset (camera được tắt lại
//             như đầu kịch bản), khởi động lại tới RUN, DVI nhả lại, bộ định thời video và VIN_FRAMES chạy lại, nguồn PRBS
//   pll_real: thời gian khoá PLL dài như PLL_INIT (MAIN_LOCK_CYC = 650000 = 13 ms: số ước tính cũ, pll_init.v cho >= 15,73 ms; TMDS_LOCK_CYC = 789000 = 15,78 ms; chưa đo trên board): không hết giờ, T_LOCK đúng, camera/HDMI khởi động đúng thứ tự
// Kiểm tra chung ở cuối MỌI kịch bản: VFB không bao giờ ra khỏi reset khi DDR3 chưa hiệu chỉnh (vfb_behav_model.n_run_nocalib = 0) và rd_data_end của DDR3 tới VFB
// luôn bằng rd_data_valid (n_rd_end_bad = 0). Mô hình DDR3 và VFB còn đếm lệnh/mask/địa chỉ sai, beat bị bỏ, underrun (xem từng kịch bản).
//
// Kịch bản hostile (và thí nghiệm +HOSTILE: vvp +HOSTILE, hoặc VVP_ARGS=+HOSTILE với run_v2_sim.sh): cho đầu ra wr_data_end của VFB ở mức 1 trong lúc VFB còn reset
// (trạng thái reset của IP thật là [UNKNOWN]); hai hàng hostile của ma trận chạy boot với điều kiện này và kỳ vọng PASS sau khi sửa D2 (trước đây boot FAIL 4 lỗi).
//
// Phát hiện của testbench ở RTL không thuộc người viết testbench (ghi ngày 07/11/2026; D1 và D2 đã sửa ngày 08/11/2026, D3 và D4 còn lại chỉ ghi nhận,
// testbench không làm FAIL ma trận vì chúng):
//   D1 (cam)   [ĐÃ SỬA 08/11] eits_soc_top_v2.v: bridge_arst_n nhả ở pha BẤT KỲ của dòng camera; eits_camera_vfb_line_bridge bắt đầu thu giữa dòng thì dòng đầu dở
//              -> cam_line_bad -> STICKY[2] và LED4 sáng tới CTRL.CLR (khung 1280 x 720: "STICKY before CLR = 004, LED4 = 0"). Nay top nhả bridge/tap chỉ ở nhịp cmos_pclk
//              đầu tiên có cmos_href_r = 0 (br_rel_q sau hai flip-flop đồng bộ); kịch bản cam kiểm STICKY[3:2] = 0 trước CLR (hình học thật in "STICKY before CLR = 00000000").
//   D2 (hostile) [ĐÃ SỬA 08/11] eits_vid_csr.v: bộ giám sát native UI chỉ cần ddr_resetn trong khi VFB còn reset tới fresh_calib: nếu IP thật lái wr_data_end != wr_data_en
//              lúc reset thì STICKY[7], MON_FLAGS[4] và LED4 lên sau mỗi lần khởi động. Nay cổng ddr_resetn của khối VID nhận vfb_rst_n và eits_vid_dctl chờ thêm 16 nhịp dma_clk
//              (chỉ gating bằng mức reset là chưa đủ vì nhịp đầu sau khi VFB nhả reset vẫn còn đầu ra trạng thái reset).
//   D3 (faults) eits_soc_top_v2.v: diag_w1c_ref = diag_w1c_ddr = 0 ở V2 nên SHELL_DIAG giữ NGUYÊN NHÂN ĐẦU TIÊN tới khi reset và STICKY[4] chỉ lên một lần mỗi lần cấp điện;
//              lỗi thứ hai khác loại chỉ thấy qua STICKY[5] (rời RUN), [8] (ddr_rst), [9] (pll_stop), đã có W1C bằng CTRL.CLR.
//   D4 (faults, MIN) SHELL_DIAG.detail[1] (pll_stop) lấy mẫu bằng ddr_clk, clock này dừng cùng memory_clk, nên xung pll_stop ngắn không bắt được; STICKY[9] (hclk) bắt được.
//
// Đổi nguồn VFB: monitor (2b) và các phép srcsw_ ở cuối kịch bản cam kiểm bộ chọn đầu vào VFB (sel_cam_m của top) chỉ đổi khi syn_vs và br_vs cùng thấp và mọi xung vs
// tới VFB dài ít nhất 4 nhịp (REV-CDC #3; đối chứng âm: bỏ cổng "cả hai vs thấp" thì srcsw_VFB_vs_no_runt_pulse FAIL).
module tb_soc_top_v2;
    // ------------------------------------------------------------------ tham số biên dịch (-P từ run_v2_sim.sh)
    parameter integer HAS_ENGINE    = 0;
    parameter integer SEQ_MIN       = 1;        // phản ánh tệp bộ tuần tự được biên dịch (CAPS[1] và chuỗi trạng thái mong đợi)
    parameter integer ENG_MHZ       = 25;
    parameter integer SMALL         = 0;        // 1: hình học thu nhỏ 64 x 16 (phát triển / đột biến nhanh)
    parameter integer MAIN_LOCK_CYC = 100000;   // thời gian khoá PLL chính (chu kỳ 50 MHz sau khi thả reset)
    parameter integer TMDS_LOCK_CYC = 1000;
    parameter integer LOCKQ_LIMIT   = 99999;    // eits_lock_qual của PLL TMDS (thật: 99999 = 2 ms)
    parameter integer CALIB_CYC     = 5000;     // chu kỳ clk_out từ lúc thả reset lõi tới init_calib_complete
    parameter integer NEVER_READY   = 0;
    parameter integer IGN_FRAMES    = 4;        // thật: 4
    parameter integer WIN_LOG2      = 26;       // thật: 26
    parameter integer CAM_VACT      = 16;       // số dòng của khung camera mô phỏng (bề rộng luôn bằng H_ACT)
    parameter integer CAM_HBLANK    = 40;
    parameter integer TIMEOUT_MS    = 400;      // đồng hồ canh toàn cục (thời gian mô phỏng)
    parameter integer CAM_OFF       = 1;        // 1: ghi CAM.CTRL = 0 sớm (camera không chạy, tiết kiệm CPU); 0: camera chạy theo mặc định CAM_EN = 1

    // ------------------------------------------------------------------ hình học
    localparam integer H_ACT = SMALL ? 64 : 1280;
    localparam integer V_ACT = SMALL ? 16 : 720;
    localparam integer H_FP  = SMALL ? 4  : 110;
    localparam integer H_SY  = SMALL ? 4  : 40;
    localparam integer H_BP  = SMALL ? 8  : 220;
    localparam integer V_FP  = SMALL ? 2  : 5;
    localparam integer V_SY  = SMALL ? 2  : 5;
    localparam integer V_BP  = SMALL ? 4  : 20;
    localparam integer H_TOT = H_ACT + H_FP + H_SY + H_BP;
    localparam integer V_TOT = V_ACT + V_FP + V_SY + V_BP;
    localparam integer NWORD = H_ACT * V_ACT;
    localparam integer NTOG  = SMALL ? 12 : 2;      // số lần đổi nguồn VFB PRBS <-> CAMERA ở cuối kịch bản cam (mỗi lần tốn 2 khung: 290 s CPU ở hình học thật)
    localparam integer NBEAT = NWORD / 16;
    localparam integer NL    = (V_ACT >= 80) ? 40 : (V_ACT / 2);     // số dòng kiểm tra "trực tiếp" ở màn hình
    localparam real    PIX_NS = 13.484;          // chu kỳ điểm ảnh của mô hình PLL TMDS (2 x 6,742 ns)

    // ------------------------------------------------------------------ DUT và dây ngoài
    reg clk = 1'b0;
    always #10 clk = ~clk;
    reg rst_n = 1'b0;
    wire uart2_txd, uart2_txd_usb;
    reg  uart2_rxd = 1'b1, uart2_rxd_usb = 1'b1;
    tri flash_spi_clk, flash_spi_csn, flash_spi_mosi, flash_spi_miso, flash_spi_wpn, flash_spi_holdn;
    tri [4:0] mcu_gpio;
    wire [4:0] state_led;
    wire cmos_pclk, cmos_vsync, cmos_href;
    wire [7:0] cmos_db;
    wire cmos_xclk, cmos_rst_n, cmos_pwdn;
    wire [2:0] i2c_sel;
    tri1 cmos_scl, cmos_sda;
    wire [2:0] tmds_d_p_0, tmds_d_n_0;
    wire tmds_clk_p_0, tmds_clk_n_0;
    wire [15:0] ddr_addr;
    wire [2:0] ddr_bank;
    wire ddr_cs, ddr_ras, ddr_cas, ddr_we, ddr_ck, ddr_ck_n, ddr_cke, ddr_odt, ddr_reset_n;
    wire [3:0] ddr_dm;
    tri [31:0] ddr_dq;
    tri [3:0] ddr_dqs, ddr_dqs_n;

    eits_soc_top_v2 #(.ENGINE_MHZ(ENG_MHZ), .BUILD_ID(32'd20261107), .HAS_ENGINE(HAS_ENGINE), .SEQ_MIN(SEQ_MIN), .CAM_SIM_FAST(1)) dut (
        .clk(clk), .rst_n(rst_n),
        .uart2_txd(uart2_txd), .uart2_rxd(uart2_rxd), .uart2_txd_usb(uart2_txd_usb), .uart2_rxd_usb(uart2_rxd_usb),
        .flash_spi_clk(flash_spi_clk), .flash_spi_csn(flash_spi_csn), .flash_spi_mosi(flash_spi_mosi),
        .flash_spi_miso(flash_spi_miso), .flash_spi_wpn(flash_spi_wpn), .flash_spi_holdn(flash_spi_holdn),
        .mcu_gpio(mcu_gpio), .state_led(state_led),
        .cmos_pclk(cmos_pclk), .cmos_vsync(cmos_vsync), .cmos_href(cmos_href), .cmos_db(cmos_db),
        .cmos_xclk(cmos_xclk), .cmos_rst_n(cmos_rst_n), .cmos_pwdn(cmos_pwdn), .cmos_scl(cmos_scl), .cmos_sda(cmos_sda), .i2c_sel(i2c_sel),
        .tmds_d_p_0(tmds_d_p_0), .tmds_d_n_0(tmds_d_n_0), .tmds_clk_p_0(tmds_clk_p_0), .tmds_clk_n_0(tmds_clk_n_0),
        .ddr_addr(ddr_addr), .ddr_bank(ddr_bank), .ddr_cs(ddr_cs), .ddr_ras(ddr_ras), .ddr_cas(ddr_cas), .ddr_we(ddr_we),
        .ddr_ck(ddr_ck), .ddr_ck_n(ddr_ck_n), .ddr_cke(ddr_cke), .ddr_odt(ddr_odt), .ddr_reset_n(ddr_reset_n),
        .ddr_dm(ddr_dm), .ddr_dq(ddr_dq), .ddr_dqs(ddr_dqs), .ddr_dqs_n(ddr_dqs_n));

    // định thời mô phỏng của mô hình IP hãng và các tham số mô phỏng của RTL (không đổi RTL: chỉ đổi giá trị tham số khi dựng mô hình)
    defparam dut.vga_timing_m0.H_ACTIVE = H_ACT;
    defparam dut.vga_timing_m0.H_FP     = H_FP;
    defparam dut.vga_timing_m0.H_SYNC   = H_SY;
    defparam dut.vga_timing_m0.H_BP     = H_BP;
    defparam dut.vga_timing_m0.V_ACTIVE = V_ACT;
    defparam dut.vga_timing_m0.V_FP     = V_FP;
    defparam dut.vga_timing_m0.V_SYNC   = V_SY;
    defparam dut.vga_timing_m0.V_BP     = V_BP;
    defparam dut.u_camera_vfb_line_bridge.LINE_PIXELS = H_ACT;
    defparam dut.u_vfb_rgb565.u_exact_vfb.IMG_BEATS   = NBEAT;
    defparam dut.u_dvi_tx0.u_exact_dvi_tx.H_ACT       = H_ACT;
    defparam dut.u_dvi_tx0.u_exact_dvi_tx.V_ACT       = V_ACT;
    defparam dut.u_tmds_pll.LOCK_CYC                  = TMDS_LOCK_CYC;
    defparam dut.u_eits_ddr3_shell.u_main_pll.LOCK_CYC = MAIN_LOCK_CYC;
    defparam dut.u_eits_ddr3_shell.u_ddr3_exact.CALIB_CYCLES = CALIB_CYC;
    defparam dut.u_eits_ddr3_shell.u_ddr3_exact.NEVER_READY  = NEVER_READY;
    defparam dut.u_tmds_lockq.LIMIT                   = LOCKQ_LIMIT;
    defparam dut.u_vid_csr.IGN_FRAMES                 = IGN_FRAMES;
    defparam dut.u_vid_csr.u_vctl.IGN_FRAMES          = IGN_FRAMES;
    defparam dut.u_vid_csr.WIN_LOG2                   = WIN_LOG2;
    defparam dut.u_vid_csr.u_dctl.WIN_LOG2            = WIN_LOG2;
    defparam dut.u_vid_csr.u_dctl.u_mon.WIN_LOG2      = WIN_LOG2;
`ifdef EITS_SEQ_MIN
`ifdef EITS_MIN_SCALE
    defparam dut.u_eits_ddr3_shell.u_reset_ctrl.T_LOCK_HIGH_LAST = 17'd1999;
    defparam dut.u_eits_ddr3_shell.u_reset_ctrl.T_LOCK_TO_LAST   = 24'd7999;
    defparam dut.u_eits_ddr3_shell.u_reset_ctrl.T_CALIB_TO_LAST  = 24'd7999;
`endif
`endif

    // camera: nguồn DVP giả và slave SCCB (tồn tại sẵn trong sim/models)
    wire        stream_on = !cmos_pwdn && cmos_rst_n;
    wire [31:0] vs_count, fpos;
    eits_cam_dvp_model u_dvp (
        .en(stream_on), .hact(H_ACT[15:0]), .vact(CAM_VACT[15:0]), .hblank(CAM_HBLANK[15:0]), .vs_cycles(32'd20),
        .vbp(16'd4), .vfp(16'd4), .half_ps(32'd5950), .start_delay(32'd200),
        .pclk(cmos_pclk), .vsync(cmos_vsync), .href(cmos_href), .db(cmos_db), .vs_count(vs_count), .fpos_o(fpos));
    wire [31:0] sc_start, sc_stop, sc_bytes, sc_tx;
    eits_cam_sccb_model u_sccb (.nack_mode(1'b0), .scl(cmos_scl), .sda(cmos_sda), .n_start(sc_start), .n_stop(sc_stop), .n_bytes(sc_bytes), .n_tx(sc_tx));

    // sự kiện cấp nguồn mô phỏng (chỉ mô phỏng): vài thanh ghi của bộ tuần tự SHELL của tiền nhiệm không có giá trị khởi tạo và chỉ được xoá bởi mạng reset
    // bất đồng bộ; trên FPGA chúng bắt đầu ở 0, trong mô phỏng không-trễ cần một sự kiện x -> 0 trên por_ok (tiền nhiệm không có reset thực của testbench).
    initial begin #100 dut.u_clk_rst.rst_ok = 1'bx; #1 dut.u_clk_rst.rst_ok = 1'b0; end

    // ------------------------------------------------------------------ tên ngắn cho các mô hình
    `define SINK dut.u_dvi_tx0.u_exact_dvi_tx
    `define VFB  dut.u_vfb_rgb565.u_exact_vfb
    `define DDR  dut.u_eits_ddr3_shell.u_ddr3_exact
    `define NAT  dut.u_eits_ddr3_shell.u_ddr3_exact.u_native

    // ------------------------------------------------------------------ kiểm tra và tiện ích
    integer errors = 0, checks = 0;
    reg [31:0] q;
    reg        qerr;
    reg [8*16-1:0] scen;

    task chk(input [8*40-1:0] name, input [63:0] got, input [63:0] exp);
        begin
            checks = checks + 1;
            if (got !== exp) begin errors = errors + 1; $display("MISMATCH %0s got=%0h exp=%0h t=%0t", name, got, exp, $time); end
        end
    endtask
    task chkm(input [8*40-1:0] name, input [63:0] got, input [63:0] mask, input [63:0] exp);
        begin
            checks = checks + 1;
            if ((got & mask) !== exp) begin errors = errors + 1; $display("MISMATCH %0s got=%0h mask=%0h exp=%0h t=%0t", name, got, mask, exp, $time); end
        end
    endtask
    task chk_true(input [8*40-1:0] name, input cond);
        begin
            checks = checks + 1;
            if (cond !== 1'b1) begin errors = errors + 1; $display("MISMATCH %0s condition false t=%0t", name, $time); end
        end
    endtask
    task chk_rng(input [8*40-1:0] name, input integer got, input integer lo, input integer hi);
        begin
            checks = checks + 1;
            if (got < lo || got > hi) begin errors = errors + 1; $display("MISMATCH %0s got=%0d expected in [%0d,%0d] t=%0t", name, got, lo, hi, $time); end
        end
    endtask

    task rd(input [31:0] a); begin dut.u_ae350.exts_rd32(a); q = dut.u_ae350.q; qerr = dut.u_ae350.qerr; end endtask
    task wr(input [31:0] a, input [31:0] d); begin dut.u_ae350.exts_wr32(a, d); qerr = dut.u_ae350.qerr; end endtask
    task vrd(input [15:0] off); begin rd({16'hE803, off}); end endtask
    task vwr(input [15:0] off, input [31:0] d); begin wr({16'hE803, off}, d); end endtask
    // đọc VID, kiểm không lỗi bus và giá trị
    task vchk(input [8*40-1:0] name, input [15:0] off, input [31:0] exp);
        begin vrd(off); chk(name, q, exp); chk_true("no_bus_error", !qerr); end
    endtask
    task vchkm(input [8*40-1:0] name, input [15:0] off, input [31:0] mask, input [31:0] exp);
        begin vrd(off); chkm(name, q, mask, exp); chk_true("no_bus_error", !qerr); end
    endtask
    task vclr(input [4:0] ctrl_now); begin vwr(16'h008, {27'd0, ctrl_now} | 32'h8); end endtask

    // đợi theo thời gian mô phỏng
    task wait_ns(input integer n); begin #(n); end endtask
    task wait_hclk(input integer n); begin repeat (n) @(posedge dut.exts_hclk); end endtask
    // đợi n cạnh lên vs của bộ định thời video (một nhịp mỗi khung hiển thị)
    task wait_vs(input integer n); begin repeat (n) @(posedge dut.syn_vs); end endtask
    // đợi tới khi khung hiện tại ở màn hình đã nhận được n dòng (có chặn trên theo ns)
    task sink_lines(input integer n, input integer max_ns);
        integer t;
        begin t = 0; while (`SINK.lines < n && t < max_ns) begin #1000; t = t + 1000; end
              chk_true("sink_lines_reached", `SINK.lines >= n); end
    endtask
    // đợi STATUS thoả (STATUS & mask) == val, thăm dò mỗi step_ns, tối đa max_ns; trả về qua got_ok
    reg got_ok;
    task wait_status(input [31:0] mask, input [31:0] val, input integer step_ns, input integer max_ns);
        integer t;
        begin
            t = 0; got_ok = 1'b0;
            while (!got_ok && t < max_ns) begin
                vrd(16'h00C);
                if ((q & mask) == val) got_ok = 1'b1; else begin #(step_ns); t = t + step_ns; end
            end
        end
    endtask

    // CRC-32 IEEE (bảng 256 mục; byte thấp trước, từ 16 bit = byte thấp rồi byte cao), tham chiếu của testbench
    reg [31:0] crc_tab [0:255];
    integer ci, cj;
    reg [31:0] cc;
    initial begin
        for (ci = 0; ci < 256; ci = ci + 1) begin
            cc = ci;
            for (cj = 0; cj < 8; cj = cj + 1) cc = cc[0] ? ((cc >> 1) ^ 32'hEDB88320) : (cc >> 1);
            crc_tab[ci] = cc;
        end
    end
    function [31:0] crc_byte(input [31:0] c, input [7:0] b);
        begin crc_byte = crc_tab[c[7:0] ^ b] ^ {8'd0, c[31:8]}; end
    endfunction
    function [31:0] crc_w16(input [31:0] c, input [15:0] w);
        reg [31:0] t;
        begin t = crc_byte(c, w[7:0]); crc_w16 = crc_byte(t, w[15:8]); end
    endfunction
    reg [31:0] crc_ref_prbs = 32'd0, crc_ref_cam = 32'd0;
    task selftest_crc;
        reg [31:0] c, cinv;
        begin
            c = 32'hFFFFFFFF;
            c = crc_byte(c, "1"); c = crc_byte(c, "2"); c = crc_byte(c, "3"); c = crc_byte(c, "4"); c = crc_byte(c, "5");
            c = crc_byte(c, "6"); c = crc_byte(c, "7"); c = crc_byte(c, "8"); c = crc_byte(c, "9");
            cinv = ~c;
            chk("crc32_check_value_123456789", cinv, 32'hCBF43926);
        end
    endtask
    task compute_prbs_crc;
        integer k; reg [15:0] s; reg [31:0] c;
        begin
            s = 16'hACE1; c = 32'hFFFFFFFF;
            for (k = 0; k < NWORD; k = k + 1) begin c = crc_w16(c, s); s = {s[0] ^ s[2] ^ s[3] ^ s[5], s[15:1]}; end
            crc_ref_prbs = ~c;
        end
    endtask
    task compute_cam_crc;
        integer x, y; reg [31:0] c;
        begin
            c = 32'hFFFFFFFF;
            for (y = 0; y < CAM_VACT; y = y + 1) for (x = 0; x < H_ACT; x = x + 1) c = crc_w16(c, u_dvp.pat(x, y));
            crc_ref_cam = ~c;
        end
    endtask
    function [23:0] rgb888_of(input [15:0] p);
        begin rgb888_of = {p[15:11], p[15:13], p[10:5], p[10:9], p[4:0], p[4:2]}; end
    endfunction

    // ------------------------------------------------------------------ máy ghi lại và bộ giám sát nền
    // (1) chuỗi trạng thái của bộ tuần tự DDR3
    reg [3:0] seq_log [0:63];
    integer   seq_n = 0;
    reg [3:0] seq_prev = 4'hF;
    reg       seq_prev_valid = 1'b0;
    always @(dut.shell_state) begin
        if ((^dut.shell_state) !== 1'bx && (!seq_prev_valid || dut.shell_state !== seq_prev) && seq_n < 64) begin
            seq_log[seq_n] = dut.shell_state; seq_n = seq_n + 1; seq_prev = dut.shell_state; seq_prev_valid = 1'b1;
        end
    end
    initial begin
        #5;
        if ((^dut.shell_state) !== 1'bx && seq_n == 0) begin seq_log[0] = dut.shell_state; seq_n = 1; seq_prev = dut.shell_state; seq_prev_valid = 1'b1; end
    end
    // (2) mux nguồn chỉ được đổi ngay sau cạnh lên vs (lấy mẫu một lần mỗi khung)
    realtime vs_edge_t = 0.0;
    integer  mux_viol = 0, mux_changes = 0;
    always @(posedge dut.syn_vs) vs_edge_t = $realtime;
    always @(dut.sel_bars or dut.sel_cam) begin
        if (dut.video_timing_resetn === 1'b1 && $realtime > 1000.0) begin
            mux_changes = mux_changes + 1;
            if ($realtime - vs_edge_t > 4.0 * PIX_NS) mux_viol = mux_viol + 1;
        end
    end
    // (2b) REV-CDC #3: bộ chọn ĐẦU VÀO VFB (sel_cam_m ở top, áp chính sách sel_cam) chỉ đổi khi CẢ HAI vs ứng viên (syn_vs, br_vs) đang thấp, và mọi xung vs
    //      tới VFB là một xung đầy đủ: xung của cầu camera rộng VS_PULSE_CYCLES = 4 nhịp, xung PRBS rộng 5 dòng; xung < 4 nhịp là xung cụt (đổi nguồn giữa xung).
    //      Cách bắt: sel_cam_m ở đầu nhịp này khác mẫu của nhịp trước => nó vừa đổi ở nhịp trước, mà điều kiện của top lấy mẫu {syn_vs, br_vs} ở chính nhịp đó.
    integer selm_viol = 0, selm_n = 0, vin_run = 0, vin_runt = 0, vin_pulses = 0;
    reg       selm_q = 1'b0;
    reg [1:0] gate_q = 2'b00;
    always @(posedge dut.video_clk) begin
        if (dut.video_timing_resetn === 1'b1 && $realtime > 1000.0) begin
            if (dut.sel_cam_m !== selm_q) begin
                selm_n = selm_n + 1;
                if (gate_q !== 2'b00) selm_viol = selm_viol + 1;
            end
            if (dut.fb_vin_vs === 1'b1) vin_run = vin_run + 1;
            else begin
                if (vin_run != 0) begin vin_pulses = vin_pulses + 1; if (vin_run < 4) vin_runt = vin_runt + 1; end
                vin_run = 0;
            end
        end
        selm_q <= dut.sel_cam_m;
        gate_q <= {dut.syn_vs, dut.br_vs};
    end
    // (3) không có X trên các đầu ra chính sau khi hệ thống chạy
    integer x_viol = 0;
    always @(state_led or uart2_txd or uart2_txd_usb or cmos_xclk or tmds_clk_p_0 or tmds_d_p_0)
        if ($realtime > 2.5e6 && ((^state_led) === 1'bx || (^{uart2_txd, uart2_txd_usb}) === 1'bx || (^{tmds_clk_p_0, tmds_d_p_0}) === 1'bx)) x_viol = x_viol + 1;
    // (4) phía N của HDMI luôn đảo phía P
    integer tmds_viol = 0;
    always @(posedge dut.video_clk)
        if (dut.dvi_rst_n === 1'b1 && ((tmds_d_n_0 !== ~tmds_d_p_0) || (tmds_clk_n_0 !== ~tmds_clk_p_0))) tmds_viol = tmds_viol + 1;
    // (4b) XCLK của camera (24 MHz từ PLL chính trong vỏ DDR3): số cạnh và khoảng cách lớn nhất giữa hai cạnh (PLL bị reset thì XCLK dừng)
    integer  xclk_n = 0;
    realtime xclk_last = 0.0, xclk_gap_max = 0.0;
    always @(posedge cmos_xclk) begin
        if (xclk_last != 0.0 && ($realtime - xclk_last) > xclk_gap_max) xclk_gap_max = $realtime - xclk_last;
        xclk_last = $realtime;
        xclk_n = xclk_n + 1;
    end
    // (4c) reset miền AHB sau lần bật nguồn đầu (nút reset)
    reg ahb_rst_seen = 1'b0;
    always @(negedge dut.ahb_rst_n) if ($realtime > 3.0e6) ahb_rst_seen = 1'b1;
    // (5) mốc thời gian của chuỗi khởi động
    realtime t_por = 0.0, t_main_lock = 0.0, t_core_rel = 0.0, t_tmds_raw = 0.0, t_tmds_q = 0.0, t_dvi_rel = 0.0, t_run = 0.0, t_qual = 0.0, t_wrap_rel = 0.0;
    always @(posedge dut.por_ok) t_por = $realtime;
    always @(posedge dut.raw_pll_lock) if (t_main_lock == 0.0) t_main_lock = $realtime;
    always @(posedge dut.gen_core_resetn) if (t_core_rel == 0.0) t_core_rel = $realtime;
    always @(posedge dut.qualified_pll_lock) if (t_qual == 0.0) t_qual = $realtime;
    always @(posedge dut.tmds_lock_raw) if (t_tmds_raw == 0.0) t_tmds_raw = $realtime;
    always @(posedge dut.tmds_lock_q) if (t_tmds_q == 0.0) t_tmds_q = $realtime;
    always @(posedge dut.u_dvi_tx0.core_release) if (t_dvi_rel == 0.0) t_dvi_rel = $realtime;
    always @(posedge dut.u_vid_csr.u_vctl.rel_q) if (t_wrap_rel == 0.0) t_wrap_rel = $realtime;
    always @(posedge dut.shell_run_q) if (t_run == 0.0) t_run = $realtime;

    // ------------------------------------------------------------------ bản đồ LED mong đợi (tích cực thấp): {err, cam, hdmi, run, hb}
    function [4:0] led_inv(input [4:0] v);
        begin led_inv = ~v; end
    endfunction
    function [4:0] led_exp(input hb, input run, input hdmi, input cam, input err);
        begin led_exp = ~{err, cam, hdmi, run, hb}; end
    endfunction

    // ================================================================== chuẩn bị chung sau reset
    task power_up;
        begin
            #1000 rst_n = 1'b1;
            wait (dut.u_clk_rst.ae_lock === 1'b1 && dut.u_clk_rst.neu_lock === 1'b1);
            wait (dut.ahb_rst_n === 1'b1 && dut.eng_alive === 1'b1);
            wait_hclk(20);
        end
    endtask

    // các thanh ghi phải trả lời ngay cả khi chuỗi video còn đang reset và khoá
    task check_registers_early;
        integer t0, t1;
        begin
            vchk("VID_ID", 16'h000, 32'h5649_4431);
            vchk("VID_CAPS", 16'h004, {28'd0, 1'b0, 1'b1, SEQ_MIN[0], HAS_ENGINE[0]});
            vchk("VID_CTRL_reset", 16'h008, 32'h0000_0010);
            vchk("VID_STICKY_boot", 16'h010, 32'h0);
            vchk("VID_VIN_boot", 16'h020, 32'h0);
            vchk("VID_VOUT_boot", 16'h024, 32'h0);
            vchk("VID_CRC_IN_boot", 16'h028, 32'h0);
            vchk("VID_CRC_OUT_boot", 16'h02C, 32'h0);
            vchk("VID_LOOP_boot", 16'h030, 32'h0);
            vchk("VID_WIN_LOG2", 16'h07C, WIN_LOG2);
            vchkm("VID_STATUS_early_no_run_no_dvi", 16'h00C, 32'h3308, 32'h0);
            // offset không ánh xạ trong slot đọc 0 không lỗi; ghi vào thanh ghi RO bị bỏ qua không lỗi
            vchk("VID_unmapped_034", 16'h034, 32'h0);
            vchk("VID_unmapped_038", 16'h038, 32'h0);
            vchk("VID_unmapped_03C", 16'h03C, 32'h0);
            vchk("VID_unmapped_080", 16'h080, 32'h0);
            vchk("VID_unmapped_0FC", 16'h0FC, 32'h0);
            vchk("VID_unmapped_1000", 16'h1000, 32'h0);
            vchk("VID_unmapped_FFFC", 16'hFFFC, 32'h0);
            vwr(16'h000, 32'hFFFF_FFFF); chk_true("VID_RO_write_no_error_ID", !qerr);
            vwr(16'h00C, 32'hFFFF_FFFF); chk_true("VID_RO_write_no_error_STATUS", !qerr);
            vwr(16'h010, 32'hFFFF_FFFF); chk_true("VID_RO_write_no_error_STICKY", !qerr);
            vwr(16'h07C, 32'hFFFF_FFFF); chk_true("VID_RO_write_no_error_PERF", !qerr);
            vwr(16'h200, 32'hFFFF_FFFF); chk_true("VID_unmapped_write_no_error", !qerr);
            vchk("VID_ID_after_RO_writes", 16'h000, 32'h5649_4431);
            vchk("VID_CTRL_after_RO_writes", 16'h008, 32'h0000_0010);
            // SYS
            rd(32'hE8010000); chk("SYS_ID", q, 32'h5359_5331); chk_true("SYS_ID_ok", !qerr);
            rd(32'hE8010004); chk("SYS_BUILD", q, 32'd20261107);
            rd(32'hE8010008); chk("SYS_CLKINFO", q, {16'd50, ENG_MHZ[15:0]});
            rd(32'hE801000C); chkm("SYS_STATUS_plls_locked_not_run", q, 32'h7, 32'h3);
            rd(32'hE8010020); chk("SYS_FEATURES", q, HAS_ENGINE ? 32'hF : 32'hE);
            // CAM, slot không có, định dạng sai
            rd(32'hE8020000); chk("CAM_ID", q, 32'h4341_4D31); chk_true("CAM_ID_ok", !qerr);
            rd(32'hE8040000); chk_true("slot_E804_AHB_error", qerr);
            rd(32'hE8030000); chk("VID_ID_after_E804_error", q, 32'h5649_4431);
            // truy cập không phải từ 32 bit căn lề 4: lõi AHB phải báo lỗi, không treo
            dut.u_ae350.exts_xfer(1'b0, 32'hE8030000, 32'd0, 3'b001); chk_true("VID_halfword_AHB_error", dut.u_ae350.qerr);
            dut.u_ae350.exts_xfer(1'b0, 32'hE8030002, 32'd0, 3'b010); chk_true("VID_unaligned_AHB_error", dut.u_ae350.qerr);
            rd(32'hE8030000); chk("VID_ID_after_format_errors", q, 32'h5649_4431);
            // cổng DDR_H của lõi: không có đường CPU -> DDR3, mọi truy cập trả AHB ERROR (fail closed, không treo)
            dut.u_ae350.ddr_probe(32'h0000_1000); chk_true("DDR_H_access_returns_AHB_error", dut.u_ae350.ddr_err);
            dut.u_ae350.ddr_probe(32'h0000_0000); chk_true("DDR_H_access_returns_AHB_error_2", dut.u_ae350.ddr_err);
            // thời gian một lần đọc VID so với một lần đọc SYS (đọc không được thêm trạng thái chờ quá 3 chu kỳ hclk)
            t0 = $time; rd(32'hE8010004); t1 = $time; t0 = t1 - t0;
            t1 = $time; vrd(16'h018); t1 = $time - t1;
            chk_true("VID_read_wait_vs_SYS", (t1 - t0) <= 3 * 20 + 20);
        end
    endtask

    task check_engine_slot;
        begin
            rd(32'hE8000000); chk("ENG_ID", q, 32'h4549_5453); chk_true("ENG_ID_ok", !qerr);
            if (HAS_ENGINE) begin
                rd(32'hE8000024); chk("ENG_VERSION", q, 32'h1);                 chk_true("ENG_VERSION_ok", !qerr);
                rd(32'hE8000028); chkm("ENG_CAPS_selftest", q, 32'h1, 32'h1);
                rd(32'hE800002C); chkm("ENG_CLKINFO", q, 32'hFFFF, ENG_MHZ);
                wr(32'hE8000100, 32'h0000_A5C3); chk_true("ENG_BIAS_write_ok", !qerr);
                rd(32'hE8000100); chk("ENG_BIAS_readback", q, 32'h0000_A5C3);
            end else begin
                wr(32'hE8000100, 32'h1234_5678); chk_true("STUB_scratch_write_ok", !qerr);
                rd(32'hE8000100); chk("STUB_scratch_readback", q, 32'h1234_5678);
                rd(32'hE8000024); chk_true("STUB_unlisted_offset_AHB_error", qerr);
            end
            rd(32'hE8000000); chk("ENG_ID_after_access", q, 32'h4549_5453);
        end
    endtask
    // CPU: sau khi đã kiểm khe ENGINE, dừng clock của PLL neural giả (engine V0.9 mô phỏng tốn ~30 s CPU mỗi ms nhưng không tương tác với chuỗi video);
    // chỉ V2B; các kịch bản không truy cập khe ENGINE nữa.
    task freeze_engine;
        begin
            if (HAS_ENGINE) begin dut.u_clk_rst.u_pll_neural.clk_en = 1'b0; $display("INFO engine clock stopped after the ENGINE slot checks (CPU budget)"); end
        end
    endtask

    // UART tee: TX ra cả U16 và P15, RX của lõi = AND của V16 và N16
    task check_uart_tee;
        begin
            chk("UART_idle_U16", uart2_txd, 1'b1);
            chk("UART_idle_P15", uart2_txd_usb, 1'b1);
            force dut.uart2_tx_w = 1'b0; #50;
            chk("UART_tee_low_U16", uart2_txd, 1'b0);
            chk("UART_tee_low_P15", uart2_txd_usb, 1'b0);
            force dut.uart2_tx_w = 1'b1; #50;
            chk("UART_tee_high_U16", uart2_txd, 1'b1);
            chk("UART_tee_high_P15", uart2_txd_usb, 1'b1);
            release dut.uart2_tx_w;
            uart2_rxd = 1'b1; uart2_rxd_usb = 1'b1; #20; chk("UART_rx_11", dut.u_ae350.UART2_RXD, 1'b1);
            uart2_rxd = 1'b0; uart2_rxd_usb = 1'b1; #20; chk("UART_rx_01_V16_low", dut.u_ae350.UART2_RXD, 1'b0);
            uart2_rxd = 1'b1; uart2_rxd_usb = 1'b0; #20; chk("UART_rx_10_N16_low", dut.u_ae350.UART2_RXD, 1'b0);
            uart2_rxd = 1'b0; uart2_rxd_usb = 1'b0; #20; chk("UART_rx_00", dut.u_ae350.UART2_RXD, 1'b0);
            uart2_rxd = 1'b1; uart2_rxd_usb = 1'b1; #20; chk("UART_rx_back", dut.u_ae350.UART2_RXD, 1'b1);
        end
    endtask

    // chân DDR3 của top mang đúng "chữ ký" của mô hình IP (phát hiện nối nhầm chân): xem ddr3_ip_stub.v
    task check_ddr_pins;
        begin
            chk("DDR_pin_A15_tied_low", ddr_addr[15], 1'b0);
            chk("DDR_pin_addr_signature", ddr_addr[14:0], 15'h2A55);
            chk("DDR_pin_bank_signature", ddr_bank, 3'b101);
            chk("DDR_pin_cs", ddr_cs, 1'b0);
            chk("DDR_pin_ras", ddr_ras, 1'b1);
            chk("DDR_pin_cas", ddr_cas, 1'b0);
            chk("DDR_pin_we", ddr_we, 1'b1);
            chk("DDR_pin_cke", ddr_cke, 1'b1);
            chk("DDR_pin_odt", ddr_odt, 1'b0);
            chk("DDR_pin_reset_n", ddr_reset_n, 1'b1);
            chk("DDR_pin_dm", ddr_dm, 4'b1010);
            chk("DDR_pin_ck", {ddr_ck, ddr_ck_n}, 2'b01);
        end
    endtask

    integer vs_n = 0;
    always @(posedge dut.syn_vs) vs_n = vs_n + 1;
    integer vs_run = -1;                                          // số cạnh vs của màn hình tính tới lúc shell lên RUN
    always @(posedge dut.shell_run_q) if (vs_run < 0) vs_run = vs_n;
    // chính sách AUTO kiểm độc lập ở mỗi lần lấy mẫu của bộ chọn nguồn (cạnh vs của bộ định thời, SRC_MODE = AUTO):
    //   nguồn muốn = (shell không RUN ? THANH MÀU : (camera sẵn sàng ? CAMERA : PRBS)), và nguồn đang dùng bằng nguồn muốn ở nhịp sau
    integer pol_viol = 0, pol_n_nrun = 0, pol_n_nrun_cam = 0, pol_n_prbs = 0, pol_n_cam = 0, pol_in_viol = 0;
    reg [1:0] pol_exp, pol_want;
    reg       pol_chk = 1'b0;
    // đầu vào thô của chính sách (đã ổn định >= 8 nhịp hclk = 160 ns) phải bằng bản đã đồng bộ sang video_clk tại thời điểm lấy mẫu
    reg [7:0] raw_run_s = 8'h00, raw_cam_s = 8'h00;
    always @(posedge dut.exts_hclk) begin
        raw_run_s <= {raw_run_s[6:0], dut.shell_run_q};
        raw_cam_s <= {raw_cam_s[6:0], dut.cam_cfg_done & dut.cam_pclk_alive};
    end
    always @(posedge dut.video_clk) begin
        if (pol_chk) begin
            pol_chk = 1'b0;
            if (dut.u_vid_csr.u_vctl.act_src !== pol_want) pol_viol = pol_viol + 1;
        end
        if (dut.u_vid_csr.u_vctl.vs_rise === 1'b1 && dut.video_timing_resetn === 1'b1 && dut.u_vid_csr.u_vctl.src_mode_v === 2'd0) begin
            pol_exp  = (dut.u_vid_csr.u_vctl.run_v === 1'b0) ? 2'd0 : ((dut.u_vid_csr.u_vctl.cam_ok_v === 1'b1) ? 2'd2 : 2'd1);
            pol_want = dut.u_vid_csr.u_vctl.want;
            if (pol_want !== pol_exp) pol_viol = pol_viol + 1;
            if ((&raw_run_s || ~|raw_run_s) && dut.u_vid_csr.u_vctl.run_v !== raw_run_s[7]) pol_in_viol = pol_in_viol + 1;
            if ((&raw_cam_s || ~|raw_cam_s) && dut.u_vid_csr.u_vctl.cam_ok_v !== raw_cam_s[7]) pol_in_viol = pol_in_viol + 1;
            if (pol_exp == 2'd0) begin pol_n_nrun = pol_n_nrun + 1; if (dut.u_vid_csr.u_vctl.cam_ok_v === 1'b1) pol_n_nrun_cam = pol_n_nrun_cam + 1; end
            if (pol_exp == 2'd1) pol_n_prbs = pol_n_prbs + 1;
            if (pol_exp == 2'd2) pol_n_cam  = pol_n_cam + 1;
            pol_chk = 1'b1;
        end
    end

    // ================================================================== kịch bản boot
    task sc_boot;
        integer i, dt;
        realtime d;
        reg ok;
        begin
            selftest_crc;
            power_up;
            check_registers_early;
            check_engine_slot;
            freeze_engine;
            if (CAM_OFF) begin wr(32'hE8020004, 32'h0); chk_true("CAM_CTRL_write_ok", !qerr); rd(32'hE8020004); chk("CAM_CTRL_readback_off", q, 32'h0); end
            if (CAM_OFF == 0) begin rd(32'hE8020004); chkm("CAM_CTRL_default_CAM_EN", q, 32'h1, 32'h1); end
            check_uart_tee;
            // LED trước khi PLL TMDS/DDR3 sẵn sàng: LED1..3 tắt (tích cực thấp: mức cao), LED4 tắt
            wait_hclk(8);
            chk("LED_boot_run_hdmi_cam_err_off", state_led[4:1], 4'hF);
            chk_true("no_X_on_outputs_so_far", x_viol == 0);

            // ---- khi nào DVI được nhả (TMDS khoá + 2 ms): từ đây bộ định thời video chạy và HDMI phải hiện THANH MÀU vì DDR3 chưa RUN
            wait_status(32'h200, 32'h200, 20000, 12_000_000);
            chk_true("DVI_released_in_time", got_ok);
            vrd(16'h00C);
            chkm("STATUS_dvi_released_tmds_q_not_run", q, 32'h308, 32'h300);
            $display("INFO boot: por_ok at %0.1f us, DVI released (STATUS[9]) seen at %0.1f us", t_por / 1000.0, $realtime / 1000.0);
            if (MAIN_LOCK_CYC >= 25000) begin
                // ddr_rst của lõi DDR3 cao TRƯỚC khi nhả reset lõi (trạng thái reset; dma_clk đã chạy vì PLL đã khoá): không phải sự cố "sau khi nhả", không được vào STICKY[8]
                `DDR.inj_ddr_rst = 1'b1; wait_ns(200_000); `DDR.inj_ddr_rst = 1'b0;
                chk_true("core_not_released_yet_during_ddr_rst_pulse", t_core_rel == 0.0);
                sink_lines(NL, 3_000_000);
                vrd(16'h00C); chkm("STATUS_still_not_run_bars", q, 32'h3008, 32'h0);
                chk_true("sink_bars_before_RUN_pixels", `SINK.cur_pix >= (NL - 1) * H_ACT);
                chk("sink_bars_before_RUN_all_pixels_bars", `SINK.cur_bars, `SINK.cur_pix);
                chk("sink_bars_before_RUN_replication_ok", `SINK.cur_nonrep, 0);
                chk_true("shell_not_RUN_while_bars", dut.shell_state !== 4'h7);
                chk("LED_hdmi_on_run_off", state_led[2:1], 2'b01);
                // định thời dòng đo trên các dòng đầu
                chk("sink_hs_period", `SINK.hs_period, H_TOT);
                chk("sink_hs_width", `SINK.hs_width, H_SY);
                chk("sink_hs_front_porch", `SINK.hs_fp, H_FP);
                chk("sink_line_length_bad_count", `SINK.n_bad_len, 0);
                chk("sink_line_length", `SINK.line_len_max, H_ACT);
            end

            // ---- tới RUN
            wait_status(32'h8, 32'h8, 50000, 20_000_000);
            chk_true("shell_RUN_reached", got_ok);
            wait_hclk(40);
            $display("INFO boot: shell_run_q rose at %0.1f us", t_run / 1000.0);
            vrd(16'h00C);
            chkm("STATUS_run_state7_locks", q, 32'h1FF, 32'h1FF & (32'h10F | 32'h70));
            rd(32'hE801000C); chkm("SYS_STATUS_run", q, 32'h7, 32'h7);
            vrd(16'h014); chk("SHELL_DIAG_no_cause", q[11:8], 4'h0);
            vrd(16'h018); i = q;
            $display("INFO boot: T_LOCK = %0d clk ticks (por_ok -> qualified lock)", i);
            chk_rng("T_LOCK_range", i, MAIN_LOCK_CYC + 100000 + 200, MAIN_LOCK_CYC + 100000 + 400);
            vrd(16'h01C); dt = q;
            $display("INFO boot: T_CALIB = %0d clk ticks (por_ok -> fresh calibration), T_CALIB - T_LOCK = %0d", dt, dt - i);
            chk_rng("T_CALIB_minus_T_LOCK", dt - i, CALIB_CYC / 2, CALIB_CYC / 2 + 700);
            // chuỗi trạng thái của bộ tuần tự
            if (SEQ_MIN) begin
                chk("SEQ_len_MIN", seq_n, 6);
                chk("SEQ_MIN_s0", seq_log[0], 4'h0); chk("SEQ_MIN_s1", seq_log[1], 4'h1); chk("SEQ_MIN_s2", seq_log[2], 4'h2);
                chk("SEQ_MIN_s3", seq_log[3], 4'h4); chk("SEQ_MIN_s4", seq_log[4], 4'h5); chk("SEQ_MIN_s5", seq_log[5], 4'h7);
            end else begin
                chk("SEQ_len_SHELL", seq_n, 8);
                for (i = 0; i < 8; i = i + 1) chk("SEQ_SHELL_state", seq_log[i], i);
            end
            // thời gian: luật khoá 2 ms của DDR3 (100 000 mẫu 50 MHz) và của PLL TMDS
            d = t_core_rel - t_main_lock;
            $display("INFO boot: DDR3 PLL lock -> core reset release = %0.1f us; TMDS lock -> qualified = %0.1f us", d / 1000.0, (t_tmds_q - t_tmds_raw) / 1000.0);
            chk_rng("DDR3_lock_rule_ns", d, 2_000_000, 2_000_000 + 40_000);
            chk_rng("TMDS_lock_rule_ns", t_tmds_q - t_tmds_raw, 2_000_000, 2_000_000 + 400);
            chk_true("DVI_released_after_TMDS_qualified", t_dvi_rel > t_tmds_q);
            chk_true("DVI_replica_equals_wrapper_release", (t_wrap_rel - t_dvi_rel) < 200.0 && (t_dvi_rel - t_wrap_rel) < 200.0);
            chk_true("RUN_after_core_release", t_run > t_core_rel);
            check_ddr_pins;
            chk("LED_run_on", state_led[1], 1'b0);
            begin : xclk_chk
                integer xn0;
                xn0 = xclk_n; wait_ns(10_000);
                chk_rng("XCLK_24MHz_edges_in_10us", xclk_n - xn0, 235, 245);
            end

            // ---- AUTO: thanh màu cho tới cạnh vs đầu tiên sau RUN, rồi PRBS
            if (!SMALL) begin vrd(16'h00C); chkm("SRC_still_BARS_in_frame_of_RUN", q, 32'h3000, 32'h0000); end   // khung 16,7 ms: cạnh vs kế tiếp còn xa; ở khung thu nhỏ (26 us) đã qua nhiều cạnh vs
            wait_vs(1); wait_ns(3000);
            vrd(16'h00C); chkm("SRC_PRBS_after_next_vs", q, 32'h3000, 32'h1000);
            // khung hoàn chỉnh đầu tiên (kết thúc ở chính cạnh vs này; ở hình học thật đó là khung thanh màu): toàn khung là thanh màu, đúng định thời 720p
            chk("sink_first_frame_pixels", `SINK.last_pix, NWORD);
            if (!SMALL) chk("sink_first_frame_all_bars", `SINK.last_bars, NWORD);
            chk("sink_first_frame_replication", `SINK.last_nonrep, 0);
            chk("sink_first_frame_lines", `SINK.last_lines, V_ACT);
            chk("sink_first_frame_hs_count", `SINK.last_hs, V_TOT);
            chk("sink_vs_width_clocks", `SINK.vs_width, V_SY * H_TOT);
            chk("sink_first_frame_clocks", `SINK.last_frame_clks, H_TOT * V_TOT);
            chk_rng("sink_first_frame_ns_x10", $rtoi(`SINK.last_frame_ns * 10.0), $rtoi(H_TOT * V_TOT * PIX_NS * 10.0 * 0.999), $rtoi(H_TOT * V_TOT * PIX_NS * 10.0 * 1.001));
            chk_rng("sink_serial_per_pixel_x1000", $rtoi(`SINK.last_ser_frame * 1000.0 / (H_TOT * V_TOT)), 4990, 5010);
            chk("sink_line_length_bad_count_frame", `SINK.n_bad_len, 0);
            // khung kế (hiển thị phần ghi dở của khung đầu): chỉ quan sát; khung sau nữa phải là PRBS đầy đủ
            wait_vs(1); wait_ns(3000);
            sink_lines(NL, 4_000_000);
            chk("sink_PRBS_live_pixels_match", `SINK.cur_prbs, `SINK.cur_pix);
            chk_true("sink_PRBS_live_enough_pixels", `SINK.cur_pix >= (NL - 1) * H_ACT);
            chk("sink_PRBS_live_replication", `SINK.cur_nonrep, 0);
            vrd(16'h00C); chkm("SRC_PRBS_stable", q, 32'h3000, 32'h1000);
            vrd(16'h020); chk_true("VIN_FRAMES_advance", q >= 2);
            vrd(16'h024); chk_true("VOUT_FRAMES_advance", q >= 2);
            vchk("STICKY_clean_after_boot", 16'h010, 32'h0);      // gồm STICKY[8]: ddr_rst trước khi nhả reset lõi không bị ghi
            chk("source_mux_change_outside_vs_edge", mux_viol, 0);
            chk_true("source_mux_changed_at_vs", mux_changes >= 1);
            chk("AUTO_policy_violations", pol_viol, 0);
            chk("AUTO_policy_inputs_vs_raw_levels", pol_in_viol, 0);
            chk_true("AUTO_sampled_not_RUN_and_PRBS", pol_n_nrun >= 1 && pol_n_prbs >= 1);
            // LED: heartbeat ép từng mức; HDMI, RUN bật, camera tắt, lỗi tắt
            force dut.hb_cnt = 25'h1000000; wait_hclk(8);
            chk("LED_map_hb_high", state_led, led_exp(1, 1, 1, 0, 0));
            force dut.hb_cnt = 25'h0; wait_hclk(8);
            chk("LED_map_hb_low", state_led, led_exp(0, 1, 1, 0, 0));
            release dut.hb_cnt;
            wr(32'hE8010018, 32'h0000_0100 | 32'h15); wait_hclk(8);
            chk("LED_override_wins", state_led, led_inv(5'b10101));
            wr(32'hE8010018, 32'h0); wait_hclk(8);
            // không có X, TMDS N đảo P, chân DDR3, DDR3 không bị ghi/đọc sai
            chk("no_X_on_outputs", x_viol, 0);
            chk("tmds_N_is_inverse_of_P", tmds_viol, 0);
            check_ddr_pins;
            chk("native_oob_or_misaligned", `NAT.n_oob + `NAT.n_misal + `NAT.n_bad_cmd + `NAT.n_mask_nz + `NAT.n_end_bad, 0);
            chk("vfb_unexpected_returns", `VFB.n_rd_unexp + `VFB.n_rf_over, 0);
            vrd(16'h06C); chk("PERF_mon_flags_clear", q, 0);
            vrd(16'h070); chk("PERF_mon_obs_clear", q, 0);
            // PLL neural mất khoá (chỉ miền neural reset; AHB, video, DDR3 không bị ảnh hưởng): LED0 tắt dù nhịp tim đang cao, SYS.STATUS[1:0] = {neural 0, AE350 1}
            force dut.hb_cnt = 25'h1000000;
            dut.u_clk_rst.u_pll_neural.lock_kill = 1'b1; wait_ns(500);
            chk("LED0_off_when_only_AE350_PLL_locked", state_led[0], 1'b1);
            rd(32'hE801000C); chkm("SYS_STATUS_neural_lock_lost_AE350_locked", q, 32'h3, 32'h1);
            dut.u_clk_rst.u_pll_neural.lock_kill = 1'b0; wait_ns(500);
            release dut.hb_cnt;
            vrd(16'h050); chk_true("PERF_lat_min_sampled", q != 32'hFFFF);
        end
    endtask

    // ================================================================== tiện ích cho các kịch bản còn lại
    integer FRAME_NS;
    initial FRAME_NS = $rtoi(H_TOT * V_TOT * PIX_NS);

    task wait_run(input integer max_ns);
        begin wait_status(32'h8, 32'h8, 50000, max_ns); chk_true("shell_RUN_reached", got_ok); end
    endtask
    // thăm dò LOOP_CNT tới khi số khớp >= nmatch, hoặc có lệch, hoặc quá hạn
    integer wl_vs = 0;                                            // vs_n lúc wait_loop thấy điều kiện
    task wait_loop(input integer nmatch, input integer max_ns);
        integer t, pstep;
        begin
            t = 0; got_ok = 1'b0; pstep = SMALL ? 300 : 50000;     // khung thu nhỏ chỉ 26 us: thăm dò mịn để biết lần so sánh rơi vào khung nào
            while (!got_ok && t < max_ns) begin
                vrd(16'h030);
                if (q[15:0] >= nmatch || q[31:16] != 0) begin got_ok = 1'b1; wl_vs = vs_n; end else begin #(pstep); t = t + pstep; end
            end
            chk_true("loop_condition_reached", got_ok);
        end
    endtask

    // CRC tham chiếu của khung PRBS đúng và của khung có MỘT từ bị XOR (tiêm lỗi của VFB)
    reg [31:0] crc_ref_prbs_fault = 32'd0;
    task compute_prbs_crcs(input integer pix, input [15:0] xm);
        integer k; reg [15:0] sr, w; reg [31:0] c, cf;
        begin
            sr = 16'hACE1; c = 32'hFFFFFFFF; cf = 32'hFFFFFFFF;
            for (k = 0; k < NWORD; k = k + 1) begin
                w = sr;
                c  = crc_w16(c, w);
                if (k == pix) w = w ^ xm;
                cf = crc_w16(cf, w);
                sr = {sr[0] ^ sr[2] ^ sr[3] ^ sr[5], sr[15:1]};
            end
            crc_ref_prbs = ~c; crc_ref_prbs_fault = ~cf;
        end
    endtask

    // các dòng 0..n-1 của khung màn hình đã ghi (rec_req) phải bằng mẫu của camera (RGB565 -> RGB888 nhân bản MSB)
    task check_cam_lines(input integer nlines);
        integer x, y, bad;
        reg [23:0] e, g;
        begin
            bad = 0;
            for (y = 0; y < nlines; y = y + 1)
                for (x = 0; x < H_ACT; x = x + 1) begin
                    e = rgb888_of(u_dvp.pat(x, y));
                    g = `SINK.fb_px(x, y);
                    if (g !== e) begin bad = bad + 1; if (bad <= 4) $display("   camera pixel (%0d,%0d): got %06h expected %06h", x, y, g, e); end
                end
            chk("camera_lines_at_HDMI_mismatches", bad, 0);
        end
    endtask

    // ================================================================== kịch bản loop: PRBS qua VFB + DDR3, so với CRC tham chiếu
    localparam integer LOOP_VS_LO = 1, LOOP_VS_HI = 2;           // đo ở bản chưa đột biến (xem run_v2_sim.sh): lần so sánh đầu tiên sau IGN_FRAMES + 1..2 cạnh vs kể từ RUN
    task sc_loop;
        integer m1, m2, vi, vo;
        reg [31:0] ci, co;
        begin
            selftest_crc; compute_prbs_crcs(0, 16'h0);
            power_up;
            check_engine_slot; freeze_engine;
            vwr(16'h008, 32'h16);                                   // SRC_MODE = PRBS, LOOP_EN, MON_EN
            vchk("CTRL_readback_0x16", 16'h008, 32'h16);
            if (CAM_OFF) wr(32'hE8020004, 32'h0);
            wait_run(20_000_000);
            wait_loop(1, (IGN_FRAMES + 3) * FRAME_NS + 8_000_000);
            $display("INFO loop: first compare seen %0d display vs edges after RUN (IGN_FRAMES=%0d)", wl_vs - vs_run, IGN_FRAMES);
            chk_rng("LOOP_first_compare_after_IGN_FRAMES_vs_edges", wl_vs - vs_run, IGN_FRAMES + LOOP_VS_LO, IGN_FRAMES + LOOP_VS_HI);
            vrd(16'h030); m1 = q[15:0];
            $display("INFO loop: first compare seen at %0.3f ms, LOOP_CNT=%08h (IGN_FRAMES=%0d)", $realtime / 1.0e6, q, IGN_FRAMES);
            if (SMALL) chk_true("LOOP_matches_ge_1", m1 >= 1); else chk("LOOP_first_compare_matches", m1, 1);
            chk("LOOP_mismatches_zero", q[31:16], 0);
            vchk("STICKY_clean_in_loop", 16'h010, 32'h0);
            vrd(16'h028); ci = q; vrd(16'h02C); co = q;
            $display("INFO loop: CRC_IN=%08h CRC_OUT=%08h reference=%08h", ci, co, crc_ref_prbs);
            chk("CRC_IN_equals_reference", ci, crc_ref_prbs);
            chk("CRC_OUT_equals_reference", co, crc_ref_prbs);
            vchk("VIN_WORDS_full_frame", 16'h074, NWORD);
            vchk("VOUT_WORDS_full_frame", 16'h078, NWORD);
            vrd(16'h020); vi = q; vrd(16'h024); vo = q;
            $display("INFO loop: VIN_FRAMES=%0d VOUT_FRAMES=%0d", vi, vo);
            chk_true("VIN_VOUT_frames_close", vi >= IGN_FRAMES + 1 && vo >= IGN_FRAMES + 1 && (vi - vo) <= 1 && (vo - vi) <= 1);
            vchkm("STATUS_PRBS_and_run", 16'h00C, 32'h300F, 32'h100F);
            chk("LED_error_off", state_led[4], 1'b1);
            if (IGN_FRAMES <= 2) begin
                wait_loop(m1 + 1, 3 * FRAME_NS);
                vrd(16'h030); m2 = q[15:0];
                if (SMALL) chk_true("LOOP_matches_grow", m2 > m1); else chk("LOOP_matches_grow_by_one", m2, m1 + 1);
                chk("LOOP_mismatches_still_zero", q[31:16], 0);
                vrd(16'h028); ci = q; vrd(16'h02C); co = q;
                chk("CRC_IN_still_reference", ci, crc_ref_prbs);
                chk("CRC_OUT_still_reference", co, crc_ref_prbs);
                vchk("STICKY_clean_after_2nd_compare", 16'h010, 32'h0);
            end
            vrd(16'h06C); chk("PERF_mon_flags_clear", q, 0);
            chk("native_oob_or_misaligned", `NAT.n_oob + `NAT.n_misal + `NAT.n_bad_cmd + `NAT.n_mask_nz + `NAT.n_end_bad, 0);
            chk("vfb_drops_and_underruns_after_start", `VFB.n_drop_full + `VFB.n_drop_img + `VFB.n_rf_over + `VFB.n_rd_unexp, 0);
            chk("source_mux_change_outside_vs_edge", mux_viol, 0);
            chk("no_X_on_outputs", x_viol, 0);
        end
    endtask

    // ================================================================== kịch bản fault: tiêm lỗi trong VFB, cờ FIFO, CLR
    // đứng ở giữa vùng hình ảnh tích cực của một khung (còn >= 12 dòng): cờ FIFO của VFB chỉ được thu khi de = 1; khung thu nhỏ luôn đợi khung kế
    task align_active;
        begin
            if (SMALL || `SINK.lines > V_ACT - 12) begin wait_vs(1); wait_ns(2000); end     // sau cạnh vs bộ đếm dòng của màn hình còn giữ giá trị của khung trước: đợi nó về 0
            sink_lines(NL, 4_000_000);
        end
    endtask
    task sc_fault;
        integer fp, inj_ns;
        reg [31:0] ci, co;
        begin
            selftest_crc;
            fp = NWORD / 2 + 37;
            compute_prbs_crcs(fp, 16'h0400);
            power_up;
            check_engine_slot; freeze_engine;
            vwr(16'h008, 32'h16);
            if (CAM_OFF) wr(32'hE8020004, 32'h0);
            `VFB.fault_en = 1'b1; `VFB.fault_pix = fp; `VFB.fault_xor = 16'h0400; `VFB.fault_drop = 1'b0;
            wait_run(20_000_000);
            // cờ FIFO của VFB chỉ được thu sau khi shell RUN và hai khung đã qua: đợi hai cạnh vs rồi giữa khung tiêm mức đầy rồi mức rỗng
            wait_vs(2); wait_ns(2000);
            sink_lines(NL, 4_000_000);
            inj_ns = 3 * H_TOT * 14;
            `VFB.inj_full = 1'b1; wait_ns(inj_ns); `VFB.inj_full = 1'b0; wait_ns(2000);
            `VFB.inj_empty = 1'b1; wait_ns(inj_ns); `VFB.inj_empty = 1'b0; wait_ns(2000);
            vrd(16'h010);
            $display("INFO fault: STICKY after FIFO-flag injection = %03h", q);
            chkm("STICKY_vin_fifo_full_set", q, 32'h1, 32'h1);
            chkm("STICKY_vout_fifo_empty_set", q, 32'h2, 32'h2);
            if (!SMALL) chkm("STICKY_no_loop_mismatch_yet", q, 32'h40, 32'h0);     // khung thu nhỏ (26 us): lần so sánh đầu đã xảy ra từ lâu
            chk("LED_error_on_after_flags", state_led[4], 1'b0);
            // tới lần so sánh vòng đầu tiên: khung ra có một điểm ảnh sai
            wait_loop(1, (IGN_FRAMES + 3) * FRAME_NS + 8_000_000);
            vrd(16'h030);
            $display("INFO fault: LOOP_CNT=%08h at %0.3f ms", q, $realtime / 1.0e6);
            if (SMALL) chk_true("LOOP_mismatches_ge_1", q[31:16] >= 1); else chk("LOOP_one_mismatch", q[31:16], 1);
            chk("LOOP_no_match_yet", q[15:0], 0);
            vchkm("STICKY_loop_mismatch_set", 16'h010, 32'h43, 32'h43);
            vrd(16'h028); ci = q; vrd(16'h02C); co = q;
            $display("INFO fault: CRC_IN=%08h CRC_OUT=%08h reference clean=%08h faulty=%08h", ci, co, crc_ref_prbs, crc_ref_prbs_fault);
            chk("CRC_IN_unaffected_by_fault", ci, crc_ref_prbs);
            chk("CRC_OUT_is_one_bad_pixel_frame", co, crc_ref_prbs_fault);
            chk_true("CRC_OUT_differs_from_IN", co != ci);
            vchk("VIN_WORDS_full_frame", 16'h074, NWORD);
            vchk("VOUT_WORDS_full_frame", 16'h078, NWORD);
            chk("LED_error_on_after_mismatch", state_led[4], 1'b0);
            // CLR (ghi CTRL.CLR cùng giá trị cũ): đọc lại CTRL, rồi mọi bộ đếm, cờ dính, CRC về 0 và LED lỗi tắt
            if (SMALL) begin `VFB.fault_en = 1'b0; wait_vs(4); end
            vclr(5'h16);
            wait_ns(4000);
            vchk("CTRL_readback_CLR_reads_zero", 16'h008, 32'h16);
            vchk("STICKY_after_CLR", 16'h010, 32'h0);
            vchk("LOOP_after_CLR", 16'h030, 32'h0);
            vchk("VIN_after_CLR", 16'h020, 32'h0);
            vchk("VOUT_after_CLR", 16'h024, 32'h0);
            vchk("CRC_IN_after_CLR", 16'h028, 32'h0);
            vchk("CRC_OUT_after_CLR", 16'h02C, 32'h0);
            vchk("VIN_WORDS_after_CLR", 16'h074, 32'h0);
            wait_hclk(8);
            chk("LED_error_off_after_CLR", state_led[4], 1'b1);
            // hết lỗi: lần so sánh kế tiếp khớp trở lại
            `VFB.fault_en = 1'b0;
            if (SMALL) begin vclr(5'h16); wait_ns(4000); end
            wait_loop(1, 4 * FRAME_NS);
            vrd(16'h030);
            $display("INFO fault: after fault removal LOOP_CNT=%08h at %0.3f ms", q, $realtime / 1.0e6);
            chk_true("LOOP_match_after_fault_removed", q[15:0] >= 1);
            chk("LOOP_no_mismatch_after_removed", q[31:16], 0);
            vchk("STICKY_clean_after_removed", 16'h010, 32'h0);
            vrd(16'h028); ci = q; vrd(16'h02C); co = q;
            chk("CRC_IN_back_to_reference", ci, crc_ref_prbs);
            chk("CRC_OUT_back_to_reference", co, crc_ref_prbs);
            chk("LED_error_off_at_end", state_led[4], 1'b1);
            // mỗi cờ FIFO đơn lẻ chỉ đặt đúng bit STICKY của nó (loop khớp, không có lỗi khác): STICKY[6] không lẫn với cờ FIFO
            vclr(5'h16); wait_ns(4000);
            vchk("STICKY_clean_before_single_flags", 16'h010, 32'h0);
            align_active;
            `VFB.inj_empty = 1'b1; wait_ns(3 * H_TOT * 14); `VFB.inj_empty = 1'b0; wait_ns(2000);
            vchk("STICKY_only_vout_fifo_empty", 16'h010, 32'h2);
            vclr(5'h16); wait_ns(4000);
            align_active;
            `VFB.inj_full = 1'b1; wait_ns(3 * H_TOT * 14); `VFB.inj_full = 1'b0; wait_ns(2000);
            vchk("STICKY_only_vin_fifo_full", 16'h010, 32'h1);
            vclr(5'h16); wait_ns(4000);
            vchk("STICKY_clean_after_single_flags", 16'h010, 32'h0);
        end
    endtask

    // ================================================================== kịch bản perf: chế độ sẵn sàng của DDR3 và bộ đếm PERF
    integer pm_dw, pm_c0, pm_lead, pm_coinc, pm_lag, pm_other, pm_sum;
    task perf_mode(input integer m, input [8*12-1:0] nm);
        begin
            `NAT.mode = m;
            wait_ns(5000);
            vclr(5'h10);
            pm_c0 = `NAT.n_wr_commit;
            wait_ns(300_000);
            `NAT.stall_all = 1'b1;                       // đóng băng lưu lượng để đọc một ảnh chụp nhất quán
            wait_ns(3000);
            vrd(16'h040); pm_lead = q; vrd(16'h044); pm_coinc = q; vrd(16'h048); pm_lag = q; vrd(16'h04C); pm_other = q;
            pm_dw = `NAT.n_wr_commit - pm_c0;
            `NAT.stall_all = 1'b0;
            pm_sum = pm_lead + pm_coinc + pm_lag + pm_other;
            $display("INFO perf mode %0s: model pairs=%0d, skew lead/coinc/lag/other = %0d/%0d/%0d/%0d", nm, pm_dw, pm_lead, pm_coinc, pm_lag, pm_other);
            chk_true("PERF_pairs_seen", pm_dw >= 100);
            chk_rng("PERF_sum_equals_model_pairs", pm_sum, pm_dw - 3, pm_dw + 1);
        end
    endtask
    task sc_perf;
        integer c0, n0, cnt, mn, mx, sm, wc, wr_, ww;
        begin
            selftest_crc;
            power_up;
            check_engine_slot; freeze_engine;
            if (CAM_OFF) wr(32'hE8020004, 32'h0);
            wait_run(20_000_000);
            // lưu lượng DDR3 thật của VFB đã chạy
            begin : wt
                integer t; t = 0;
                while (`NAT.n_wr_commit < 200 && t < 12_000_000) begin #20000; t = t + 20000; end
            end
            chk_true("DDR3_write_traffic_started", `NAT.n_wr_commit >= 200);
            chk_true("DDR3_read_traffic_started", `NAT.n_rd_cmd >= 100);
            vchk("PERF_WIN_LOG2_reads_param", 16'h07C, WIN_LOG2);
            // độ lệch giữa lệnh ghi và dữ liệu ghi theo từng chế độ sẵn sàng của mô hình DDR3
            perf_mode(1, "coincident");
            chk("skew_COINC_lead_zero", pm_lead, 0);  chk("skew_COINC_lag_zero", pm_lag, 0);  chk("skew_COINC_other_zero", pm_other, 0);
            perf_mode(2, "data_leads");
            chk("skew_LEAD_coinc_zero", pm_coinc, 0); chk("skew_LEAD_lag_zero", pm_lag, 0);   chk("skew_LEAD_other_zero", pm_other, 0);
            perf_mode(3, "data_lags");
            chk("skew_LAG_lead_zero", pm_lead, 0);    chk("skew_LAG_coinc_zero", pm_coinc, 0); chk("skew_LAG_other_zero", pm_other, 0);
            perf_mode(4, "skew_plus3");
            chk("skew_OTHER_lead_zero", pm_lead, 0);  chk("skew_OTHER_coinc_zero", pm_coinc, 0); chk("skew_OTHER_lag_zero", pm_lag, 0);
            perf_mode(0, "random");
            chk_true("skew_RANDOM_all_classes_seen", pm_lead > 0 && pm_coinc > 0 && pm_lag > 0 && pm_other > 0);
            // độ trễ đọc: cố định 12 nhịp, rồi khoảng 9..21
            `NAT.mode = 0; `NAT.lat_min = 12; `NAT.lat_max = 12;
            wait_ns(5000); vclr(5'h10); wait_ns(300_000);
            vrd(16'h050); mn = q; vrd(16'h054); mx = q; vrd(16'h058); sm = q; vrd(16'h05C); cnt = q;
            $display("INFO perf: fixed latency 12: min=%0d max=%0d sum=%0d cnt=%0d", mn, mx, sm, cnt);
            chk("LAT_MIN_fixed_12", mn, 12); chk("LAT_MAX_fixed_12", mx, 12); chk_true("LAT_CNT_seen", cnt >= 10); chk("LAT_SUM_is_12_x_CNT", sm, 12 * cnt);
            `NAT.lat_min = 9; `NAT.lat_max = 21;
            wait_ns(5000); vclr(5'h10); wait_ns(300_000);
            vrd(16'h050); mn = q; vrd(16'h054); mx = q; vrd(16'h058); sm = q; vrd(16'h05C); cnt = q;
            $display("INFO perf: latency 9..21: min=%0d max=%0d sum=%0d cnt=%0d", mn, mx, sm, cnt);
            chk_true("LAT_range_min", mn >= 9 && mn <= mx); chk_true("LAT_range_max", mx <= 21);
            chk_true("LAT_avg_in_range", cnt >= 10 && sm >= 9 * cnt && sm <= 21 * cnt);
            // CLR xoá mọi thống kê (kể cả khi đang có lưu lượng nếu DDR3 tạm ngừng nhận): ngừng DDR3 vài us rồi CLR
            `NAT.stall_all = 1'b1; wait_ns(3000);
            vclr(5'h10); wait_ns(3000);
            vchk("PERF_LAT_CNT_after_CLR", 16'h05C, 32'h0);
            vchk("PERF_LAT_MIN_after_CLR", 16'h050, 32'hFFFF);
            vchk("PERF_LAT_MAX_after_CLR", 16'h054, 32'h0);
            vchk("PERF_SKEW_COINC_after_CLR", 16'h044, 32'h0);
            vchk("PERF_WIN_RD_after_CLR", 16'h060, 32'h0);
            vchk("PERF_WIN_CNT_after_CLR", 16'h068, 32'h0);
            `NAT.stall_all = 1'b0;
            // MON_EN = 0 đóng băng bộ đếm; MON_EN = 1 chạy lại
            `NAT.mode = 0; `NAT.lat_min = 9; `NAT.lat_max = 21;
            wait_ns(200_000);
            vwr(16'h008, 32'h00);                        // MON_EN = 0
            wait_ns(3000);
            vrd(16'h05C); cnt = q; vrd(16'h044); sm = q;
            wait_ns(200_000);
            vrd(16'h05C); chk("MON_EN_off_LAT_CNT_frozen", q, cnt);
            vrd(16'h044); chk("MON_EN_off_SKEW_frozen", q, sm);
            vwr(16'h008, 32'h10);                        // MON_EN = 1
            wait_ns(200_000);
            vrd(16'h05C); chk_true("MON_EN_on_LAT_CNT_advances", q > cnt);
            // cửa sổ lệnh (WIN_LOG2 nhỏ): sau 1,4 ms đã hoàn tất >= 2 cửa sổ
            vclr(5'h10); wait_ns(1_400_000);
            vrd(16'h068); wc = q; vrd(16'h060); wr_ = q; vrd(16'h064); ww = q;
            $display("INFO perf: window count=%0d, last window reads=%0d writes=%0d (window = 2^%0d cycles)", wc, wr_, ww, WIN_LOG2);
            chk_true("WIN_CNT_ge_2", wc >= 2);
            chk_true("WIN_RD_WR_plausible", (wr_ + ww) >= 100 && (wr_ + ww) <= (1 << WIN_LOG2));
            // cờ giao thức và quan sát sạch sau toàn bộ lưu lượng
            vchk("PERF_MON_FLAGS_clear", 16'h06C, 32'h0);
            vchk("PERF_MON_OBS_clear", 16'h070, 32'h0);
            vchkm("STICKY_raw_UI_protocol_clear", 16'h010, 32'h80, 32'h0);
            chk("native_oob_or_misaligned", `NAT.n_oob + `NAT.n_misal + `NAT.n_bad_cmd + `NAT.n_mask_nz + `NAT.n_end_bad + `NAT.n_wc_over + `NAT.n_wd_over, 0);
            // ép BARS khi DDR3 và VFB KHỎE: màn hình hiện thanh màu (không phải PRBS) từ cạnh vs kế tiếp, VFB vẫn được nuôi
            vwr(16'h008, 32'h11);
            wait_vs(1); wait_ns(3000);
            vchkm("STATUS_forced_BARS_healthy_DDR3", 16'h00C, 32'h300F, 32'h000F);
            sink_lines(NL, 4_000_000);
            chk("forced_BARS_live_pixels_enough", `SINK.cur_pix >= (NL - 1) * H_ACT, 1'b1);
            chk("forced_BARS_live_all_bars", `SINK.cur_bars, `SINK.cur_pix);
            chk("VFB_still_fed_in_BARS_mode", `VFB.vin_frames >= 1, 1'b1);
            chk("no_X_on_outputs", x_viol, 0);
            chk("source_mux_change_outside_vs_edge", mux_viol, 0);
            chk("AUTO_policy_violations", pol_viol, 0);
            // đường cờ giao thức tới thanh ghi: ép wr_data_mask != 0 trên đường ghi (flags[3]) -> PERF.MON_FLAGS = 08, STICKY[7], LED4; ép một nhịp dữ liệu đọc
            // không có lệnh (obs[1]) khi DDR3 đã ngừng nhận lệnh và hết lệnh đọc đang chờ -> PERF.MON_OBS = 02; CLR xoá
            vclr(5'h10); wait_ns(3000);
            vchk("PERF_MON_FLAGS_clean_before_injection", 16'h06C, 32'h0);
            `VFB.inj_mask = 1'b1; wait_ns(60_000); `VFB.inj_mask = 1'b0; wait_ns(3000);
            vrd(16'h06C); chk("PERF_MON_FLAGS_only_mask_nonzero", q, 32'h8);
            vchkm("STICKY_protocol_error_bit", 16'h010, 32'h80, 32'h80);
            chk("LED_error_on_after_protocol_flag", state_led[4], 1'b0);
            `NAT.stall_all = 1'b1; wait_ns(5000);
            `NAT.inj_rd = 1'b1; wait_ns(3000);
            `NAT.stall_all = 1'b0;
            vrd(16'h070); chk("PERF_MON_OBS_only_unrequested_read_data", q, 32'h2);
            vrd(16'h06C); chk("PERF_MON_FLAGS_not_changed_by_obs", q, 32'h8);
            vclr(5'h10); wait_ns(3000);
            vchk("PERF_MON_FLAGS_after_CLR", 16'h06C, 32'h0);
            vchk("PERF_MON_OBS_after_CLR", 16'h070, 32'h0);
            vchkm("STICKY_protocol_error_after_CLR", 16'h010, 32'h80, 32'h0);
            // lưu lượng KHÔNG đối xứng (phá hoại, nên đứng cuối): DDR3 bỏ dữ liệu đọc nên VFB dừng đọc sau tối đa 256 beat treo, còn ghi vẫn tiếp diễn:
            // cửa sổ lệnh phải có WIN_WR lớn và WIN_RD ~ 0 (kiểm hai thanh ghi không bị hoán đổi; lưu lượng đọc/ghi thường ngày bằng nhau nên không phân biệt được)
            `NAT.drop_reads = 1'b1;
            vclr(5'h10); wait_ns(2_000_000);
            vrd(16'h068); wc = q; vrd(16'h060); wr_ = q; vrd(16'h064); ww = q;
            $display("INFO perf: asymmetric traffic (read data dropped): window count=%0d, last window reads=%0d writes=%0d", wc, wr_, ww);
            chk_true("WIN_asymmetric_writes_continue_reads_stop", wc >= 2 && wr_ <= 300 && ww >= 4 * (wr_ + 1));
        end
    endtask

    // ================================================================== kịch bản nordy: DDR3 không bao giờ sẵn sàng -> HDMI luôn có thanh màu
    task sc_nordy;
        begin
            selftest_crc;
            power_up;
            check_engine_slot; freeze_engine;
            if (CAM_OFF) wr(32'hE8020004, 32'h0);
            wait_status(32'h200, 32'h200, 20000, 12_000_000);
            chk_true("DVI_released", got_ok);
            sink_lines(NL, 4_000_000);
            chk_true("bars_pixels_seen", `SINK.cur_pix >= (NL - 1) * H_ACT);
            chk("bars_live_all_pixels_bars", `SINK.cur_bars, `SINK.cur_pix);
            wait_ns(3 * 1000 * 1000);                    // 3 ms nữa: shell đã tới CALIB_WAIT và ở lại đó
            vrd(16'h00C);
            chkm("STATUS_not_run_not_fresh", q, 32'h000C, 32'h0);
            chkm("STATUS_state5_CALIB_WAIT", q, 32'h00F0, 32'h0050);
            chkm("STATUS_qualified_lock_tmds", q, 32'h0102, 32'h0102);
            chkm("STATUS_source_BARS", q, 32'h3000, 32'h0000);
            vrd(16'h018); chk_true("T_LOCK_recorded", q != 0);
            vchk("T_CALIB_never", 16'h01C, 32'h0);
            rd(32'hE801000C); chkm("SYS_STATUS_no_run", q, 32'h4, 32'h0);
            chk("LED_run_off", state_led[1], 1'b1);
            chk("DDR3_never_calibrated", `DDR.init_calib_complete, 1'b0);
            chk("VFB_issued_no_commands", `VFB.n_wr_beats + `VFB.n_rd_cmds, 0);
            // một khung đầy đủ của thanh màu rồi kiểm lại ở khung kế (AUTO không bao giờ cho màn hình đen)
            wait_vs(1); wait_ns(3000);
            chk("full_frame_all_bars", `SINK.last_bars, NWORD);
            chk("full_frame_no_black_screen", `SINK.last_zero < NWORD, 1'b1);
            chk("full_frame_timing", `SINK.last_frame_clks, H_TOT * V_TOT);
            vchkm("STATUS_source_still_BARS", 16'h00C, 32'h3000, 32'h0000);
            // chế độ ép PRBS khi DDR3 chết: màn hình đen (đã biết, ghi trong tài liệu: chỉ AUTO có dự phòng)
            vwr(16'h008, 32'h12);
            wait_vs(1); wait_ns(3000);
            vchkm("STATUS_forced_PRBS", 16'h00C, 32'h3000, 32'h1000);
            sink_lines(NL, 4_000_000);
            chk("forced_PRBS_with_dead_DDR_is_black", `SINK.cur_zero, `SINK.cur_pix);
            // ép BARS: thanh màu ngay cả khi DDR3 chết (bản hình học thật bỏ bước này để tiết kiệm một khung; ép BARS khi DDR3 KHỎE được kiểm ở kịch bản perf)
            if (SMALL) begin
                vwr(16'h008, 32'h11);
                wait_vs(1); wait_ns(3000);
                vchkm("STATUS_forced_BARS", 16'h00C, 32'h3000, 32'h0000);
                sink_lines(NL, 4_000_000);
                chk("forced_BARS_live_all_bars", `SINK.cur_bars, `SINK.cur_pix);
            end
            vchk("STICKY_clean_without_DDR", 16'h010, 32'h0);
            chk("no_X_on_outputs", x_viol, 0);
            chk("source_mux_change_outside_vs_edge", mux_viol, 0);
        end
    endtask

    // ================================================================== kịch bản cam: camera thật qua cầu -> VFB -> DDR3 -> HDMI
    task sc_cam;
        integer i, fa, fb, vi0, vi1, nr, r, c, vs_clr;
        reg [31:0] ci, sum;
        begin
            selftest_crc; compute_cam_crc;
            power_up;
            check_engine_slot; freeze_engine;
            vchk("CTRL_default", 16'h008, 32'h10);
            rd(32'hE8020004); chkm("CAM_CTRL_default_CAM_EN", q, 32'h1, 32'h1);
            // camera được cấu hình bằng bảng SCCB thật (CAM_SIM_FAST): cam_cfg_done và PCLK sống ở khoảng 25,0 ms mô phỏng, tức ~21 ms sau khi camera được nhả (khoá PLL chính đạt chuẩn ở ~4,0 ms)
            wait_status(32'hC00, 32'hC00, 200000, 45_000_000);
            chk_true("camera_cfg_done_and_pclk_alive", got_ok);
            $display("INFO cam: cam_cfg_done and PCLK alive seen at %0.3f ms (SCCB transactions so far: %0d)", $realtime / 1.0e6, sc_tx);
            rd(32'hE8020008);
            chkm("CAM_STATUS_cfg_done", q, 32'h1, 32'h1);
            chkm("CAM_STATUS_no_cfg_error", q, 32'h2, 32'h0);
            chkm("CAM_STATUS_power_state_RUN", q, 32'hC, 32'hC);
            chkm("CAM_STATUS_pclk_alive", q, 32'h100, 32'h100);
            rd(32'hE802001C); chk_rng("CAM_PCLK_KHZ", q, 80000, 88000);
            chk_true("SCCB_table_written", sc_tx >= 250);
            chk("SCCB_no_extra_error", u_sccb.n_start >= u_sccb.n_stop, 1'b1);
            rd(32'hE801000C); chkm("SYS_STATUS_camera_alive", q, 32'h8, 32'h8);
            wait_hclk(10);
            chk("LED_camera_on", state_led[3], 1'b0);
            // chính sách nguồn: camera sẵn sàng mà shell chưa RUN -> vẫn thanh màu
            wait_run(60_000_000);
            $display("INFO cam: shell RUN at %0.3f ms; AUTO samples so far: not-RUN %0d (of which camera ready %0d), PRBS %0d, CAMERA %0d, violations %0d",
                     t_run / 1.0e6, pol_n_nrun, pol_n_nrun_cam, pol_n_prbs, pol_n_cam, pol_viol);
            chk_true("AUTO_sampled_camera_ready_but_not_RUN", pol_n_nrun_cam >= 1);
            // cạnh vs kế tiếp: AUTO chuyển sang CAMERA
            wait_vs(1); wait_ns(3000);
            vchkm("STATUS_source_CAMERA", 16'h00C, 32'h3000, 32'h2000);
            vchkm("STATUS_cam_bits", 16'h00C, 32'hC00, 32'hC00);
            chk_true("AUTO_sampled_RUN_and_camera_ready", pol_n_cam >= 1);
            chk("AUTO_policy_violations", pol_viol, 0);
            chk("AUTO_policy_inputs_vs_raw_levels", pol_in_viol, 0);
            // khung camera tới VFB: số từ, CRC (so với tham chiếu tính từ mô hình DVP), số khung
            wait_ns(3_000_000);
            vchk("VIN_WORDS_camera_frame", 16'h074, H_ACT * CAM_VACT);
            vrd(16'h028); ci = q;
            $display("INFO cam: CRC_IN=%08h reference(camera frame)=%08h", ci, crc_ref_cam);
            chk("CRC_IN_equals_camera_reference", ci, crc_ref_cam);
            vrd(16'h020); vi0 = q;
            wait_ns(2_000_000);
            vrd(16'h020); vi1 = q;
            $display("INFO cam: VIN_FRAMES %0d -> %0d in 2 ms", vi0, vi1);
            chk_true("VIN_FRAMES_advance_in_camera_mode", vi1 >= vi0 + 2);
            vrd(16'h030); chk("LOOP_idle_in_camera_mode", q, 32'h0);
            // cờ dính: ghi nhận (khung đầu có thể ngắn / dòng đầu dở), rồi CLR và quan sát trạng thái ổn định
            vrd(16'h010); $display("INFO cam: STICKY before CLR = %03h (bit2 = bridge line_bad, bit3 = bridge overflow), LED4 (error, active low) = %b", q, state_led[4]);
            chkm("STICKY_bridge_no_line_bad_before_CLR", q, 32'h4, 32'h0);      // D1: cầu chỉ nhả ở HREF thấp nên dòng đầu không cụt (trước đây 004 ở khung 1280 x 720)
            chkm("STICKY_bridge_no_overflow_before_CLR", q, 32'h8, 32'h0);
            vclr(5'h10); vs_clr = vs_n; wait_ns(3_000_000);
            vchk("STICKY_clean_in_camera_steady_state", 16'h010, 32'h0);
            vrd(16'h024); vi0 = q;
            // ảnh chụp CPU (khe CAM): vẫn đúng với mô hình DVP (khối V1-lite không đổi, thêm thanh ghi chân)
            wr(32'hE8020004, 32'h3);
            begin : capwait
                integer t; t = 0;
                rd(32'hE8020008);
                while (!q[17] && t < 4_000_000) begin #50000; t = t + 50000; rd(32'hE8020008); end
                chk_true("CAM_CAP_DONE", q[17]);
            end
            nr = (CAM_VACT + 7) / 8;
            sum = 32'd0;
            for (r = 0; r < nr; r = r + 1) for (c = 0; c < H_ACT / 8; c = c + 1) sum = sum + {16'd0, u_dvp.pat(c * 8, r * 8)};
            rd(32'hE8020010); chk("CAM_MEAS", q, {CAM_VACT[15:0], H_ACT[15:0]});
            rd(32'hE8020020); chk("CAM_CAP_COUNT", q, (H_ACT / 8) * nr);
            rd(32'hE8020014); chk("CAM_CAP_SUM", q, sum);
            rd(32'hE8021000); chk("CAM_BUF_k0", q, {u_dvp.pat(8, 0), u_dvp.pat(0, 0)});
            // điểm ảnh camera tới HDMI: ghi khung màn hình KẾ TIẾP và so các dòng đầu với mẫu của camera
            `SINK.rec_req = 1'b1;
            wait_vs(1); wait_ns(2000);
            sink_lines(CAM_VACT + 2, 4_000_000);
            check_cam_lines(CAM_VACT);
            vchkm("STATUS_still_CAMERA", 16'h00C, 32'h3000, 32'h2000);
            vrd(16'h024); chk_true("VOUT_FRAMES_advance", q > vi0);
            chk_rng("VOUT_FRAMES_equals_display_vs_edges_since_CLR", q, (vs_n - vs_clr) - 3, (vs_n - vs_clr) + 3);   // khác VIN_FRAMES (camera chạy nhịp khác màn hình)
            vchk("STICKY_clean_at_HDMI_check", 16'h010, 32'h0);
            chk("LED_error_off", state_led[4], 1'b1);
            chk("source_mux_change_outside_vs_edge", mux_viol, 0);
            chk("no_X_on_outputs", x_viol, 0);
            chk("vfb_drops", `VFB.n_drop_full + `VFB.n_drop_img + `VFB.n_rf_over + `VFB.n_rd_unexp, 0);
            // đổi nguồn của VFB (PRBS <-> CAMERA, ép bằng CTRL.SRC_MODE) ở các pha khác nhau so với xung vs của cầu camera, camera đang chạy (REV-CDC #3)
            begin : srcsw
                integer k, n_sw0, n_pl0;
                n_sw0 = selm_n; n_pl0 = vin_pulses;
                for (k = 0; k < NTOG; k = k + 1) begin
                    wait_ns(1013 + 331 * k);                                     // pha khác nhau so với vs của bộ định thời và so với khung camera
                    vwr(16'h008, (k % 2 == 0) ? 32'h16 : 32'h17);                // SRC_MODE = PRBS (2) rồi CAMERA (3), MON_EN + LOOP_EN
                    wait_vs(2);
                end
                wait_ns(1000);
                chk_true("srcsw_VFB_select_changed_every_switch", (selm_n - n_sw0) >= NTOG);
                chk_true("srcsw_VFB_vs_pulses_seen", (vin_pulses - n_pl0) >= NTOG);
                chk("srcsw_VFB_select_only_with_both_vs_low", selm_viol, 0);
                chk("srcsw_VFB_vs_no_runt_pulse", vin_runt, 0);
                chk("srcsw_no_X_on_outputs", x_viol, 0);
                vwr(16'h008, 32'h14);                                            // trở lại AUTO
            end
        end
    endtask

    // ================================================================== kịch bản hostile: boot với VFB lái wr_data_end = 1 trong lúc reset (REV-CDC #2 / D2)
    task sc_hostile;
        begin
            `VFB.rst_out_hostile = 1'b1;
            sc_boot;
        end
    endtask

    // ================================================================== kịch bản stall: DDR3 ngừng nhận lệnh giữa khung
    task sc_stall;
        integer d0, u0;
        begin
            selftest_crc;
            power_up;
            check_engine_slot; freeze_engine;
            if (CAM_OFF) wr(32'hE8020004, 32'h0);
            wait_run(20_000_000);
            wait_vs(2); wait_ns(2000);
            sink_lines(NL, 4_000_000);
            vchk("STICKY_clean_before_stall", 16'h010, 32'h0);
            d0 = `VFB.n_drop_full; u0 = `VFB.n_underrun;
            `NAT.stall_all = 1'b1; wait_ns(100_000); `NAT.stall_all = 1'b0;
            wait_ns(5000);
            $display("INFO stall: VFB dropped %0d write beats and %0d display pixels underran during a 100 us DDR3 stall", `VFB.n_drop_full - d0, `VFB.n_underrun - u0);
            chk_true("VFB_wrote_nothing_lost_silently_drops_counted", `VFB.n_drop_full > d0);
            chk_true("VFB_display_underrun_counted", `VFB.n_underrun > u0);
            vrd(16'h010);
            chkm("STICKY_vin_fifo_full", q, 32'h1, 32'h1);
            chkm("STICKY_vout_fifo_empty", q, 32'h2, 32'h2);
            chk("LED_error_on", state_led[4], 1'b0);
            vclr(5'h10);
            wait_ns(1_000_000);
            vchk("STICKY_stays_clear_after_stall_ends", 16'h010, 32'h0);
            chk("LED_error_off_after_CLR", state_led[4], 1'b1);
            chk("DDR3_traffic_resumed", `NAT.n_rd_cmd > 0 && `NAT.stall_all === 1'b0, 1'b1);
            chk("no_X_on_outputs", x_viol, 0);
        end
    endtask

    // ================================================================== kịch bản csr: giao thức bus của slot VID và đọc khi các miền clock chết
    integer cs_max_dt, cs_dt, cs_base_dt;
    reg [31:0] cs_ref [0:31];
    task read_all_words(input integer store);
        integer w, t0;
        begin
            for (w = 0; w < 32; w = w + 1) begin
                t0 = $time;
                vrd(w * 4);
                cs_dt = $time - t0;
                if (cs_dt > cs_max_dt) cs_max_dt = cs_dt;
                chk_true("VID_read_no_error", !qerr);
                if (store) cs_ref[w] = q;
            end
        end
    endtask
    task read_all_static(input [8*16-1:0] tag);
        begin
            cs_max_dt = 0;
            read_all_words(0);
            $display("INFO csr: all 32 words read with %0s, max read time %0d ns (SYS read %0d ns)", tag, cs_max_dt, cs_base_dt);
            chk_true("VID_read_time_bounded_when_domain_dead", cs_max_dt <= cs_base_dt + 100);
            vchk("VID_ID_dead_domain", 16'h000, 32'h5649_4431);
            vchk("VID_CAPS_dead_domain", 16'h004, {28'd0, 1'b0, 1'b1, SEQ_MIN[0], HAS_ENGINE[0]});
            vchk("VID_PERF_WIN_LOG2_dead_domain", 16'h07C, WIN_LOG2);
        end
    endtask
    task sc_csr;
        integer t0, k;
        begin
            selftest_crc;
            power_up;
            check_engine_slot; freeze_engine;
            wait_run(20_000_000);
            wait_status(32'h800, 32'h800, 20000, 8_000_000);
            chk_true("camera_PCLK_alive_for_the_test", got_ok);
            // RUN đã tới mà camera còn đang cấu hình (cam_cfg_done = 0) và sensor đã phát hình: cầu camera phải còn reset (không line_bad / overflow)
            wait_ns(100_000);
            vrd(16'h00C); chkm("STATUS_camera_streaming_but_not_configured", q, 32'hC00, 32'h800);
            vchkm("STICKY_bridge_idle_while_camera_unconfigured", 16'h010, 32'hC, 32'h0);
            chk("LED3_off_camera_streaming_but_not_configured", state_led[3], 1'b1);                    // LED3 = cam_cfg_done AND PCLK sống: PCLK sống một mình chưa đủ
            t0 = $time; rd(32'hE8010004); cs_base_dt = $time - t0;
            cs_max_dt = 0; read_all_words(1);
            $display("INFO csr: all 32 words read with every clock alive, max %0d ns (SYS read %0d ns)", cs_max_dt, cs_base_dt);
            chk_true("VID_read_time_all_alive", cs_max_dt <= cs_base_dt + 100);
            // CTRL: chỉ các bit [4] và [2:0] được giữ; CLR đọc lại 0
            vwr(16'h008, 32'hFFFF_FFFF); vchk("CTRL_mask_all_ones", 16'h008, 32'h17);
            vwr(16'h008, 32'h0000_0000); vchk("CTRL_all_zero", 16'h008, 32'h00);
            vwr(16'h008, 32'h0000_0006); vchk("CTRL_0x06", 16'h008, 32'h06);
            vwr(16'h008, 32'h0000_0010); vchk("CTRL_back_to_reset_value", 16'h008, 32'h10);
            vwr(16'h008, 32'h0000_0018); vchk("CTRL_CLR_reads_zero_MON_EN_kept", 16'h008, 32'h10);
            // đọc khi từng miền chết: video_clk (PLL TMDS dừng), dma_clk (memory_clk dừng), ddr_hclk, cmos_pclk (camera về PWDN)
            dut.u_tmds_pll.stop_clks = 1'b1; wait_ns(500);
            read_all_static("video_clk dead");
            dut.u_tmds_pll.stop_clks = 1'b0; wait_ns(2000);
            `DDR.inj_pll_stop_low = 1'b1; wait_ns(500);
            read_all_static("dma_clk dead");
            `DDR.inj_pll_stop_low = 1'b0; wait_ns(2000);
            dut.u_clk_rst.u_pll_ae350.ddr_clk_en = 1'b0; wait_ns(500);
            read_all_static("ddr_hclk dead");
            dut.u_clk_rst.u_pll_ae350.ddr_clk_en = 1'b1; wait_ns(2000);
            wr(32'hE8020004, 32'h0); wait_ns(2000);
            chk("cmos_pclk_really_dead", cmos_pclk, 1'b0);
            read_all_static("cmos_pclk dead");
            // cả bốn cùng chết
            dut.u_tmds_pll.stop_clks = 1'b1; `DDR.inj_pll_stop_low = 1'b1; dut.u_clk_rst.u_pll_ae350.ddr_clk_en = 1'b0; wait_ns(500);
            read_all_static("all four dead");
            // các thanh ghi tĩnh trả cùng giá trị như lúc mọi clock sống (ID, CAPS, hằng số)
            vrd(16'h000); chk("static_ID_same", q, cs_ref[0]);
            vrd(16'h004); chk("static_CAPS_same", q, cs_ref[1]);
            dut.u_tmds_pll.stop_clks = 1'b0; `DDR.inj_pll_stop_low = 1'b0; dut.u_clk_rst.u_pll_ae350.ddr_clk_en = 1'b1;
            wait_ns(50_000);
            // sau khi khôi phục: bộ định thời video chạy lại và lưu lượng DDR3 tiếp tục
            k = vs_n;
            wait_vs(1);
            chk_true("video_timing_alive_again", vs_n > k);
            k = `NAT.n_rd_cmd; wait_ns(100_000);
            chk_true("DDR3_traffic_alive_again", `NAT.n_rd_cmd > k);
            vrd(16'h00C); chk_true("STATUS_readable_after_recovery", !qerr);
            // lỗi bus và truy cập chéo slot vẫn đúng
            rd(32'hE8040010); chk_true("other_slot_AHB_error", qerr);
            rd(32'hE8030000); chk("VID_ID_after_everything", q, 32'h5649_4431);
            chk("no_X_on_outputs", x_viol, 0);
        end
    endtask

    // ================================================================== kịch bản pll_real: thời gian khoá PLL dài như PLL_INIT (số ước tính, chưa đo trên board)
    task sc_pll_real;
        integer i, dt;
        begin
            selftest_crc;
            power_up;
            check_registers_early;
            wr(32'hE8020004, 32'h0);
            wait_run(40_000_000);
            vrd(16'h018); i = q;
            $display("INFO pll_real: T_LOCK=%0d ticks (%0.3f ms)", i, i * 0.00002);
            chk_rng("T_LOCK_with_real_PLL_init", i, MAIN_LOCK_CYC + 100000 + 200, MAIN_LOCK_CYC + 100000 + 400);
            vrd(16'h01C); dt = q;
            chk_rng("T_CALIB_minus_T_LOCK", dt - i, CALIB_CYC / 2, CALIB_CYC / 2 + 700);
            vrd(16'h014); chk("SHELL_DIAG_no_timeout_or_restart", q[11:8], 4'h0);
            vchkm("STATUS_run_state7", 16'h00C, 32'hFF, 32'h7F);
            vchk("STICKY_clean_after_real_lock_times", 16'h010, 32'h0);
            chk_true("RUN_before_50ms_lock_timeout", t_run < 50.0e6);
            // PLL TMDS khoá muộn hơn: HDMI bắt đầu sau RUN, chính sách AUTO cho PRBS ngay từ khung đầu
            wait_status(32'h300, 32'h300, 100000, 15_000_000);
            chk_true("DVI_released_after_real_TMDS_lock", got_ok);
            $display("INFO pll_real: DVI released seen at %0.3f ms (TMDS raw lock %0.3f ms, qualified %0.3f ms)", $realtime / 1.0e6, t_tmds_raw / 1.0e6, t_tmds_q / 1.0e6);
            chk_rng("TMDS_raw_lock_ms_x100", $rtoi((t_tmds_raw - t_por) / 1.0e4), 1578 - 5, 1578 + 5);
            chk_rng("TMDS_lock_rule_ns", $rtoi(t_tmds_q - t_tmds_raw), 2_000_000, 2_000_400);
            chk_true("DVI_after_RUN", t_dvi_rel > t_run);
            wait_vs(1); wait_ns(3000);
            vchkm("SRC_PRBS_from_first_frame", 16'h00C, 32'h3000, 32'h1000);
            chk("LED_all_up", state_led[2:1], 2'b00);
            chk("no_X_on_outputs", x_viol, 0);
            chk("tmds_N_is_inverse_of_P", tmds_viol, 0);
        end
    endtask

    // ================================================================== kịch bản faults: lỗi phía DDR3 và mất khoá PLL
    reg [31:0] fs_status, fs_sticky, fs_diag;
    task fault_show(input [8*24-1:0] tag);
        begin
            vrd(16'h00C); fs_status = q; vrd(16'h010); fs_sticky = q; vrd(16'h014); fs_diag = q;
            $display("INFO faults: %0s: STATUS=%08h (state %0d, run %0d, src %0d) STICKY=%03h SHELL_DIAG=%08h (cause %0h detail %02h)", tag, fs_status, fs_status[7:4], fs_status[3],
                     fs_status[13:12], fs_sticky, fs_diag, fs_diag[11:8], fs_diag[7:0]);
        end
    endtask
    // đợi shell RUN lại sau một lỗi (có chặn trên), trả về thời gian đã chờ (ns) trong fs_wait_ns
    integer fs_wait_ns;
    task wait_run_again(input integer max_ns);
        integer t;
        begin
            t = 0; got_ok = 1'b0;
            while (!got_ok && t < max_ns) begin
                vrd(16'h00C);
                if (q[3] && q[7:4] == 4'h7) got_ok = 1'b1; else begin #10000; t = t + 10000; end
            end
            fs_wait_ns = t;
            chk_true("shell_back_in_RUN_after_fault", got_ok);
        end
    endtask
    task sc_faults;
        integer lead_ns, k, v0, cyc0;
        reg [31:0] diag0;
        realtime tk;
        begin
            selftest_crc;
            power_up;
            check_engine_slot; freeze_engine;
            if (CAM_OFF) wr(32'hE8020004, 32'h0);
            wait_run(20_000_000);
            wait_vs(1); wait_ns(2000);
            vchk("STICKY_clean_before_faults", 16'h010, 32'h0);
            vchkm("STATUS_RUN_before_faults", 16'h00C, 32'hFF, 32'h7F);
            // ---------------- F1: lõi DDR3 kéo pll_stop xuống (yêu cầu dừng memory_clk) 2 us
            vclr(5'h10);
            `DDR.inj_pll_stop_low = 1'b1; wait_ns(2000); `DDR.inj_pll_stop_low = 1'b0;
            wait_ns(30_000);
            fault_show("F1 pll_stop low");
            chkm("F1_STICKY_pll_stop_low_after_RUN", fs_sticky, 32'h200, 32'h200);
            if (SEQ_MIN) begin
                chkm("F1_MIN_no_restart_still_RUN", fs_status, 32'hFF, 32'h7F);
                chkm("F1_MIN_no_left_RUN_event", fs_sticky, 32'h30, 32'h00);
                // detail[1] của SHELL_DIAG (MIN) lấy mẫu pll_stop bằng ddr_clk; ở mô hình này memory_clk (nên ddr_clk) dừng đúng trong lúc pll_stop thấp
                // nên xung 2 us có thể không bị bắt: chỉ ghi nhận (STICKY[9] lấy mẫu bằng hclk độc lập và đã bắt được)
                $display("INFO faults: F1 MIN SHELL_DIAG.detail[1] (pll_stop seen by the ddr_clk observer) = %0d", fs_diag[1]);
                chk("F1_MIN_no_cause", fs_diag[11:8], 4'h0);
            end else begin
                wait_run_again(3_000_000);
                fault_show("F1 after recovery");
                chkm("F1_SHELL_left_RUN_event", fs_sticky, 32'h20, 32'h20);
                chkm("F1_SHELL_cause_event", fs_sticky, 32'h10, 32'h10);
                chk("F1_SHELL_cause_MEMORY_CLOCK_STOP", fs_diag[11:8], 4'hB);
            end
            // ---------------- F2: ddr_rst của lõi DDR3 lên cao 1 us sau khi nhả reset
            vclr(5'h10); wait_ns(2000);
            vchk("F2_STICKY_clean_after_CLR", 16'h010, 32'h0);
            `DDR.inj_ddr_rst = 1'b1; wait_ns(1000); `DDR.inj_ddr_rst = 1'b0;
            wait_ns(30_000);
            fault_show("F2 ddr_rst pulse");
            chkm("F2_STICKY_ddr_rst_seen", fs_sticky, 32'h100, 32'h100);
            if (SEQ_MIN) begin
                chkm("F2_MIN_no_restart_still_RUN", fs_status, 32'hFF, 32'h7F);
                chkm("F2_MIN_no_left_RUN_event", fs_sticky, 32'h30, 32'h00);
                chkm("F2_MIN_detail_ddr_rst_seen", fs_diag, 32'h1, 32'h1);
            end else begin
                wait_run_again(3_000_000);
                fault_show("F2 after recovery");
                chkm("F2_SHELL_left_RUN_event", fs_sticky, 32'h20, 32'h20);
            end
            // ---------------- F3: init_calib_complete mất 1 us (mất hiệu chỉnh)
            vclr(5'h10); wait_ns(2000);
            diag0 = fs_diag;
            `DDR.inj_calib_drop = 1'b1; wait_ns(1000); `DDR.inj_calib_drop = 1'b0;
            wait_ns(30_000);
            fault_show("F3 calibration lost");
            chkm("F3_left_RUN_event", fs_sticky, 32'h20, 32'h20);
            chkm("F3_cause_event_or_first_cause_kept", fs_sticky, 32'h10, SEQ_MIN ? 32'h10 : 32'h00);
            wait_run_again(8_000_000);
            fault_show("F3 after recovery");
            if (SEQ_MIN) chk("F3_MIN_cause_CALIB_LOSS", fs_diag[11:8], 4'h7);
            else         chk("F3_SHELL_first_cause_unchanged", fs_diag[11:8], 4'hB);
            chkm("F3_STATUS_fresh_calibration_again", fs_status, 32'hF, 32'hF);
            // ---------------- F5: PLL TMDS mất khoá 10 us (shell không bị ảnh hưởng, DVI và bộ định thời video reset rồi khởi động lại)
            vclr(5'h10); wait_ns(2000);
            k = `SINK.resets; v0 = vs_n;
            dut.u_tmds_pll.lock_kill = 1'b1; wait_ns(10_000);
            vrd(16'h00C);
            chkm("F5_STATUS_tmds_lock_q_dropped", q, 32'h100, 32'h0);
            chkm("F5_STATUS_dvi_released_dropped", q, 32'h200, 32'h0);
            chkm("F5_STATUS_shell_still_RUN", q, 32'h8, 32'h8);
            chk_true("F5_sink_saw_core_reset", `SINK.resets > k);
            chk("F5_LED_hdmi_off", state_led[2], 1'b1);
            tk = $realtime;
            dut.u_tmds_pll.lock_kill = 1'b0;
            wait_status(32'h300, 32'h300, 20000, 6_000_000);
            chk_true("F5_TMDS_qualified_and_DVI_released_again", got_ok);
            $display("INFO faults: F5 TMDS lock back -> qualified lock + DVI release took %0.1f us", ($realtime - tk) / 1000.0);
            chk_rng("F5_requalification_takes_2ms", $rtoi($realtime - tk), 1_990_000, 2_100_000);
            wait_ns(2 * H_TOT * 14 * 30);
            chk_true("F5_video_timing_running_again", vs_n > v0);
            vchkm("F5_STATUS_shell_still_RUN_after", 16'h00C, 32'hFF, 32'h7F);
            vchkm("F5_STICKY_no_shell_event", 16'h010, 32'h30, 32'h00);
            // ---------------- F4: PLL chính (DDR3 + XCLK) mất khoá: mọi biến thể khởi động lại; AUTO về thanh màu rồi quay lại
            vclr(5'h10); wait_ns(2000);
            wait_vs(1);                                   // sau F5 bộ định thời khởi động lại: cạnh vs đầu tiên tới sau vài chục us
            lead_ns = (FRAME_NS > 5_000_000) ? 1_500_000 : FRAME_NS / 2;
            wait_ns(FRAME_NS - lead_ns);
            `DDR.inj_ddr_rst = 1'b0;
            xclk_gap_max = 0.0;
            dut.u_eits_ddr3_shell.u_main_pll.lock_kill = 1'b1; wait_ns(10_000); dut.u_eits_ddr3_shell.u_main_pll.lock_kill = 1'b0;
            wait_vs(1); wait_ns(3000);
            fault_show("F4 PLL lock lost");
            chkm("F4_STATUS_not_RUN", fs_status, 32'h8, 32'h0);
            chk_true("F4_XCLK_stopped_while_PLL_in_reset", xclk_gap_max > 3000.0);
            chkm("F4_STATUS_source_BARS_during_restart", fs_status, 32'h3000, 32'h0000);
            chkm("F4_left_RUN_event", fs_sticky, 32'h20, 32'h20);
            chkm("F4_no_new_cause_event_first_cause_kept", fs_sticky, 32'h10, 32'h00);   // SHELL_DIAG giữ nguyên nhân đầu tiên (không có W1C ở top) nên STICKY[4] chỉ lên một lần
            wait_run_again(8_000_000);
            $display("INFO faults: F4 shell back in RUN after %0.2f ms", fs_wait_ns / 1.0e6);
            fault_show("F4 after recovery");
            if (SEQ_MIN) chk("F4_MIN_first_cause_kept_CALIB_LOSS", fs_diag[11:8], 4'h7);
            else         chk("F4_SHELL_first_cause_kept", fs_diag[11:8], 4'hB);
            wait_vs(1); wait_ns(3000);
            vchkm("F4_STATUS_source_PRBS_again", 16'h00C, 32'h3000, 32'h1000);
            chk("AUTO_policy_violations", pol_viol, 0);
            chk("AUTO_policy_inputs_vs_raw_levels", pol_in_viol, 0);
            chk("source_mux_change_outside_vs_edge", mux_viol, 0);
            chk("no_X_on_outputs", x_viol, 0);
        end
    endtask


    // ================================================================== kịch bản reset: nút reset giữa chừng rồi khởi động lại tới RUN
    task sc_reset;
        integer s0, rs0, rl0, v0, pre_vin, i;
        begin
            selftest_crc;
            power_up;
            check_engine_slot;
            wr(32'hE8020004, 32'h0);
            wait_run(20_000_000);
            wait_vs(1); wait_ns(2000);
            vwr(16'h008, 32'h16);
            vchk("CTRL_before_reset", 16'h008, 32'h16);
            vrd(16'h020); pre_vin = q;
            chk_true("VIN_counted_frames_before_reset", pre_vin >= 1);
            s0 = seq_n; rs0 = `SINK.resets; rl0 = `SINK.releases; v0 = vs_n;
            // nhấn nút reset (K16, tích cực thấp) 60 us
            rst_n = 1'b0; wait_ns(60_000);
            chk_true("reset_reached_the_AHB_domain", ahb_rst_seen);
            chk("LED_all_off_during_reset", state_led, 5'h1F);
            chk("DVI_core_in_reset_during_button", dut.dvi_rst_n, 1'b0);
            chk("shell_in_HOLD_during_reset", dut.shell_state, 4'h0);
            rst_n = 1'b1;
            // miền AHB trở lại sau ~2 ms (debounce) cộng thời gian khoá PLL AE350
            wait (dut.ahb_rst_n === 1'b1);
            wait_hclk(20);
            rd(32'hE8020004); chkm("CAM_CTRL_back_to_reset_value_CAM_EN", q, 32'h1, 32'h1);     // sau reset camera chạy lại theo mặc định
            wr(32'hE8020004, 32'h0);                                                              // yên lặng như đầu kịch bản (tiết kiệm CPU, SRC = PRBS)
            vchk("CTRL_back_to_reset_value", 16'h008, 32'h10);
            vchk("STICKY_clear_after_button_reset", 16'h010, 32'h0);
            vchk("T_LOCK_restarted", 16'h018, 32'h0);
            vchk("T_CALIB_restarted", 16'h01C, 32'h0);
            vchkm("STATUS_no_run_no_dvi_after_reset", 16'h00C, 32'h3308, 32'h0);
            vrd(16'h020);
            $display("INFO reset: VIN_FRAMES right after the AHB domain is released = %0d (before the reset: %0d)", q, pre_vin);
            // (các bản chụp eits_vid_snap không có reset nên giữ giá trị cũ tới khi miền video chạy lại; ở mô hình này miền video chạy lại trước khi miền AHB được nhả nên không thấy giá trị cũ)
            // khởi động lại tới RUN lần nữa
            wait_run(20_000_000);
            vrd(16'h018); i = q;
            $display("INFO reset: T_LOCK after the button reset = %0d ticks", i);
            chk_rng("T_LOCK_range_after_reset", i, MAIN_LOCK_CYC + 100000 + 200, MAIN_LOCK_CYC + 100000 + 400);
            chk("SEQ_states_after_reset", seq_n - s0, SEQ_MIN ? 6 : 8);
            wait_status(32'h300, 32'h300, 20000, 12_000_000);
            chk_true("DVI_released_again_after_reset", got_ok);
            chk_true("sink_saw_core_reset", `SINK.resets > rs0);
            chk_true("sink_saw_core_release_again", `SINK.releases > rl0);
            wait_vs(2); wait_ns(3000);
            chk_true("video_timing_alive_after_reset", vs_n > v0);
            vrd(16'h020); $display("INFO reset: VIN_FRAMES after the video restart = %0d (vs edges since reset: %0d)", q, vs_n - v0);
            chk_true("VIN_FRAMES_restarted_from_zero", q + 2 >= (vs_n - v0) && q <= (vs_n - v0) + 2);
            vchkm("SRC_PRBS_after_reset", 16'h00C, 32'h3000, 32'h1000);
            vchk("STICKY_clean_after_reboot", 16'h010, 32'h0);
            chk("AUTO_policy_violations", pol_viol, 0);
            chk("AUTO_policy_inputs_vs_raw_levels", pol_in_viol, 0);
            chk("no_X_on_outputs", x_viol, 0);
            check_ddr_pins;
        end
    endtask

    // ================================================================== kịch bản nordy_to: bộ tuần tự MIN với hết giờ co lại (DDR3 không bao giờ sẵn sàng hoặc PLL khoá quá chậm)
    task sc_nordy_to;
        integer i, n1, n7, want_cause;
        begin
            selftest_crc;
            power_up;
            check_engine_slot; freeze_engine;
            if (CAM_OFF) wr(32'hE8020004, 32'h0);
            xclk_gap_max = 0.0;
            wait_status(32'h200, 32'h200, 20000, 12_000_000);
            chk_true("DVI_released", got_ok);
            sink_lines(NL, 4_000_000);
            chk("bars_live_all_pixels_bars", `SINK.cur_bars, `SINK.cur_pix);
            chk_true("bars_pixels_seen", `SINK.cur_pix >= (NL - 1) * H_ACT);
            n1 = 0; n7 = 0;
            for (i = 0; i < seq_n; i = i + 1) begin if (seq_log[i] == 4'h1) n1 = n1 + 1; if (seq_log[i] == 4'h7) n7 = n7 + 1; end
            $display("INFO nordy_to: the MIN sequencer entered PLL_RESET %0d times (RUN %0d times) by %0.2f ms", n1, n7, $realtime / 1.0e6);
            chk_true("shell_restarted_repeatedly_after_timeouts", n1 >= 4);
            chk("shell_never_reached_RUN", n7, 0);
            want_cause = (MAIN_LOCK_CYC > 8000) ? 2 : 5;
            vrd(16'h014);
            $display("INFO nordy_to: SHELL_DIAG=%08h (cause %0h detail %02h)", q, q[11:8], q[7:0]);
            chk("SHELL_DIAG_cause_is_timeout", q[11:8], want_cause);
            chk("SHELL_DIAG_state_at_event", q[7:4], want_cause);
            vchkm("STICKY_cause_event_no_left_RUN", 16'h010, 32'h30, 32'h10);
            vchk("T_CALIB_never", 16'h01C, 32'h0);
            vrd(16'h018);
            if (MAIN_LOCK_CYC > 8000) chk("T_LOCK_never_qualified", q, 32'h0); else chk_true("T_LOCK_recorded_first_lock", q != 0);
            vchkm("STATUS_not_RUN", 16'h00C, 32'h8, 32'h0);
            chk("LED_run_off", state_led[1], 1'b1);
            chk_true("XCLK_stopped_in_every_PLL_reset", xclk_gap_max > 3000.0);
            chk("full_set_AUTO_policy_violations", pol_viol, 0);
            chk("no_X_on_outputs", x_viol, 0);
        end
    endtask

    initial begin
        if (!$value$plusargs("SCEN=%s", scen)) scen = "boot";
        $display("TB_SOC_TOP_V2 start: scen=%0s HAS_ENGINE=%0d SEQ_MIN=%0d SMALL=%0d H_ACT=%0d V_ACT=%0d", scen, HAS_ENGINE, SEQ_MIN, SMALL, H_ACT, V_ACT);
        // thí nghiệm: +HOSTILE cho đầu ra wr_data_end của VFB ở mức 1 trong lúc VFB còn reset, áp được cho kịch bản bất kỳ (hàng hostile = boot + điều kiện này; trạng thái reset của IP thật là [UNKNOWN])
        if ($test$plusargs("HOSTILE")) begin `VFB.rst_out_hostile = 1'b1; $display("INFO experiment +HOSTILE: VFB drives wr_data_end = 1 while in reset"); end
        case (scen)
            "boot":    sc_boot;
            "loop":    sc_loop;
            "fault":   sc_fault;
            "perf":    sc_perf;
            "nordy":   sc_nordy;
            "reset":   sc_reset;
            "nordy_to": sc_nordy_to;
            "faults":  sc_faults;
            "cam":     sc_cam;
            "stall":   sc_stall;
            "csr":     sc_csr;
            "pll_real": sc_pll_real;
            "hostile": sc_hostile;
            default:   begin errors = errors + 1; $display("unknown scenario %0s", scen); end
        endcase
        chk("VFB_never_out_of_reset_without_calibration", `VFB.n_run_nocalib, 0);
        chk("DDR3_rd_data_end_equals_valid_at_VFB", `VFB.n_rd_end_bad, 0);
        $display("INFO end of scenario at %0.3f ms (%0d checks)", $realtime / 1.0e6, checks);
        if (errors == 0) $display("TB_SOC_TOP_V2[%0s E=%0d SEQ=%0s]: PASS checks=%0d errors=0", scen, HAS_ENGINE, SEQ_MIN ? "min" : "shell", checks);
        else             $display("TB_SOC_TOP_V2[%0s E=%0d SEQ=%0s]: FAIL checks=%0d errors=%0d", scen, HAS_ENGINE, SEQ_MIN ? "min" : "shell", checks, errors);
        $finish;
    end
    initial begin
        #(TIMEOUT_MS * 1000000);
        $display("TB_SOC_TOP_V2: FAIL watchdog (%0d ms) checks=%0d errors=%0d", TIMEOUT_MS, checks, errors);
        $finish;
    end
endmodule
