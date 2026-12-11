`timescale 1ns/1ps
// dvi_tx_stub - mô hình thay thế của IP Gowin EITS_DVI_TX_720P60 (DVI TX 3.0, TLVDS, RGB888 + HS/VS/DE, hai clock): một "màn hình" (sink) ghi lại
// luồng điểm ảnh mà lõi DVI nhận. Danh sách cổng đúng như ip/gowin/dvi_tx_720p60_fpg676/eits_dvi_tx_720p60_tmp.v (13 cổng).
// IP thật mã hoá TMDS 8b/10b và tuần tự hoá bằng OSER10: mô hình này KHÔNG mã hoá TMDS, nên không chứng minh điện áp, độ trễ ký hiệu hay việc màn hình
// nhận tín hiệu; nó chỉ chứng minh rằng top đưa ĐÚNG luồng hình ảnh (điểm ảnh, đồng bộ, định thời) tới ngõ vào của lõi.
//
// Quan sát (tất cả ở cạnh lên I_rgb_clk, chỉ khi I_rst_n = 1, I_rst_n của lõi là core_rst_n = I_rst_n & core_release của eits_dvi_tx_wrapper):
//   * khung: cạnh lên của I_rgb_vs bắt đầu khung (đồng bộ DƯƠNG như vga_timing); số dòng = số lần de lên; chiều dài mỗi dòng đếm theo de;
//     chu kỳ hs (nhịp), độ rộng hs (nhịp mức cao), front porch (de xuống -> hs lên), độ rộng vs (nhịp mức cao), độ dài khung (nhịp và ns thực),
//     số cạnh I_serial_clk trong khung (tỉ lệ serial/pixel = 5).
//   * phân loại nội dung từng điểm ảnh khi de = 1 (RGB888 sau nhân bản MSB): "thanh màu" (đúng bảng màu và đúng cột x[9:7] của eits_vid_pat,
//     10 thanh với BARS_160 = 0), "PRBS" (đúng LFSR 16 bit x^16+x^14+x^13+x^11+1 hạt 0xACE1, bước một lần mỗi điểm ảnh, nạp lại ở đầu khung),
//     "đen" (0), và "nhân bản MSB đúng" (ba bit thấp của R/B và hai bit thấp của G lặp lại các bit cao). Cộng băm 32 bit của cả khung.
//     Các giá trị cuối cùng của khung vừa kết thúc nằm ở last_*; giá trị đang chạy ở cur_*.
//   * ghi toàn bộ khung 1280 x 720 vào fb[] khi testbench yêu cầu (rec_req = 1: khung KẾ TIẾP, xong thì rec_done_cnt tăng); fb_px(x, y) đọc ra RGB888.
// Đầu ra TMDS: clock = I_rgb_clk khi lõi chạy; dữ liệu là XOR rút gọn của ngõ vào (đổi theo hình ảnh, KHÔNG phải TMDS), cặp N là đảo của cặp P.
module EITS_DVI_TX_720P60 #(
    parameter integer H_ACT = 1280,
    parameter integer V_ACT = 720
) (
    input  wire       I_rst_n,
    input  wire       I_serial_clk,
    input  wire       I_rgb_clk,
    input  wire       I_rgb_vs,
    input  wire       I_rgb_hs,
    input  wire       I_rgb_de,
    input  wire [7:0] I_rgb_r,
    input  wire [7:0] I_rgb_g,
    input  wire [7:0] I_rgb_b,
    output wire       O_tmds_clk_p,
    output wire       O_tmds_clk_n,
    output wire [2:0] O_tmds_data_p,
    output wire [2:0] O_tmds_data_n
);
    // ------------------------------------------------------------------ bảng màu / PRBS tham chiếu (cùng định nghĩa với eits_vid_pat, viết lại độc lập)
    function [15:0] bars565(input integer xx);
        reg [2:0] sel;
        begin
            sel = xx[9:7];
            case (sel)
                3'd0: bars565 = 16'hFFFF;
                3'd1: bars565 = 16'hFFE0;
                3'd2: bars565 = 16'h07FF;
                3'd3: bars565 = 16'h07E0;
                3'd4: bars565 = 16'hF81F;
                3'd5: bars565 = 16'hF800;
                3'd6: bars565 = 16'h001F;
                default: bars565 = 16'h0000;
            endcase
        end
    endfunction

    // ------------------------------------------------------------------ trạng thái
    reg [23:0] fb [0:H_ACT*V_ACT-1];
    reg        rec_req = 1'b0;
    reg        rec_active = 1'b0;
    integer    rec_done_cnt = 0;

    integer frames = 0;           // số khung đã kết thúc (có vs lên sau đó)
    integer releases = 0, resets = 0;
    reg     vs_q = 1'b0, hs_q = 1'b0, de_q = 1'b0, rst_q = 1'b0;
    reg     frame_open = 1'b0;
    integer y = -1, x = 0, lines = 0, pc = 0;
    integer hs_prev = -1, hs_rise_pc = 0;
    integer hs_period = 0, hs_period_min = 1 << 30, hs_period_max = 0, hs_width = 0, hs_in_frame = 0, hs_fp = 0, vs_width = 0, de_fall_pc = 0;
    integer line_len_min = 1 << 30, line_len_max = 0, n_bad_len = 0;
    integer vs_prev_pc = -1;
    realtime vs_prev_t = 0.0, last_frame_ns = 0.0;
    integer last_frame_clks = 0;
    integer ser_cnt = 0, ser_prev = 0, last_ser_frame = 0;

    // phân loại
    reg [15:0] lfsr = 16'hACE1;
    reg [15:0] p565;
    reg [23:0] pv;
    reg        rep_ok;
    integer    cur_pix = 0, cur_bars = 0, cur_prbs = 0, cur_zero = 0, cur_nonrep = 0;
    reg [31:0] cur_hash = 32'd0;
    integer    last_pix = 0, last_bars = 0, last_prbs = 0, last_zero = 0, last_nonrep = 0, last_lines = 0, last_hs = 0;
    reg [31:0] last_hash = 32'd0;
    integer    tot_pix = 0;

    always @(posedge I_serial_clk) ser_cnt <= ser_cnt + 1;

    always @(posedge I_rgb_clk or negedge I_rst_n) begin
        if (!I_rst_n) begin
            if (rst_q) resets = resets + 1;
            rst_q      <= 1'b0;
            frame_open = 1'b0;
            vs_q <= 1'b0; hs_q <= 1'b0; de_q <= 1'b0;
            y = -1; x = 0;
        end else begin
            if (!rst_q) begin releases = releases + 1; rst_q <= 1'b1; pc = 0; vs_prev_pc = -1; hs_prev = -1; end
            pc = pc + 1;
            // ---- cạnh vs: kết thúc khung trước, mở khung mới
            if (I_rgb_vs && !vs_q) begin
                if (frame_open) begin
                    frames = frames + 1;
                    last_pix = cur_pix; last_bars = cur_bars; last_prbs = cur_prbs; last_zero = cur_zero; last_nonrep = cur_nonrep;
                    last_lines = lines; last_hash = cur_hash; last_hs = hs_in_frame;
                    last_frame_clks = pc - vs_prev_pc;
                    last_frame_ns = $realtime - vs_prev_t;
                    last_ser_frame = ser_cnt - ser_prev;
                    if (rec_active) rec_done_cnt = rec_done_cnt + 1;
                end
                rec_active = rec_req;
                rec_req = 1'b0;
                frame_open = 1'b1;
                vs_prev_pc = pc; vs_prev_t = $realtime; ser_prev = ser_cnt;
                y = -1; x = 0; lines = 0; hs_in_frame = 0;
                cur_pix = 0; cur_bars = 0; cur_prbs = 0; cur_zero = 0; cur_nonrep = 0; cur_hash = 32'd0;
                lfsr = 16'hACE1;
            end
            // ---- hs: chu kỳ và độ rộng
            if (I_rgb_hs && !hs_q) begin
                if (hs_prev >= 0) begin
                    hs_period = pc - hs_prev;
                    if (hs_period < hs_period_min) hs_period_min = hs_period;
                    if (hs_period > hs_period_max) hs_period_max = hs_period;
                end
                hs_prev = pc; hs_rise_pc = pc; hs_in_frame = hs_in_frame + 1;
            end
            if (!I_rgb_hs && hs_q) hs_width = pc - hs_rise_pc;
            if (!I_rgb_vs && vs_q && vs_prev_pc >= 0) vs_width = pc - vs_prev_pc;
            if (!I_rgb_de && de_q) de_fall_pc = pc;
            if (I_rgb_hs && !hs_q) hs_fp = pc - de_fall_pc;                // khoảng từ de xuống tới hs lên (front porch)
            // ---- de: dòng và điểm ảnh
            if (frame_open) begin
                if (I_rgb_de && !de_q) begin y = y + 1; x = 0; lines = lines + 1; end
                if (!I_rgb_de && de_q) begin
                    if (x != H_ACT) n_bad_len = n_bad_len + 1;
                    if (x < line_len_min) line_len_min = x;
                    if (x > line_len_max) line_len_max = x;
                end
                if (I_rgb_de) begin
                    pv     = {I_rgb_r, I_rgb_g, I_rgb_b};
                    p565   = {I_rgb_r[7:3], I_rgb_g[7:2], I_rgb_b[7:3]};
                    rep_ok = (I_rgb_r[2:0] == I_rgb_r[7:5]) && (I_rgb_g[1:0] == I_rgb_g[7:6]) && (I_rgb_b[2:0] == I_rgb_b[7:5]);
                    cur_pix = cur_pix + 1; tot_pix = tot_pix + 1;
                    if (!rep_ok) cur_nonrep = cur_nonrep + 1;
                    if (rep_ok && p565 == bars565(x)) cur_bars = cur_bars + 1;
                    if (rep_ok && p565 == lfsr)       cur_prbs = cur_prbs + 1;
                    if (pv == 24'd0)                  cur_zero = cur_zero + 1;
                    cur_hash = {cur_hash[26:0], 5'b00000} + cur_hash + {8'd0, pv};
                    lfsr = {lfsr[0] ^ lfsr[2] ^ lfsr[3] ^ lfsr[5], lfsr[15:1]};
                    if (rec_active && y >= 0 && y < V_ACT && x < H_ACT) fb[y * H_ACT + x] = pv;
                    x = x + 1;
                end
            end
            vs_q <= I_rgb_vs; hs_q <= I_rgb_hs; de_q <= I_rgb_de;
        end
    end

    function [23:0] fb_px(input integer xx, input integer yy);
        begin fb_px = fb[yy * H_ACT + xx]; end
    endfunction

    // ------------------------------------------------------------------ đầu ra TMDS (không phải TMDS thật)
    reg [2:0] tq = 3'b000;
    always @(posedge I_rgb_clk) tq <= {^{I_rgb_r, I_rgb_vs}, ^{I_rgb_g, I_rgb_hs}, ^{I_rgb_b, I_rgb_de}};
    assign O_tmds_clk_p  = I_rst_n & I_rgb_clk;
    assign O_tmds_clk_n  = ~O_tmds_clk_p;
    assign O_tmds_data_p = I_rst_n ? tq : 3'b000;
    assign O_tmds_data_n = ~O_tmds_data_p;
endmodule
