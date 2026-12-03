`timescale 1ns/1ps
// tb_vid_crc - testbench tự kiểm của eits_vid_crc (CRC-32 theo từng khung trên luồng pixel RGB565 16 bit, ARCH_fast 9.3).
//
// Mô hình tham chiếu nằm trong testbench, viết khác RTL: CRC theo BYTE bằng bảng 256 phần tử (RTL dùng cây XOR 16 bit phẳng); bảng được
// kiểm với các vector vàng do python3 (zlib.crc32) sinh ra (tệp crc_gold.hex trong thư mục +VECDIR): 60 khung, gồm khung rỗng, "12345678"
// (CRC 0x9AE0DAAF), toàn 0000, toàn FFFF, dãy tăng và khung ngẫu nhiên độ dài 1..300 từ. Mô hình chạy theo chu kỳ, cùng cách đặt tên đầu vào
// và thứ tự ưu tiên như phần đầu tệp RTL (tầng đăng ký vs/de/data một nhịp, clr và rst_n KHÔNG bị trễ, rst_n > clr > biên khung) và so với
// MỌI đầu ra (crc_last, frame_cnt, words_last, upd) ở mỗi chu kỳ, 1 ns sau cạnh lên clk. Kích thích: khung có cấu trúc (gap trong dòng, khung rỗng,
// khung dài hơn độ rộng bộ đếm), nhiễu ngẫu nhiên hoàn toàn (vs, de, clr, rst_n ngẫu nhiên), clr đặt đúng nhịp biên khung / trước / sau,
// reset giữa khung, vs giữ cao qua reset, khung đếm quay vòng 65.536 lần (FRAME_W = 16), bão hoà words_last bằng deposit (WORDS_W = 24).
// Hai instance: (FRAME_W, WORDS_W) = (16, 24) mặc định và (3, 3) (quay vòng và bão hoà thật sự xảy ra trong mô phỏng); thêm một instance
// không ghi đè tham số để kiểm giá trị mặc định.
// Chạy: sim/run_vid_unit.sh OUT vid_crc      In "TB_VID_CRC: PASS checks=N errors=0" hoặc FAIL.
module crc_case #(
    parameter integer FW = 16,
    parameter integer WW = 24
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        clr,
    input  wire        vs,
    input  wire        de,
    input  wire [15:0] data,
    input  wire        with_def,          // 1: có instance mặc định để so sánh
    output reg  [31:0] checks,
    output reg  [31:0] errors,
    output reg  [31:0] cov_bnd,           // số biên khung (không clr) đã gặp
    output reg  [31:0] cov_bnd_de,        // biên khung có de = 1 ở nhịp biên
    output reg  [31:0] cov_bnd_clr,       // biên khung trùng clr
    output reg  [31:0] cov_sat,           // số lần words_last được chốt ở giá trị bão hoà
    output reg  [31:0] cov_wrap           // số lần frame_cnt quay về 0 do tràn
);
    wire [31:0]   crc_last;
    wire [FW-1:0] frame_cnt;
    wire [WW-1:0] words_last;
    wire          upd;
    eits_vid_crc #(.FRAME_W(FW), .WORDS_W(WW)) dut (
        .clk(clk), .rst_n(rst_n), .clr(clr), .vs(vs), .de(de), .data(data),
        .crc_last(crc_last), .frame_cnt(frame_cnt), .words_last(words_last), .upd(upd));

    // instance mặc định (không ghi đè): phải giống hệt dut (16, 24) và có đúng độ rộng
    wire [31:0] d_crc;
    wire [15:0] d_frm;
    wire [23:0] d_wrd;
    wire        d_upd;
    eits_vid_crc dut_def (
        .clk(clk), .rst_n(rst_n), .clr(clr), .vs(vs), .de(de), .data(data),
        .crc_last(d_crc), .frame_cnt(d_frm), .words_last(d_wrd), .upd(d_upd));

    initial begin
        checks = 0; errors = 0; cov_bnd = 0; cov_bnd_de = 0; cov_bnd_clr = 0; cov_sat = 0; cov_wrap = 0;
    end

    // ------------------------------------------------------------------ bảng CRC-32 theo byte (đa thức phản chiếu 0xEDB88320)
    reg [31:0] tbl [0:255];
    integer ti, tj;
    reg [31:0] tv;
    initial begin
        for (ti = 0; ti < 256; ti = ti + 1) begin
            tv = ti;
            for (tj = 0; tj < 8; tj = tj + 1) tv = (tv & 32'd1) ? ((tv >> 1) ^ 32'hEDB88320) : (tv >> 1);
            tbl[ti] = tv;
        end
    end
    function [31:0] crc_byte(input [31:0] c, input [7:0] b);
        begin crc_byte = tbl[(c ^ {24'd0, b}) & 32'hFF] ^ (c >> 8); end
    endfunction
    // một từ 16 bit: byte thấp trước rồi byte cao
    function [31:0] crc_word(input [31:0] c, input [15:0] w);
        begin crc_word = crc_byte(crc_byte(c, w[7:0]), w[15:8]); end
    endfunction

    // ------------------------------------------------------------------ mô hình theo chu kỳ
    localparam integer WMAX = (1 << WW) - 1;
    reg        m_vs_i = 1'b0, m_de_i = 1'b0, m_vs_q = 1'b0;
    reg [15:0] m_data_i = 16'd0;
    reg [31:0] m_run  = 32'hFFFF_FFFF;       // CRC đang chạy, chưa xor cuối
    integer    m_wc   = 0;                    // số từ của khung đang chạy (bão hoà)
    reg [31:0] m_last = 32'd0;
    integer    m_fc   = 0;
    integer    m_wl   = 0;
    reg        m_upd  = 1'b0;
    reg        vs_rise;
    // tầng đăng ký đầu vào được cập nhật SAU khi dùng giá trị cũ
    always @(posedge clk) begin
        m_upd = 1'b0;
        vs_rise = m_vs_i & ~m_vs_q;
        if (!rst_n) begin
            m_vs_q = 1'b0; m_run = 32'hFFFF_FFFF; m_wc = 0; m_last = 32'd0; m_fc = 0; m_wl = 0;
        end else begin
            m_vs_q = m_vs_i;
            if (vs_rise) begin
                cov_bnd_de = cov_bnd_de + (m_de_i ? 1 : 0);
                if (clr) begin
                    m_last = 32'd0; m_fc = 0; m_wl = 0;
                    cov_bnd_clr = cov_bnd_clr + 1;
                end else begin
                    m_last = ~m_run;
                    if (m_fc == ((1 << FW) - 1)) cov_wrap = cov_wrap + 1;
                    m_fc = (m_fc + 1) & ((1 << FW) - 1);
                    m_wl = m_wc;
                    if (m_wc == WMAX) cov_sat = cov_sat + 1;
                    cov_bnd = cov_bnd + 1;
                end
                m_upd = 1'b1;
                m_run = m_de_i ? crc_word(32'hFFFF_FFFF, m_data_i) : 32'hFFFF_FFFF;
                m_wc  = m_de_i ? 1 : 0;
            end else begin
                if (clr) begin
                    m_last = 32'd0; m_fc = 0; m_wl = 0; m_upd = 1'b1;
                end
                if (m_de_i) begin
                    m_run = crc_word(m_run, m_data_i);
                    if (m_wc != WMAX) m_wc = m_wc + 1;
                end
            end
        end
        m_vs_i = vs; m_de_i = de; m_data_i = data;
        #1;
        chk_all;
    end

    task chk1(input [255:0] name, input [31:0] got, input [31:0] exp);
        begin
            checks = checks + 1;
            if (got !== exp) begin
                errors = errors + 1;
                if (errors < 20) $display("MISMATCH crc FW=%0d WW=%0d %0s got=%h exp=%h t=%0t", FW, WW, name, got, exp, $time);
            end
        end
    endtask
    task chk_all;
        begin
            chk1("crc_last",   crc_last,   m_last);
            chk1("frame_cnt",  frame_cnt,  m_fc);
            chk1("words_last", words_last, m_wl);
            chk1("upd",        upd,        m_upd);
            if (with_def) begin
                chk1("def_crc", d_crc, crc_last);
                chk1("def_frm", d_frm, frame_cnt);
                chk1("def_wrd", d_wrd, words_last);
                chk1("def_upd", d_upd, upd);
            end
        end
    endtask

    // deposit: đặt bộ đếm từ của khung đang chạy (cả DUT lẫn mô hình) để kiểm bão hoà ở độ rộng lớn
    task deposit_wcnt(input integer v);
        begin
            dut.wcnt = v;
            if (with_def) dut_def.wcnt = v;
            m_wc = v;
        end
    endtask
    // độ rộng của instance mặc định
    task chk_default_widths;
        begin
            chk1("def_width_frm", $bits(dut_def.frame_cnt), 16);
            chk1("def_width_wrd", $bits(dut_def.words_last), 24);
        end
    endtask
endmodule

module tb_vid_crc;
    reg clk = 1'b0;
    always #5 clk = ~clk;                       // 100 MHz, cạnh lên ở 5, 15, 25 ns

    reg        rst_n = 1'b0, clr = 1'b0, vs = 1'b0, de = 1'b0;
    reg [15:0] data  = 16'd0;

    wire [31:0] ca_c, ca_e, ca_b, ca_bd, ca_bc, ca_s, ca_w;
    wire [31:0] cb_c, cb_e, cb_b, cb_bd, cb_bc, cb_s, cb_w;
    crc_case #(.FW(16), .WW(24)) ua (.clk(clk), .rst_n(rst_n), .clr(clr), .vs(vs), .de(de), .data(data), .with_def(1'b1),
        .checks(ca_c), .errors(ca_e), .cov_bnd(ca_b), .cov_bnd_de(ca_bd), .cov_bnd_clr(ca_bc), .cov_sat(ca_s), .cov_wrap(ca_w));
    crc_case #(.FW(3),  .WW(3))  ub (.clk(clk), .rst_n(rst_n), .clr(clr), .vs(vs), .de(de), .data(data), .with_def(1'b0),
        .checks(cb_c), .errors(cb_e), .cov_bnd(cb_b), .cov_bnd_de(cb_bd), .cov_bnd_clr(cb_bc), .cov_sat(cb_s), .cov_wrap(cb_w));

    // ------------------------------------------------------------------ PRNG (xorshift32)
    reg [31:0] rs = 32'hC0FFEE11;
    function [31:0] urand(input integer dummy);
        begin
            rs = rs ^ (rs << 13); rs = rs ^ (rs >> 17); rs = rs ^ (rs << 5);
            urand = rs;
        end
    endfunction

    // ------------------------------------------------------------------ một chu kỳ kích thích (đổi đầu vào ở cạnh xuống clk)
    task cyc(input r, input c, input v, input d, input [15:0] w);
        begin
            @(negedge clk);
            rst_n = r; clr = c; vs = v; de = d; data = w;
        end
    endtask

    integer i, j, n, gap, vw;
    reg [31:0] r;

    // một khung có cấu trúc: xung vs rộng vw, rồi nw từ; mỗi từ cách nhau ngẫu nhiên (gap = 0..2 chu kỳ de = 0); tuỳ chọn clr tại offset
    // clr_at: -1 không clr; k >= 0: clr ở chu kỳ thứ k kể từ chu kỳ vs lên (k = 1 trùng nhịp biên vì tầng đăng ký trễ một nhịp)
    task frame(input integer nw, input integer vwidth, input integer maxgap, input integer clr_at, input integer de_on_vs);
        integer k, g, cc;
        reg [15:0] w;
        begin
            cc = 0;
            for (k = 0; k < vwidth; k = k + 1) begin
                r = urand(0);
                cyc(1'b1, (clr_at == cc), 1'b1, (de_on_vs != 0) && (k == 0) && (nw > 0), r[15:0]);
                cc = cc + 1;
            end
            for (k = 0; k < nw; k = k + 1) begin
                r = urand(0);
                w = r[31:16];
                if (!((de_on_vs != 0) && (k == 0))) begin
                    cyc(1'b1, (clr_at == cc), 1'b0, 1'b1, w);
                    cc = cc + 1;
                end
                r = urand(0);
                g = (maxgap == 0) ? 0 : (r[3:0] % (maxgap + 1));
                if (r[7:4] < 4'd10) g = 0;
                while (g > 0) begin
                    r = urand(0);
                    cyc(1'b1, (clr_at == cc), 1'b0, 1'b0, r[15:0]);
                    cc = cc + 1;
                    g = g - 1;
                end
            end
            // chu kỳ nghỉ cuối (de = 0)
            r = urand(0);
            cyc(1'b1, (clr_at == cc), 1'b0, 1'b0, r[15:0]);
        end
    endtask

    // ------------------------------------------------------------------ vector vàng từ python3 (zlib.crc32)
    reg [31:0] gold [0:32767];
    reg [8*256-1:0] vecdir;
    reg [8*300-1:0] gpath;
    integer gpos, gnf, gk, gnw, gw;
    reg [31:0] gexp;
    integer gold_errors = 0, gold_checks = 0;

    task send_gold_frame(input integer start_pos, output integer next_pos);
        integer k, nw;
        begin
            nw = gold[start_pos];
            // khung trước phải kết thúc bằng biên: vs lên rồi các từ; kết quả đọc ở biên của khung SAU (vs lên lần nữa)
            cyc(1'b1, 1'b0, 1'b1, 1'b0, 16'd0);
            cyc(1'b1, 1'b0, 1'b0, 1'b0, 16'd0);
            for (k = 0; k < nw; k = k + 1) begin
                cyc(1'b1, 1'b0, 1'b0, 1'b1, gold[start_pos + 1 + k][15:0]);
                if (k % 7 == 3) cyc(1'b1, 1'b0, 1'b0, 1'b0, 16'hDEAD);    // gap trong khung
            end
            cyc(1'b1, 1'b0, 1'b0, 1'b0, 16'd0);
            // biên kế tiếp: vs lên; sau 4 chu kỳ (tầng đăng ký + chốt) đọc crc_last
            cyc(1'b1, 1'b0, 1'b1, 1'b0, 16'd0);
            cyc(1'b1, 1'b0, 1'b0, 1'b0, 16'd0);
            cyc(1'b1, 1'b0, 1'b0, 1'b0, 16'd0);
            cyc(1'b1, 1'b0, 1'b0, 1'b0, 16'd0);
            @(posedge clk); #2;
            gold_checks = gold_checks + 1;
            if (ua.dut.crc_last !== gold[start_pos + 1 + nw]) begin
                gold_errors = gold_errors + 1;
                $display("MISMATCH gold frame at %0d: crc=%h expected(zlib)=%h nwords=%0d", start_pos, ua.dut.crc_last, gold[start_pos + 1 + nw], nw);
            end
            gold_checks = gold_checks + 1;
            if (ua.dut.words_last !== nw) begin
                gold_errors = gold_errors + 1;
                $display("MISMATCH gold frame at %0d: words_last=%0d expected=%0d", start_pos, ua.dut.words_last, nw);
            end
            next_pos = start_pos + nw + 2;
        end
    endtask

    integer it;
    initial begin
        // tệp vector vàng
        if (!$value$plusargs("VECDIR=%s", vecdir)) vecdir = ".";
        $sformat(gpath, "%0s/crc_gold.hex", vecdir);
        for (i = 0; i < 32768; i = i + 1) gold[i] = 32'hxxxx_xxxx;
        $readmemh(gpath, gold);
        if (gold[0] === 32'hxxxx_xxxx) begin
            $display("TB_VID_CRC: FAIL cannot read %0s", gpath);
            $finish;
        end
        gnf = gold[0];

        // kiểm giá trị khởi tạo (declaration initialiser) và độ rộng mặc định
        #1;
        ua.chk1("init_crc", ua.crc_last, 32'd0);
        ua.chk1("init_frm", ua.frame_cnt, 0);
        ua.chk1("init_wrd", ua.words_last, 0);
        ua.chk1("init_upd", ua.upd, 0);
        ua.chk_default_widths;

        // reset ban đầu 4 chu kỳ
        rst_n = 1'b0;
        repeat (4) cyc(1'b0, 1'b0, 1'b0, 1'b0, 16'd0);

        // ---- A: vector vàng (vs/de sạch), kiểm CRC và số từ so với zlib
        gpos = 1;
        for (gk = 0; gk < gnf; gk = gk + 1) begin
            send_gold_frame(gpos, gpos);
        end

        // ---- B: khung có cấu trúc ngẫu nhiên (độ dài 0..40 từ, gap, vs rộng 1..3)
        for (it = 0; it < 400; it = it + 1) begin
            r = urand(0);
            frame(r[5:0] % 41, 1 + (r[7:6] % 3), r[11:8] % 3, -1, 0);
        end
        // khung có de = 1 ngay nhịp biên (từ đầu tiên thuộc khung mới)
        for (it = 0; it < 60; it = it + 1) begin
            r = urand(0);
            frame(1 + r[5:0] % 12, 1, r[11:8] % 3, -1, 1);
        end
        // clr ở các offset quanh biên khung (0 = cùng chu kỳ vs đầu vào, 1 = nhịp biên thật, 2 = sau biên, 3.. giữa khung)
        for (it = 0; it < 120; it = it + 1) begin
            r = urand(0);
            frame(r[5:0] % 20, 1 + (r[7:6] % 2), r[11:8] % 3, it % 12, (r[12] && (r[5:0] % 20 > 0)) ? 1 : 0);
        end
        // khung dài hơn 2^3 - 1 (ub bão hoà) và hơn 31
        for (it = 0; it < 10; it = it + 1) begin
            frame(8 + it, 1, 0, -1, 0);
            frame(7, 1, 1, -1, 0);
            frame(9, 1, 0, -1, 0);
            frame(33 + it, 1, 1, -1, 0);
        end

        // ---- C: reset
        // reset giữa khung, reset một chu kỳ, reset khi vs cao, vs giữ cao qua lúc nhả reset
        for (it = 0; it < 40; it = it + 1) begin
            r = urand(0);
            cyc(1'b1, 1'b0, 1'b1, 1'b0, 16'd0);
            for (j = 0; j < 6; j = j + 1) cyc(1'b1, 1'b0, 1'b0, 1'b1, urand(0));
            case (it % 5)
                0: begin cyc(1'b0, 1'b0, 1'b0, 1'b1, 16'h1234); end                                    // reset một chu kỳ giữa khung
                1: begin cyc(1'b0, 1'b0, 1'b1, 1'b1, 16'h5678); cyc(1'b0, 1'b0, 1'b1, 1'b0, 16'h0); end  // reset khi vs đang cao, vs giữ cao qua reset
                2: begin cyc(1'b0, 1'b1, 1'b0, 1'b1, 16'h9ABC); cyc(1'b1, 1'b1, 1'b0, 1'b1, 16'h9ABC); end // reset cùng clr
                3: begin repeat (3) cyc(1'b0, 1'b0, 1'b1, 1'b1, urand(0)); end                          // reset 3 chu kỳ với vs cao liên tục
                default: begin cyc(1'b0, 1'b0, 1'b0, 1'b0, 16'h0); end
            endcase
            for (j = 0; j < 8; j = j + 1) begin
                r = urand(0);
                cyc(1'b1, 1'b0, (it % 5 == 1 || it % 5 == 3) ? 1'b1 : r[0], r[1], r[31:16]);
            end
            frame(5, 1, 0, -1, 0);
            frame(3, 1, 0, -1, 0);
        end

        // ---- D: nhiễu ngẫu nhiên hoàn toàn (nhiều mức xác suất)
        for (it = 0; it < 24; it = it + 1) begin
            for (j = 0; j < 1500; j = j + 1) begin
                r = urand(0);
                // vs: lật với xác suất ~ 1/(2 + 2*(it%6)); de ngẫu nhiên; clr ~ 1/24; rst_n thấp ~ 1/300
                cyc((it % 3 == 2) ? 1'b1 : (r[31:25] != 7'd0),             // rst_n thấp với xác suất ~ 1/128 (trừ mỗi nhóm thứ ba)
                    (r[14:10] == 5'd0),
                    ((r[3:0] % (2 + 2 * (it % 6))) == 0) ? ~vs : vs,
                    (it % 4 == 0) ? 1'b1 : r[6],
                    {r[31:24], r[18:11]});
            end
        end
        // lặng lại để kết thúc ở khung sạch
        cyc(1'b1, 1'b0, 1'b0, 1'b0, 16'd0);
        frame(10, 1, 0, -1, 0);
        frame(10, 1, 0, -1, 0);

        // ---- E: frame_cnt quay vòng 65.536 khung với (FW = 16): vs 1,0 liên tục (khung rỗng) kèm một từ mỗi khung
        for (it = 0; it < 70000; it = it + 1) begin
            cyc(1'b1, 1'b0, 1'b1, (it % 3 == 0), it[15:0]);
            cyc(1'b1, 1'b0, 1'b0, 1'b0, 16'd0);
        end
        frame(2, 1, 0, -1, 0);
        frame(2, 1, 0, -1, 0);

        // ---- F: bão hoà words_last (WORDS_W = 24) bằng deposit: bộ đếm của khung đang chạy gần FFFFFF rồi cấp thêm từ
        cyc(1'b1, 1'b0, 1'b1, 1'b0, 16'd0);
        cyc(1'b1, 1'b0, 1'b0, 1'b0, 16'd0);
        cyc(1'b1, 1'b0, 1'b0, 1'b0, 16'd0);
        cyc(1'b1, 1'b0, 1'b0, 1'b0, 16'd0);
        ua.deposit_wcnt(24'hFFFFFC);
        for (j = 0; j < 8; j = j + 1) cyc(1'b1, 1'b0, 1'b0, 1'b1, 16'hA000 + j);
        cyc(1'b1, 1'b0, 1'b0, 1'b0, 16'd0);
        cyc(1'b1, 1'b0, 1'b1, 1'b0, 16'd0);            // biên: words_last phải là FFFFFF
        repeat (4) cyc(1'b1, 1'b0, 1'b0, 1'b0, 16'd0);
        // và bộ đếm không tràn thành 0 khi đúng bằng FFFFFE rồi FFFFFF rồi thêm từ
        cyc(1'b1, 1'b0, 1'b1, 1'b0, 16'd0);
        cyc(1'b1, 1'b0, 1'b0, 1'b0, 16'd0);
        cyc(1'b1, 1'b0, 1'b0, 1'b0, 16'd0);
        ua.deposit_wcnt(24'hFFFFFE);
        for (j = 0; j < 4; j = j + 1) cyc(1'b1, 1'b0, 1'b0, 1'b1, 16'hB000 + j);
        cyc(1'b1, 1'b0, 1'b1, 1'b0, 16'd0);
        repeat (4) cyc(1'b1, 1'b0, 1'b0, 1'b0, 16'd0);
        repeat (6) cyc(1'b1, 1'b0, 1'b0, 1'b0, 16'd0);
        @(posedge clk); #3;

        // ---- kết quả
        begin : report
            reg [31:0] tc, te;
            integer ok;
            tc = ca_c + cb_c + gold_checks;
            te = ca_e + cb_e + gold_errors;
            ok = (te == 0);
            // độ phủ tối thiểu (bảo vệ chống mất kích thích)
            if (ca_b < 500 || cb_b < 500 || ca_bd < 50 || ca_bc < 20 || cb_bc < 20 || cb_s < 20 || ca_s < 1 || cb_w < 20 || ca_w < 1) begin
                ok = 0;
                $display("coverage too low: bnd=%0d/%0d bnd_de=%0d bnd_clr=%0d/%0d sat=%0d/%0d wrap=%0d/%0d", ca_b, cb_b, ca_bd, ca_bc, cb_bc, ca_s, cb_s, ca_w, cb_w);
            end
            if (ok) $display("TB_VID_CRC: PASS checks=%0d errors=0 (boundaries=%0d wraps=%0d sat=%0d gold_frames=%0d)", tc, ca_b, ca_w, cb_s, gnf);
            else    $display("TB_VID_CRC: FAIL checks=%0d errors=%0d", tc, te);
        end
        $finish;
    end

    initial begin
        #(32'd10_000_000);                  // 10 ms mô phỏng (bài chạy xong ở khoảng 1,9 ms)
        $display("TB_VID_CRC: FAIL watchdog");
        $finish;
    end
endmodule
