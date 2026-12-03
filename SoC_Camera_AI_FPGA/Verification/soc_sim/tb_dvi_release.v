`timescale 1ns/1ps
// tb_dvi_release - testbench tự kiểm của eits_dvi_tx_wrapper (13 cổng): cơ chế nhả reset của lõi DVI chỉ ở khoảng blanking,
// và tầng đăng ký RGB/DE/HS/VS đúng một nhịp pixel. Lõi mã hoá EITS_DVI_TX_720P60 của Gowin được thay bằng sim/models/unit_dvi_core.v.
// Hai bản cài đặt cùng tên module, chọn bằng định nghĩa biên dịch (sim/run_vid_unit.sh):
//   mặc định     rtl/vid/eits_dvi_tx_wrapper_nosclk.v  (bản của luồng V2: KHÔNG có ống serial_clk; điều kiện nhả chỉ phía pixel)
//   -DDVI_PRED   rtl_variants/eits_dvi_tx_wrapper_pred.v  (nguyên văn của tiền nhiệm: có ống serial_clk, điều kiện (b) bên dưới)
// Với bản nosclk điều kiện (b) bị bỏ: nhả đúng ở cạnh pixel thứ 4 trở đi có de = 0, kể cả khi serial clock dừng.
//
// Mô hình tham chiếu (đếm cạnh, độc lập với cấu trúc flip-flop của wrapper), theo chú thích ở đầu tệp wrapper:
//   * reset bất đồng bộ: I_rst_n xuống (kể cả hẹp hơn một chu kỳ, kể cả khi không có clock) => core_rst_n = 0 NGAY và bộ đếm của mô hình về 0;
//   * sau khi I_rst_n lên: p = số cạnh lên I_rgb_clk, s = số cạnh lên I_serial_clk kể từ đó. Điều kiện nhả: (a) đã có >= 3 cạnh pixel TRƯỚC cạnh đang xét (p >= 4 tính cả
//     cạnh này), (b) [chỉ bản PRED] 3 cạnh serial đã qua, rồi hai cạnh pixel nữa kể từ cạnh pixel đầu tiên SAU cạnh serial thứ ba (đồng bộ hoá lại sang miền pixel), (c) I_rgb_de = 0 đúng ở cạnh
//     pixel này. Cạnh pixel đầu tiên thoả cả ba điều kiện đặt core_release = 1 (giữ cho tới khi I_rst_n xuống); core_rst_n = I_rst_n & core_release.
//   * tầng đăng ký: khi core_rst_n = 1 (trước cạnh) các đầu vào của lõi (vs, hs, de, r, g, b) bằng đầu vào của wrapper được lấy mẫu ở cạnh pixel đó; khi core_rst_n = 0 là giá trị
//     điền reset: vs = 1, hs = 1, de = 0, r = g = b = 0.
// Bất biến riêng (không qua mô hình): ở thời điểm core_rst_n lên, I_rgb_de = 0 (đã được lấy mẫu ở cạnh vừa rồi); core_rst_n không bao giờ lên khi I_rst_n thấp.
// Kích thích: ba pha serial/pixel (serial = 5 x pixel, pha 0,4 / 1,1 / 2,3 ns), I_rst_n nhả ở mọi thời điểm trong dòng (cả khi de = 1), pulse thấp hẹp / đúng một cạnh /
// nhiều chu kỳ, serial clock dừng (bản PRED không bao giờ nhả, bản nosclk nhả như thường), pixel clock dừng, de giữ cao rất lâu, dữ liệu RGB ngẫu nhiên.
// Chạy: sim/run_vid_unit.sh OUT dvi_release      In "TB_DVI_RELEASE: PASS checks=N errors=0" hoặc FAIL.
module dvi_case #(
    parameter real PH   = 0.4,       // pha của serial clock so với pixel clock (ns)
    parameter integer SEED = 1,
    parameter integer MODE = 0       // 0 chu kỳ serial = pixel / 5, 1 tỉ lệ 3 (thử đồng bộ ở tỉ lệ khác), 2 serial chậm hơn pixel
) (
    output reg         done,
    output reg [31:0]  checks,
    output reg [31:0]  errors,
    output reg [31:0]  rel_count,
    output reg [31:0]  rel_active_wait
);
`ifdef DVI_PRED
    localparam integer SERIAL_TERM = 1;            // wrapper nguyên văn của tiền nhiệm: có ống serial_clk
