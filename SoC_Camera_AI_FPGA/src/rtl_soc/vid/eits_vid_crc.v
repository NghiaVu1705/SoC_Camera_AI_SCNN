// eits_vid_crc - CRC-32 (IEEE 802.3) theo từng khung trên luồng pixel RGB565 16 bit (ARCH_fast 9.3, vòng kiểm tra DDR3 bằng CRC).
// Hai bản được dùng ở top: một ở đầu vào VFB (CRC_IN) và một ở đầu ra VFB (CRC_OUT); so sánh CRC_IN với CRC_OUT khi nguồn là PRBS.
//
// Miền clock : video_clk (74,1667 MHz), một miền duy nhất; các giá trị ra là flip-flop, giữ nguyên suốt một khung
//              (khoảng 16,7 ms) nên đưa thẳng vào eits_vid_snap (src_data) để sang miền AHB.
// Reset      : rst_n đồng bộ, tích cực thấp; clr là xung đồng bộ một nhịp. Có giá trị nạp sẵn khi cấu hình (không bắt đầu bằng X).
//
// Cổng
//   clk              in   video_clk
//   rst_n            in   reset đồng bộ, tích cực thấp: xoá toàn bộ (bộ tích luỹ, bộ đếm, giá trị đã chốt)
//   clr              in   xung đồng bộ một nhịp (CTRL.CLR sau khi qua miền clock): xoá giá trị đã chốt (crc_last, frame_cnt, words_last)
//                         NHƯNG KHÔNG đụng vào khung đang được tích luỹ, nên cạnh vs kế tiếp vẫn chốt CRC đúng của khung đó
//   vs               in   đồng bộ dọc cực DƯƠNG (cạnh lên = biên khung): dữ liệu tích luỹ giữa hai cạnh lên liên tiếp thuộc một khung.
//                         Ở đầu vào VFB là vin_vs (vs của vga_timing ở chế độ PRBS, vs của cầu line_bridge ở chế độ camera); ở
//                         đầu ra VFB là vs của vga_timing đã qua cùng độ trễ với den (độ lệch vài nhịp không ảnh hưởng vì biên
//                         khung nằm trong blanking dọc)
//   de               in   dữ liệu hợp lệ: vin_de (đầu vào) hoặc O_vout0_den (đầu ra); chỉ các nhịp de = 1 được tích luỹ
//   data[15:0]       in   từ RGB565 của nhịp đó (có hiệu lực cùng nhịp với de; không có độ trễ nội bộ)
//   crc_last[31:0]   out  CRC-32 của khung vừa kết thúc (đã xor cuối); giữ đến biên khung kế tiếp
//   frame_cnt[W-1:0] out  số biên khung đã gặp (FRAME_W bit, mặc định 16); tăng cùng nhịp với crc_last nên luôn khớp nhau:
//                         crc_last là CRC của khung số frame_cnt (khung số 1 là phần tích luỹ từ lúc reset đến biên khung đầu tiên)
//   words_last[N-1:0] out số từ 16 bit đã tích luỹ trong khung vừa kết thúc (WORDS_W bit, bão hoà; một khung 1280x720 đầy đủ
//                         là 921.600 từ; số khác nghĩa là khung thiếu dòng/pixel hoặc rỗng)
//   upd              out  xung một nhịp, nằm đúng ở nhịp ngay sau khi {crc_last, frame_cnt, words_last} đổi (biên khung hoặc clr);
//                         dùng làm "có giá trị mới" cho bộ so sánh vòng ở cùng miền video_clk
// Tham số
//   FRAME_W   16   độ rộng frame_cnt (khớp VIN_FRAMES/VOUT_FRAMES [15:0] của VID CSR; wrap tự nhiên)
//   WORDS_W   24   độ rộng words_last
//
// Phép tính: CRC-32 IEEE, đa thức phản chiếu 0xEDB88320, khởi tạo 0xFFFFFFFF, xor cuối 0xFFFFFFFF, trên chuỗi byte
//   thấp trước: với mỗi từ w, byte w[7:0] rồi byte w[15:8], mỗi byte đi LSB trước (tức là các bit w[0], w[1], ..., w[15] lần lượt).
//   Kết quả bằng đúng zlib.crc32(bytes) của chuỗi byte đó. Mỗi nhịp xử lý 16 bit (cây XOR 16 bước trải phẳng, một nhịp).
//   Thanh ghi tích luỹ crc_acc giữ giá trị CHƯA xor cuối (khởi tạo 0xFFFFFFFF); crc_last = ~crc_acc tại biên khung.
// Thanh ghi đầu vào (lead, 07/11/2026): vs, de, data đi qua MỘT tầng flip-flop trước bộ tích luỹ. Lý do: ở đầu ra VFB, data đến thẳng từ
//   FIFO BSRAM của IP hãng và cây XOR 16 bước ngay sau đó là đường dài nhất của miền video_clk sau P&R (slack +0,08 ns ở 74,17 MHz); tầng
//   thanh ghi tách đường vendor khỏi cây XOR. Mọi đầu ra (crc_last, frame_cnt, words_last, upd) vì vậy chậm hơn đúng MỘT nhịp so với đầu vào;
//   hai bản ở top có cùng độ trễ nên quan hệ vào/ra không đổi. clr và rst_n không bị trễ.
// Biên khung (cạnh lên của vs): crc_last <= ~crc_acc, frame_cnt <= frame_cnt + 1, words_last <= số từ, upd; bộ tích luỹ nạp lại
//   0xFFFFFFFF. Nếu de = 1 đúng ở nhịp biên khung thì từ đó được tính vào khung MỚI (không mất từ nào).
// Ưu tiên: rst_n > clr > biên khung. clr cùng nhịp với biên khung: giá trị đã chốt về 0 (frame_cnt không tăng), bộ tích luỹ vẫn bắt
//   đầu khung mới. clr tạo xung upd (để giá trị 0 đi sang miền kia qua eits_vid_snap).
module eits_vid_crc #(
    parameter integer FRAME_W = 16,
    parameter integer WORDS_W = 24
) (
    input  wire               clk,
    input  wire               rst_n,
    input  wire               clr,
    input  wire               vs,
    input  wire               de,
    input  wire [15:0]        data,
    output wire [31:0]        crc_last,
    output wire [FRAME_W-1:0] frame_cnt,
    output wire [WORDS_W-1:0] words_last,
    output wire               upd
);
    localparam [31:0] CRC_INIT = 32'hFFFFFFFF;
    localparam [31:0] CRC_POLY = 32'hEDB88320;

    // 16 bit mỗi nhịp, LSB trước (w[0] đến w[15]) = byte thấp trước, LSB trước trong từng byte.
    function [31:0] crc32_w16(input [31:0] c, input [15:0] w);
        integer i;
        reg [31:0] r;
        begin
            r = c;
            for (i = 0; i < 16; i = i + 1)
                r = {1'b0, r[31:1]} ^ ((r[0] ^ w[i]) ? CRC_POLY : 32'h0000_0000);
            crc32_w16 = r;
        end
    endfunction

    /* verilator lint_off PROCASSINIT */
    reg                  vs_q    = 1'b0;
    reg [31:0]           crc_acc = CRC_INIT;       // khung đang chạy, CHƯA xor cuối
    reg [WORDS_W-1:0]    wcnt    = {WORDS_W{1'b0}};
    reg [31:0]           crc_q   = 32'h0000_0000;
    reg [FRAME_W-1:0]    fcnt_q  = {FRAME_W{1'b0}};
    reg [WORDS_W-1:0]    wlast_q = {WORDS_W{1'b0}};
    reg                  upd_q   = 1'b0;
    /* verilator lint_on PROCASSINIT */

    // tầng thanh ghi đầu vào (xem phần đầu tệp)
    /* verilator lint_off PROCASSINIT */
    reg                  vs_i    = 1'b0;
    reg                  de_i    = 1'b0;
    reg [15:0]           data_i  = 16'h0000;
    /* verilator lint_on PROCASSINIT */
    always @(posedge clk) begin
        vs_i   <= vs;
        de_i   <= de;
        data_i <= data;
    end

    wire vs_rise = vs_i & ~vs_q;
    wire wmax;
    wire [WORDS_W-1:0] wcnt_p1;
    generate
        if (WORDS_W == 24) begin : g_w24
            wire [3:0] ws_all1_k = {
                &wcnt[23:18], &wcnt[17:12], &wcnt[11:6], &wcnt[5:0]
            };
            wire wmax_k = &ws_all1_k;
            wire c1 = ws_all1_k[0];
            wire c2 = ws_all1_k[0] & ws_all1_k[1];
            wire c3 = ws_all1_k[0] & ws_all1_k[1] & ws_all1_k[2];
            assign wmax = wmax_k;
            assign wcnt_p1 = {
                wcnt[23:18] + {5'd0, c3},
                wcnt[17:12] + {5'd0, c2},
                wcnt[11:6]  + {5'd0, c1},
                wcnt[5:0]   + 6'd1
            };
        end else begin : g_wn
            assign wmax    = &wcnt;                           // bộ đếm từ bão hoà
            assign wcnt_p1 = wcnt + {{(WORDS_W-1){1'b0}}, 1'b1};
        end
    endgenerate

    always @(posedge clk) begin
        upd_q <= 1'b0;
        if (!rst_n) begin
            vs_q    <= 1'b0;
            crc_acc <= CRC_INIT;
            wcnt    <= {WORDS_W{1'b0}};
            crc_q   <= 32'h0000_0000;
            fcnt_q  <= {FRAME_W{1'b0}};
            wlast_q <= {WORDS_W{1'b0}};
        end else begin
            vs_q <= vs_i;
            if (vs_rise) begin
                // biên khung: chốt khung vừa xong, bắt đầu khung mới (từ ở nhịp này, nếu có, thuộc khung mới)
                if (clr) begin
                    crc_q   <= 32'h0000_0000;
                    fcnt_q  <= {FRAME_W{1'b0}};
                    wlast_q <= {WORDS_W{1'b0}};
                end else begin
                    crc_q   <= ~crc_acc;
                    fcnt_q  <= fcnt_q + {{(FRAME_W-1){1'b0}}, 1'b1};
                    wlast_q <= wcnt;
                end
                upd_q   <= 1'b1;
                crc_acc <= de_i ? crc32_w16(CRC_INIT, data_i) : CRC_INIT;
                wcnt    <= {{(WORDS_W-1){1'b0}}, de_i};
            end else begin
                if (clr) begin
                    crc_q   <= 32'h0000_0000;
                    fcnt_q  <= {FRAME_W{1'b0}};
                    wlast_q <= {WORDS_W{1'b0}};
                    upd_q   <= 1'b1;
                end
                if (de_i) begin
                    crc_acc <= crc32_w16(crc_acc, data_i);
                    if (!wmax) wcnt <= wcnt_p1;
                end
            end
        end
    end

    assign crc_last   = crc_q;
    assign frame_cnt  = fcnt_q;
    assign words_last = wlast_q;
    assign upd        = upd_q;
endmodule
