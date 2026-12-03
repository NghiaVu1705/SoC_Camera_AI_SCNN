`timescale 1ns/1ps
// tb_lock_qual - testbench tự kiểm của eits_lock_qual (bộ lọc "LOCK phải cao liên tục LIMIT+1 mẫu" của PLL TMDS, ARCH_fast 5.1).
//
// Mô hình tham chiếu nằm trong testbench và được viết theo cách khác với RTL (không có flip-flop đồng bộ hoá, không có bộ đếm cnt):
//   h = số cạnh lên clk liên tiếp mà raw_lock cao VÀ không có cạnh xuống nào của raw_lock từ cạnh clk trước (kể cả cạnh hiện tại);
//   lock_q (sau cạnh clk) = 1 khi h >= LIMIT + 3  (hai cạnh cho hai flip-flop đồng bộ hoá, rồi LIMIT + 1 mẫu đếm: E0 là cạnh đầu tiên
//   sau khi raw_lock lên thì h = 1 ở E0, mẫu đếm đầu tiên là E2, mẫu cuối là E(LIMIT+2) nên h = LIMIT + 3 ở cạnh đó);
//   mọi cạnh xuống của raw_lock (dù hẹp hơn một chu kỳ clk, không cần cạnh clk) đặt ngay h = 0 và lock_q = 0 (xoá bất đồng bộ).
// Mô hình được so với lock_q ba lần mỗi chu kỳ (2 ns sau cạnh lên, 7 ns sau cạnh xuống, tức 3 ns trước cạnh lên kế tiếp) và 1 ns sau mỗi
// lần testbench kéo raw_lock xuống (kiểm "xoá không cần cạnh clk"). Mọi thay đổi của raw_lock cách cạnh clk ít nhất 1 ns (không bao giờ
// trùng cạnh clk: kết quả khi trùng là cuộc đua của mô phỏng, không phải hành vi cần kiểm).
//
// Các instance: LIMIT = 0, 1, 2, 3, 7, 16 (kịch bản có định hướng + dạng sóng ngẫu nhiên), LIMIT mặc định (99.999, không ghi đè tham số,
// kiểm hằng số mặc định = 100.000 mẫu = 2 ms ở 50 MHz) và LIMIT cực đại 17'h1FFFF (kiểm độ rộng bộ đếm).
// Chạy: sim/run_vid_unit.sh OUT lock_qual     In "TB_LOCK_QUAL: PASS checks=N errors=0" hoặc FAIL.
module lq_case #(
    parameter [16:0] L        = 17'd3,
    parameter integer USE_DEF = 0,          // 1: instance không ghi đè LIMIT (L phải bằng 99999)
    parameter integer MODE    = 0,          // 0 đầy đủ, 1 rút gọn (instance dài), 2 chỉ hằng số cực đại
    parameter integer SEED    = 1,
    parameter integer NRAND   = 0,          // số chu kỳ clk của dạng sóng ngẫu nhiên
    parameter integer START_HIGH = 0        // 1: raw_lock đã cao từ thời điểm 0 (kiểm giá trị cấp nguồn của các flip-flop)
) (
    input  wire        clk,
    output reg         done,
    output reg [31:0]  checks,
    output reg [31:0]  errors,
    output reg [31:0]  cov_rise,            // số lần lock_q (mô hình) lên 1
    output reg [31:0]  cov_clear            // số lần lock_q về 0 do raw_lock xuống khi đang ở 1
);
    reg  raw_lock = (START_HIGH != 0);
    wire lock_q;

    generate
        if (USE_DEF != 0) begin : g_def
            eits_lock_qual dut (.clk(clk), .raw_lock(raw_lock), .lock_q(lock_q));
        end else begin : g_par
            eits_lock_qual #(.LIMIT(L)) dut (.clk(clk), .raw_lock(raw_lock), .lock_q(lock_q));
        end
    endgenerate

    initial begin done = 1'b0; checks = 32'd0; errors = 32'd0; cov_rise = 32'd0; cov_clear = 32'd0; end

    // ------------------------------------------------------------------ mô hình tham chiếu
    integer h     = 0;
    reg     exp_q = 1'b0;
    always @(negedge raw_lock) begin
        if (exp_q) cov_clear = cov_clear + 1;
        h = 0; exp_q = 1'b0;
    end
    always @(posedge clk) begin
        if (raw_lock) begin
            h = h + 1;
            if (h >= L + 3) begin
                if (!exp_q) cov_rise = cov_rise + 1;
                exp_q = 1'b1;
            end
        end else begin
            h = 0; exp_q = 1'b0;
        end
    end

    task chk(input integer tag);
        begin
            checks = checks + 1;
            if (lock_q !== exp_q) begin
                errors = errors + 1;
                if (errors < 20) $display("MISMATCH lq L=%0d tag=%0d t=%0t h=%0d raw=%b lock_q=%b exp=%b", L, tag, $time, h, raw_lock, lock_q, exp_q);
            end
        end
    endtask
    always @(posedge clk) begin #2; chk(1); end
    always @(negedge clk) begin #7; chk(2); end
    always @(negedge raw_lock) begin #1; chk(3); end
    initial begin #1; chk(0); end                            // giá trị cấp nguồn: lock_q = 0 trước cạnh clk đầu tiên      // lock_q phải về 0 trong vòng 1 ns sau cạnh xuống của raw_lock, không cần cạnh clk

    // ------------------------------------------------------------------ PRNG riêng của instance (xorshift32)
    reg [31:0] rs;
    function [31:0] urand(input integer dummy);
        begin
            rs = rs ^ (rs << 13); rs = rs ^ (rs >> 17); rs = rs ^ (rs << 5);
            urand = rs;
        end
    endfunction

    // ------------------------------------------------------------------ các thao tác kích thích (offset tính bằng ns sau cạnh lên clk, 1.0 .. 19.0)
    task rise_at(input real off);  begin @(posedge clk); #(off); raw_lock = 1'b1; end endtask
    task fall_at(input real off);  begin @(posedge clk); #(off); raw_lock = 1'b0; end endtask
    task edges(input integer n);   begin repeat (n) @(posedge clk); end endtask

    // giữ cao n cạnh clk rồi kéo xuống: pulse thấp hẹp hơn một chu kỳ (kiểu 0), kéo dài qua một cạnh (kiểu 1), hoặc giữ thấp 3 cạnh (kiểu 2)
    task glitch(input integer kind);
        begin
            case (kind)
                0: begin #7;  raw_lock = 1'b0; #3.2; raw_lock = 1'b1; end                       // thấp 3.2 ns, không có cạnh clk nào thấy
                1: begin #7;  raw_lock = 1'b0; #20; raw_lock = 1'b1; end                        // thấp 20 ns: đúng một cạnh clk thấy mức thấp
                default: begin #7; raw_lock = 1'b0; edges(3); #4; raw_lock = 1'b1; end
            endcase
        end
    endtask

    integer i, k, kk, nn, pick;
    reg [31:0] r;
    real o1, o2;
    integer ks [0:7];

    initial begin
        rs = 32'h2545F491 ^ (SEED * 32'h9E3779B1);
        if (START_HIGH != 0) begin
            // raw_lock cao từ thời điểm 0: hai flip-flop đồng bộ hoá và bộ đếm phải bắt đầu từ 0 (đếm từ cạnh clk đầu tiên)
            edges(L + 8);
            #4; raw_lock = 1'b0;
            edges(3);
        end else begin
            edges(6);
        end
        // S1: nằm thấp, không X
        edges(4);

        if (MODE == 2) begin
            // chỉ hằng số cực đại: một lần lên, giữ cao qua LIMIT + 8 cạnh, xuống
            rise_at(6.5);
            edges(L + 8);
            fall_at(3.0);
            edges(4);
        end else begin
            // S2: lên ở các pha khác nhau, giữ cao LIMIT + 8 cạnh (qua ngưỡng 5 cạnh), xuống ở pha khác
            for (i = 0; i < ((MODE == 1) ? 2 : 5); i = i + 1) begin
                o1 = 1.0 + 4.3 * i;
                o2 = 19.0 - 3.7 * i;
                rise_at(o1);
                edges(L + 8);
                fall_at(o2);
                edges(3);
            end

            // S3: glitch sát ngưỡng. k = số cạnh clk đã thấy raw_lock cao trước khi tụt (ngưỡng ở cạnh thứ L + 3)
            ks[0] = 1; ks[1] = 2; ks[2] = 3; ks[3] = L + 1; ks[4] = L + 2; ks[5] = L + 3; ks[6] = L + 4; ks[7] = L + 5;
            for (kk = 0; kk < 8; kk = kk + 1) begin
                if (MODE == 1 && kk != 4 && kk != 5) begin
                    // instance dài: chỉ hai điểm sát ngưỡng (L + 2 chưa đạt, L + 3 vừa đạt)
                end else begin
                    for (pick = 0; pick < ((MODE == 1) ? 1 : 3); pick = pick + 1) begin
                        k = ks[kk];
                        rise_at(2.0 + 5.0 * pick);
                        edges(k);                       // k cạnh clk thấy mức cao (cạnh cuối vừa xong)
                        glitch((MODE == 1) ? (kk == 4 ? 0 : 1) : pick);
                        edges(L + 8);                   // phải đếm lại từ đầu: chỉ đạt sau L + 3 cạnh kể từ lần lên cuối
                        fall_at(9.0);
                        edges(2);
                    end
                end
            end

            // S4: pulse cao hẹp (không bao giờ đủ hai cạnh) rồi xuống
            for (i = 0; i < 4; i = i + 1) begin
                rise_at(3.0 + 4.0 * i);
                #(6.0);
                raw_lock = 1'b0;
                edges(2);
            end
            rise_at(2.0); edges(1); #5; raw_lock = 1'b0; edges(3);

            // S5: dạng sóng ngẫu nhiên (chỉ có ý nghĩa với LIMIT nhỏ)
            for (i = 0; i < NRAND; i = i + 1) begin
                @(posedge clk);
                r = urand(0);
                // mỗi chu kỳ: 0..2 lần đổi mức ở các thời điểm ngẫu nhiên (cách cạnh >= 1 ns, cách nhau >= 0.5 ns)
                nn = r[1:0];
                if (nn == 3) nn = 1;
                // xác suất giữ nguyên cao lớn để có chuỗi cao dài
                if (raw_lock && (r[7:4] < 4'd13)) nn = 0;
                if (!raw_lock && (r[7:4] < 4'd3)) nn = 0;
                o1 = 1.0 + (r[15:8] % 80) * 0.1;                    // 1.0 .. 8.9
                o2 = 9.5 + (r[23:16] % 80) * 0.1;                   // 9.5 .. 17.4
                if (nn >= 1) begin
                    #(o1); raw_lock = ~raw_lock;
                end
                if (nn >= 2) begin
                    #(o2 - o1); raw_lock = ~raw_lock;
                end
            end
            // kết thúc: giữ cao cho tới khi đạt rồi xuống
            #3; raw_lock = 1'b1; edges(L + 6); fall_at(5.0); edges(3);
        end

        edges(4);
        done = 1'b1;
    end
endmodule

module tb_lock_qual;
    reg clk = 1'b0;
    always #10 clk = ~clk;                      // 50 MHz, cạnh lên ở 10, 30, 50 ns ...

    localparam NC = 10;
    wire [NC-1:0]  d;
    wire [31:0]    c [0:NC-1];
    wire [31:0]    e [0:NC-1];
    wire [31:0]    r [0:NC-1];
    wire [31:0]    k [0:NC-1];

    lq_case #(.L(17'd0),      .SEED(1), .NRAND(3000)) u0 (.clk(clk), .done(d[0]), .checks(c[0]), .errors(e[0]), .cov_rise(r[0]), .cov_clear(k[0]));
    lq_case #(.L(17'd1),      .SEED(2), .NRAND(3000)) u1 (.clk(clk), .done(d[1]), .checks(c[1]), .errors(e[1]), .cov_rise(r[1]), .cov_clear(k[1]));
    lq_case #(.L(17'd2),      .SEED(3), .NRAND(3000)) u2 (.clk(clk), .done(d[2]), .checks(c[2]), .errors(e[2]), .cov_rise(r[2]), .cov_clear(k[2]));
    lq_case #(.L(17'd3),      .SEED(4), .NRAND(4000)) u3 (.clk(clk), .done(d[3]), .checks(c[3]), .errors(e[3]), .cov_rise(r[3]), .cov_clear(k[3]));
    lq_case #(.L(17'd7),      .SEED(5), .NRAND(4000)) u4 (.clk(clk), .done(d[4]), .checks(c[4]), .errors(e[4]), .cov_rise(r[4]), .cov_clear(k[4]));
    lq_case #(.L(17'd16),     .SEED(6), .NRAND(4000)) u5 (.clk(clk), .done(d[5]), .checks(c[5]), .errors(e[5]), .cov_rise(r[5]), .cov_clear(k[5]));
    lq_case #(.L(17'd99999),  .USE_DEF(1), .MODE(1), .SEED(7)) u6 (.clk(clk), .done(d[6]), .checks(c[6]), .errors(e[6]), .cov_rise(r[6]), .cov_clear(k[6]));
    lq_case #(.L(17'h1FFFF),  .MODE(2), .SEED(8)) u7 (.clk(clk), .done(d[7]), .checks(c[7]), .errors(e[7]), .cov_rise(r[7]), .cov_clear(k[7]));
    lq_case #(.L(17'd3),      .START_HIGH(1), .SEED(9), .NRAND(500)) u8 (.clk(clk), .done(d[8]), .checks(c[8]), .errors(e[8]), .cov_rise(r[8]), .cov_clear(k[8]));
    lq_case #(.L(17'd0),      .START_HIGH(1), .SEED(10), .NRAND(500)) u9 (.clk(clk), .done(d[9]), .checks(c[9]), .errors(e[9]), .cov_rise(r[9]), .cov_clear(k[9]));

    integer i;
    reg [31:0] tc, te, tr, tk;
    integer cov_ok;
    initial begin
        wait (&d);
        #100;
        tc = 0; te = 0; tr = 0; tk = 0; cov_ok = 1;
        for (i = 0; i < NC; i = i + 1) begin
            tc = tc + c[i]; te = te + e[i]; tr = tr + r[i]; tk = tk + k[i];
            // độ phủ tối thiểu: instance ngắn đạt chuẩn >= 5 lần và bị glitch xoá >= 3 lần; hai instance dài (6, 7) ít hơn (bảo vệ chống mất kích thích)
            if (r[i] < ((i == 7) ? 1 : (i == 6) ? 2 : 5) || k[i] < ((i == 7) ? 1 : (i == 6) ? 2 : 3)) begin cov_ok = 0; $display("coverage too low: instance %0d rise=%0d clear=%0d", i, r[i], k[i]); end
        end
        if (te == 0 && cov_ok) $display("TB_LOCK_QUAL: PASS checks=%0d errors=0 (qualifications=%0d glitch-clears=%0d)", tc, tr, tk);
        else                   $display("TB_LOCK_QUAL: FAIL checks=%0d errors=%0d", tc, te);
        $finish;
    end
    // watchdog
    initial begin
        #(32'd60_000_000);                  // 60 ms mô phỏng (bài chạy xong ở khoảng 14 ms)
        $display("TB_LOCK_QUAL: FAIL watchdog");
        $finish;
    end
endmodule
