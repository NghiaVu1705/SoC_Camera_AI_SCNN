`timescale 1ns/1ps
// tb_vid_pat - testbench tự kiểm của eits_vid_pat (PRBS16 đồng bộ khung + thanh màu, ARCH_fast 5.4).
//
// Mô hình tham chiếu trong testbench, viết khác RTL:
//   * PRBS: danh sách 65.535 giá trị do python3 -B sinh ra (tệp prbs16.hex trong +VECDIR; đa thức x^16 + x^14 + x^13 + x^11 + 1, seed ACE1) và
//     8 giá trị đầu cho sẵn trong header RTL (ACE1 5670 AB38 559C 2ACE 1567 8AB3 4559) được kiểm cứng trong testbench; mô hình giữ CHỈ SỐ k
//     (số pixel active đã qua kể từ cạnh lên của vs hoặc reset) và so prbs_rgb565 = danh sách[(vị trí seed + k) mod 65535] ở MỌI chu kỳ,
//     1 ns TRƯỚC cạnh clk (tức là đúng chu kỳ có de = 1 của pixel k: độ trễ 0 nhịp như header).
//   * Thanh màu: độ trễ đúng 2 nhịp so với de; chỉ số thanh = (số pixel active liên tiếp đã qua trong dòng) / 128 mod 8 (BARS_160 = 0) hoặc
//     / 160 mod 8 (BARS_160 = 1); bảng 8 màu FFFF FFE0 07FF 07E0 F81F F800 001F 0000; đầu ra 0 khi de (đã trễ) = 0. So ở mọi chu kỳ,
//     1 ns SAU cạnh clk.
// Ba instance dùng chung vs/de/rst_n: A (mặc định), B (BARS_160 = 1), C (SEED = 16'h1234, kiểm tham số seed).
// Kích thích: (1) khung hình học tay (dòng ngắn 40/16, dòng 1650/1280 với vài dòng active, nhiều độ rộng vs); (2) vs lên cùng chu kỳ de = 1,
// vs giữ cao, de giữ cao hơn 2.048 chu kỳ; (3) nhiễu ngẫu nhiên (vs, de, rst_n); (4) một khung đầy đủ 1650 x 750 từ vga_timing thật
// (bỏ qua nếu +QUICK): đúng 921.600 pixel active, mọi pixel đúng chuỗi PRBS, thanh màu đúng.
// Chạy: sim/run_vid_unit.sh OUT vid_pat      In "TB_VID_PAT: PASS checks=N errors=0" hoặc FAIL.
module pat_case #(
    parameter [15:0] SEED     = 16'hACE1,
    parameter        BARS_160 = 1'b0,
    parameter        USE_DEF  = 1                  // 1: không ghi đè tham số của DUT (A); 0: ghi đè SEED và BARS_160
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        vs,
    input  wire        de,
    output reg  [31:0] checks,
    output reg  [31:0] errors,
    output reg  [31:0] cov_vsrise,            // số cạnh lên vs đã thấy (không reset)
    output reg  [7:0]  cov_mask               // bit i = thanh màu i đã xuất hiện ít nhất một lần ở đầu ra mong đợi
);
    wire [15:0] prbs_rgb565, bars_rgb565;
    generate
        if (USE_DEF != 0) begin : g_def
            eits_vid_pat dut (.clk(clk), .rst_n(rst_n), .vs(vs), .de(de), .prbs_rgb565(prbs_rgb565), .bars_rgb565(bars_rgb565));
        end else begin : g_par
            eits_vid_pat #(.SEED(SEED), .BARS_160(BARS_160)) dut (.clk(clk), .rst_n(rst_n), .vs(vs), .de(de), .prbs_rgb565(prbs_rgb565), .bars_rgb565(bars_rgb565));
        end
    endgenerate

    initial begin
        checks = 0; errors = 0; cov_vsrise = 0; cov_mask = 8'd0;
        // giá trị cấp nguồn (declaration initialiser, trước cạnh clk đầu tiên): LFSR = SEED, thanh màu = 0, không X
        #1;
        checks = checks + 2;
        if (prbs_rgb565 !== SEED)  begin errors = errors + 1; $display("MISMATCH pat power-up prbs got=%h exp=%h", prbs_rgb565, SEED); end
        if (bars_rgb565 !== 16'd0) begin errors = errors + 1; $display("MISMATCH pat power-up bars got=%h exp=0", bars_rgb565); end
    end

    function [15:0] palette(input integer i);
        begin
            case (i)
                0: palette = 16'hFFFF;
                1: palette = 16'hFFE0;
                2: palette = 16'h07FF;
                3: palette = 16'h07E0;
                4: palette = 16'hF81F;
                5: palette = 16'hF800;
                6: palette = 16'h001F;
                default: palette = 16'h0000;
            endcase
        end
    endfunction

    // ------------------------------------------------------------------ vị trí seed trong danh sách PRBS
    integer seed_pos;
    integer si;
    initial begin
        seed_pos = -1;
        #0.1;
        for (si = 0; si < 65535; si = si + 1)
            if (tb_vid_pat.prbs[si] === SEED && seed_pos < 0) seed_pos = si;
    end

    // ------------------------------------------------------------------ mô hình theo chu kỳ
    integer ki   = 0;            // số pixel active đã qua kể từ vs lên / reset (chỉ số PRBS so với seed)
    integer xrun = 0;            // số nhịp de = 1 liên tiếp đã qua trong dòng (trước nhịp hiện tại)
    reg     m_vsq = 1'b0;
    reg [15:0] pipe1 = 16'd0;    // màu của nhịp trước (đã gồm cổng de)
    reg [15:0] exp_bars = 16'd0; // giá trị bars_rgb565 mong đợi sau cạnh hiện tại
    reg [15:0] val;
    integer    bsel;
    always @(posedge clk) begin
        if (!rst_n) begin
            m_vsq = 1'b0; ki = 0; xrun = 0; val = 16'd0; exp_bars = 16'd0;
        end else begin
            if (vs && !m_vsq) cov_vsrise = cov_vsrise + 1;
            if (vs && !m_vsq) ki = 0;
            else if (de)      ki = ki + 1;
            m_vsq = vs;
            if (BARS_160 != 0 && USE_DEF == 0) bsel = (xrun / 160) % 8;
            else                               bsel = (xrun / 128) % 8;
            val = de ? palette(bsel) : 16'd0;
            xrun = de ? (xrun + 1) : 0;
            exp_bars = pipe1;
            if (de) cov_mask[bsel] = 1'b1;
        end
        pipe1 = val;
        #1;
        checks = checks + 1;
        if (bars_rgb565 !== exp_bars) begin
            errors = errors + 1;
            if (errors < 20) $display("MISMATCH pat SEED=%h B160=%b bars got=%h exp=%h t=%0t", SEED, BARS_160, bars_rgb565, exp_bars, $time);
        end
    end

    // so PRBS 1 ns trước cạnh lên kế tiếp (đầu ra là chính LFSR: độ trễ 0 nhịp)
    reg [15:0] exp_prbs;
    always @(negedge clk) begin
        #4;
        exp_prbs = tb_vid_pat.prbs[(seed_pos + ki) % 65535];
        checks = checks + 1;
        if (prbs_rgb565 !== exp_prbs) begin
            errors = errors + 1;
            if (errors < 20) $display("MISMATCH pat SEED=%h B160=%b prbs got=%h exp=%h ki=%0d t=%0t", SEED, BARS_160, prbs_rgb565, exp_prbs, ki, $time);
        end
    end
endmodule

module tb_vid_pat;
    reg clk = 1'b0;
    always #5 clk = ~clk;                       // cạnh lên ở 5, 15, 25 ns; các đầu vào đổi ở cạnh xuống

    reg  rst_n_m = 1'b0, vs_m = 1'b0, de_m = 1'b0;     // kích thích tay
    reg  use_real = 1'b0;                              // 1: vs/de lấy từ vga_timing thật
    wire vt_vs, vt_hs, vt_de;
    wire [11:0] vt_x, vt_y;
    reg  vt_rst = 1'b1;
    vga_timing vga_timing_m0 (.clk(clk), .rst(vt_rst), .hs(vt_hs), .vs(vt_vs), .de(vt_de), .active_x(vt_x), .active_y(vt_y));

    wire rst_n = use_real ? ~vt_rst : rst_n_m;
    wire vs    = use_real ? vt_vs : vs_m;
    wire de    = use_real ? vt_de : de_m;

    reg [15:0] prbs [0:65534];
    reg [8*256-1:0] vecdir;
    reg [8*300-1:0] ppath;

    wire [31:0] a_c, a_e, a_v, b_c, b_e, b_v, c_c, c_e, c_v;
    wire [7:0]  a_m, b_m, c_m;
    pat_case #(.USE_DEF(1)) ua (.clk(clk), .rst_n(rst_n), .vs(vs), .de(de), .checks(a_c), .errors(a_e), .cov_vsrise(a_v), .cov_mask(a_m));
    pat_case #(.USE_DEF(0), .SEED(16'hACE1), .BARS_160(1'b1)) ub (.clk(clk), .rst_n(rst_n), .vs(vs), .de(de), .checks(b_c), .errors(b_e), .cov_vsrise(b_v), .cov_mask(b_m));
    pat_case #(.USE_DEF(0), .SEED(16'h1234), .BARS_160(1'b0)) uc (.clk(clk), .rst_n(rst_n), .vs(vs), .de(de), .checks(c_c), .errors(c_e), .cov_vsrise(c_v), .cov_mask(c_m));

    // ------------------------------------------------------------------ PRNG (xorshift32)
    reg [31:0] rs = 32'h5EED1234;
    function [31:0] urand(input integer dummy);
        begin
            rs = rs ^ (rs << 13); rs = rs ^ (rs >> 17); rs = rs ^ (rs << 5);
            urand = rs;
        end
    endfunction

    task cyc(input r, input v, input d);
        begin
            @(negedge clk);
            rst_n_m = r; vs_m = v; de_m = d;
        end
    endtask

    // một dòng: ht chu kỳ, vùng active ở cuối dòng (ha chu kỳ), vs = vs_val trong cả dòng, de chỉ khi active = 1
    task line(input integer ht, input integer ha, input integer active, input vs_val);
        integer c;
        begin
            for (c = 0; c < ht; c = c + 1) cyc(1'b1, vs_val, (active != 0) && (c >= (ht - ha)));
        end
    endtask
    // một khung: front lines, sync lines (vs = 1), back lines, va dòng active
    task frame_geom(input integer ht, input integer ha, input integer va, input integer fp, input integer sy, input integer bp);
        integer l;
        begin
            for (l = 0; l < fp; l = l + 1) line(ht, ha, 0, 1'b0);
            for (l = 0; l < sy; l = l + 1) line(ht, ha, 0, 1'b1);
            for (l = 0; l < bp; l = l + 1) line(ht, ha, 0, 1'b0);
            for (l = 0; l < va; l = l + 1) line(ht, ha, 1, 1'b0);
        end
    endtask

    integer i, j, it, np;
    reg [31:0] r;
    integer de_count;
    integer ok;
    integer real_ok;
    initial begin
        real_ok = 1;
        if (!$value$plusargs("VECDIR=%s", vecdir)) vecdir = ".";
        $sformat(ppath, "%0s/prbs16.hex", vecdir);
        for (i = 0; i < 65535; i = i + 1) prbs[i] = 16'hxxxx;
        $readmemh(ppath, prbs);
        if (prbs[0] === 16'hxxxx || prbs[65534] === 16'hxxxx) begin
            $display("TB_VID_PAT: FAIL cannot read %0s", ppath);
            $finish;
        end
        // 8 giá trị đầu cho sẵn trong header RTL (độc lập với python)
        if (prbs[0] !== 16'hACE1 || prbs[1] !== 16'h5670 || prbs[2] !== 16'hAB38 || prbs[3] !== 16'h559C ||
            prbs[4] !== 16'h2ACE || prbs[5] !== 16'h1567 || prbs[6] !== 16'h8AB3 || prbs[7] !== 16'h4559) begin
            $display("TB_VID_PAT: FAIL golden PRBS list does not start like the RTL header");
            $finish;
        end

        // reset ban đầu
        repeat (3) cyc(1'b0, 1'b0, 1'b0);

        // ---- 1: khung hình học tay
        for (it = 0; it < 4; it = it + 1) frame_geom(40, 16, 8, 1, 2, 2);
        for (it = 0; it < 3; it = it + 1) frame_geom(1650, 1280, 3, 1, 1, 1);     // thanh màu qua đủ 1280 pixel (x[9:7] quay lại sau 1024)
        frame_geom(500, 300, 4, 1, 3, 1);
        frame_geom(23, 23, 5, 2, 1, 0);                                           // dòng không có blanking ngang
        frame_geom(10, 1, 6, 1, 1, 1);
        frame_geom(200, 150, 3, 0, 2, 3);
        for (it = 0; it < 6; it = it + 1) frame_geom(24 + it, 12 + it % 5, 4 + it % 3, 1, 1 + it % 2, 1);

        // ---- 2: ca đặc biệt
        // 2a: vs lên cùng chu kỳ de = 1 (vs ưu tiên hơn bước LFSR), de nhiều nhịp quanh biên
        for (it = 0; it < 30; it = it + 1) begin
            for (j = 0; j < 7; j = j + 1) cyc(1'b1, 1'b0, (j > 2));
            cyc(1'b1, 1'b1, 1'b1);                 // vs lên, de = 1
            for (j = 0; j < (it % 4); j = j + 1) cyc(1'b1, 1'b1, 1'b1);
            for (j = 0; j < 9; j = j + 1) cyc(1'b1, 1'b0, 1'b1);
            cyc(1'b1, 1'b0, 1'b0);
        end
        // 2b: vs giữ cao nhiều chu kỳ trong khi de chạy; vs xuống rồi lên ngay
        for (it = 0; it < 20; it = it + 1) begin
            cyc(1'b1, 1'b1, 1'b0);
            for (j = 0; j < 10; j = j + 1) cyc(1'b1, 1'b1, j[0]);
            cyc(1'b1, 1'b0, 1'b1);
            cyc(1'b1, 1'b1, 1'b1);
            cyc(1'b1, 1'b0, 1'b0);
        end
        // 2c: de giữ cao dài (x 11 bit quay vòng ở 2048, thanh 160 qua 8 vạch), qua hai cạnh vs
        cyc(1'b1, 1'b1, 1'b0); cyc(1'b1, 1'b0, 1'b0);
        for (j = 0; j < 2300; j = j + 1) cyc(1'b1, 1'b0, 1'b1);
        for (j = 0; j < 20; j = j + 1) cyc(1'b1, 1'b0, 1'b0);
        for (j = 0; j < 1400; j = j + 1) cyc(1'b1, 1'b0, 1'b1);
        cyc(1'b1, 1'b1, 1'b1);
        for (j = 0; j < 2200; j = j + 1) cyc(1'b1, 1'b0, 1'b1);
        // 2d: reset giữa khung (đồng bộ, một chu kỳ và nhiều chu kỳ), reset khi vs cao / de cao
        for (it = 0; it < 40; it = it + 1) begin
            cyc(1'b1, 1'b1, 1'b0); cyc(1'b1, 1'b0, 1'b0);
            for (j = 0; j < 150 + 7 * it; j = j + 1) cyc(1'b1, 1'b0, 1'b1);       // chạy de đủ dài để x > 128 và > 160 trước khi reset
            case (it % 4)
                0: cyc(1'b0, 1'b0, 1'b1);
                1: begin cyc(1'b0, 1'b1, 1'b1); cyc(1'b0, 1'b1, 1'b0); end
                2: begin repeat (3) cyc(1'b0, 1'b0, 1'b1); end
                default: begin cyc(1'b0, 1'b1, 1'b1); cyc(1'b1, 1'b1, 1'b1); end   // vs giữ cao qua lúc nhả reset
            endcase
            for (j = 0; j < 25; j = j + 1) cyc(1'b1, (it % 4 == 3) ? 1'b1 : 1'b0, (it % 2 == 0) ? 1'b1 : (j > 3));   // chẵn: de tiếp tục cao ngay sau reset
            cyc(1'b1, 1'b0, 1'b0);
        end

        // ---- 3: nhiễu ngẫu nhiên
        for (it = 0; it < 30; it = it + 1) begin
            for (j = 0; j < 3000; j = j + 1) begin
                r = urand(0);
                cyc((it % 3 == 2) ? 1'b1 : (r[31:26] != 6'd0),                   // rst_n thấp ~ 1/64 (trừ mỗi nhóm thứ ba)
                    ((r[3:0] % (3 + 2 * (it % 7))) == 0) ? ~vs_m : vs_m,
                    (it % 5 == 0) ? (r[9:6] != 4'd0) : r[6]);
            end
        end
        cyc(1'b1, 1'b0, 1'b0);
        repeat (6) cyc(1'b1, 1'b0, 1'b0);

        // ---- 4: một khung đầy đủ 1650 x 750 từ vga_timing thật
        if (!$test$plusargs("QUICK")) begin
            @(negedge clk);
            use_real = 1'b1;
            vt_rst = 1'b0;                       // vga_timing chạy từ đây; rst_n của DUT = ~vt_rst = 1 (không còn reset)
            de_count = 0;
            // đếm de trong một khung đầy đủ
            np = 1650 * 760;                     // một khung đầy đủ + 10 dòng blanking của khung kế tiếp (vs lên lần thứ hai)
            for (j = 0; j < np; j = j + 1) begin
                @(posedge clk);
                if (vt_de) de_count = de_count + 1;
            end
            @(negedge clk);
            use_real = 1'b0;
            vt_rst = 1'b1;
            rst_n_m = 1'b1; vs_m = 1'b0; de_m = 1'b0;
            repeat (6) cyc(1'b1, 1'b0, 1'b0);
            if (de_count != 921600) begin
                $display("MISMATCH real timing: %0d active pixels in one frame (expected 921600)", de_count);
                real_ok = 0;
            end
        end

        // ---- kết quả
        begin : report
            reg [31:0] tc, te;
            tc = a_c + b_c + c_c;
            te = a_e + b_e + c_e;
            ok = (te == 0) && real_ok;
            if (a_v < 100) begin ok = 0; $display("coverage too low: vs rises = %0d", a_v); end
            if (a_m != 8'hFF || b_m != 8'hFF || c_m != 8'hFF) begin ok = 0; $display("coverage too low: colour masks %h %h %h", a_m, b_m, c_m); end
            if (ok) $display("TB_VID_PAT: PASS checks=%0d errors=0 (frame starts=%0d)", tc, a_v);
            else    $display("TB_VID_PAT: FAIL checks=%0d errors=%0d", tc, te);
        end
        $finish;
    end

    initial begin
        #(32'd60_000_000);                  // 60 ms mô phỏng (bài chạy xong ở khoảng 14 ms, 1,4 ms với +QUICK)
        $display("TB_VID_PAT: FAIL watchdog");
        $finish;
    end
endmodule
