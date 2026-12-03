// eits_vid_pat - bộ tạo mẫu hình của chuỗi video V2 (ARCH_fast 5.4): nguồn PRBS16 đồng bộ khung và bộ tạo thanh màu.
//
// Miền clock : video_clk (74,1667 MHz). Toàn bộ logic nằm trong một miền clock, không có crossing.
// Reset      : rst_n đồng bộ, tích cực thấp (ví dụ video_timing_resetn). Mọi thanh ghi còn có giá trị nạp sẵn khi cấu hình
//              (declaration initialiser, giống eits_cam_sync2) nên mô phỏng không bắt đầu bằng X. Module tự đồng bộ lại ở
//              mỗi cạnh lên của vs (LFSR nạp lại seed) và ở mỗi lần de xuống (bộ đếm x về 0) nên không cần reset để đúng.
// Lựa chọn thiết kế (theo yêu cầu "chọn và ghi tài liệu"): module KHÔNG nhận bộ đếm x từ ngoài. Nó tự sinh x từ de và tự
//              phát hiện đầu khung từ cạnh lên của vs, nên chỉ cần đi dây hai tín hiệu của vga_timing (vs, de) và không phụ
//              thuộc vào active_x của vga_timing (active_x của bản kế thừa chậm hơn de một nhịp, giữ giá trị cũ khi de = 0).
//
// Cổng
//   clk          in   video_clk
//   rst_n        in   reset đồng bộ, tích cực thấp
//   vs           in   đồng bộ dọc cực DƯƠNG của vga_timing (cạnh lên = đầu khung, xảy ra trong vùng blanking dọc)
//   de           in   active-video của vga_timing (một nhịp một pixel; liên tục trong 1280 nhịp mỗi dòng active)
//   prbs_rgb565  out  [15:0] pixel PRBS đưa vào cổng vào VFB (đầu ra là chính các flip-flop LFSR)
//   bars_rgb565  out  [15:0] thanh màu RGB565 đưa thẳng vào DVI ({R[4:0], G[5:0], B[4:0]})
// Tham số
//   SEED      16'hACE1  trạng thái LFSR nạp lại ở mỗi đầu khung (không được là 0)
//   BARS_160  1'b0      0: chỉ số thanh = x[9:7] đúng như ARCH_fast 5.4 (thanh rộng 128 pixel; vùng active 1280 pixel nên x từ
//                          1024 đến 1279 lặp lại thanh 0 và 1, tức trên màn hình có 10 thanh: trắng, vàng, lục lam, lục,
//                          tím, đỏ, lam, đen, trắng, vàng)
//                       1: tám thanh bằng nhau, mỗi thanh 160 pixel, hết đúng ở pixel 1279 (chỉ dùng nếu muốn ảnh đẹp hơn)
//
// Hành vi PRBS (prbs_rgb565)
//   LFSR Fibonacci 16 bit dịch phải, đa thức x^16 + x^14 + x^13 + x^11 + 1 (các tap s[0], s[2], s[3], s[5]):
//     s_next = {s[0] ^ s[2] ^ s[3] ^ s[5], s[15:1]},  chu kỳ 65.535 (đã kiểm bằng mô hình Python độc lập).
//   Ở mỗi cạnh lên của vs LFSR được nạp lại SEED (0xACE1); sau đó nó tiến đúng MỘT bước ở mỗi nhịp có de = 1. Nhờ vậy pixel
//   thứ k của vùng active (k = 0 là pixel đầu tiên của dòng đầu tiên, đếm liên tục qua các dòng) luôn có giá trị s_k với
//   s_0 = SEED, s_(k+1) = s_next(s_k), và mọi khung giống nhau từng bit. Chuỗi 8 pixel đầu: ACE1 5670 AB38 559C 2ACE 1567 8AB3 4559.
//   Chu kỳ 65.535 không chia hết cho 16 nên mỗi beat 256 bit của VFB (16 pixel) thấy một pha khác nhau [INF].
//   Ngoài vùng active (de = 0) đầu ra giữ nguyên trạng thái LFSR hiện tại (không ép về 0); phía dùng phải bỏ qua dữ liệu khi de = 0.
//   ĐỘ TRỄ: 0 nhịp. Ở nhịp có de = 1 của pixel thứ k, prbs_rgb565 = s_k ngay trong cùng nhịp (đầu ra là flip-flop, không có
//   đường tổ hợp từ de/vs đến đầu ra). Vì vậy vin_vs/vin_de của VFB lấy thẳng vs/de của vga_timing, không cần dịch.
//
// Hành vi thanh màu (bars_rgb565)
//   Bảng màu theo chỉ số thanh: 0 trắng FFFF, 1 vàng FFE0, 2 lục lam 07FF, 3 lục 07E0, 4 tím F81F, 5 đỏ F800, 6 lam 001F,
//   7 đen 0000. Chỉ số thanh lấy từ x (số pixel active đã qua trong dòng, x = 0 ở pixel đầu dòng; bộ đếm x về 0 khi de = 0).
//   Đầu ra bằng 0 khi de (đã trễ) = 0. ĐỘ TRỄ: 2 nhịp video_clk so với de. Tức là ở nhịp t + 2, bars_rgb565 là màu của pixel
//   có de = 1 ở nhịp t (và 0 nếu de ở nhịp t bằng 0). Đây đúng là độ trễ của hs/vs/de đã qua hai thanh ghi trong ARCH_fast 5.3
//   (Pout_*[1]); cặp (Pout_de, bars_rgb565) dùng thẳng cho bộ chọn nguồn HDMI mà không cần thanh ghi trễ thêm. Chuyển RGB565 sang
//   RGB888 bằng nhân bản MSB là việc của top (trắng thành FFFFFF).
//
// Tài nguyên (yosys, LUT4 chung, [INF] không phải số liệu Gowin): khoảng 34 flip-flop và 20 LUT4 với BARS_160 = 0 (yosys gộp các bit trùng nhau của bảng màu).
module eits_vid_pat #(
    parameter [15:0] SEED     = 16'hACE1,
    parameter        BARS_160 = 1'b0
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        vs,
    input  wire        de,
    output wire [15:0] prbs_rgb565,
    output wire [15:0] bars_rgb565
);
    /* verilator lint_off PROCASSINIT */
    reg        vs_q   = 1'b0;
    reg [15:0] lfsr   = SEED;
    reg [15:0] col_q  = 16'h0000;
    reg        de_q1  = 1'b0;
    reg [15:0] bars_q = 16'h0000;
    /* verilator lint_on PROCASSINIT */

    wire vs_rise = vs & ~vs_q;
    wire fb      = lfsr[0] ^ lfsr[2] ^ lfsr[3] ^ lfsr[5];

    always @(posedge clk) begin
        if (!rst_n) begin
            vs_q <= 1'b0;
            lfsr <= SEED;
        end else begin
            vs_q <= vs;
            if (vs_rise)  lfsr <= SEED;               // đầu khung: nạp lại seed (ưu tiên hơn việc tiến một bước)
            else if (de)  lfsr <= {fb, lfsr[15:1]};   // một bước cho mỗi pixel active
        end
    end
    assign prbs_rgb565 = lfsr;

    // ---- chỉ số thanh: sinh nội bộ từ de ----
    wire [2:0] bar_sel;
    generate
        if (!BARS_160) begin : g_x
            /* verilator lint_off PROCASSINIT */
            reg [10:0] x = 11'd0;                      // số pixel active đã qua trong dòng hiện tại
            /* verilator lint_on PROCASSINIT */
            always @(posedge clk) begin
                if (!rst_n)  x <= 11'd0;
                else if (de) x <= x + 11'd1;
                else         x <= 11'd0;
            end
            assign bar_sel = x[9:7];
        end else begin : g_160
            /* verilator lint_off PROCASSINIT */
            reg [7:0] bx  = 8'd0;                      // vị trí trong thanh (0 đến 159)
            reg [2:0] bar = 3'd0;                      // chỉ số thanh
            /* verilator lint_on PROCASSINIT */
            always @(posedge clk) begin
                if (!rst_n || !de) begin
                    bx  <= 8'd0;
                    bar <= 3'd0;
                end else if (bx == 8'd159) begin
                    bx  <= 8'd0;
                    bar <= bar + 3'd1;
                end else begin
                    bx  <= bx + 8'd1;
                end
            end
            assign bar_sel = bar;
        end
    endgenerate

    function [15:0] palette(input [2:0] i);
        case (i)
            3'd0:    palette = 16'hFFFF;   // trắng
            3'd1:    palette = 16'hFFE0;   // vàng
            3'd2:    palette = 16'h07FF;   // lục lam (cyan)
            3'd3:    palette = 16'h07E0;   // lục
            3'd4:    palette = 16'hF81F;   // tím (magenta)
            3'd5:    palette = 16'hF800;   // đỏ
            3'd6:    palette = 16'h001F;   // lam
            default: palette = 16'h0000;   // đen
        endcase
    endfunction

    // Đường ống hai tầng: màu (tầng 1) rồi cổng bằng de đã trễ một nhịp (tầng 2) => độ trễ 2 nhịp so với de.
    always @(posedge clk) begin
        if (!rst_n) begin
            col_q  <= 16'h0000;
            de_q1  <= 1'b0;
            bars_q <= 16'h0000;
        end else begin
            col_q  <= palette(bar_sel);
            de_q1  <= de;
            bars_q <= de_q1 ? col_q : 16'h0000;
        end
    end
    assign bars_rgb565 = bars_q;
endmodule