`else
    localparam integer SERIAL_TERM = 0;            // wrapper nosclk của luồng V2: không có ống serial_clk
`endif
    localparam real P = 13.47;                     // chu kỳ pixel
    localparam real S = (MODE == 0) ? (13.47 / 5.0) : ((MODE == 1) ? (13.47 / 3.0) : 17.3);
    reg pclk = 1'b0, sclk = 1'b0;
    reg pclk_en = 1'b1, sclk_en = 1'b1;
    initial begin forever begin #(P / 2.0); if (pclk_en) pclk = ~pclk; end end
    initial begin #(PH); forever begin #(S / 2.0); if (sclk_en) sclk = ~sclk; end end

    reg        rst_n = 1'b0;
    reg        vs = 1'b0, hs = 1'b0, de = 1'b0;
    reg [7:0]  r8 = 8'd0, g8 = 8'd0, b8 = 8'd0;
    wire       tclk_p, tclk_n;
    wire [2:0] td_p, td_n;
    eits_dvi_tx_wrapper dut (.I_rst_n(rst_n), .I_serial_clk(sclk), .I_rgb_clk(pclk), .I_rgb_vs(vs), .I_rgb_hs(hs), .I_rgb_de(de),
                             .I_rgb_r(r8), .I_rgb_g(g8), .I_rgb_b(b8),
                             .O_tmds_clk_p(tclk_p), .O_tmds_clk_n(tclk_n), .O_tmds_data_p(td_p), .O_tmds_data_n(td_n));

    initial begin done = 1'b0; checks = 0; errors = 0; rel_count = 0; rel_active_wait = 0; end

    // ------------------------------------------------------------------ mô hình
    integer p_n = 0, s_n = 0, a_n = 0;
    real    s3_t = -1.0;
    reg     rel_m = 1'b0;
    reg     rel_pre;
    reg     vs_s, hs_s, de_s;
    reg [7:0] r_s, g_s, b_s;
    reg     reg_vs = 1'b1, reg_hs = 1'b1, reg_de = 1'b0;
    reg [7:0] reg_r = 8'd0, reg_g = 8'd0, reg_b = 8'd0;
    reg     de_blocked = 1'b0;
    always @(negedge rst_n) begin
        p_n = 0; s_n = 0; a_n = 0; s3_t = -1.0; rel_m = 1'b0;
        reg_vs = 1'b1; reg_hs = 1'b1; reg_de = 1'b0; reg_r = 8'd0; reg_g = 8'd0; reg_b = 8'd0;
    end
    always @(posedge sclk) if (rst_n) begin
        s_n = s_n + 1;
        if (s_n == 3) s3_t = $realtime;
    end
    always @(posedge pclk) begin
        rel_pre = rel_m;
        vs_s = vs; hs_s = hs; de_s = de; r_s = r8; g_s = g8; b_s = b8;
        if (rst_n) begin
            p_n = p_n + 1;
            if (s3_t >= 0.0 && a_n == 0 && $realtime > s3_t) a_n = p_n;
            if (!rel_m && p_n >= 4 && (SERIAL_TERM == 0 || (a_n != 0 && p_n >= a_n + 2))) begin
                if (!de_s) begin rel_m = 1'b1; rel_count = rel_count + 1; end
                else de_blocked = 1'b1;
            end
        end
        // tầng đăng ký (reset bởi core_rst_n trước cạnh)
        if (rel_pre && rst_n) begin
            reg_vs = vs_s; reg_hs = hs_s; reg_de = de_s; reg_r = r_s; reg_g = g_s; reg_b = b_s;
        end else begin
            reg_vs = 1'b1; reg_hs = 1'b1; reg_de = 1'b0; reg_r = 8'd0; reg_g = 8'd0; reg_b = 8'd0;
        end
        #0.01;
        chk;
    end
    always @(negedge pclk) begin #0.01; chk; end

    task chk1(input [255:0] name, input [31:0] got, input [31:0] exp);
        begin
            checks = checks + 1;
            if (got !== exp) begin
                errors = errors + 1;
                if (errors < 25) $display("MISMATCH dvi(PH=%0f MODE=%0d) %0s got=%h exp=%h t=%0t", PH, MODE, name, got, exp, $time);
            end
        end
    endtask
    task chk;
        begin
            chk1("core I_rst_n", dut.u_exact_dvi_tx.I_rst_n, rel_m & rst_n);
            chk1("core I_rgb_vs", dut.u_exact_dvi_tx.I_rgb_vs, reg_vs);
            chk1("core I_rgb_hs", dut.u_exact_dvi_tx.I_rgb_hs, reg_hs);
            chk1("core I_rgb_de", dut.u_exact_dvi_tx.I_rgb_de, reg_de);
            chk1("core I_rgb_r",  dut.u_exact_dvi_tx.I_rgb_r,  reg_r);
            chk1("core I_rgb_g",  dut.u_exact_dvi_tx.I_rgb_g,  reg_g);
            chk1("core I_rgb_b",  dut.u_exact_dvi_tx.I_rgb_b,  reg_b);
            chk1("core I_serial_clk", dut.u_exact_dvi_tx.I_serial_clk, sclk);
            chk1("core I_rgb_clk", dut.u_exact_dvi_tx.I_rgb_clk, pclk);
            chk1("O_tmds_clk_p", tclk_p, dut.u_exact_dvi_tx.O_tmds_clk_p);
            chk1("O_tmds_clk_n", tclk_n, dut.u_exact_dvi_tx.O_tmds_clk_n);
            chk1("O_tmds_data_p", td_p, dut.u_exact_dvi_tx.O_tmds_data_p);
            chk1("O_tmds_data_n", td_n, dut.u_exact_dvi_tx.O_tmds_data_n);
        end
    endtask
    // I_rst_n xuống: lõi vào reset ngay (không cần cạnh clock), các đầu vào của lõi về giá trị điền
    always @(negedge rst_n) begin
        #0.01;
        chk1("core I_rst_n falls with I_rst_n", dut.u_exact_dvi_tx.I_rst_n, 1'b0);
        chk1("core vs fill", dut.u_exact_dvi_tx.I_rgb_vs, 1'b1);
        chk1("core hs fill", dut.u_exact_dvi_tx.I_rgb_hs, 1'b1);
        chk1("core de fill", dut.u_exact_dvi_tx.I_rgb_de, 1'b0);
        chk1("core rgb fill", {dut.u_exact_dvi_tx.I_rgb_r, dut.u_exact_dvi_tx.I_rgb_g, dut.u_exact_dvi_tx.I_rgb_b}, 24'd0);
    end
    // bất biến độc lập: core_rst_n chỉ lên ở blanking và không bao giờ khi I_rst_n thấp
    always @(posedge dut.u_exact_dvi_tx.I_rst_n) begin
        checks = checks + 2;
        if (de !== 1'b0) begin errors = errors + 1; $display("MISMATCH dvi: core released while I_rgb_de = %b t=%0t", de, $time); end
        if (rst_n !== 1'b1) begin errors = errors + 1; $display("MISMATCH dvi: core released while I_rst_n low t=%0t", $time); end
    end

    // ------------------------------------------------------------------ kích thích
    reg [31:0] rs;
    function [31:0] urand(input integer dummy);
        begin rs = rs ^ (rs << 13); rs = rs ^ (rs >> 17); rs = rs ^ (rs << 5); urand = rs; end
    endfunction
    // sinh dữ liệu video: dòng 30 chu kỳ, de cao 18 chu kỳ cuối dòng; vs, hs, rgb ngẫu nhiên
    integer pix = 0;
    reg [31:0] vr;
    reg video_run = 1'b1;
    integer de_force = 0;            // 1: de giữ cao, 2: de giữ thấp
    reg     rnd_video = 1'b0;        // 1: vs, hs, de độc lập ngẫu nhiên từng chu kỳ (không thực tế, kiểm đường dữ liệu của tầng đăng ký)
    always @(negedge pclk) if (video_run) begin
        pix = (pix + 1) % 30;
        vr = urand(0);
        if (rnd_video) begin
            de <= (de_force == 1) ? 1'b1 : ((de_force == 2) ? 1'b0 : vr[1]);
            hs <= vr[2];
            vs <= vr[3];
        end else begin
            de  <= (de_force == 1) ? 1'b1 : ((de_force == 2) ? 1'b0 : (pix >= 12));
            hs  <= (pix >= 4 && pix < 8);
            vs  <= (vr[7:4] == 4'd0) ? ~vs : vs;
        end
        r8  <= vr[15:8]; g8 <= vr[23:16]; b8 <= vr[31:24];
    end

    task pe(input integer n); begin repeat (n) @(posedge pclk); end endtask
    task at_phase(input real off); begin @(posedge pclk); #(off); end endtask       // sau cạnh pixel kế tiếp off ns (off không trùng cạnh serial)

    integer i, j, k, wt, trial;
    integer t_rise_p;
    reg [31:0] r;
    initial begin
        rs = 32'h0D1CE5ED ^ (SEED * 32'h9E3779B1);
        rst_n = 1'b0;
        pe(5);

        // ---- 1: nhả reset ở nhiều pha trong dòng (kể cả khi de = 1) và quan sát: mô hình so ở mọi chu kỳ
        for (trial = 0; trial < 90; trial = trial + 1) begin
            // reset ở mức thấp một lúc rồi nhả ở một thời điểm bất kỳ của dòng
            rst_n = 1'b0;
            pe(2 + (trial % 3));
            r = urand(0);
            #(0.213 + (r[7:0] % 120) * 0.1);         // lệch trong 12 ns (số lẻ ps: không bao giờ trùng cạnh serial), xen cả hai bên cạnh serial
            rst_n = 1'b1;
            pe(10 + (trial % 7));
            wt = 0;
            while (rel_m !== 1'b1 && wt < 100) begin pe(1); wt = wt + 1; end
            if (rel_m !== 1'b1) begin errors = errors + 1; $display("MISMATCH dvi: not released in 100 pixel cycles (de blocked? trial %0d)", trial); end
            pe(8);
        end

        // ---- 2: de giữ cao rất lâu: không nhả cho tới khi de xuống; rồi xuống đúng một chu kỳ rồi lên lại
        for (trial = 0; trial < 6; trial = trial + 1) begin
            rst_n = 1'b0; pe(3);
            de_force = 1; pe(2);                     // de cao
            rst_n = 1'b1;
            pe(60);
            chk1("held high de: not released", dut.u_exact_dvi_tx.I_rst_n, 1'b0);
            if (trial % 2 == 0) begin
                de_force = 2; pe(2);                  // de thấp: nhả ngay ở cạnh đầu tiên
                de_force = 1; pe(2);
            end else begin
                de_force = 0; pe(40);
            end
            de_force = 0;
            pe(20);
        end

        // ---- 3: pulse thấp của I_rst_n sau khi đã nhả: hẹp hơn một chu kỳ (không cạnh nào thấy), đúng một cạnh, nhiều chu kỳ: mọi lần phải về reset hẳn và nhả lại đủ thời gian
        for (trial = 0; trial < 30; trial = trial + 1) begin
            if (rel_m !== 1'b1) begin pe(20); end
            at_phase(1.0 + (trial % 5) * 2.1);
            case (trial % 3)
                0: begin rst_n = 1'b0; #0.7; rst_n = 1'b1; end                  // hẹp (không cạnh pixel nào, có thể không cạnh serial nào thấy)
                1: begin rst_n = 1'b0; #(P + 1.0); rst_n = 1'b1; end            // đúng một cạnh pixel thấy mức thấp
                default: begin rst_n = 1'b0; pe(4); #3; rst_n = 1'b1; end
            endcase
            pe(25);
        end

        // ---- 4: serial clock dừng: reset, dừng serial, nhả: bản PRED không bao giờ nhả, bản nosclk nhả như thường; rồi cho serial chạy lại
        for (trial = 0; trial < 4; trial = trial + 1) begin
            rst_n = 1'b0; pe(3);
            sclk_en = 1'b0;
            #5;
            rst_n = 1'b1;
            pe(80);
            chk1("serial clock stopped", dut.u_exact_dvi_tx.I_rst_n, (SERIAL_TERM == 0) ? 32'd1 : 32'd0);
            sclk_en = 1'b1;
            pe(30);
            chk1("serial clock back: released", dut.u_exact_dvi_tx.I_rst_n, 1'b1);
        end
        // pixel clock dừng: reset không cần clock; nhả khi clock chưa chạy: không nhả
        for (trial = 0; trial < 4; trial = trial + 1) begin
            @(negedge pclk);
            pclk_en = 1'b0;
            #4;
            rst_n = 1'b0;                             // assert khi pixel clock dừng
            #3;
            chk1("async fall with no pixel clock", dut.u_exact_dvi_tx.I_rst_n, 1'b0);
            rst_n = 1'b1;
            #200;
            chk1("pixel clock stopped: not released", dut.u_exact_dvi_tx.I_rst_n, 1'b0);
            pclk_en = 1'b1;
            pe(40);
            chk1("pixel clock back: released", dut.u_exact_dvi_tx.I_rst_n, 1'b1);
        end

        // ---- 5: reset ngẫu nhiên (xuống / lên ở thời điểm ngẫu nhiên), de ngẫu nhiên; nửa sau với vs, hs, de độc lập ngẫu nhiên
        for (k = 0; k < 4000; k = k + 1) begin
            if (k == 2000) rnd_video = 1'b1;
            @(posedge pclk);
            r = urand(0);
            if (r[7:4] < 4'd2) begin
                #(0.317 + (r[15:8] % 120) * 0.1);
                rst_n = ~rst_n;
            end
            if (r[19:16] == 4'd0) de_force = (de_force == 0) ? 2 : 0;
        end
        de_force = 0;
        rnd_video = 1'b0;
        #2.113;                                   // không đổi I_rst_n đúng tại cạnh pixel (cuộc đua của mô phỏng)
        rst_n = 1'b1;
        pe(40);

        done = 1'b1;
    end
endmodule

module tb_dvi_release;
    localparam NC = 5;
    wire [NC-1:0] d;
    wire [31:0] c [0:NC-1];
    wire [31:0] e [0:NC-1];
    wire [31:0] rc [0:NC-1];
    wire [31:0] rw [0:NC-1];
    dvi_case #(.PH(0.4), .SEED(1), .MODE(0)) u0 (.done(d[0]), .checks(c[0]), .errors(e[0]), .rel_count(rc[0]), .rel_active_wait(rw[0]));
    dvi_case #(.PH(1.1), .SEED(2), .MODE(0)) u1 (.done(d[1]), .checks(c[1]), .errors(e[1]), .rel_count(rc[1]), .rel_active_wait(rw[1]));
    dvi_case #(.PH(2.3), .SEED(3), .MODE(0)) u2 (.done(d[2]), .checks(c[2]), .errors(e[2]), .rel_count(rc[2]), .rel_active_wait(rw[2]));
    dvi_case #(.PH(0.9), .SEED(4), .MODE(1)) u3 (.done(d[3]), .checks(c[3]), .errors(e[3]), .rel_count(rc[3]), .rel_active_wait(rw[3]));
    dvi_case #(.PH(3.7), .SEED(5), .MODE(2)) u4 (.done(d[4]), .checks(c[4]), .errors(e[4]), .rel_count(rc[4]), .rel_active_wait(rw[4]));

    integer i, cov_ok;
    reg [31:0] tc, te, tr;
    initial begin
        wait (&d);
        #100;
        tc = 0; te = 0; tr = 0; cov_ok = 1;
        for (i = 0; i < NC; i = i + 1) begin
            tc = tc + c[i]; te = te + e[i]; tr = tr + rc[i];
            if (rc[i] < 100) begin cov_ok = 0; $display("coverage too low: dvi case %0d releases=%0d", i, rc[i]); end
        end
        if (te == 0 && cov_ok) $display("TB_DVI_RELEASE: PASS checks=%0d errors=0 (releases=%0d)", tc, tr);
        else                   $display("TB_DVI_RELEASE: FAIL checks=%0d errors=%0d", tc, te);
        $finish;
    end
    initial begin
        #(32'd5_000_000);                   // 5 ms mô phỏng (bài chạy xong ở khoảng 0,12 ms)
        $display("TB_DVI_RELEASE: FAIL watchdog");
        $finish;
    end
endmodule
