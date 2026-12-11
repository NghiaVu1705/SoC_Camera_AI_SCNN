`timescale 1ns/1ps
// ddr3_ip_stub - mô hình thay thế của IP Gowin EITS_DDR3_HYNIX_400M (DDR3 Memory Interface 6.0, native UI, 400 MHz, 1:4, DQ32, 256 bit).
// Danh sách cổng đúng như ip/gowin/ddr3_hynix_400m_fpg676/eits_ddr3_hynix_400m_tmp.v (40 cổng, cùng tên, độ rộng, hướng).
// Bên trong: clock chia 4, chuỗi hiệu chỉnh, các đầu ra trạng thái (pll_stop, ddr_rst, init_calib_complete) và giao diện native UI do
// ddr3_native_model (ready ngẫu nhiên, độ trễ đọc ngẫu nhiên, bộ nhớ 6 MiB). IP thật bị mã hoá: hành vi thật của ddr_rst, pll_stop,
// thời gian hiệu chỉnh [UNKNOWN] cho tới khi có board; mọi con số dưới đây do dự án chọn để mô phỏng ngắn, không phải số đo.
//
// Clock    : clk_out = memory_clk / 4 (100 MHz khi memory_clk = 400 MHz); clk_out chạy chừng nào pll_lock = 1 và memory_clk còn xung (PLL dừng
//            memory_clk khi enclk2 = pll_stop = 0 hoặc khi bị reset, nên clk_out cũng dừng), về 0 ngay khi pll_lock thấp.
// Hiệu chỉnh: rst_n (generated_core_resetn của bộ tuần tự) thấp -> init_calib_complete = 0 NGAY (bất đồng bộ), bộ đếm về 0. rst_n cao và clk_out chạy:
//            sau CALIB_CYCLES chu kỳ clk_out init_calib_complete lên 1 (mặc định 5000 = 50 us). NEVER_READY = 1: không bao giờ lên (DDR3 hỏng).
//            Giữ bằng móc hold_calib. Khi init_calib_complete = 0 giao diện native không nhận gì (cmd_ready = wr_data_rdy = 0).
// pll_stop : mức 1 (chạy) luôn, thấp khi móc inj_pll_stop_low = 1 (mô phỏng lõi yêu cầu dừng memory_clk); ddr_rst: 0, cao khi inj_ddr_rst = 1.
// Móc kiểm thử (reg, testbench ghi qua tên phân cấp, vd dut.u_eits_ddr3_shell.u_ddr3_exact.inj_ddr_rst = 1):
//   hold_calib, inj_pll_stop_low, inj_ddr_rst, inj_calib_drop (init_calib_complete = 0 bất đồng bộ khi 1, bộ đếm hiệu chỉnh về 0)
//   và mọi móc của u_native (mode, stall_all, p_cmd, p_data, lat_min, lat_max, drop_reads, ...: xem ddr3_native_model.v)
// Chân DDR3: đầu ra mang chữ ký tĩnh khi rst_n = 1 (xem cuối tệp), trạng thái nghỉ khi rst_n = 0; IO_ddr_dq/dqs/dqs_n để trôi (Hi-Z) vì không có bộ nhớ DDR3 vật lý trong mô hình.
module EITS_DDR3_HYNIX_400M #(
    parameter integer CALIB_CYCLES = 5000,
    parameter integer NEVER_READY  = 0
) (
    input  wire         clk,
    output wire         pll_stop,
    input  wire         memory_clk,
    input  wire         pll_lock,
    input  wire         rst_n,
    output wire         clk_out,
    output wire         ddr_rst,
    output wire         init_calib_complete,
    output wire         cmd_ready,
    input  wire [2:0]   cmd,
    input  wire         cmd_en,
    input  wire [28:0]  addr,
    output wire         wr_data_rdy,
    input  wire [255:0] wr_data,
    input  wire         wr_data_en,
    input  wire         wr_data_end,
    input  wire [31:0]  wr_data_mask,
    output wire [255:0] rd_data,
    output wire         rd_data_valid,
    output wire         rd_data_end,
    input  wire         sr_req,
    input  wire         ref_req,
    output wire         sr_ack,
    output wire         ref_ack,
    input  wire         burst,
    output wire [14:0]  O_ddr_addr,
    output wire [2:0]   O_ddr_ba,
    output wire         O_ddr_cs_n,
    output wire         O_ddr_ras_n,
    output wire         O_ddr_cas_n,
    output wire         O_ddr_we_n,
    output wire         O_ddr_clk,
    output wire         O_ddr_clk_n,
    output wire         O_ddr_cke,
    output wire         O_ddr_odt,
    output wire         O_ddr_reset_n,
    output wire [3:0]   O_ddr_dqm,
    inout  wire [31:0]  IO_ddr_dq,
    inout  wire [3:0]   IO_ddr_dqs,
    inout  wire [3:0]   IO_ddr_dqs_n
);
    // ------------------------------------------------------------------ móc
    reg hold_calib       = 1'b0;
    reg inj_pll_stop_low = 1'b0;
    reg inj_ddr_rst      = 1'b0;
    reg inj_calib_drop   = 1'b0;

    // ------------------------------------------------------------------ clk_out = memory_clk / 4
    reg [1:0] div       = 2'd0;
    reg       clk_out_r = 1'b0;
    always @(posedge memory_clk or negedge pll_lock) begin
        if (!pll_lock) begin
            div       <= 2'd0;
            clk_out_r <= 1'b0;
        end else begin
            div <= div + 2'd1;
            if (div[0]) clk_out_r <= ~clk_out_r;
        end
    end
    assign clk_out = clk_out_r;

    // ------------------------------------------------------------------ hiệu chỉnh
    reg     calib_q = 1'b0;
    integer ccnt    = 0;
    always @(posedge clk_out_r or negedge rst_n) begin
        if (!rst_n) begin
            ccnt    <= 0;
            calib_q <= 1'b0;
        end else if (inj_calib_drop) begin
            ccnt    <= 0;
            calib_q <= 1'b0;
        end else if (!hold_calib && (NEVER_READY == 0)) begin
            if (ccnt >= CALIB_CYCLES) calib_q <= 1'b1;
            else                      ccnt    <= ccnt + 1;
        end
    end
    wire calib_ok = calib_q & ~inj_calib_drop;
    assign init_calib_complete = calib_ok;
    assign pll_stop = ~inj_pll_stop_low;
    assign ddr_rst  = inj_ddr_rst;

    // ------------------------------------------------------------------ giao diện native UI
    ddr3_native_model u_native (
        .clk(clk_out_r), .rst_n(calib_ok),
        .cmd(cmd), .cmd_en(cmd_en), .addr(addr), .cmd_ready(cmd_ready),
        .wr_data_rdy(wr_data_rdy), .wr_data(wr_data), .wr_data_en(wr_data_en), .wr_data_end(wr_data_end), .wr_data_mask(wr_data_mask),
        .rd_data(rd_data), .rd_data_valid(rd_data_valid), .rd_data_end(rd_data_end)
    );

    assign sr_ack  = 1'b0;
    assign ref_ack = 1'b0;

    // ------------------------------------------------------------------ chân DDR3
    // Khi lõi đang chạy (rst_n = 1) mỗi nhóm chân mang một "chữ ký" tĩnh khác nhau để testbench phát hiện nối nhầm chân ở top (hoán đổi cs/ras/cas/we, bank/addr, dm...);
    // khi rst_n = 0 chân ở trạng thái nghỉ hợp lệ của DDR3 (CS# = 1, RESET# = 0, CKE = 0). Không phải tín hiệu DDR3 thật.
    assign O_ddr_addr    = rst_n ? 15'h2A55 : 15'd0;
    assign O_ddr_ba      = rst_n ? 3'b101   : 3'd0;
    assign O_ddr_cs_n    = rst_n ? 1'b0     : 1'b1;
    assign O_ddr_ras_n   = 1'b1;
    assign O_ddr_cas_n   = rst_n ? 1'b0     : 1'b1;
    assign O_ddr_we_n    = 1'b1;
    assign O_ddr_clk     = 1'b0;
    assign O_ddr_clk_n   = 1'b1;
    assign O_ddr_cke     = rst_n;
    assign O_ddr_odt     = 1'b0;
    assign O_ddr_reset_n = rst_n;
    assign O_ddr_dqm     = rst_n ? 4'b1010 : 4'd0;

    wire unused_ok = &{1'b0, clk, sr_req, ref_req, burst, IO_ddr_dq[0], IO_ddr_dqs[0], IO_ddr_dqs_n[0]};
endmodule
