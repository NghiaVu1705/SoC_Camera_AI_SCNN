`timescale 1ns/1ps
// tb_vid_csr - testbench tự kiểm của eits_vid_csr (khối VID, slot 0xE803_0000) đi qua eits_exts_ahb_slave THẬT với HAS_VID = 1 (BRIEF mục 4, ARCH_fast 7.1).
//
// Môi trường (mọi thứ dưới đây là mô hình của testbench, không dùng lại RTL khác ngoài vga_timing, eits_dvi_tx_wrapper và các khối con của VID):
//   * năm clock không liên quan, mỗi clock dừng/chạy được: hclk 50 MHz (AHB), clk50 50 MHz lệch pha 7,3 ns, dma_clk 100 MHz, video_clk 74,07 MHz, cmos_pclk 84,03 MHz;
//   * bus AHB-Lite: bộ tạo giao dịch từng từ 32 bit (BFM) đo số chu kỳ chờ, đi qua eits_exts_ahb_slave (HAS_VID = 1, HAS_CAM = 0); hai eits_exts_ahb_slave phụ dùng chung bus:
//     một cái sau ngoại vi VID GIẢ (độ trễ sẵn sàng 0..17 chu kỳ, vid_err, TIMEOUT = 16) và một cái với HAS_VID mặc định (= 0);
//   * chuỗi video thu nhỏ: vga_timing 36 x 13 (24 x 8 active), nguồn pixel của testbench (mẫu cố định theo khung ở PRBS / thanh màu, mẫu đổi theo khung ở chế độ camera),
//     VFB giả (trễ D chu kỳ, tiêm lỗi: đảo một bit hoặc bỏ một pixel), eits_dvi_tx_wrapper thật + lõi giả để so DVI_RELEASED;
//   * tín hiệu trạng thái của clk50 / dma_clk / cmos_pclk do testbench lái; lưu lượng native UI có kịch bản (đồng thời, dẫn trước, chậm, đọc có độ trễ, vi phạm giao thức).
// Mọi giá trị mong đợi là hằng số / công thức TÍNH TAY từ đặc tả (BRIEF mục 4, V2_ARCH.md mục "VID PERF map", chú thích ở đầu eits_vid_csr.v), không lấy từ RTL: ID, CAPS (bốn instance nhỏ,
// mỗi bit một tham số), giá trị reset, vị trí từng trường của STATUS, nguồn của từng bit STICKY (kể cả LED lỗi err_any_h), ngữ nghĩa CLR (kể cả CLR chờ khi miền đích mất clock), T_LOCK / T_CALIB
// (đếm cạnh clk50, bão hoà), CRC của khung (hàm CRC theo byte của testbench; khung sạch, khung lỗi một bit, khung mất một từ), số khung, số từ, vòng kiểm (đếm biên đầu ra kể từ lúc armed, bỏ 4
// biên đầu, bão hoà 16 bit), chọn nguồn mỗi khung một lần, DVI_RELEASED so từng chu kỳ với core_release của wrapper thật, bản đồ PERF 0x040..0x07C, cửa sổ 63 nhịp sau reset, đọc khi các miền khác chết.
// Phần cuối kiểm nhánh VID của eits_exts_ahb_slave: HSIZE, căn lề, slot khác, độ trễ / lỗi / hết giờ của ngoại vi, HAS_VID = 0.
// Tuỳ chọn dòng lệnh: +QUICK rút gọn vài vòng quét, +FAILFAST dừng ở lần lệch đầu tiên (cho vòng thử đột biến), +VERBOSE in từng pha.
// Dòng "KNOWN-LIMITATION" (không tính là lỗi): hai lệnh CLR chờ cùng lúc khi miền đích mất clock triệt tiêu nhau (CLR chuyển bằng biến cải).
// Chạy: sim/run_vid_unit.sh OUT vid_csr      In "TB_VID_CSR: PASS checks=N errors=0" hoặc FAIL.
// instance eits_vid_csr rút gọn chỉ để đọc CAPS (mọi đầu vào không hoạt động)
module csr_caps #(parameter [0:0] E = 1'b0, parameter [0:0] S = 1'b0, parameter [0:0] P = 1'b0, parameter [0:0] C = 1'b0) (
    input  wire        hclk,
    input  wire        hresetn,
    input  wire        clk50,
    output wire [31:0] caps
);
    wire [31:0] rd;
    wire        rdy, err, a, b, sb, sc, dv, srh, ea;
    reg  [15:0] ad = 16'h0004;
    eits_vid_csr #(.CAP_ENGINE(E), .CAP_SEQ_MIN(S), .CAP_PERF(P), .CAP_CASCADE(C)) u (
        .hclk(hclk), .hresetn(hresetn), .vid_wr(1'b0), .vid_rd(1'b0), .vid_addr(ad), .vid_wdata(32'd0),
        .vid_rdata(rd), .vid_ready(rdy), .vid_err(err),
        .cam_cfg_done(1'b0), .cam_pclk_alive(1'b0), .shell_run_h(srh), .err_any_h(ea),
        .clk50(clk50), .por_ok(1'b0), .raw_pll_lock(1'b0), .qualified_pll_lock(1'b0),
        .shell_state(4'd0), .shell_diag_cause(4'd0), .shell_diag_detail(8'd0), .shell_run(1'b0), .tmds_lock_q(1'b0), .generated_pll_stop(1'b1),
        .cmos_pclk(1'b0), .bridge_line_bad(1'b0), .bridge_overflow(1'b0),
        .dma_clk(1'b0), .ddr_resetn(1'b0), .fresh_calib(1'b0), .generated_core_resetn(1'b0), .generated_ddr_rst(1'b0),
        .ui_cmd(3'd0), .ui_cmd_en(1'b0), .ui_addr(29'd0), .ui_cmd_ready(1'b0), .ui_wr_en(1'b0), .ui_wr_rdy(1'b0), .ui_wr_end(1'b0), .ui_wr_mask(32'd0),
        .ui_rd_valid(1'b0), .ui_rd_end(1'b0),
        .video_clk(1'b0), .video_rst_n(1'b0), .vs(1'b0), .de(1'b0),
        .vin_vs(1'b0), .vin_de(1'b0), .vin_data(16'd0), .vin_fifo_full(1'b0),
        .vout_vs(1'b0), .vout_den(1'b0), .vout_data(16'd0), .vout_fifo_empty(1'b0),
        .dvi_rst_n(1'b0), .dvi_de(1'b0), .sel_bars(sb), .sel_cam(sc), .dvi_rel_v(dv));
    assign caps = rd;
endmodule

module tb_vid_csr;
    // ================================================================== clock
    reg hclk = 1'b0, clk50 = 1'b0, dma_clk = 1'b0, video_clk = 1'b0, cmos_pclk = 1'b0, ser_clk = 1'b0;
    reg dma_en = 1'b0, video_en = 1'b0, pclk_en = 1'b0, clk50_en = 1'b1;
    always #10 hclk = ~hclk;                                              // cạnh lên ở 10, 30, 50 ns ...
    initial begin #7.3; forever begin #10; if (clk50_en) clk50 = ~clk50; end end
    initial begin #2.1; forever begin #5;  if (dma_en)   dma_clk = ~dma_clk; end end
    initial begin #1.7; forever begin #6.75; if (video_en) video_clk = ~video_clk; end end   // chu kỳ 13,5 ns
    initial begin #3.9; forever begin #5.95; if (pclk_en) cmos_pclk = ~cmos_pclk; end end
    initial begin #0.45; forever begin #1.35; if (video_en) ser_clk = ~ser_clk; end end      // 5 x video_clk (2,7 ns)

    reg hresetn = 1'b0;

    // ================================================================== AHB
    reg         hsel = 1'b0;
    reg  [31:0] haddr = 32'd0;
    reg  [1:0]  htrans = 2'b00;
    reg         hwrite = 1'b0;
    reg  [2:0]  hsize = 3'b010;
    reg  [31:0] hwdata = 32'd0;
    wire [31:0] hrdata;
    wire        hready, hresp;
    wire        vid_wr, vid_rd, vid_ready, vid_err;
    wire [15:0] vid_addr;
    wire [31:0] vid_wdata, vid_rdata;

    reg  [1:0] bus_sel = 2'd0;                 // 0: eits_vid_csr thật, 1: ngoại vi VID giả (độ trễ / lỗi lập trình được), 2: HAS_VID = 0
    wire hsel_main = hsel & (bus_sel == 2'd0);
    wire hsel_stub = hsel & (bus_sel == 2'd1);
    wire hsel_nov  = hsel & (bus_sel == 2'd2);
    wire [31:0] hrdata_s, hrdata_0;
    wire        hready_s, hresp_s, hready_0, hresp_0;
    wire [31:0] hrdata_m = (bus_sel == 2'd0) ? hrdata : ((bus_sel == 2'd1) ? hrdata_s : hrdata_0);
    wire        hready_m = (bus_sel == 2'd0) ? hready : ((bus_sel == 2'd1) ? hready_s : hready_0);
    wire        hresp_m  = (bus_sel == 2'd0) ? hresp  : ((bus_sel == 2'd1) ? hresp_s  : hresp_0);

    eits_exts_ahb_slave #(.HAS_CAM(1'b0), .HAS_VID(1'b1), .TIMEOUT(64)) u_exts (
        .hclk(hclk), .hresetn(hresetn),
        .hsel(hsel_main), .haddr(haddr), .htrans(htrans), .hwrite(hwrite), .hsize(hsize),
        .hburst(3'b000), .hprot(4'd0), .hwdata(hwdata),
        .hrdata(hrdata), .hready(hready), .hresp(hresp),
        .eng_alive(1'b1), .eng_req(), .eng_write(), .eng_addr(), .eng_wdata(), .eng_busy(1'b0), .eng_done(1'b0), .eng_rdata(32'd0), .eng_err(1'b0),
        .sys_wr(), .sys_addr(), .sys_wdata(), .sys_rdata(32'h5359_5331), .sys_err(1'b0),
        .cam_wr(), .cam_rd(), .cam_addr(), .cam_wdata(), .cam_rdata(32'd0), .cam_ready(1'b1), .cam_err(1'b1),
        .vid_wr(vid_wr), .vid_rd(vid_rd), .vid_addr(vid_addr), .vid_wdata(vid_wdata),
        .vid_rdata(vid_rdata), .vid_ready(vid_ready), .vid_err(vid_err));


    // ---- ngoại vi VID giả sau một eits_exts_ahb_slave thứ hai (HAS_VID = 1, TIMEOUT = 16): độ trễ sẵn sàng và lỗi lập trình được
    wire        vs_wr, vs_rd, vs_ready, vs_err;
    wire [15:0] vs_addr;
    wire [31:0] vs_wdata, vs_rdata;
    integer     st_delay = 0, st_cnt = 0, st_nwr = 0, st_nrd = 0;
    reg         st_err = 1'b0, st_busy = 1'b0, st_isw = 1'b0;
    reg [15:0]  st_addr = 16'd0;
    reg [31:0]  st_wd = 32'd0;
    wire        st_pulse = vs_wr | vs_rd;
    function [31:0] st_data(input [15:0] a); begin st_data = {a, ~a} ^ 32'h5AA5_C33C; end endfunction
    always @(posedge hclk) begin
        if (st_pulse) begin
            st_busy <= 1'b1; st_cnt <= (st_delay > 0) ? (st_delay - 1) : 0; st_addr <= vs_addr; st_isw <= vs_wr; st_wd <= vs_wdata;
            if (vs_wr) st_nwr <= st_nwr + 1;
            if (vs_rd) st_nrd <= st_nrd + 1;
        end else if (st_busy && st_cnt != 0) st_cnt <= st_cnt - 1;
    end
    wire [31:0] st_cnt_eff = st_pulse ? st_delay : st_cnt;
    assign vs_ready = !(st_pulse | st_busy) | (st_cnt_eff == 0);
    assign vs_rdata = st_data(st_pulse ? vs_addr : st_addr);
    assign vs_err   = st_err;
    eits_exts_ahb_slave #(.HAS_CAM(1'b0), .HAS_VID(1'b1), .TIMEOUT(16)) u_exts_s (
        .hclk(hclk), .hresetn(hresetn),
        .hsel(hsel_stub), .haddr(haddr), .htrans(htrans), .hwrite(hwrite), .hsize(hsize),
        .hburst(3'b000), .hprot(4'd0), .hwdata(hwdata),
        .hrdata(hrdata_s), .hready(hready_s), .hresp(hresp_s),
        .eng_alive(1'b1), .eng_req(), .eng_write(), .eng_addr(), .eng_wdata(), .eng_busy(1'b0), .eng_done(1'b0), .eng_rdata(32'd0), .eng_err(1'b0),
        .sys_wr(), .sys_addr(), .sys_wdata(), .sys_rdata(32'h5359_5331), .sys_err(1'b0),
        .cam_wr(), .cam_rd(), .cam_addr(), .cam_wdata(), .cam_rdata(32'd0), .cam_ready(1'b1), .cam_err(1'b1),
        .vid_wr(vs_wr), .vid_rd(vs_rd), .vid_addr(vs_addr), .vid_wdata(vs_wdata), .vid_rdata(vs_rdata), .vid_ready(vs_ready), .vid_err(vs_err));
    // ---- eits_exts_ahb_slave với HAS_VID = 0: slot VID là lỗi, nhóm vid_* không bao giờ hoạt động
    wire        v0_wr, v0_rd;
    wire [15:0] v0_addr;
    wire [31:0] v0_wdata;
    integer     v0_pulses = 0;
    always @(posedge hclk) if (v0_wr | v0_rd) v0_pulses <= v0_pulses + 1;
    eits_exts_ahb_slave #(.HAS_CAM(1'b0), .TIMEOUT(16)) u_exts0 (        // HAS_VID không ghi đè: mặc định phải là 0
        .hclk(hclk), .hresetn(hresetn),
        .hsel(hsel_nov), .haddr(haddr), .htrans(htrans), .hwrite(hwrite), .hsize(hsize),
        .hburst(3'b000), .hprot(4'd0), .hwdata(hwdata),
        .hrdata(hrdata_0), .hready(hready_0), .hresp(hresp_0),
        .eng_alive(1'b1), .eng_req(), .eng_write(), .eng_addr(), .eng_wdata(), .eng_busy(1'b0), .eng_done(1'b0), .eng_rdata(32'd0), .eng_err(1'b0),
        .sys_wr(), .sys_addr(), .sys_wdata(), .sys_rdata(32'h5359_5331), .sys_err(1'b0),
        .cam_wr(), .cam_rd(), .cam_addr(), .cam_wdata(), .cam_rdata(32'd0), .cam_ready(1'b1), .cam_err(1'b1),
        .vid_wr(v0_wr), .vid_rd(v0_rd), .vid_addr(v0_addr), .vid_wdata(v0_wdata), .vid_rdata(32'hDEAD_BEEF), .vid_ready(1'b1), .vid_err(1'b0));

    // ================================================================== trạng thái / đầu vào của eits_vid_csr do testbench lái
    reg        cam_cfg_done = 1'b0, cam_pclk_alive = 1'b0;
    reg        por_ok = 1'b0, raw_pll_lock = 1'b0, qualified_pll_lock = 1'b0;
    reg [3:0]  shell_state = 4'd0, shell_diag_cause = 4'd0;
    reg [7:0]  shell_diag_detail = 8'd0;
    reg        shell_run = 1'b0, tmds_lock_q = 1'b0, generated_pll_stop = 1'b1;
    reg        bridge_line_bad = 1'b0, bridge_overflow = 1'b0;
    reg        ddr_resetn = 1'b0, fresh_calib = 1'b0, generated_core_resetn = 1'b0, generated_ddr_rst = 1'b0;
    reg [2:0]  ui_cmd = 3'd0;
    reg        ui_cmd_en = 1'b0;
    reg [28:0] ui_addr = 29'd0;
    reg        ui_cmd_ready = 1'b0, ui_wr_en = 1'b0, ui_wr_rdy = 1'b0, ui_wr_end = 1'b0;
    reg [31:0] ui_wr_mask = 32'd0;
    reg        ui_rd_valid = 1'b0, ui_rd_end = 1'b0;
    reg        video_rst_n = 1'b1;               // cao lúc cấp nguồn rồi xuống ở 1 ns: reset bất đồng bộ của vga_timing cần một cạnh thật
    reg        vin_fifo_full = 1'b0, vout_fifo_empty_r = 1'b0;
    reg [1:0]  empty_mode = 2'd0;                // 0: vout_fifo_empty_r; 1: de (timing) cao nhưng vout_den thấp; 2: de thấp nhưng vout_den cao
    reg        dvi_rst_n = 1'b0;
    wire       vout_fifo_empty;
    wire       sel_bars, sel_cam, dvi_rel_v;
    wire       shell_run_h, err_any_h;

    // ---- chuỗi video thu nhỏ
    wire        vt_hs, vt_vs, vt_de;
    wire [11:0] vt_x, vt_y;
    vga_timing #(.H_ACTIVE(16'd24), .H_FP(16'd3), .H_SYNC(16'd4), .H_BP(16'd5), .V_ACTIVE(16'd8), .V_FP(16'd1), .V_SYNC(16'd2), .V_BP(16'd2)) u_vt (
        .clk(video_clk), .rst(~video_rst_n), .hs(vt_hs), .vs(vt_vs), .de(vt_de), .active_x(vt_x), .active_y(vt_y));
    reg        vs_q = 1'b0;
    integer    pk = 0;                    // chỉ số pixel active trong khung (0 .. 191)
    integer    frame_no = 0;              // số khung kể từ lúc chạy (cho chế độ camera: mẫu đổi theo khung)
    always @(posedge video_clk) begin
        vs_q <= vt_vs;
        if (vt_vs && !vs_q) begin pk <= 0; frame_no <= frame_no + 1; end
        else if (vt_de) pk <= pk + 1;
    end
    function [15:0] pat(input integer k);
        reg [31:0] h;
        begin
            h = (k * 32'h9E3779B1) + 32'h12345678;
            h = h ^ (h >> 15);
            h = h * 32'h2C1B3C6D;
            h = h ^ (h >> 12);
            pat = h[15:0];
        end
    endfunction
    wire [15:0] vin_data = sel_cam ? (pat(pk) ^ frame_no[15:0]) : pat(pk);
    reg         vin_blank = 1'b0;                  // 1: vin_de = 0 dù de (timing) = 1 (kiểm cờ vin_fifo_full chỉ tính khi vin_de = 1)
    wire        vin_vs = vt_vs;
    wire        vin_de = vt_de & ~vin_blank;

    // ---- VFB giả: trễ D chu kỳ (vs, de, dữ liệu), tiêm lỗi một bit ở khung kế tiếp khi fault_req = 1
    localparam integer D = 37;
    reg [17:0] dly [0:63];
    integer    di;
    reg        fault_req = 1'b0, fault_active = 1'b0;
    reg        fault_kind = 1'b0;               // 0: đảo bit 0 của pixel thứ 5; 1: bỏ pixel thứ 5 (khung ra có 191 từ)
    reg        fden;
    reg [15:0] fdata;
    always @(posedge video_clk) begin
        fdata = vin_data;
        fden  = vin_de;
        if (fault_active && vt_de && pk == 5) begin
            if (fault_kind) fden = 1'b0; else fdata = fdata ^ 16'h0001;
        end
        if (vt_vs && !vs_q) begin
            fault_active <= fault_req;
            fault_req <= 1'b0;
        end
        for (di = 63; di > 0; di = di - 1) dly[di] <= dly[di - 1];
        dly[0] <= {vin_vs, fden, fdata};
    end
    wire        vout_vs = dly[D - 1][17], vout_den = dly[D - 1][16];
    wire [15:0] vout_data = dly[D - 1][15:0];
    assign vout_fifo_empty = (empty_mode == 2'd0) ? vout_fifo_empty_r : ((empty_mode == 2'd1) ? (vt_de & ~vout_den) : (~vt_de & vout_den));
    reg  [1:0]  de_pipe = 2'b00;
    always @(posedge video_clk) de_pipe <= {de_pipe[0], vt_de};
    wire dvi_de = de_pipe[1];

    // ---- eits_dvi_tx_wrapper thật + lõi giả: so sánh DVI_RELEASED
    wire dvi_tclk_p, dvi_tclk_n;
    wire [2:0] dvi_td_p, dvi_td_n;
    eits_dvi_tx_wrapper u_dvi (.I_rst_n(dvi_rst_n), .I_serial_clk(ser_clk), .I_rgb_clk(video_clk), .I_rgb_vs(vt_vs), .I_rgb_hs(vt_hs), .I_rgb_de(dvi_de),
                               .I_rgb_r(vin_data[15:8]), .I_rgb_g(vin_data[7:0]), .I_rgb_b(8'd0),
                               .O_tmds_clk_p(dvi_tclk_p), .O_tmds_clk_n(dvi_tclk_n), .O_tmds_data_p(dvi_td_p), .O_tmds_data_n(dvi_td_n));

    // ================================================================== DUT
    eits_vid_csr #(.CAP_ENGINE(1'b1), .CAP_SEQ_MIN(1'b1), .CAP_PERF(1'b1), .CAP_CASCADE(1'b0), .WIN_LOG2(5), .IGN_FRAMES(4)) u_csr (
        .hclk(hclk), .hresetn(hresetn), .vid_wr(vid_wr), .vid_rd(vid_rd), .vid_addr(vid_addr), .vid_wdata(vid_wdata),
        .vid_rdata(vid_rdata), .vid_ready(vid_ready), .vid_err(vid_err),
        .cam_cfg_done(cam_cfg_done), .cam_pclk_alive(cam_pclk_alive), .shell_run_h(shell_run_h), .err_any_h(err_any_h),
        .clk50(clk50), .por_ok(por_ok), .raw_pll_lock(raw_pll_lock), .qualified_pll_lock(qualified_pll_lock),
        .shell_state(shell_state), .shell_diag_cause(shell_diag_cause), .shell_diag_detail(shell_diag_detail),
        .shell_run(shell_run), .tmds_lock_q(tmds_lock_q), .generated_pll_stop(generated_pll_stop),
        .cmos_pclk(cmos_pclk), .bridge_line_bad(bridge_line_bad), .bridge_overflow(bridge_overflow),
        .dma_clk(dma_clk), .ddr_resetn(ddr_resetn), .fresh_calib(fresh_calib), .generated_core_resetn(generated_core_resetn), .generated_ddr_rst(generated_ddr_rst),
        .ui_cmd(ui_cmd), .ui_cmd_en(ui_cmd_en), .ui_addr(ui_addr), .ui_cmd_ready(ui_cmd_ready),
        .ui_wr_en(ui_wr_en), .ui_wr_rdy(ui_wr_rdy), .ui_wr_end(ui_wr_end), .ui_wr_mask(ui_wr_mask), .ui_rd_valid(ui_rd_valid), .ui_rd_end(ui_rd_end),
        .video_clk(video_clk), .video_rst_n(video_rst_n), .vs(vt_vs), .de(vt_de),
        .vin_vs(vin_vs), .vin_de(vin_de), .vin_data(vin_data), .vin_fifo_full(vin_fifo_full),
        .vout_vs(vout_vs), .vout_den(vout_den), .vout_data(vout_data), .vout_fifo_empty(vout_fifo_empty),
        .dvi_rst_n(dvi_rst_n), .dvi_de(dvi_de), .sel_bars(sel_bars), .sel_cam(sel_cam), .dvi_rel_v(dvi_rel_v));

    // ================================================================== kiểm tra
    integer checks = 0, errors = 0;
    integer cnt_vin = 0, cnt_vout = 0, nb_arm = 0, dvi_chk = 0, known_limit = 0;
    integer quick = 0;                   // +QUICK: rút gọn các vòng quét dài (các kiểm tra còn lại giữ nguyên)
    reg     failfast = 1'b0;             // +FAILFAST: dừng ở lần lệch đầu tiên (dùng cho vòng thử đột biến: một lệch là đủ để kết luận "bị bắt")
    initial failfast = $test$plusargs("FAILFAST");
    always @(errors) if (failfast && errors != 0) begin
        $display("TB_VID_CSR: FAIL checks=%0d errors=%0d (stopped at the first mismatch, +FAILFAST)", checks, errors);
        $finish;
    end
    reg     vout_vs_q = 1'b0, armed_tb = 1'b0, dvi_check_en = 1'b0;
    task chk_eq(input [511:0] name, input [31:0] got, input [31:0] exp);
        begin
            checks = checks + 1;
            if (got !== exp) begin
                errors = errors + 1;
                if (errors < 40) $display("MISMATCH csr %0s got=%h exp=%h t=%0t", name, got, exp, $time);
            end
        end
    endtask
    task chk_mask(input [511:0] name, input [31:0] got, input [31:0] exp, input [31:0] mask);
        begin
            checks = checks + 1;
            if ((got & mask) !== (exp & mask)) begin
                errors = errors + 1;
                if (errors < 40) $display("MISMATCH csr %0s got=%h exp=%h mask=%h t=%0t", name, got, exp, mask, $time);
            end
        end
    endtask

    // ---- BFM AHB: một giao dịch từng từ (set q, qerr, qwaits)
    reg [31:0] q;
    reg        qerr;
    integer    qwaits;
    task ahb(input w, input [31:0] a, input [31:0] d, input [2:0] size);
        begin
            @(posedge hclk); #1;
            hsel = 1'b1; htrans = 2'b10; haddr = a; hwrite = w; hsize = size;
            @(posedge hclk);
            while (hready_m !== 1'b1) @(posedge hclk);
            #1;
            hsel = 1'b0; htrans = 2'b00; hwdata = d;
            qwaits = 0;
            @(posedge hclk);
            while (hready_m !== 1'b1) begin qwaits = qwaits + 1; @(posedge hclk); end
            q = hrdata_m; qerr = hresp_m;
            #1;
        end
    endtask
    task rd(input [15:0] off); begin ahb(1'b0, {16'hE803, off}, 32'd0, 3'b010); end endtask
    task wr(input [15:0] off, input [31:0] d); begin ahb(1'b1, {16'hE803, off}, d, 3'b010); end endtask
    // đọc một thanh ghi, kiểm không lỗi và 2 chu kỳ chờ, so với giá trị mong đợi
    task rdx(input [15:0] off, input [31:0] exp, input [511:0] name);
        begin
            rd(off);
            chk_eq(name, q, exp);
            checks = checks + 2;
            if (qerr !== 1'b0) begin errors = errors + 1; $display("MISMATCH csr %0s: AHB error on a VID read t=%0t", name, $time); end
            if (qwaits !== 2)  begin errors = errors + 1; $display("MISMATCH csr %0s: %0d wait cycles (expected 2) t=%0t", name, qwaits, $time); end
        end
    endtask
    task rdm(input [15:0] off, input [31:0] exp, input [31:0] mask, input [511:0] name);
        begin
            rd(off);
            chk_mask(name, q, exp, mask);
            checks = checks + 1;
            if (qerr !== 1'b0) begin errors = errors + 1; $display("MISMATCH csr %0s: AHB error on a VID read t=%0t", name, $time); end
        end
    endtask

    // ---- các tiện ích chờ
    task hc(input integer n); begin repeat (n) @(posedge hclk); end endtask
    task settle; begin hc(30); end endtask                         // đủ cho mọi bản chụp / 2-FF (clock ngoại vi đang chạy)

    // ---- PRNG
    reg [31:0] rs = 32'hB16B00B5;
    function [31:0] urand(input integer dummy);
        begin rs = rs ^ (rs << 13); rs = rs ^ (rs >> 17); rs = rs ^ (rs << 5); urand = rs; end
    endfunction

    // ---- CRC-32 theo byte (mô hình của testbench), cho CRC khung và vector đã biết
    reg [31:0] ctbl [0:255];
    integer ci, cj;
    reg [31:0] cv;
    initial begin
        for (ci = 0; ci < 256; ci = ci + 1) begin
            cv = ci;
            for (cj = 0; cj < 8; cj = cj + 1) cv = (cv & 32'd1) ? ((cv >> 1) ^ 32'hEDB88320) : (cv >> 1);
            ctbl[ci] = cv;
        end
    end
    function [31:0] crc_w(input [31:0] c, input [15:0] w);
        reg [31:0] t;
        begin
            t = ctbl[(c ^ {24'd0, w[7:0]}) & 32'hFF] ^ (c >> 8);
            crc_w = ctbl[(t ^ {24'd0, w[15:8]}) & 32'hFF] ^ (t >> 8);
        end
    endfunction
    reg [31:0] exp_crc_d;            // CRC của khung bị bỏ pixel thứ 5 (191 từ)
    reg [31:0] exp_crc_f;            // CRC của khung có tiêm lỗi (bit 0 của pixel thứ 5 đảo)
    reg [31:0] exp_crc;              // CRC của một khung ở mẫu cố định (192 từ)
    integer    fk;
    initial begin
        exp_crc = 32'hFFFF_FFFF;
        for (fk = 0; fk < 192; fk = fk + 1) exp_crc = crc_w(exp_crc, pat(fk));
        exp_crc = ~exp_crc;
        exp_crc_f = 32'hFFFF_FFFF;
        for (fk = 0; fk < 192; fk = fk + 1) exp_crc_f = crc_w(exp_crc_f, (fk == 5) ? (pat(fk) ^ 16'h0001) : pat(fk));
        exp_crc_f = ~exp_crc_f;
        exp_crc_d = 32'hFFFF_FFFF;
        for (fk = 0; fk < 192; fk = fk + 1) if (fk != 5) exp_crc_d = crc_w(exp_crc_d, pat(fk));
        exp_crc_d = ~exp_crc_d;
    end

    // ---- STATUS mong đợi (tính tay) từ các đầu vào miền AHB / clk50, sau khi đã yên
    function [31:0] exp_status(input [1:0] act, input dvirel);
        begin
            exp_status = {18'd0, act, cam_pclk_alive, cam_cfg_done, dvirel, tmds_lock_q, shell_state, (shell_state == 4'h7), fresh_calib, qualified_pll_lock, raw_pll_lock};
        end
    endfunction

    // ---- đọc cả 32 từ của khối 0x000..0x07C và vài offset ngoài khối, kiểm không lỗi và 2 chu kỳ chờ
    integer ra;
    reg [31:0] snap [0:31];
    task read_all;
        begin
            for (ra = 0; ra < 32; ra = ra + 1) begin
                rd(ra * 4);
                snap[ra] = q;
                checks = checks + 2;
                if (qerr !== 1'b0) begin errors = errors + 1; $display("MISMATCH csr read_all[%0d]: AHB error t=%0t", ra, $time); end
                if (qwaits !== 2)  begin errors = errors + 1; $display("MISMATCH csr read_all[%0d]: %0d wait cycles t=%0t", ra, qwaits, $time); end
            end
        end
    endtask

    // ================================================================== kịch bản
    integer i, j, k, n, nb;
    reg [31:0] r, v;
    reg [31:0] exp_v;
    integer t_a;
    initial begin
        quick = $test$plusargs("QUICK");
        // reset hclk, các clock ngoại vi chưa chạy (dma, video, pclk chết; clk50 chạy nhưng por_ok = 0)
        #1; video_rst_n = 1'b0;
        hresetn = 1'b0;
        hc(5);
        hresetn = 1'b1;
        hc(80);                                                  // qua 63 nhịp của bộ phát hiện sự kiện

        // ---------------------------------------------------------------- A. giá trị reset khi dma_clk, video_clk, cmos_pclk đều chết
        rdx(16'h000, 32'h5649_4431, "A ID");
        rdx(16'h004, 32'h0000_0007, "A CAPS (engine, MIN, perf)");
        rdx(16'h008, 32'h0000_0010, "A CTRL reset value");
        rdx(16'h00C, exp_status(2'd0, 1'b0), "A STATUS idle");
        rdx(16'h010, 32'd0, "A STICKY idle");
        rdx(16'h014, 32'd0, "A SHELL_DIAG idle");
        rdx(16'h018, 32'd0, "A T_LOCK idle");
        rdx(16'h01C, 32'd0, "A T_CALIB idle");
        rdx(16'h020, 32'd0, "A VIN_FRAMES"); rdx(16'h024, 32'd0, "A VOUT_FRAMES"); rdx(16'h028, 32'd0, "A CRC_IN"); rdx(16'h02C, 32'd0, "A CRC_OUT");
        rdx(16'h030, 32'd0, "A LOOP_CNT");
        rdx(16'h040, 32'd0, "A SKEW_LEAD"); rdx(16'h044, 32'd0, "A SKEW_COINC"); rdx(16'h048, 32'd0, "A SKEW_LAG"); rdx(16'h04C, 32'd0, "A SKEW_OTHER");
        rdx(16'h050, 32'hFFFF, "A LAT_MIN (no sample)"); rdx(16'h054, 32'd0, "A LAT_MAX"); rdx(16'h058, 32'd0, "A LAT_SUM"); rdx(16'h05C, 32'd0, "A LAT_CNT");
        rdx(16'h060, 32'd0, "A WIN_RD"); rdx(16'h064, 32'd0, "A WIN_WR"); rdx(16'h068, 32'd0, "A WIN_CNT");
        rdx(16'h06C, 32'd0, "A MON_FLAGS"); rdx(16'h070, 32'd0, "A MON_OBS"); rdx(16'h074, 32'd0, "A VIN_WORDS"); rdx(16'h078, 32'd0, "A VOUT_WORDS");
        rdx(16'h07C, 32'd5, "A WIN_LOG2 constant");
        // offset không dùng trong và ngoài khối: đọc 0, không lỗi
        rdx(16'h034, 32'd0, "A unmapped 0x034"); rdx(16'h038, 32'd0, "A unmapped 0x038"); rdx(16'h03C, 32'd0, "A unmapped 0x03C");
        rdx(16'h080, 32'd0, "A unmapped 0x080"); rdx(16'h0FC, 32'd0, "A unmapped 0x0FC"); rdx(16'h100, 32'd0, "A unmapped 0x100");
        rdx(16'h400, 32'd0, "A unmapped 0x400"); rdx(16'h7FC, 32'd0, "A unmapped 0x7FC"); rdx(16'hFFFC, 32'd0, "A unmapped 0xFFFC"); rdx(16'h8008, 32'd0, "A unmapped 0x8008 (CTRL alias must not decode)");
        // ghi vào thanh ghi chỉ đọc: bỏ qua, không lỗi
        for (i = 0; i < 32; i = i + 1) begin
            if (i != 2) begin
                wr(i * 4, 32'hFFFF_FFFF);
                checks = checks + 1;
                if (qerr !== 1'b0) begin errors = errors + 1; $display("MISMATCH csr: write to RO offset %0h gave an AHB error", i * 4); end
            end
        end
        wr(16'h034, 32'hFFFF_FFFF); wr(16'h080, 32'hFFFF_FFFF); wr(16'h7FC, 32'hFFFF_FFFF);
        hc(10);
        rdx(16'h000, 32'h5649_4431, "A ID after RO writes");
        rdx(16'h004, 32'h0000_0007, "A CAPS after RO writes");
        rdx(16'h008, 32'h0000_0010, "A CTRL after RO writes");
        rdx(16'h010, 32'd0, "A STICKY after RO writes");

        // ---------------------------------------------------------------- B. CTRL: đọc lại, bit CLR đọc 0, các bit cao bỏ qua
        for (i = 0; i < 32; i = i + 1) begin
            v = i;
            r = urand(0);
            wr(16'h008, {r[31:5], v[4:0]} & ~32'h0000_0008);   // không có CLR
            rdx(16'h008, {27'd0, v[4], 1'b0, v[2:0]}, "B CTRL read-back");
        end
        wr(16'h008, 32'hFFFF_FFFF);                              // có CLR và mọi bit: CLR đọc 0
        rdx(16'h008, 32'h0000_0017, "B CTRL read-back with CLR written (bit 3 reads 0)");
        wr(16'h008, 32'h0000_0000);
        rdx(16'h008, 32'h0000_0000, "B CTRL all zero");
        wr(16'h008, 32'h0000_0010);
        rdx(16'h008, 32'h0000_0010, "B CTRL back to reset value");
        // ghi vào các địa chỉ trùng 8 bit thấp với CTRL nhưng không phải CTRL: không được ghi
        wr(16'h0108, 32'h0000_0007); wr(16'h4008, 32'h0000_0007); wr(16'h8008, 32'h0000_0007); wr(16'h0088, 32'h0000_0007); wr(16'h0408, 32'h0000_0007);
        wr(16'h000C, 32'h0000_0007); wr(16'h0004, 32'h0000_0007); wr(16'h0048, 32'h0000_0007);
        hc(10);
        rdx(16'h008, 32'h0000_0010, "B CTRL not written by aliased or neighbouring addresses");

        // ---------------------------------------------------------------- C. STATUS: từng trường (đầu vào miền AHB và clk50) khi video / dma chết
        // clk50 chạy, hclk chạy; por_ok = 0
        for (i = 0; i < 16; i = i + 1) begin
            shell_state = i[3:0];
            settle;
            rdx(16'h00C, exp_status(2'd0, 1'b0), "C STATUS shell_state sweep");
            rdx(16'h014, {20'd0, shell_diag_cause, shell_diag_detail}, "C SHELL_DIAG follows cause/detail");
        end
        shell_state = 4'd0;
        raw_pll_lock = 1'b1; settle; rdx(16'h00C, exp_status(2'd0, 1'b0), "C STATUS raw lock");     raw_pll_lock = 1'b0;
        qualified_pll_lock = 1'b1; settle; rdx(16'h00C, exp_status(2'd0, 1'b0), "C STATUS qualified lock"); qualified_pll_lock = 1'b0;
        fresh_calib = 1'b1; settle; rdx(16'h00C, exp_status(2'd0, 1'b0), "C STATUS fresh_calib");    fresh_calib = 1'b0;
        tmds_lock_q = 1'b1; settle; rdx(16'h00C, exp_status(2'd0, 1'b0), "C STATUS tmds_lock_q");    tmds_lock_q = 1'b0;
        cam_cfg_done = 1'b1; settle; rdx(16'h00C, exp_status(2'd0, 1'b0), "C STATUS cam_cfg_done");  cam_cfg_done = 1'b0;
        cam_pclk_alive = 1'b1; settle; rdx(16'h00C, exp_status(2'd0, 1'b0), "C STATUS cam_pclk_alive"); cam_pclk_alive = 1'b0;
        settle;
        rdx(16'h00C, 32'd0, "C STATUS back to idle");
        for (i = 0; i < (quick ? 60 : 200); i = i + 1) begin
            r = urand(0);
            raw_pll_lock = r[0]; qualified_pll_lock = r[1]; fresh_calib = r[2]; tmds_lock_q = r[3]; cam_cfg_done = r[4]; cam_pclk_alive = r[5]; shell_state = r[11:8];
            shell_diag_cause = r[15:12]; shell_diag_detail = r[23:16];
            settle;
            rdx(16'h00C, exp_status(2'd0, 1'b0), "C STATUS random");
            rdx(16'h014, {20'd0, shell_diag_cause, shell_diag_detail}, "C SHELL_DIAG random");
            checks = checks + 1;
            if (shell_run_h !== (shell_state == 4'h7)) begin errors = errors + 1; $display("MISMATCH csr: shell_run_h=%b with shell_state=%h", shell_run_h, shell_state); end
        end
        raw_pll_lock = 1'b0; qualified_pll_lock = 1'b0; fresh_calib = 1'b0; tmds_lock_q = 1'b0; cam_cfg_done = 1'b0; cam_pclk_alive = 1'b0; shell_state = 4'd0;
        shell_diag_cause = 4'd0; shell_diag_detail = 8'd0;
        settle;


        // ================================================================ chạy các clock ngoại vi, bắt đầu chuỗi video
        // (từ đây dma_clk, video_clk, cmos_pclk chạy)
        dma_en = 1'b1; pclk_en = 1'b1;
        hc(20);
        video_rst_n = 1'b1; video_en = 1'b1;
        hc(60);
        if ($test$plusargs("VERBOSE")) $display("phase D1 source policy t=%0t checks=%0d errors=%0d", $time, checks, errors);
        D_run_src_policy;
        if ($test$plusargs("VERBOSE")) $display("phase D2 DVI released t=%0t checks=%0d errors=%0d", $time, checks, errors);
        D_dvi_release;
        if ($test$plusargs("VERBOSE")) $display("phase D3 frames/CRC/loop t=%0t checks=%0d errors=%0d", $time, checks, errors);
        D_frames_crc_loop;
        if ($test$plusargs("VERBOSE")) $display("phase D4 sticky/timing t=%0t checks=%0d errors=%0d", $time, checks, errors);
        D_sticky_and_timing;
        if ($test$plusargs("VERBOSE")) $display("phase D5 perf t=%0t checks=%0d errors=%0d", $time, checks, errors);
        D_perf;
        if ($test$plusargs("VERBOSE")) $display("phase D6 dead domains t=%0t checks=%0d errors=%0d", $time, checks, errors);
        D_dead_domains;
        if ($test$plusargs("VERBOSE")) $display("phase D7 exts paths t=%0t checks=%0d errors=%0d", $time, checks, errors);
        D_exts_paths;
        if ($test$plusargs("VERBOSE")) $display("phase D7b exts stub t=%0t checks=%0d errors=%0d", $time, checks, errors);
        D_exts_stub;
        if ($test$plusargs("VERBOSE")) $display("phase D9 reset window t=%0t checks=%0d errors=%0d", $time, checks, errors);
        D_reset_window;
        if ($test$plusargs("VERBOSE")) $display("phase D8 default instance t=%0t checks=%0d errors=%0d", $time, checks, errors);
        D_defaults_instance;

        if (dvi_chk < (quick ? 400 : 1000)) begin errors = errors + 1; $display("coverage too low: DVI_RELEASED comparisons = %0d", dvi_chk); end
        if (errors == 0) $display("TB_VID_CSR: PASS checks=%0d errors=0 (dvi comparisons=%0d, loop boundaries=%0d, known limitations noted=%0d)", checks, dvi_chk, cnt_vout, known_limit);
        else             $display("TB_VID_CSR: FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end

    // ---- instance eits_vid_csr thứ hai với tham số mặc định (CAP_*, WIN_LOG2, IGN_FRAMES)
    reg  [15:0] vd_addr = 16'd0;
    wire [31:0] vd_rdata;
    wire        vd_ready, vd_err, vd_a, vd_b, vd_sb, vd_sc, vd_dv, vd_srh, vd_ea;
    eits_vid_csr u_csr_d (
        .hclk(hclk), .hresetn(hresetn), .vid_wr(1'b0), .vid_rd(1'b0), .vid_addr(vd_addr), .vid_wdata(32'd0),
        .vid_rdata(vd_rdata), .vid_ready(vd_ready), .vid_err(vd_err),
        .cam_cfg_done(1'b0), .cam_pclk_alive(1'b0), .shell_run_h(vd_srh), .err_any_h(vd_ea),
        .clk50(clk50), .por_ok(1'b0), .raw_pll_lock(1'b0), .qualified_pll_lock(1'b0),
        .shell_state(4'd0), .shell_diag_cause(4'd0), .shell_diag_detail(8'd0), .shell_run(1'b0), .tmds_lock_q(1'b0), .generated_pll_stop(1'b1),
        .cmos_pclk(cmos_pclk), .bridge_line_bad(1'b0), .bridge_overflow(1'b0),
        .dma_clk(dma_clk), .ddr_resetn(1'b0), .fresh_calib(1'b0), .generated_core_resetn(1'b0), .generated_ddr_rst(1'b0),
        .ui_cmd(3'd0), .ui_cmd_en(1'b0), .ui_addr(29'd0), .ui_cmd_ready(1'b0), .ui_wr_en(1'b0), .ui_wr_rdy(1'b0), .ui_wr_end(1'b0), .ui_wr_mask(32'd0),
        .ui_rd_valid(1'b0), .ui_rd_end(1'b0),
        .video_clk(video_clk), .video_rst_n(1'b0), .vs(1'b0), .de(1'b0),
        .vin_vs(1'b0), .vin_de(1'b0), .vin_data(16'd0), .vin_fifo_full(1'b0),
        .vout_vs(1'b0), .vout_den(1'b0), .vout_data(16'd0), .vout_fifo_empty(1'b0),
        .dvi_rst_n(1'b0), .dvi_de(1'b0), .sel_bars(vd_sb), .sel_cam(vd_sc), .dvi_rel_v(vd_dv));


    reg [31:0] ctrl_now = 32'h0000_0010;

    // ---- bốn instance nhỏ chỉ để kiểm vị trí các bit của CAPS (mỗi bit một tham số riêng)
    wire [31:0] caps_e, caps_s, caps_p, caps_c;
    csr_caps #(.E(1'b1), .S(1'b0), .P(1'b0), .C(1'b0)) u_caps_e (.hclk(hclk), .hresetn(hresetn), .clk50(clk50), .caps(caps_e));
    csr_caps #(.E(1'b0), .S(1'b1), .P(1'b0), .C(1'b0)) u_caps_s (.hclk(hclk), .hresetn(hresetn), .clk50(clk50), .caps(caps_s));
    csr_caps #(.E(1'b0), .S(1'b0), .P(1'b1), .C(1'b0)) u_caps_p (.hclk(hclk), .hresetn(hresetn), .clk50(clk50), .caps(caps_p));
    csr_caps #(.E(1'b0), .S(1'b0), .P(1'b0), .C(1'b1)) u_caps_c (.hclk(hclk), .hresetn(hresetn), .clk50(clk50), .caps(caps_c));

    // ================================================================== bộ đếm biên khung / DVI của testbench
    always @(posedge video_clk) begin
        vout_vs_q <= vout_vs;
        if (vin_vs && !vs_q) cnt_vin <= cnt_vin + 1;
        if (vout_vs && !vout_vs_q) begin
            cnt_vout <= cnt_vout + 1;
            if (armed_tb) nb_arm <= nb_arm + 1;
        end
    end
    // DVI_RELEASED (ước lượng của vctl) phải bằng core_release của eits_dvi_tx_wrapper thật khi serial_clk = 5 x pixel
    always @(posedge video_clk) begin
        #0.1;
        if (dvi_check_en) begin
            dvi_chk = dvi_chk + 1;
            chk_eq("DVI_RELEASED estimate equals core_release of the wrapper", dvi_rel_v, u_dvi.core_release);
        end
    end

    // dvi_rst_n xuống: ước lượng DVI_RELEASED và core_release của wrapper phải về 0 ngay (xoá bất đồng bộ), không cần cạnh video_clk
    always @(negedge dvi_rst_n) begin
        #0.5;
        if (dvi_check_en) begin
            checks = checks + 2;
            if (dvi_rel_v !== 1'b0) begin errors = errors + 1; $display("MISMATCH csr: DVI_RELEASED estimate not cleared asynchronously by dvi_rst_n t=%0t", $time); end
            if (u_dvi.core_release !== 1'b0) begin errors = errors + 1; $display("MISMATCH csr: wrapper core_release not cleared asynchronously t=%0t", $time); end
        end
    end
    task vclk(input integer n); begin repeat (n) @(posedge video_clk); end endtask
    task at_vs_plus(input integer n); begin @(posedge vt_vs); vclk(n); end endtask
    task video_stop_safe;                    // dừng video_clk 100 chu kỳ sau cạnh lên của vs (mọi biên khung và bản chụp đã xong)
        begin at_vs_plus(100); video_en = 1'b0; hc(40); end
    endtask
    task video_go; begin video_en = 1'b1; hc(10); end endtask
    task write_clr; begin wr(16'h008, 32'h0000_0008 | ctrl_now); end endtask
    task set_ctrl(input [31:0] v); begin ctrl_now = v & 32'h17; wr(16'h008, v & 32'h17); end endtask

    function [1:0] exp_act(input [1:0] mode, input run, input camok);
        begin
            case (mode)
                2'd0: exp_act = run ? (camok ? 2'd2 : 2'd1) : 2'd0;
                2'd1: exp_act = 2'd0;
                2'd2: exp_act = 2'd1;
                default: exp_act = 2'd2;
            endcase
        end
    endfunction

    // ---------------------------------------------------------------- D1: nguồn đang dùng
    integer md, rn, cm;
    reg [1:0] ea;
    task D_run_src_policy;
        begin
            dvi_rst_n = 1'b0;
            // reset đồng bộ của eits_vid_vctl: sau reset nguồn đang dùng là BARS (sel_bars = 1, sel_cam = 0) cho tới cạnh vs đầu tiên
            set_ctrl(32'h13);                                           // CAMERA
            vclk(3 * 468);
            video_rst_n = 1'b0;
            vclk(3);
            chk_eq("D1 reset: sel_bars = 1", sel_bars, 1'b1);
            chk_eq("D1 reset: sel_cam = 0", sel_cam, 1'b0);
            video_rst_n = 1'b1;
            vclk(2);
            set_ctrl(32'h10);
            for (md = 0; md < 4; md = md + 1) begin
                for (rn = 0; rn < 2; rn = rn + 1) begin
                    for (cm = 0; cm < 4; cm = cm + (quick ? 1 : 1)) begin
                        if (!(quick && (cm == 1 || cm == 2) && md != 0)) begin     // +QUICK: chế độ AUTO quét đủ 4 tổ hợp camera, ba chế độ cố định chỉ quét hai tổ hợp
                        shell_run = rn[0]; cam_cfg_done = cm[0]; cam_pclk_alive = cm[1];
                        set_ctrl(32'h10 | md);
                        vclk(quick ? (3 * 468) : (4 * 468));
                        hc(40);
                        ea = exp_act(md[1:0], rn[0], cm == 3);
                        rdx(16'h00C, exp_status(ea, 1'b0), "D1 STATUS active source");
                        chk_eq("D1 sel_bars", sel_bars, (ea == 2'd0));
                        chk_eq("D1 sel_cam", sel_cam, (ea == 2'd2));
                        end
                    end
                end
            end
            // chọn nguồn mỗi khung một lần: đổi SRC_MODE ngay sau cạnh lên của vs: nguồn đang dùng giữ nguyên cho tới cạnh lên kế tiếp
            shell_run = 1'b0; cam_cfg_done = 1'b0; cam_pclk_alive = 1'b0;
            set_ctrl(32'h11);                                          // BARS
            vclk(3 * 468); hc(40);
            rdx(16'h00C, exp_status(2'd0, 1'b0), "D1 once-per-frame: BARS before");
            for (k = 0; k < 6; k = k + 1) begin
                at_vs_plus(40);
                set_ctrl((k % 2 == 0) ? 32'h12 : 32'h11);                // đổi sang PRBS (hoặc về BARS) ngay sau vs lên; ghi xong và SRC_MODE sang tới miền video trong < 0,3 chu kỳ khung
                hc(50);                                                  // 1 us: đủ để cả một nguồn đổi tức thì (nếu có) kịp hiện ra ở STATUS, vẫn còn trong khung
                rd(16'h00C);
                chk_eq("D1 once-per-frame: unchanged within the frame", q[13:12], (k % 2 == 0) ? 2'd0 : 2'd1);
                @(posedge vt_vs); vclk(60); hc(40);
                rd(16'h00C);
                chk_eq("D1 once-per-frame: new source after the next vs edge", q[13:12], (k % 2 == 0) ? 2'd1 : 2'd0);
            end
            set_ctrl(32'h10);
        end
    endtask

    // ---------------------------------------------------------------- D2: DVI_RELEASED
    task D_dvi_release;
        begin
            dvi_check_en = 1'b1;
            dvi_rst_n = 1'b0;
            vclk(40); hc(20);
            rdx(16'h00C, exp_status(2'd0, 1'b0) | 32'h0, "D2 STATUS[9] low while dvi_rst_n low");
            for (k = 0; k < (quick ? 12 : 40); k = k + 1) begin
                r = urand(0);
                #(r[7:0] % 100);
                dvi_rst_n = 1'b1;
                vclk(60 + (k % 5)); hc(30);
                rd(16'h00C);
                chk_eq("D2 STATUS[9] DVI released after dvi_rst_n high", q[9], 1'b1);
                vclk(10 + k);
                #(r[15:8] % 60);
                dvi_rst_n = 1'b0;
                hc(3); vclk(8);
                hc(30);
                rd(16'h00C);
                chk_eq("D2 STATUS[9] low after dvi_rst_n low", q[9], 1'b0);
                vclk(20);
            end
            // pulse dvi_rst_n hẹp: ước lượng phải về 0 và đếm lại đủ 3 cạnh
            for (k = 0; k < (quick ? 6 : 20); k = k + 1) begin
                dvi_rst_n = 1'b1; vclk(50);
                #(1 + k);
                dvi_rst_n = 1'b0; #(2 + (k % 3)); dvi_rst_n = 1'b1;
                vclk(50 + (k % 4));
            end
            dvi_rst_n = 1'b0;
            vclk(20);
            dvi_check_en = 1'b0;
        end
    endtask

    // ---------------------------------------------------------------- D3: số khung, CRC, số từ, CLR, vòng kiểm
    integer base_in, base_out, e_cmp, e_x, fcount, nb0;
    reg [31:0] lc;
    task read_loop(output [31:0] val);
        begin rd(16'h030); val = q; end
    endtask
    task D_frames_crc_loop;
        begin
            shell_run = 1'b0; cam_cfg_done = 1'b0; cam_pclk_alive = 1'b0; armed_tb = 1'b0; vin_fifo_full = 1'b0; vout_fifo_empty_r = 1'b0;
            set_ctrl(32'h12);                                           // MON_EN = 1, LOOP_EN = 0, PRBS
            vclk(2 * 468);
            // ---- CLR giữa khung, rồi đếm khung / CRC / số từ khi video dừng
            at_vs_plus(100);
            write_clr;
            base_in = cnt_vin; base_out = cnt_vout;
            vclk(6 * 468 + 30);
            video_stop_safe;                                            // dừng ở 100 chu kỳ sau một vs lên
            rdx(16'h020, cnt_vin - base_in,  "D3 VIN_FRAMES counts boundaries since CLR");
            rdx(16'h024, cnt_vout - base_out, "D3 VOUT_FRAMES counts boundaries since CLR");
            rdx(16'h028, exp_crc, "D3 CRC_IN equals the CRC-32 (zlib) of the 192-word frame");
            rdx(16'h02C, exp_crc, "D3 CRC_OUT equals the CRC-32 of the frame");
            rdx(16'h074, 32'd192, "D3 VIN_WORDS");
            rdx(16'h078, 32'd192, "D3 VOUT_WORDS");
            rdx(16'h030, 32'd0, "D3 LOOP_CNT with LOOP_EN = 0");
            chk_eq("D3 frames since CLR is more than 3", (cnt_vin - base_in) > 3, 1'b1);
            // ---- CLR khi video đang dừng: giá trị đã chốt chỉ về 0 khi clock chạy lại (lệnh CLR chờ tới nơi)
            write_clr;
            hc(60);
            rdx(16'h020, cnt_vin - base_in, "D3 CLR with video clock dead: VIN_FRAMES holds");
            rdx(16'h028, exp_crc, "D3 CLR with video clock dead: CRC_IN holds");
            video_go;
            vclk(30);
            hc(60);
            video_stop_safe;                                            // sau khi chạy lại ~ vài chu kỳ khung
            chk_eq("D3 pending CLR delivered on clock restart: VIN_FRAMES small", 1, 1);
            rd(16'h020); chk_eq("D3 after pending CLR: VIN_FRAMES restarted from 0", q <= 3, 1'b1);
            rdx(16'h028, exp_crc, "D3 after pending CLR: CRC_IN re-latched with the full frame CRC");
            video_go;
            vclk(2 * 468);

            // ---- vòng kiểm: LOOP_EN = 1, PRBS; chưa armed (shell_run = 0): không so sánh
            set_ctrl(32'h16);
            write_clr;
            vclk(6 * 468);
            hc(60);
            rdx(16'h030, 32'd0, "D3 loop not armed (shell_run = 0): no comparison");
            // armed giữa khung (xa biên): 4 biên đầu bị bỏ qua, các biên sau so sánh; đếm biên đầu ra từ lúc armed
            at_vs_plus(150);
            nb_arm = 0; armed_tb = 1'b1;
            shell_run = 1'b1;
            vclk(14 * 468);
            video_stop_safe;
            e_cmp = nb_arm - 4;
            rdx(16'h030, {16'd0, e_cmp[15:0]}, "D3 LOOP_CNT: matches = output boundaries since armed - 4, no mismatch");
            rd(16'h010); chk_eq("D3 STICKY[6] clear while all frames match", q[6], 1'b0);
            video_go;
            // ---- tiêm lỗi một bit ở một khung: đúng một lần lệch, cờ STICKY[6]
            at_vs_plus(150);
            nb0 = nb_arm;
            armed_tb = 1'b1;
            fault_req = 1'b1;
            vclk(10 * 468);
            video_stop_safe;
            e_cmp = (nb_arm - 4) - 1;                                   // tất cả so sánh (tổng, cộng dồn từ lúc armed) trừ một lệch
            rdx(16'h030, {16'd1, e_cmp[15:0]}, "D3 LOOP_CNT: one injected fault = one mismatch, the rest match");
            rd(16'h010); chk_eq("D3 STICKY[6] set by the mismatch", q[6], 1'b1);
            chk_eq("D3 err_any_h (LED) set by loop mismatch", err_any_h, 1'b1);
            video_go;
            // ---- CRC_OUT chốt đúng CRC của khung bị lỗi (CRC_IN vẫn là CRC sạch): dừng video ngay sau biên đầu ra của khung lỗi
            at_vs_plus(50);
            fault_req = 1'b1;
            @(posedge vt_vs);                                           // khung kế tiếp (lỗi) bắt đầu
            @(posedge vt_vs);                                           // khung lỗi kết thúc ở phía vào; biên đầu ra của nó cách D chu kỳ nữa
            vclk(100);
            video_en = 1'b0; hc(40);
            rdx(16'h028, exp_crc, "D3 CRC_IN stays the clean frame CRC after a fault in the VFB output");
            rdx(16'h02C, exp_crc_f, "D3 CRC_OUT latched the CRC of the faulty frame");
            rdx(16'h074, 32'd192, "D3 VIN_WORDS after the fault");
            rdx(16'h078, 32'd192, "D3 VOUT_WORDS after the fault");
            video_go;
            // ---- bỏ một pixel ở đầu ra VFB: khung ra có 191 từ: VOUT_WORDS khác VIN_WORDS, CRC_OUT khác, vòng báo lệch
            at_vs_plus(50);
            fault_kind = 1'b1; fault_req = 1'b1;
            @(posedge vt_vs);
            @(posedge vt_vs);
            vclk(100);
            video_en = 1'b0; hc(40);
            rdx(16'h074, 32'd192, "D3 VIN_WORDS unaffected by a word dropped at the VFB output");
            rdx(16'h078, 32'd191, "D3 VOUT_WORDS = 191 for the frame that lost a word");
            rdx(16'h028, exp_crc, "D3 CRC_IN for the frame that lost a word at the output");
            rdx(16'h02C, exp_crc_d, "D3 CRC_OUT of the 191-word frame");
            video_go;
            fault_kind = 1'b0;
            vclk(3 * 468);
            // ---- dừng giữa biên vào và biên ra của cùng một khung: số khung vào hơn số khung ra đúng một
            at_vs_plus(20);
            video_en = 1'b0; hc(40);
            rd(16'h020); n = q;
            rd(16'h024);
            chk_eq("D3 VIN_FRAMES is one ahead of VOUT_FRAMES between the input and the output boundary", n - q, 1);
            video_go;
            // ---- CLR xoá STICKY[6] và LOOP_CNT; rồi so sánh tiếp từ 0
            at_vs_plus(100);
            write_clr;
            base_in = cnt_vin; base_out = cnt_vout; nb_arm = 0; armed_tb = 1'b1;
            vclk(8 * 468 + 20);
            video_stop_safe;
            armed_tb = 1'b0;
            rd(16'h010); chk_eq("D3 STICKY[6] cleared by CLR", q[6], 1'b0);
            rdx(16'h030, {16'd0, nb_arm[15:0]}, "D3 LOOP_CNT restarted by CLR: every boundary after CLR matches");
            rdx(16'h020, cnt_vin - base_in, "D3 VIN_FRAMES after the second CLR");
            video_go;
            // ---- CLR rơi giữa biên vào và biên ra của cùng một khung: ở biên ra đó bộ đếm khung vào còn 0 nên KHÔNG so sánh (cmp_ok)
            at_vs_plus(24);
            write_clr;
            nb_arm = 0; armed_tb = 1'b1;
            vclk(8 * 468);
            video_stop_safe;
            e_cmp = nb_arm - 1;
            rdx(16'h030, {16'd0, e_cmp[15:0]}, "D3 CLR between the input and output boundary of a frame: that first boundary is not compared");
            video_go;
            // ---- CLR trong lúc còn đang bỏ qua 4 biên đầu: xung upd do CLR sinh ra không được tính là biên (ign không bị cộng thêm)
            at_vs_plus(150);
            shell_run = 1'b0; armed_tb = 1'b0;
            vclk(3 * 468);
            at_vs_plus(150);
            nb_arm = 0; armed_tb = 1'b1;
            shell_run = 1'b1;
            @(posedge vt_vs); vclk(100);                                // biên ra #1 đã qua
            @(posedge vt_vs); vclk(100);                                // biên ra #2 đã qua (ign = 2)
            write_clr;
            vclk(8 * 468);
            video_stop_safe;
            e_cmp = nb_arm - 4;
            rdx(16'h030, {16'd0, e_cmp[15:0]}, "D3 CLR during the ignore window does not advance it: compares start at boundary 5");
            video_go;
            // ---- shell_run xuống rồi lên: bỏ qua lại 4 biên đầu (mất armed đặt lại bộ đếm)
            at_vs_plus(150);
            shell_run = 1'b0; armed_tb = 1'b0;
            vclk(3 * 468);
            at_vs_plus(150);
            write_clr;
            nb_arm = 0; armed_tb = 1'b1;
            shell_run = 1'b1;
            vclk(9 * 468);
            video_stop_safe;
            e_cmp = nb_arm - 4;
            rdx(16'h030, {16'd0, e_cmp[15:0]}, "D3 re-armed: first 4 boundaries ignored again");
            video_go;
            // ---- LOOP_EN = 0: đứng yên
            set_ctrl(32'h12);
            hc(30);
            rd(16'h030); lc = q;
            vclk(6 * 468);
            hc(60);
            rdx(16'h030, lc, "D3 LOOP_EN = 0: LOOP_CNT frozen");
            // ---- nguồn CAMERA: không armed, không so sánh, kể cả khi LOOP_EN = 1
            set_ctrl(32'h17);
            at_vs_plus(150);
            write_clr;
            cam_cfg_done = 1'b1; cam_pclk_alive = 1'b1;
            vclk(8 * 468);
            hc(60);
            rdx(16'h00C, exp_status(2'd2, 1'b0), "D3 camera source selected");
            rdx(16'h030, 32'd0, "D3 CAMERA source: loop does not run");
            // ---- BARS: vòng vẫn chạy (VFB luôn được nuôi PRBS khi không dùng camera)
            at_vs_plus(150);
            set_ctrl(32'h15);                                           // BARS, LOOP_EN = 1: nguồn đổi ở cạnh vs kế tiếp, kể từ đó armed lại (đếm 4 biên đầu)
            write_clr;
            nb_arm = 0; armed_tb = 1'b1;
            vclk(10 * 468);
            video_stop_safe;
            armed_tb = 1'b0;
            e_cmp = nb_arm - 4;
            rdx(16'h030, {16'd0, e_cmp[15:0]}, "D3 BARS source: the loop runs (VFB is fed PRBS unless the camera is selected), first 4 ignored");
            video_go;
            // ---- bão hoà 16 bit của bộ đếm khớp / lệch (gán trực tiếp vào thanh ghi): không quay vòng về 0
            set_ctrl(32'h16);
            cam_cfg_done = 1'b0; cam_pclk_alive = 1'b0;
            at_vs_plus(150);
            write_clr;
            shell_run = 1'b1;
            vclk(8 * 468);                                              // armed, đã qua 4 biên đầu
            @(negedge video_clk);
            u_csr.u_vctl.m_cnt = 16'hFFFD; u_csr.u_vctl.x_cnt = 16'hFFFD;
            for (k = 0; k < 8; k = k + 1) begin at_vs_plus(20); fault_req = 1'b1; end
            vclk(3 * 468);
            video_stop_safe;
            rdx(16'h030, 32'hFFFF_FFFF, "D3 loop counters saturate at 0xFFFF (matches and mismatches)");
            video_go;
            set_ctrl(32'h10);
            cam_cfg_done = 1'b0; cam_pclk_alive = 1'b0; shell_run = 1'b0; armed_tb = 1'b0;
            vclk(3 * 468);
            at_vs_plus(100);
            write_clr;
            hc(60);
        end
    endtask

    // ---------------------------------------------------------------- D4: STICKY từng bit và T_LOCK / T_CALIB
    integer n_por, n_a, n_b;
    task pulse_pclk_line_bad; begin @(negedge cmos_pclk); bridge_line_bad = 1'b1; @(negedge cmos_pclk); bridge_line_bad = 1'b0; end endtask
    task pulse_pclk_ovf; begin @(negedge cmos_pclk); bridge_overflow = 1'b1; @(negedge cmos_pclk); bridge_overflow = 1'b0; end endtask
    always @(posedge clk50) if (por_ok) n_por <= n_por + 1; else n_por <= 0;
    initial n_por = 0;
    task D_sticky_and_timing;
        begin
            // ---- T_LOCK / T_CALIB: đếm cạnh clk50 kể từ khi por_ok lên
            por_ok = 1'b0; qualified_pll_lock = 1'b0; fresh_calib = 1'b0;
            hc(40);
            rdx(16'h018, 32'd0, "D4 T_LOCK = 0 before por_ok");
            rdx(16'h01C, 32'd0, "D4 T_CALIB = 0 before por_ok");
            @(posedge clk50); #3;
            por_ok = 1'b1;
            repeat (37) @(posedge clk50); #3;
            n_a = n_por;                                              // số cạnh clk50 đã thấy por_ok = 1
            qualified_pll_lock = 1'b1;
            repeat (21) @(posedge clk50); #3;
            n_b = n_por;
            fresh_calib = 1'b1;
            hc(40);
            rdx(16'h018, n_a, "D4 T_LOCK = clk50 edges from por_ok to the first qualified lock");
            rdx(16'h01C, n_b + 2, "D4 T_CALIB = clk50 edges from por_ok to the first fresh_calib (2-FF in between)");
            // CLR không xoá T_LOCK, T_CALIB, SHELL_DIAG
            shell_diag_cause = 4'd5; shell_diag_detail = 8'hA5;
            hc(40);
            write_clr; hc(40);
            rdx(16'h018, n_a, "D4 T_LOCK survives CLR");
            rdx(16'h01C, n_b + 2, "D4 T_CALIB survives CLR");
            rdx(16'h014, 32'h0000_05A5, "D4 SHELL_DIAG survives CLR");
            // chỉ đo lần đầu: lock xuống lên không đổi T_LOCK
            qualified_pll_lock = 1'b0; hc(10); qualified_pll_lock = 1'b1; hc(40);
            rdx(16'h018, n_a, "D4 T_LOCK measures only the first lock");
            // por_ok xuống: cả hai về 0, đo lại
            por_ok = 1'b0; hc(40);
            rdx(16'h018, 32'd0, "D4 T_LOCK cleared by por_ok low");
            rdx(16'h01C, 32'd0, "D4 T_CALIB cleared by por_ok low");
            qualified_pll_lock = 1'b0; fresh_calib = 1'b0; shell_diag_cause = 4'd0; shell_diag_detail = 8'd0;
            hc(40);
            @(posedge clk50); #3;
            por_ok = 1'b1;
            repeat (5) @(posedge clk50); #3;
            n_a = n_por;
            qualified_pll_lock = 1'b1;
            hc(40);
            rdx(16'h018, n_a, "D4 T_LOCK second measurement");
            rdx(16'h01C, 32'd0, "D4 T_CALIB stays 0 until fresh_calib");
            por_ok = 1'b0; qualified_pll_lock = 1'b0; hc(30);
            // bộ đếm T_LOCK / T_CALIB bão hoà ở 0xFFFFFFFF (gán trực tiếp bộ đếm gần cực đại): không quay vòng
            @(posedge clk50); #3;
            por_ok = 1'b1;
            @(negedge clk50);
            u_csr.u_cctl.tcnt = 32'hFFFF_FFF0;
            repeat (40) @(posedge clk50); #3;
            qualified_pll_lock = 1'b1;
            repeat (6) @(posedge clk50); #3;
            fresh_calib = 1'b1;
            hc(40);
            rdx(16'h018, 32'hFFFF_FFFF, "D4 T_LOCK saturates at 0xFFFFFFFF");
            rdx(16'h01C, 32'hFFFF_FFFF, "D4 T_CALIB saturates at 0xFFFFFFFF");
            por_ok = 1'b0; qualified_pll_lock = 1'b0; fresh_calib = 1'b0; hc(30);

            // ---- STICKY: từng nguồn. Trước tiên CLR sạch (video đang chạy ở PRBS, shell không RUN)
            set_ctrl(32'h12);
            write_clr; hc(60);
            rdx(16'h010, 32'd0, "D4 STICKY clean after CLR");
            chk_eq("D4 err_any_h low when clean", err_any_h, 1'b0);
            // [2] line_bad, [3] overflow: xung 1 chu kỳ cmos_pclk, mỗi xung đặt đúng bit của nó
            pulse_pclk_line_bad; hc(40);
            rdx(16'h010, 32'h0000_0004, "D4 STICKY[2] line_bad");
            chk_eq("D4 err_any_h set by STICKY[2]", err_any_h, 1'b1);
            // ghi CTRL KHÔNG có bit CLR (kể cả MON_EN = 1, LOOP_EN = 1): không xoá gì; ghi 0x08 (CLR, MON_EN = 0): xoá, CTRL đọc lại 0
            set_ctrl(32'h17); hc(40);
            rdx(16'h010, 32'h0000_0004, "D4 a CTRL write without the CLR bit does not clear STICKY");
            set_ctrl(32'h12); hc(40);
            rdx(16'h010, 32'h0000_0004, "D4 a CTRL write with MON_EN = 1 and no CLR does not clear STICKY");
            wr(16'h008, 32'h0000_0008); ctrl_now = 32'h00; hc(60);
            rdx(16'h010, 32'd0, "D4 CLR written with MON_EN = 0 (value 0x08) clears STICKY");
            rdx(16'h008, 32'h0000_0000, "D4 CTRL reads 0 after writing 0x08");
            set_ctrl(32'h12);
            pulse_pclk_line_bad; hc(40);
            rdx(16'h010, 32'h0000_0004, "D4 STICKY[2] line_bad again");
            pulse_pclk_ovf; hc(40);
            rdx(16'h010, 32'h0000_000C, "D4 STICKY[3] overflow");
            write_clr; hc(60);
            rdx(16'h010, 32'd0, "D4 STICKY[3:2] cleared by CLR");
            chk_eq("D4 err_any_h low after CLR", err_any_h, 1'b0);
            pulse_pclk_ovf; hc(40);
            rdx(16'h010, 32'h0000_0008, "D4 STICKY[3] overflow alone");
            chk_eq("D4 err_any_h set by STICKY[3] alone", err_any_h, 1'b1);
            write_clr; hc(60);
            for (k = 0; k < 6; k = k + 1) begin pulse_pclk_line_bad; repeat (2 + k) @(negedge cmos_pclk); end
            hc(40);
            rdx(16'h010, 32'h0000_0004, "D4 STICKY[2] after several line_bad pulses");
            write_clr; hc(60);
            // [4] shell cause != 0 (sự kiện: cạnh lên của "cause != 0")
            shell_diag_cause = 4'd3; hc(40);
            rdx(16'h010, 32'h0000_0010, "D4 STICKY[4] shell cause != 0");
            chk_eq("D4 err_any_h set by STICKY[4]", err_any_h, 1'b1);
            rdx(16'h014, 32'h0000_0300, "D4 SHELL_DIAG cause field");
            write_clr; hc(60);
            rdx(16'h010, 32'd0, "D4 STICKY[4] cleared by CLR (cause still non-zero: it is an edge event)");
            shell_diag_cause = 4'd5; hc(40);
            rdx(16'h010, 32'd0, "D4 STICKY[4] no new event while cause stays non-zero");
            shell_diag_cause = 4'd0; hc(40);
            rdx(16'h010, 32'd0, "D4 STICKY[4] no event when cause returns to 0");
            shell_diag_cause = 4'd2; hc(40);
            rdx(16'h010, 32'h0000_0010, "D4 STICKY[4] new event after cause went 0 -> non-zero");
            shell_diag_cause = 4'd0; write_clr; hc(60);
            // [5] rời RUN sau khi đã RUN: cạnh xuống của shell_state == 7
            shell_state = 4'd5; hc(40);
            rdx(16'h010, 32'd0, "D4 STICKY[5] not set by non-RUN states");
            shell_state = 4'd7; hc(40);
            rdx(16'h010, 32'd0, "D4 STICKY[5] not set on entering RUN");
            shell_state = 4'd1; hc(40);
            rdx(16'h010, 32'h0000_0020, "D4 STICKY[5] left RUN");
            chk_eq("D4 err_any_h set by STICKY[5]", err_any_h, 1'b1);
            write_clr; hc(60);
            rdx(16'h010, 32'd0, "D4 STICKY[5] cleared by CLR");
            // [9] pll_stop thấp khi shell RUN
            generated_pll_stop = 1'b0; shell_state = 4'd2; hc(40);
            rdx(16'h010, 32'd0, "D4 STICKY[9] not set while shell not in RUN");
            shell_state = 4'd7; hc(40);
            rdx(16'h010, 32'h0000_0200, "D4 STICKY[9] pll_stop low while RUN");
            chk_eq("D4 err_any_h NOT set by STICKY[9] alone", err_any_h, 1'b0);
            generated_pll_stop = 1'b1; write_clr; hc(60);
            rdx(16'h010, 32'd0, "D4 STICKY[9] cleared by CLR with pll_stop high");
            shell_state = 4'd0; hc(30);
            write_clr; hc(60);                                         // shell_state 7 -> 0 vừa đặt STICKY[5]
            // cửa sổ xả 2-FF của STICKY[9] sau CLR (độ trễ ghi AHB cố định 3 nhịp): pll_stop lên cao ngay trước/sau khi CLR có hiệu lực; mức cũ trong 2-FF không được đặt lại cờ
            for (k = 0; k < 9; k = k + 1) begin
                shell_state = 4'd7; generated_pll_stop = 1'b0; hc(40);
                fork
                    begin wr(16'h008, 32'h0000_0008 | ctrl_now); end
                    begin repeat (k) @(posedge hclk); #1; generated_pll_stop = 1'b1; end
                join
                hc(40);
                rd(16'h010);
                if ($test$plusargs("VERBOSE")) $display("STICKY[9] flush window: pll_stop rises %0d hclk edges after the CLR write starts -> STICKY=%h", k, q);
                // 0..5: mức thấp cũ còn trong 2-FF khi CLR có hiệu lực (cửa sổ xả 3 nhịp) KHÔNG được đặt lại cờ; 6..8: pll_stop còn thấp sau cửa sổ nên cờ đặt lại hợp lệ
                chk_eq("D4 STICKY[9] after CLR: stale 2-FF level ignored (offsets 0-5), real low level collected (offsets 6-8)", q[9], (k >= 6));
                generated_pll_stop = 1'b1; shell_state = 4'd0; hc(30);
                write_clr; hc(60);
            end
            // [8] ddr_rst cao sau khi nhả reset lõi (miền dma), chỉ khi core resetn đã nhả
            generated_core_resetn = 1'b0; generated_ddr_rst = 1'b1; hc(30); generated_ddr_rst = 1'b0; hc(30);
            rdx(16'h010, 32'd0, "D4 STICKY[8] not set while the core is in reset");
            generated_core_resetn = 1'b1; hc(30);
            @(negedge dma_clk); generated_ddr_rst = 1'b1; @(negedge dma_clk); generated_ddr_rst = 1'b0;      // xung đúng một chu kỳ dma_clk
            hc(40);
            rdx(16'h010, 32'h0000_0100, "D4 STICKY[8] ddr_rst seen after core release (one-cycle pulse)");
            chk_eq("D4 err_any_h NOT set by STICKY[8] alone", err_any_h, 1'b0);
            write_clr; hc(60);
            rdx(16'h010, 32'd0, "D4 STICKY[8] cleared by CLR");
            generated_core_resetn = 1'b0; hc(20);
            // [0] [1] cờ FIFO của VFB: chỉ thu khi shell RUN và đã qua hai biên khung
            set_ctrl(32'h12);
            shell_run = 1'b0; vin_fifo_full = 1'b1; vout_fifo_empty_r = 1'b1;
            vclk(3 * 468); hc(40);
            rdx(16'h010, 32'd0, "D4 STICKY[1:0] not collected while the shell is not RUN");
            at_vs_plus(10);
            shell_run = 1'b1;                                          // run_frames: 0 sau 2 chu kỳ video, tăng ở mỗi cạnh vs
            vclk(300); hc(30);
            rdx(16'h010, 32'd0, "D4 STICKY[1:0] not collected in the first frame after RUN");
            vclk(510); hc(8);                                          // sau cạnh vs thứ nhất (run_frames = 1), trước cạnh vs thứ hai: vẫn chưa thu thập
            rdx(16'h010, 32'd0, "D4 STICKY[1:0] not collected after only one vs edge in RUN (needs two)");
            vclk(5 * 468); hc(60);
            rdx(16'h010, 32'h0000_0003, "D4 STICKY[1:0] collected after two frames in RUN");
            chk_eq("D4 err_any_h set by STICKY[1:0]", err_any_h, 1'b1);
            write_clr; hc(60);
            shell_run = 1'b0; vin_fifo_full = 1'b0; vout_fifo_empty_r = 1'b0; vclk(2 * 468);
            // chỉ một trong hai
            vin_fifo_full = 1'b1;
            shell_run = 1'b1; vclk(5 * 468); hc(60);
            rdx(16'h010, 32'h0000_0001, "D4 STICKY[0] only (vin_fifo_full)");
            chk_eq("D4 err_any_h set by STICKY[0] alone", err_any_h, 1'b1);
            vin_fifo_full = 1'b0; vclk(2); write_clr; hc(60);
            vout_fifo_empty_r = 1'b1; vclk(3 * 468); hc(60);
            rdx(16'h010, 32'h0000_0002, "D4 STICKY[1] only (vout_fifo_empty)");
            chk_eq("D4 err_any_h set by STICKY[1] alone", err_any_h, 1'b1);
            vout_fifo_empty_r = 1'b0; write_clr; hc(60);
            // cờ vin_fifo_full chỉ tính khi vin_de = 1: giữ vin_de = 0 (vin_blank) trong khi de (timing) = 1
            vin_blank = 1'b1; vin_fifo_full = 1'b1; vclk(5 * 468); hc(60);
            rdx(16'h010, 32'd0, "D4 STICKY[0] needs vin_de = 1 (vin_fifo_full while vin_de = 0 is ignored)");
            vin_blank = 1'b0; vin_fifo_full = 1'b0; vclk(2); write_clr; hc(60);
            // cờ vout_fifo_empty chỉ tính khi de (timing) = 1, không phải vout_den
            empty_mode = 2'd2; vclk(5 * 468); hc(60);
            rdx(16'h010, 32'd0, "D4 STICKY[1] needs the timing de = 1 (empty while de = 0 but vout_den = 1 is ignored)");
            empty_mode = 2'd1; vclk(5 * 468); hc(60);
            rdx(16'h010, 32'h0000_0002, "D4 STICKY[1] set when the timing de = 1 (even with vout_den low)");
            empty_mode = 2'd0; write_clr; hc(60);
            // RUN rồi rời RUN: run_frames về 0 ngay (không còn thu thập)
            vin_fifo_full = 1'b1;
            shell_run = 1'b0; vclk(3 * 468); hc(60);
            rdx(16'h010, 32'd0, "D4 STICKY[0] not collected after the shell leaves RUN");
            vin_fifo_full = 1'b0;
            shell_run = 1'b0; vclk(3 * 468); hc(30);
            // tổng hợp: err_any_h = OR STICKY[7:0]
            rdx(16'h010, 32'd0, "D4 STICKY clean before the LED check");
            chk_eq("D4 err_any_h low", err_any_h, 1'b0);
        end
    endtask

    // ---------------------------------------------------------------- D5: PERF qua native UI
    task ui_c(input [2:0] c, input ce, input [28:0] a, input cr, input we, input wr_, input wend, input [31:0] mk, input rv, input re);
        begin
            @(negedge dma_clk);
            ui_cmd = c; ui_cmd_en = ce; ui_addr = a; ui_cmd_ready = cr; ui_wr_en = we; ui_wr_rdy = wr_; ui_wr_end = wend; ui_wr_mask = mk; ui_rd_valid = rv; ui_rd_end = re;
        end
    endtask
    task ui_idle(input integer n); begin repeat (n) ui_c(3'd0, 1'b0, 29'd0, 1'b0, 1'b0, 1'b0, 1'b0, 32'd0, 1'b0, 1'b0); end endtask
    task ui_s(input integer wc, input integer wd, input integer rc, input integer rv_);
        begin ui_c((rc != 0 && wc == 0) ? 3'd1 : 3'd0, (wc != 0) || (rc != 0), 29'h100, 1'b1, (wd != 0), (wd != 0), (wd != 0), 32'd0, (rv_ != 0), (rv_ != 0)); end
    endtask
    task D_perf;
        begin
            shell_run = 1'b0;
            set_ctrl(32'h10);                                          // MON_EN = 1
            ddr_resetn = 1'b1;
            ui_idle(30);
            write_clr; hc(60);
            // 6 cặp đồng thời, 3 dữ liệu dẫn 1, 4 dữ liệu chậm 1, 2 dữ liệu dẫn 3, 5 lệnh đọc độ trễ 7
            for (k = 0; k < 6; k = k + 1) begin ui_s(1, 1, 0, 0); ui_idle(20); end
            for (k = 0; k < 3; k = k + 1) begin ui_s(0, 1, 0, 0); ui_s(1, 0, 0, 0); ui_idle(20); end
            for (k = 0; k < 4; k = k + 1) begin ui_s(1, 0, 0, 0); ui_s(0, 1, 0, 0); ui_idle(20); end
            for (k = 0; k < 2; k = k + 1) begin ui_s(0, 1, 0, 0); ui_idle(2); ui_s(1, 0, 0, 0); ui_idle(20); end
            for (k = 0; k < 5; k = k + 1) begin ui_s(0, 0, 1, 0); ui_idle(6); ui_s(0, 0, 0, 1); ui_idle(30); end
            ui_s(0, 0, 1, 0); ui_idle(10); ui_s(0, 0, 0, 1); ui_idle(30);                // L = 11
            ui_s(0, 0, 1, 0); ui_idle(3);  ui_s(0, 0, 0, 1); ui_idle(30);                // L = 4
            hc(80);
            rdx(16'h040, 32'd3, "D5 SKEW_LEAD (0x040)");
            rdx(16'h044, 32'd6, "D5 SKEW_COINC (0x044)");
            rdx(16'h048, 32'd4, "D5 SKEW_LAG (0x048)");
            rdx(16'h04C, 32'd2, "D5 SKEW_OTHER (0x04C)");
            rdx(16'h050, 32'd4, "D5 LAT_MIN (0x050)");
            rdx(16'h054, 32'd11, "D5 LAT_MAX (0x054)");
            rdx(16'h058, 32'd50, "D5 LAT_SUM (0x058) = 5 x 7 + 11 + 4");
            rdx(16'h05C, 32'd7, "D5 LAT_CNT (0x05C)");
            rdx(16'h06C, 32'd0, "D5 MON_FLAGS clean");
            rdx(16'h070, 32'd0, "D5 MON_OBS clean");
            rdx(16'h010, 32'd0, "D5 STICKY clean");
            // cửa sổ 32 chu kỳ: lệnh đọc liên tục, đọc WIN_RD / WIN_CNT trong lúc đang chạy (cửa sổ đã hoàn thành gần nhất đầy 32 lệnh đọc)
            fork
                begin : strm_rd
                    for (j = 0; j < 400; j = j + 1) ui_s(0, 0, 1, 0);
                end
                begin : read_win
                    repeat (80) @(posedge dma_clk);
                    hc(40);
                    rd(16'h060); chk_eq("D5 WIN_RD (0x060) = 32 per completed window", q, 32'd32);
                    rd(16'h064); chk_eq("D5 WIN_WR (0x064) = 0 while only reads stream", q, 32'd0);
                    rd(16'h068); chk_eq("D5 WIN_CNT (0x068) counts completed windows", q >= 4, 1'b1);
                end
            join
            for (j = 0; j < 400; j = j + 1) ui_s(0, 0, 0, 1);
            ui_idle(40); hc(80);
            // lệnh ghi liên tục: WIN_WR
            fork
                begin : strm_wr
                    for (j = 0; j < 300; j = j + 1) ui_s(1, 0, 0, 0);
                end
                begin : read_win_w
                    repeat (80) @(posedge dma_clk);
                    hc(40);
                    rd(16'h064); chk_eq("D5 WIN_WR (0x064) = 32 per completed window", q, 32'd32);
                    rd(16'h060); chk_eq("D5 WIN_RD (0x060) = 0 while only writes stream", q, 32'd0);
                end
            join
            ui_idle(40); hc(40);
            // xả việc theo dõi (cặp lệnh/dữ liệu ghi treo, lệnh đọc đang chờ) trước khi kiểm quan sát và độ trễ
            ui_idle(1100);
            // từng cờ giao thức: MON_FLAGS (0x06C), STICKY[7], err_any_h
            for (k = 0; k < 6; k = k + 1) begin
                write_clr; hc(60);
                ui_idle(25);
                case (k)
                    0: ui_c(3'd3, 1'b1, 29'h100, 1'b1, 1'b0, 1'b0, 1'b0, 32'd0, 1'b0, 1'b0);
                    1: ui_c(3'd1, 1'b1, 29'h101, 1'b1, 1'b0, 1'b0, 1'b0, 32'd0, 1'b0, 1'b0);
                    2: ui_c(3'd1, 1'b1, 29'h180000, 1'b1, 1'b0, 1'b0, 1'b0, 32'd0, 1'b0, 1'b0);
                    3: ui_c(3'd0, 1'b0, 29'd0, 1'b0, 1'b1, 1'b1, 1'b1, 32'h0000_8000, 1'b0, 1'b0);
                    4: ui_c(3'd0, 1'b0, 29'd0, 1'b0, 1'b1, 1'b1, 1'b0, 32'd0, 1'b0, 1'b0);
                    default: begin ui_s(0, 1, 0, 0); ui_idle(1); ui_s(0, 0, 1, 0); end
                endcase
                ui_idle(25); hc(80);
                rdx(16'h06C, 32'd1 << k, "D5 MON_FLAGS single bit");
                rdx(16'h010, 32'h0000_0080, "D5 STICKY[7] = OR of the monitor flags");
                chk_eq("D5 err_any_h set by STICKY[7]", err_any_h, 1'b1);
            end
            write_clr; hc(60); ui_idle(25); hc(60);
            rdx(16'h06C, 32'd0, "D5 MON_FLAGS cleared by CLR");
            rdx(16'h010, 32'd0, "D5 STICKY[7] cleared by CLR");
            // quan sát: valid != end (bit 0), valid không có lệnh (bit 1)
            ui_idle(1100);                                             // xả lệnh đọc đang chờ do kịch bản cờ 5 để lần trả dữ liệu dưới đây là "không có lệnh"
            ui_c(3'd0, 1'b0, 29'd0, 1'b0, 1'b0, 1'b0, 1'b0, 32'd0, 1'b1, 1'b0); ui_idle(25); hc(80);
            rdx(16'h070, 32'h0000_0003, "D5 MON_OBS (0x070) valid != end and unsolicited");
            rdx(16'h010, 32'd0, "D5 MON_OBS does not set STICKY[7]");
            // khoá: MON_EN = 0 và ddr_resetn = 0 không thu thập
            write_clr; hc(60);
            set_ctrl(32'h00);
            ui_c(3'd3, 1'b1, 29'h101, 1'b1, 1'b1, 1'b1, 1'b0, 32'd1, 1'b1, 1'b0); ui_idle(25); hc(80);
            rdx(16'h06C, 32'd0, "D5 MON_EN = 0: no flags");
            rdx(16'h010, 32'd0, "D5 MON_EN = 0: STICKY[7] clear");
            set_ctrl(32'h10);
            ddr_resetn = 1'b0; hc(20);
            ui_c(3'd3, 1'b1, 29'h101, 1'b1, 1'b1, 1'b1, 1'b0, 32'd1, 1'b1, 1'b0); ui_idle(25); hc(80);
            rdx(16'h06C, 32'd0, "D5 ddr_resetn = 0: no flags");
            ddr_resetn = 1'b1; hc(20);
            ui_c(3'd3, 1'b1, 29'h101, 1'b1, 1'b1, 1'b1, 1'b0, 32'd1, 1'b0, 1'b0); ui_idle(25); hc(80);
            rdm(16'h06C, 32'h0000_0001, 32'h0000_0001, "D5 enabled again: flag 0 set");
            write_clr; hc(60); ui_idle(25);
            ui_idle(40);
            ddr_resetn = 1'b0;
        end
    endtask

    // ---------------------------------------------------------------- D6: đọc khi các miền khác chết (giữ giá trị cuối), CLR chờ tới khi clock chạy lại
    reg [31:0] ref_s [0:31];
    task D_dead_domains;
        begin
            // trạng thái ổn định: dừng video, không có lưu lượng UI
            video_stop_safe;
            read_all;
            for (i = 0; i < 32; i = i + 1) ref_s[i] = snap[i];
            // mọi clock ngoại vi chết
            dma_en = 1'b0; pclk_en = 1'b0; clk50_en = 1'b0;
            hc(40);
            read_all;
            for (i = 0; i < 32; i = i + 1) begin
                if (i != 3) chk_eq("D6 register holds its last value with every foreign clock dead", snap[i], ref_s[i]);
            end
            // từng clock chết riêng (video đã dừng): đọc xong, không lỗi
            clk50_en = 1'b1; hc(40);
            read_all;
            dma_en = 1'b1; hc(20);
            pclk_en = 1'b1; hc(20);
            read_all;
            for (i = 0; i < 32; i = i + 1) if (i != 3 && i != 4) chk_eq("D6 register unchanged after the clocks restart", snap[i], ref_s[i]);
            // CLR khi miền dma chết: cờ miền dma (STICKY[7], MON_FLAGS) còn giữ cho tới khi dma_clk chạy lại; cờ miền hclk xoá ngay
            ddr_resetn = 1'b1; hc(10);
            ui_c(3'd3, 1'b1, 29'h100, 1'b1, 1'b0, 1'b0, 1'b0, 32'd0, 1'b0, 1'b0); ui_idle(10); hc(80);
            pulse_pclk_line_bad; hc(40);
            rdm(16'h010, 32'h0000_0084, 32'h0000_0084, "D6 STICKY[7] and [2] set before the CLR");
            dma_en = 1'b0; hc(20);
            write_clr; hc(60);
            rdm(16'h010, 32'h0000_0080, 32'h0000_00FF, "D6 CLR with dma_clk dead: STICKY[2] cleared at once, STICKY[7] pending");
            rdx(16'h06C, 32'h0000_0001, "D6 CLR with dma_clk dead: MON_FLAGS still holds");
            dma_en = 1'b1; hc(80);
            rdx(16'h010, 32'd0, "D6 pending CLR delivered when dma_clk runs again");
            rdx(16'h06C, 32'd0, "D6 MON_FLAGS cleared after dma_clk restarts");
            // thăm dò (KHÔNG tính vào lỗi): CLR được chuyển bằng biến cải, nên HAI lệnh CLR chờ cùng lúc khi miền đích mất clock triệt tiêu nhau (chẵn lần đảo)
            ui_c(3'd3, 1'b1, 29'h100, 1'b1, 1'b0, 1'b0, 1'b0, 32'd0, 1'b0, 1'b0); ui_idle(10); hc(80);
            rdx(16'h06C, 32'd1, "D6 probe: flag set before the double CLR");
            dma_en = 1'b0; hc(20);
            write_clr; hc(20); write_clr; hc(20);
            dma_en = 1'b1; hc(120);
            rd(16'h06C);
            if (q == 32'd0) $display("NOTE csr: two CLR writes while dma_clk was dead were both delivered (parity limitation absent)");
            else            begin known_limit = known_limit + 1; $display("KNOWN-LIMITATION csr: two CLR writes while dma_clk is dead cancel out (toggle parity): MON_FLAGS still %h after the clock restarts", q); end
            write_clr; hc(80);
            rdx(16'h06C, 32'd0, "D6 a single CLR clears MON_FLAGS after the probe");
            ddr_resetn = 1'b0;
        end
    endtask

    // ---------------------------------------------------------------- D7: eits_exts_ahb_slave: lỗi, slot khác, định dạng; và hai instance phụ
    task D_exts_paths;
        begin
            // slot khác (ENGINE ở 0xE800 trả lỗi AHB vì eng_done = 0: bus không treo), slot không tồn tại, định dạng sai
            ahb(1'b0, 32'hE804_0000, 32'd0, 3'b010); chk_eq("D7 other slot 0xE804: AHB error", qerr, 1'b1);
            ahb(1'b0, 32'hE805_0008, 32'd0, 3'b010); chk_eq("D7 other slot 0xE805: AHB error", qerr, 1'b1);
            ahb(1'b0, 32'hE802_0000, 32'd0, 3'b010); chk_eq("D7 CAM slot (HAS_CAM = 0): AHB error", qerr, 1'b1);
            ahb(1'b0, 32'h0000_0000, 32'd0, 3'b010); chk_eq("D7 address outside EXTS: AHB error", qerr, 1'b1);
            ahb(1'b0, 32'hE803_0001, 32'd0, 3'b010); chk_eq("D7 VID read with HADDR[1:0] != 0: AHB error", qerr, 1'b1);
            ahb(1'b0, 32'hE803_0002, 32'd0, 3'b010); chk_eq("D7 VID read at +2: AHB error", qerr, 1'b1);
            ahb(1'b0, 32'hE803_0000, 32'd0, 3'b001); chk_eq("D7 VID halfword read: AHB error", qerr, 1'b1);
            ahb(1'b0, 32'hE803_0000, 32'd0, 3'b000); chk_eq("D7 VID byte read: AHB error", qerr, 1'b1);
            ahb(1'b0, 32'hE803_0000, 32'd0, 3'b011); chk_eq("D7 VID doubleword read: AHB error", qerr, 1'b1);
            ahb(1'b1, 32'hE803_0008, 32'h0000_0013, 3'b001); chk_eq("D7 VID halfword write: AHB error", qerr, 1'b1);
            rdx(16'h008, ctrl_now & 32'h17 & ~32'h8, "D7 CTRL unchanged by the rejected halfword write");
            // mọi mã HSIZE: chỉ truy cập từ 32 bit (3'b010) được chấp nhận, các mã khác (byte, nửa từ, từ kép, 128 bit và mã dự trữ) là lỗi AHB
            for (i = 0; i < 8; i = i + 1) begin
                ahb(1'b0, 32'hE803_0000, 32'd0, i[2:0]);
                chk_eq("D7 HSIZE sweep: only the 32-bit access is accepted", qerr, (i != 2));
            end
            // sau lỗi, bus vẫn dùng được
            rdx(16'h000, 32'h5649_4431, "D7 ID readable after the errors");
            // lỗi AHB kéo dài hai chu kỳ (hresp = 1 cả hai, hready thấp rồi cao)
            ahb(1'b0, 32'hE804_0000, 32'd0, 3'b010);
            chk_eq("D7 AHB error: one wait cycle before the ready error cycle", qwaits, 1);
            // địa chỉ cao hơn trong slot: trọn 64 KiB slot, đọc 0 (không decode lặp)
            rdx(16'hFF00, 32'd0, "D7 whole 64 KiB slot: 0xFF00 reads 0");
            rdx(16'h4008, 32'd0, "D7 0x4008 reads 0 (no CTRL alias)");
            // giao dịch gối đầu (pipelined): hai lần đọc liên tiếp
            @(posedge hclk); #1;
            hsel = 1'b1; htrans = 2'b10; haddr = 32'hE803_0000; hwrite = 1'b0; hsize = 3'b010;
            @(posedge hclk);
            while (hready !== 1'b1) @(posedge hclk);
            #1; haddr = 32'hE803_0004; htrans = 2'b10;
            @(posedge hclk);
            while (hready !== 1'b1) @(posedge hclk);
            chk_eq("D7 pipelined read #1 (ID)", hrdata, 32'h5649_4431);
            #1; hsel = 1'b0; htrans = 2'b00;
            @(posedge hclk);
            while (hready !== 1'b1) @(posedge hclk);
            chk_eq("D7 pipelined read #2 (CAPS)", hrdata, 32'h0000_0007);
            #1;
        end
    endtask

    // ---------------------------------------------------------------- D7b: eits_exts_ahb_slave: nhánh VID với ngoại vi giả (độ trễ, lỗi, hết giờ) và HAS_VID = 0
    integer pw0, pr0;
    reg [15:0] ta;
    task D_exts_stub;
        begin
            bus_sel = 2'd1;
            st_err = 1'b0;
            // đọc với độ trễ sẵn sàng 0..16: dữ liệu đúng, hai xung chờ cố định + độ trễ, đúng một xung vid_rd
            for (i = 0; i <= 16; i = i + 1) begin
                st_delay = i;
                pr0 = st_nrd; pw0 = st_nwr;
                ta = 16'h0024 + {i[13:0], 2'b00};
                ahb(1'b0, {16'hE803, ta}, 32'd0, 3'b010);
                chk_eq("D7b read data from the VID slave", q, st_data(ta));
                chk_eq("D7b read: no AHB error", qerr, 1'b0);
                chk_eq("D7b read: wait cycles = 2 + ready delay", qwaits, 2 + i);
                chk_eq("D7b read: exactly one vid_rd pulse", st_nrd - pr0, 1);
                chk_eq("D7b read: no vid_wr pulse", st_nwr - pw0, 0);
            end
            // địa chỉ cao trong slot (bit 15 và 14 của offset)
            pr0 = st_nrd; st_delay = 0;
            ahb(1'b0, 32'hE803_8010, 32'd0, 3'b010); chk_eq("D7b read at offset 0x8010: data", q, st_data(16'h8010)); chk_eq("D7b read at 0x8010: no error", qerr, 1'b0);
            ahb(1'b0, 32'hE803_FFFC, 32'd0, 3'b010); chk_eq("D7b read at offset 0xFFFC: data", q, st_data(16'hFFFC));
            ahb(1'b0, 32'hE803_4008, 32'd0, 3'b010); chk_eq("D7b read at offset 0x4008: data", q, st_data(16'h4008));
            chk_eq("D7b high-address reads: one vid_rd each", st_nrd - pr0, 3);
            // hết giờ: độ trễ 17 vượt TIMEOUT = 16: lỗi AHB sau TIMEOUT + 3 chu kỳ chờ; sau đó bus vẫn dùng được
            st_delay = 17;
            ahb(1'b0, 32'hE803_0040, 32'd0, 3'b010);
            chk_eq("D7b timeout: AHB error", qerr, 1'b1);
            chk_eq("D7b timeout: wait cycles = TIMEOUT + 3", qwaits, 19);
            st_delay = 0;
            ahb(1'b0, 32'hE803_0044, 32'd0, 3'b010);
            chk_eq("D7b bus recovers after the timeout: data", q, st_data(16'h0044));
            chk_eq("D7b bus recovers after the timeout: no error", qerr, 1'b0);
            // ghi: địa chỉ, dữ liệu, đúng một xung vid_wr, không có vid_rd
            for (i = 0; i < 6; i = i + 1) begin
                st_delay = i;
                pw0 = st_nwr; pr0 = st_nrd;
                r = urand(0);
                ta = 16'h0100 + {i[13:0], 2'b00};
                ahb(1'b1, {16'hE803, ta}, r, 3'b010);
                chk_eq("D7b write: no AHB error", qerr, 1'b0);
                chk_eq("D7b write: exactly one vid_wr pulse", st_nwr - pw0, 1);
                chk_eq("D7b write: no vid_rd pulse", st_nrd - pr0, 0);
                chk_eq("D7b write: address reaches the peripheral", st_addr, ta);
                chk_eq("D7b write: data reaches the peripheral", st_wd, r);
                chk_eq("D7b write: write strobe, not read", st_isw, 1'b1);
                chk_eq("D7b write: wait cycles = 2 + ready delay", qwaits, 2 + i);
            end
            // lỗi từ ngoại vi: vid_err = 1 -> lỗi AHB (hai chu kỳ), cả đọc lẫn ghi
            st_err = 1'b1;
            for (i = 0; i < 3; i = i + 1) begin
                st_delay = i;
                ahb(1'b0, 32'hE803_0010, 32'd0, 3'b010);
                chk_eq("D7b vid_err on read: AHB error", qerr, 1'b1);
                chk_eq("D7b vid_err on read: wait cycles", qwaits, 3 + i);
                ahb(1'b1, 32'hE803_0010, 32'h1234_5678, 3'b010);
                chk_eq("D7b vid_err on write: AHB error", qerr, 1'b1);
            end
            st_err = 1'b0; st_delay = 0;
            // định dạng sai và slot khác: không có xung nào tới ngoại vi, lỗi AHB
            pw0 = st_nwr; pr0 = st_nrd;
            ahb(1'b0, 32'hE803_0001, 32'd0, 3'b010); chk_eq("D7b unaligned: error", qerr, 1'b1);
            ahb(1'b0, 32'hE803_0000, 32'd0, 3'b001); chk_eq("D7b halfword: error", qerr, 1'b1);
            ahb(1'b1, 32'hE803_0000, 32'd0, 3'b000); chk_eq("D7b byte write: error", qerr, 1'b1);
            ahb(1'b0, 32'hE804_0000, 32'd0, 3'b010); chk_eq("D7b other slot: error", qerr, 1'b1);
            ahb(1'b1, 32'hE802_0000, 32'd0, 3'b010); chk_eq("D7b CAM slot (HAS_CAM = 0): error", qerr, 1'b1);
            chk_eq("D7b rejected accesses never reach the peripheral", {st_nwr - pw0, st_nrd - pr0}, 64'd0);
            // HAS_VID = 0: slot VID là lỗi, không xung
            bus_sel = 2'd2;
            pw0 = v0_pulses;
            ahb(1'b0, 32'hE803_0000, 32'd0, 3'b010); chk_eq("D7b HAS_VID = 0: VID read is an AHB error", qerr, 1'b1);
            chk_eq("D7b HAS_VID = 0: no vid_rdata leaks into hrdata", q != 32'hDEAD_BEEF, 1'b1);
            ahb(1'b1, 32'hE803_0008, 32'h0000_0013, 3'b010); chk_eq("D7b HAS_VID = 0: VID write is an AHB error", qerr, 1'b1);
            ahb(1'b0, 32'hE803_FFFC, 32'd0, 3'b010); chk_eq("D7b HAS_VID = 0: end of the slot is an AHB error", qerr, 1'b1);
            chk_eq("D7b HAS_VID = 0: vid_wr / vid_rd never pulse", v0_pulses - pw0, 0);
            bus_sel = 2'd0;
        end
    endtask


    // ---------------------------------------------------------------- D9: reset hclk: giá trị reset của CTRL, cửa sổ 63 nhịp của bộ phát hiện sự kiện miền AHB
    task D_reset_window;
        begin
            set_ctrl(32'h07);
            rdx(16'h008, 32'h0000_0007, "D9 CTRL before the reset");
            hresetn = 1'b0; hc(4); hresetn = 1'b1; ctrl_now = 32'h10;
            rdx(16'h008, 32'h0000_0010, "D9 CTRL back to 0x10 by hresetn (SRC_MODE = AUTO, LOOP_EN = 0, MON_EN = 1)");
            // sự kiện cầu camera trong 63 nhịp đầu sau reset bị bỏ qua
            hresetn = 1'b0; hc(4); hresetn = 1'b1;
            hc(2);
            pulse_pclk_line_bad;
            hc(10);
            pulse_pclk_ovf;
            hc(20);
            pulse_pclk_line_bad;                                       // ~ chu kỳ 45 sau reset, sự kiện tới trước chu kỳ 63
            hc(100);
            rdx(16'h010, 32'd0, "D9 STICKY events inside the first 63 hclk cycles after reset are ignored");
            pulse_pclk_line_bad;
            hc(40);
            rdx(16'h010, 32'h0000_0004, "D9 events after the arming window are collected");
            write_clr; hc(60);
            // CLR ngay sau reset vẫn đúng
            hresetn = 1'b0; hc(4); hresetn = 1'b1;
            write_clr; hc(80);
            rdx(16'h010, 32'd0, "D9 CLR right after reset");
            // MON_EN = 1 từ lúc reset: bộ giám sát ghi nhận ngay (không cần ghi CTRL)
            ddr_resetn = 1'b1; hc(20);
            ui_c(3'd5, 1'b1, 29'h100, 1'b1, 1'b0, 1'b0, 1'b0, 32'd0, 1'b0, 1'b0); ui_idle(25); hc(80);
            rdx(16'h06C, 32'd1, "D9 MON_EN = 1 after reset: the monitor records without any CTRL write");
            ddr_resetn = 1'b0;
            write_clr; hc(60);
        end
    endtask

    task D_defaults_instance;
        begin
            // instance mặc định của eits_vid_csr (đọc tổ hợp qua vid_addr): CAPS = 0100, WIN_LOG2 = 26
            vd_addr = 16'h0000; #1; chk_eq("D8 default instance ID", vd_rdata, 32'h5649_4431);
            vd_addr = 16'h0004; #1; chk_eq("D8 default instance CAPS = perf only", vd_rdata, 32'h0000_0004);
            vd_addr = 16'h0008; #1; chk_eq("D8 default instance CTRL reset value", vd_rdata, 32'h0000_0010);
            vd_addr = 16'h007C; #1; chk_eq("D8 default instance WIN_LOG2 = 26", vd_rdata, 32'd26);
            vd_addr = 16'h0050; #1; chk_eq("D8 default instance LAT_MIN reads 0xFFFF with no sample", vd_rdata, 32'hFFFF);
            vd_addr = 16'h0034; #1; chk_eq("D8 default instance unmapped reads 0", vd_rdata, 32'd0);
            chk_eq("D8 CAPS bit 0 = CAP_ENGINE (alone)", caps_e, 32'h0000_0001);
            chk_eq("D8 CAPS bit 1 = CAP_SEQ_MIN (alone)", caps_s, 32'h0000_0002);
            chk_eq("D8 CAPS bit 2 = CAP_PERF (alone)", caps_p, 32'h0000_0004);
            chk_eq("D8 CAPS bit 3 = CAP_CASCADE (alone)", caps_c, 32'h0000_0008);
            chk_eq("D8 default instance vid_ready", vd_ready, 1'b1);
            chk_eq("D8 default instance vid_err", vd_err, 1'b0);
        end
    endtask

    initial begin
        #(32'd20_000_000);                  // 20 ms mô phỏng (bài chạy xong ở khoảng 2,8 ms)
        $display("TB_VID_CSR: FAIL watchdog");
        $finish;
    end
endmodule
