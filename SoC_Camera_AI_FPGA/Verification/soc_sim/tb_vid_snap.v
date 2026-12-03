`timescale 1ns/1ps
// tb_vid_snap - testbench tự kiểm của các khối bắt chéo miền clock của ảnh V2: eits_vid_snap (bản chụp nhiều bit, bắt tay toggle + 2-FF),
// eits_vid_sync1 (đồng bộ hoá mức một bit, 2-FF) và eits_vid_tog_x (biến cải -> xung một nhịp, nằm trong eits_vid_csr.v).
//
// eits_vid_snap, mô hình tham chiếu = LỊCH SỬ nguồn: mỗi lần src_data đổi, testbench ghi (giá trị, thời điểm) vào mảng lịch sử. Bất biến kiểm ở mỗi cạnh dst_clk:
//   (1) mỗi lần dst_valid = 1, dst_data PHẢI là một giá trị mà nguồn thật sự đã giữ, và chỉ số lịch sử của nó phải LỚN HƠN chỉ số của lần giao trước
//       (đúng thứ tự, mỗi mục nhiều nhất một lần, không bao giờ là hỗn hợp của hai giá trị);
//   (2) dst_data chỉ đổi cùng chu kỳ với dst_valid; dst_valid không bao giờ cao ở hai chu kỳ dst_clk liên tiếp; không X;
//   (3) nguồn đứng yên thì không có xung dst_valid nào; sau khi nguồn đứng yên đủ lâu, dst_data = giá trị cuối cùng của nguồn (không mất giá trị cuối);
//   (4) thay đổi đơn lẻ khi nguồn rảnh: đúng MỘT xung dst_valid và độ trễ nằm trong khoảng (4*Ts + 2*Td, 4*Ts + 3*Td] như header (Ts, Td là chu kỳ
//       src_clk, dst_clk; thời gian tính từ cạnh src_clk mà giá trị mới xuất hiện đến cạnh dst_clk cập nhật dst_data);
//   (5) giao thức (nhìn vào bên trong): hold_src chỉ đổi khi nguồn rảnh; hai lần đảo yêu cầu cách nhau hơn 2*Td + 3*Ts; hold_src ổn định ít nhất một chu kỳ
//       src_clk trước khi yêu cầu đảo.
// Kích thích: thay đổi đơn lẻ (lật từng bit của từng độ rộng, giá trị ngẫu nhiên), chạy nhanh (đổi MỌI chu kỳ), chạy ngẫu nhiên với khe 0..30 chu kỳ, A-B-A
// với khe 1..12 chu kỳ. Các cặp clock: (Ts, Td, pha) = 14 cặp kể cả cùng tần số lệch pha, lệch tần rất nhỏ (quét hết pha), 10:3 và 3:10 (chu kỳ 10 ns / 3 ns), 74,25 MHz/50 MHz
// (TS = 13,468 ns), 84 MHz/50 MHz; độ rộng W = 2, 6, 10, 32 (mặc định), 72, 80, 96, 128 (các độ rộng thật của eits_vid_csr) và 16, 17 (biên của bộ so sánh theo khối 16 bit của eits_vid_snap).
// eits_vid_sync1: mô hình "q = d lấy mẫu hai cạnh trước", INIT_VAL = 0 / 1 / mặc định. eits_vid_tog_x: mỗi lần đảo cho đúng một xung một chu kỳ
// ở nhịp thứ hai sau đó, ở hai tần số clk khác nhau, khe giữa hai lần đảo >= 3 chu kỳ như header.
// Chạy: sim/run_vid_unit.sh OUT vid_snap      In "TB_VID_SNAP: PASS checks=N errors=0" hoặc FAIL.
module snap_case #(
    parameter integer W    = 32,
    parameter real    TS   = 10.0,        // chu kỳ src_clk (ns)
    parameter real    TD   = 13.333,      // chu kỳ dst_clk (ns)
    parameter real    SPH  = 0.0,         // pha src (ns)
    parameter real    DPH  = 3.1,         // pha dst (ns)
    parameter integer SEED = 1,
    parameter integer NFAST = 3000,
    parameter integer NRND  = 3000
) (
    output reg         done,
    output reg [31:0]  checks,
    output reg [31:0]  errors,
    output reg [31:0]  ndeliv,
    output reg [31:0]  niso
);
    reg src_clk = 1'b0, dst_clk = 1'b0;
    initial begin #(SPH); forever #(TS / 2.0) src_clk = ~src_clk; end
    initial begin #(DPH); forever #(TD / 2.0) dst_clk = ~dst_clk; end

    reg  [W-1:0] sd = {W{1'b0}};
    wire [W-1:0] dst_data;
    wire         dst_valid;
    eits_vid_snap #(.WIDTH(W)) dut (.src_clk(src_clk), .src_data(sd), .dst_clk(dst_clk), .dst_data(dst_data), .dst_valid(dst_valid));

    // ------------------------------------------------------------------ lịch sử
    localparam integer HMAX = 40000;
    reg [W-1:0] hv [0:HMAX-1];
    integer     hn = 1;
    integer     last_idx = 0;
    real        te_cur = 0.0;
    initial begin hv[0] = {W{1'b0}}; end
    task hist_add(input [W-1:0] v);
        begin
            if (hn < HMAX) begin hv[hn] = v; hn = hn + 1; end
        end
    endtask

    initial begin done = 1'b0; checks = 0; errors = 0; ndeliv = 0; niso = 0; end

    task err(input [255:0] what);
        begin
            errors = errors + 1;
            if (errors < 20) $display("MISMATCH snap W=%0d TS=%0f TD=%0f: %0s t=%0t", W, TS, TD, what, $time);
        end
    endtask

    // ------------------------------------------------------------------ giám sát phía đích
    real        t_dst_edge = 0.0;
    real        t_valid_last = -1.0;
    integer     pulse_cnt = 0;
    reg         prev_valid = 1'b0;
    reg [W-1:0] prev_data = {W{1'b0}};
    integer     jj;
    reg         found;
    always @(posedge dst_clk) begin
        t_dst_edge = $realtime;
        #0.05;
        checks = checks + 1;
        if ((^dst_data === 1'bx) || (dst_valid !== 1'b0 && dst_valid !== 1'b1)) err("X on outputs");
        if (dst_valid === 1'b1) begin
            pulse_cnt = pulse_cnt + 1;
            ndeliv = ndeliv + 1;
            t_valid_last = t_dst_edge;
            if (prev_valid) err("dst_valid high for two consecutive dst_clk cycles");
            found = 1'b0;
            for (jj = last_idx + 1; jj < hn && !found; jj = jj + 1)
                if (hv[jj] === dst_data) begin found = 1'b1; last_idx = jj; end
            if (!found) err("delivered value is not a later value of the source history (wrong value, repeated entry or out of order)");
        end else begin
            if (dst_data !== prev_data) err("dst_data changed without dst_valid");
        end
        prev_valid = (dst_valid === 1'b1);
        prev_data  = dst_data;
    end

    // ------------------------------------------------------------------ giao thức (hold_src, req_tog_src, idle_src)
    reg  idle_mid = 1'b1;
    real t_hold = -1000.0, t_tog = -1000.0;
    always @(negedge src_clk) idle_mid <= dut.idle_src;
    always @(dut.hold_src) begin
        if ($realtime > 1.0) begin
            checks = checks + 1;
            if (idle_mid !== 1'b1) err("hold_src changed while a request was outstanding");
            t_hold = $realtime;
        end
    end
    always @(dut.req_tog_src) begin
        if ($realtime > 1.0) begin
            checks = checks + 2;
            if (!(($realtime - t_tog) > (2.0 * TD + 3.0 * TS))) err("request toggles closer than 2*Td + 3*Ts");
            if (($realtime - t_hold) < (TS - 0.002)) err("hold_src not stable for a full src_clk period before the request toggle");
            t_tog = $realtime;
        end
    end

    // ------------------------------------------------------------------ PRNG
    reg [31:0] rs;
    function [31:0] urand(input integer dummy);
        begin
            rs = rs ^ (rs << 13); rs = rs ^ (rs >> 17); rs = rs ^ (rs << 5);
            urand = rs;
        end
    endfunction
    function [W-1:0] rvalue(input integer dummy);
        reg [W-1:0] v;
        integer q;
        begin
            v = {W{1'b0}};
            for (q = 0; q < W; q = q + 32) v = v ^ ({{(W+32){1'b0}}, urand(0)} << q);
            rvalue = v;
        end
    endfunction

    // ------------------------------------------------------------------ kích thích
    localparam real SETTLE = 14.0 * TS + 10.0 * TD + 30.0;
    task put(input [W-1:0] v);               // đổi ở cạnh src_clk kế tiếp (nonblocking: DUT thấy giá trị cũ ở cạnh đó)
        begin
            @(posedge src_clk);
            sd <= v;
            hist_add(v);
            te_cur = $realtime;
        end
    endtask
    task settle_check(input [255:0] what);   // chờ nguồn đứng yên rồi kiểm giá trị cuối
        begin
            #(SETTLE);
            checks = checks + 1;
            if (dst_data !== sd) begin
                errors = errors + 1;
                if (errors < 20) $display("MISMATCH snap W=%0d: final value not delivered (%0s) dst=%h src=%h t=%0t", W, what, dst_data, sd, $time);
            end
        end
    endtask

    // thay đổi đơn lẻ khi nguồn rảnh: đúng một xung, độ trễ trong (4Ts + 2Td, 4Ts + 3Td]
    task iso_change(input [W-1:0] v);
        integer p0;
        real    lat;
        begin
            #(SETTLE);
            p0 = pulse_cnt;
            t_valid_last = -1.0;
            put(v);
            #(SETTLE);
            checks = checks + 4;
            if (pulse_cnt - p0 != 1) err("isolated change did not produce exactly one dst_valid pulse");
            if (dst_data !== v)      err("isolated change not delivered");
            lat = t_valid_last - te_cur;
            if (!(lat > (4.0 * TS + 2.0 * TD - 0.002) && lat <= (4.0 * TS + 3.0 * TD + 0.002))) begin
                err("isolated change latency outside (4Ts+2Td, 4Ts+3Td]");
                if (errors < 20) $display("   latency=%f window=(%f, %f]", lat, 4.0 * TS + 2.0 * TD, 4.0 * TS + 3.0 * TD);
            end
            niso = niso + 1;
        end
    endtask

    integer i, g, k, n;
    reg [W-1:0] v, cur;
    reg [31:0] r;
    initial begin
        rs = 32'h1BADB002 ^ (SEED * 32'h9E3779B1);
        #(5.0 * (TS + TD));

        // ---- P0: nguồn đứng yên một lúc: không có xung nào
        begin : p0
            integer c0;
            c0 = pulse_cnt;
            #(SETTLE);
            checks = checks + 1;
            if (pulse_cnt != c0) err("pulse with a constant source at power-up");
        end

        // ---- P1: thay đổi đơn lẻ: lật từng bit (0 -> bit i -> 0), rồi giá trị ngẫu nhiên
        cur = {W{1'b0}};
        for (i = 0; i < W; i = i + 1) begin
            v = {W{1'b0}}; v[i] = 1'b1;
            iso_change(v);
            iso_change({W{1'b0}});
        end
        v = {W{1'b1}};
        iso_change(v);
        iso_change({W{1'b0}});
        for (i = 0; i < 40; i = i + 1) begin
            v = rvalue(0);
            if (v !== sd) iso_change(v);
        end
        // lật một bit của giá trị ngẫu nhiên (chạm chunk khác nhau mà các bit khác không đổi)
        for (i = 0; i < W; i = i + 1) begin
            v = sd; v[i] = ~v[i];
            iso_change(v);
        end

        // ---- P2: chạy nhanh: đổi mọi chu kỳ src_clk
        for (i = 0; i < NFAST; i = i + 1) put(rvalue(0));
        settle_check("fast run");
        // chạy nhanh với thay đổi chỉ ở một bit
        for (i = 0; i < NFAST / 3; i = i + 1) begin
            v = sd; v[i % W] = ~v[i % W];
            put(v);
        end
        settle_check("fast single-bit run");

        // ---- P3: khe ngẫu nhiên 0..30 chu kỳ
        for (i = 0; i < NRND; i = i + 1) begin
            r = urand(0);
            g = r[4:0] % 31;
            if (r[9:5] < 5'd8) g = 0;
            repeat (g) @(posedge src_clk);
            if (r[12:10] == 3'd0) begin v = sd; v[r[20:13] % W] = ~v[r[20:13] % W]; put(v); end
            else put(rvalue(0));
        end
        settle_check("random gaps");

        // ---- P4: A-B-A với khe cố định (giá trị quay lại giá trị cũ rất nhanh)
        for (k = 1; k <= 12; k = k + 1) begin
            v = rvalue(0);
            cur = sd;
            for (i = 0; i < 120; i = i + 1) begin
                put((i % 2 == 0) ? v : cur);
                repeat (k - 1) @(posedge src_clk);
            end
            settle_check("A-B-A");
        end

        // ---- P5: nhiều chuỗi đổi rồi đứng yên ở nhiều độ dài khác nhau (kiểm giá trị cuối không mất)
        for (k = 0; k < 60; k = k + 1) begin
            n = 1 + (k % 9);
            for (i = 0; i < n; i = i + 1) begin
                put(rvalue(0));
                repeat (k % 4) @(posedge src_clk);
            end
            settle_check("burst then idle");
        end

        done = 1'b1;
    end
endmodule

// eits_vid_sync1: q = d lấy mẫu hai cạnh clk trước
module sync1_case #(
    parameter integer USE_DEF  = 0,
    parameter         INIT_VAL = 1'b0,
    parameter real    TC       = 10.0,
    parameter integer SEED     = 1
) (
    output reg         done,
    output reg [31:0]  checks,
    output reg [31:0]  errors
);
    reg clk = 1'b0;
    initial begin #3.3; forever #(TC / 2.0) clk = ~clk; end
    reg  d = 1'b0;
    wire q;
    generate
        if (USE_DEF != 0) begin : g_def
            eits_vid_sync1 dut (.clk(clk), .d(d), .q(q));
        end else begin : g_par
            eits_vid_sync1 #(.INIT_VAL(INIT_VAL)) dut (.clk(clk), .d(d), .q(q));
        end
    endgenerate
    localparam IV = (USE_DEF != 0) ? 1'b0 : INIT_VAL;
    reg m1 = IV, m2 = IV;
    initial begin done = 1'b0; checks = 0; errors = 0; end
    // giá trị cấp nguồn: q = INIT_VAL trước cạnh đầu tiên
    initial begin
        #1;
        checks = checks + 1;
        if (q !== IV) begin errors = errors + 1; $display("MISMATCH sync1 power-up q=%b exp=%b", q, IV); end
    end
    always @(posedge clk) begin
        m2 = m1; m1 = d;
        #0.05;
        checks = checks + 1;
        if (q !== m2) begin errors = errors + 1; if (errors < 20) $display("MISMATCH sync1 INIT=%b q=%b exp=%b t=%0t", IV, q, m2, $time); end
    end
    always @(negedge clk) begin
        #0.2;
        checks = checks + 1;
        if (q !== m2) begin errors = errors + 1; if (errors < 20) $display("MISMATCH sync1 (mid) INIT=%b q=%b exp=%b t=%0t", IV, q, m2, $time); end
    end
    reg [31:0] rs;
    function [31:0] urand(input integer dummy);
        begin rs = rs ^ (rs << 13); rs = rs ^ (rs >> 17); rs = rs ^ (rs << 5); urand = rs; end
    endfunction
    integer i;
    reg [31:0] r;
    initial begin
        rs = 32'h3EDC0DE5 ^ (SEED * 32'h9E3779B1);
        #(10.0 * TC);
        // d đổi ở thời điểm ngẫu nhiên giữa các cạnh clk (cách cạnh >= 0.3 ns): trên 3000 chu kỳ
        for (i = 0; i < 3000; i = i + 1) begin
            @(posedge clk);
            r = urand(0);
            if (r[3:0] < 4'd6) begin
                #(0.4 + (r[11:4] % 90) * (TC - 0.8) / 90.0);       // 0.4 .. TC - 0.4 ns sau cạnh (không trùng cạnh kế tiếp)
                d = ~d;
            end
        end
        // chuỗi dài giữ nguyên để q ổn định
        #(5.0 * TC);
        d = 1'b1;
        #(6.0 * TC);
        d = 1'b0;
        #(6.0 * TC);
        done = 1'b1;
    end
endmodule

// eits_vid_tog_x: mỗi lần đảo của tog cho đúng một xung một chu kỳ dst_clk ở sau cạnh thứ hai kể từ lúc đảo
module togx_case #(
    parameter real    TC   = 10.0,
    parameter integer SEED = 1
) (
    output reg         done,
    output reg [31:0]  checks,
    output reg [31:0]  errors
);
    reg clk = 1'b0;
    initial begin #2.1; forever #(TC / 2.0) clk = ~clk; end
    reg  tog = 1'b0;
    wire pulse;
    eits_vid_tog_x dut (.dst_clk(clk), .tog(tog), .pulse(pulse));
    initial begin done = 1'b0; checks = 0; errors = 0; end

    // mô hình: nếu tog đổi ở thời điểm t thì xung cao trong khoảng (cạnh thứ 2 sau t, cạnh thứ 3 sau t]; ngoài ra thấp
    integer edge_cnt = 0;
    integer ntog = 0, npulse = 0;
    integer exp_arrive [0:1023];            // số thứ tự cạnh mà xung phải xuất hiện sau đó
    integer rd = 0, wr = 0;
    reg     pulse_exp = 1'b0;
    always @(tog) begin
        // cạnh dst_clk kế tiếp có số thứ tự edge_cnt + 1 (d1); d2 = edge_cnt + 2: xung hiện sau d2, tức là ở chu kỳ sau cạnh số edge_cnt + 2
        exp_arrive[wr % 1024] = edge_cnt + 2;
        wr = wr + 1;
        ntog = ntog + 1;
    end
    always @(posedge clk) begin
        edge_cnt = edge_cnt + 1;
        pulse_exp = 1'b0;
        if (rd < wr && exp_arrive[rd % 1024] == edge_cnt) begin
            pulse_exp = 1'b1;
            rd = rd + 1;
        end
        #0.05;
        checks = checks + 1;
        if (pulse !== pulse_exp) begin
            errors = errors + 1;
            if (errors < 20) $display("MISMATCH tog_x pulse=%b exp=%b t=%0t", pulse, pulse_exp, $time);
        end
        if (pulse === 1'b1) npulse = npulse + 1;
    end
    reg [31:0] rs;
    function [31:0] urand(input integer dummy);
        begin rs = rs ^ (rs << 13); rs = rs ^ (rs >> 17); rs = rs ^ (rs << 5); urand = rs; end
    endfunction
    integer i;
    reg [31:0] r;
    initial begin
        rs = 32'h70661EAF ^ (SEED * 32'h9E3779B1);
        #(12.0 * TC);
        // khe giữa hai lần đảo >= 3 chu kỳ clk (header), thời điểm đảo ngẫu nhiên trong chu kỳ
        for (i = 0; i < 2500; i = i + 1) begin
            r = urand(0);
            repeat (3 + (r[3:0] % 8)) @(posedge clk);
            #(0.5 + (r[11:4] % 85) * (TC - 1.0) / 85.0);
            tog = ~tog;
        end
        #(10.0 * TC);
        checks = checks + 1;
        if (ntog != npulse) begin errors = errors + 1; $display("MISMATCH tog_x: %0d toggles, %0d pulses", ntog, npulse); end
        done = 1'b1;
    end
endmodule

// eits_vid_snap khi một trong hai clock DỪNG giữa lúc bắt tay: giá trị cuối vẫn tới nơi sau khi clock chạy lại, không có giá trị lạ (header: "if one clock stops, the handshake simply pauses and resumes")
module stop_case #(
    parameter real TS = 10.0,
    parameter real TD = 13.0
) (
    output reg         done,
    output reg [31:0]  checks,
    output reg [31:0]  errors
);
    reg sclk = 1'b0, dclk = 1'b0, s_en = 1'b1, d_en = 1'b1;
    initial begin forever begin #(TS / 2.0); if (s_en) sclk = ~sclk; end end
    initial begin #1.3; forever begin #(TD / 2.0); if (d_en) dclk = ~dclk; end end
    reg  [31:0] sd = 32'd0;
    wire [31:0] dd;
    wire        dv;
    eits_vid_snap #(.WIDTH(32)) dut (.src_clk(sclk), .src_data(sd), .dst_clk(dclk), .dst_data(dd), .dst_valid(dv));
    initial begin done = 1'b0; checks = 0; errors = 0; end
    // mọi giá trị giao đều phải thuộc tập {0x1000+i, 0x2000+i, 0x3000+i} đã được nguồn giữ
    always @(posedge dclk) if (dv === 1'b1) begin
        checks = checks + 1;
        if (!(dd[31:12] == 20'h00001 || dd[31:12] == 20'h00002 || dd[31:12] == 20'h00003 || dd == 32'd0)) begin
            errors = errors + 1; $display("MISMATCH stop_case: invented value %h", dd);
        end
    end
    integer i;
    initial begin
        #200;
        for (i = 0; i < 60; i = i + 1) begin
            @(posedge sclk); sd <= 32'h1000 + i;
            #(i * 2.1);
            d_en = 1'b0;                                      // dst_clk dừng ở một điểm bất kỳ của bắt tay
            #200;
            @(posedge sclk); sd <= 32'h2000 + i;
            #100;
            d_en = 1'b1;
            #(30.0 * (TS + TD));
            checks = checks + 1;
            if (dd !== 32'h2000 + i) begin errors = errors + 1; $display("MISMATCH stop_case: value lost after dst_clk restart i=%0d dd=%h", i, dd); end
            @(posedge sclk); sd <= 32'h3000 + i;
            #(i * 1.7);
            s_en = 1'b0;                                      // src_clk dừng ở một điểm bất kỳ
            #200;
            s_en = 1'b1;
            #(30.0 * (TS + TD));
            checks = checks + 1;
            if (dd !== 32'h3000 + i) begin errors = errors + 1; $display("MISMATCH stop_case: value lost after src_clk restart i=%0d dd=%h", i, dd); end
        end
        done = 1'b1;
    end
endmodule

module tb_vid_snap;
    localparam NS = 14;
    wire [NS-1:0] d;
    wire [31:0] c [0:NS-1];
    wire [31:0] e [0:NS-1];
    wire [31:0] v [0:NS-1];
    wire [31:0] q [0:NS-1];

    //                 W   TS      TD      SPH   DPH   SEED
    snap_case #(.W(32),  .TS(10.0),  .TD(13.333), .SPH(0.0),  .DPH(3.1),  .SEED(1))  s0  (.done(d[0]),  .checks(c[0]),  .errors(e[0]),  .ndeliv(v[0]),  .niso(q[0]));
    snap_case #(.W(72),  .TS(13.468), .TD(20.0),   .SPH(1.3),  .DPH(0.0),  .SEED(2))  s1  (.done(d[1]),  .checks(c[1]),  .errors(e[1]),  .ndeliv(v[1]),  .niso(q[1]));
    snap_case #(.W(128), .TS(20.0),  .TD(10.0),   .SPH(0.0),  .DPH(2.7),  .SEED(3))  s2  (.done(d[2]),  .checks(c[2]),  .errors(e[2]),  .ndeliv(v[2]),  .niso(q[2]));
    snap_case #(.W(2),   .TS(10.0),  .TD(10.0),   .SPH(0.0),  .DPH(3.7),  .SEED(4))  s3  (.done(d[3]),  .checks(c[3]),  .errors(e[3]),  .ndeliv(v[3]),  .niso(q[3]));
    snap_case #(.W(6),   .TS(10.0),  .TD(10.013), .SPH(0.0),  .DPH(0.7),  .SEED(5))  s4  (.done(d[4]),  .checks(c[4]),  .errors(e[4]),  .ndeliv(v[4]),  .niso(q[4]));
    snap_case #(.W(10),  .TS(7.0),   .TD(20.0),   .SPH(0.3),  .DPH(0.0),  .SEED(6))  s5  (.done(d[5]),  .checks(c[5]),  .errors(e[5]),  .ndeliv(v[5]),  .niso(q[5]));
    snap_case #(.W(16),  .TS(20.0),  .TD(7.0),    .SPH(0.0),  .DPH(0.9),  .SEED(7))  s6  (.done(d[6]),  .checks(c[6]),  .errors(e[6]),  .ndeliv(v[6]),  .niso(q[6]));
    snap_case #(.W(17),  .TS(11.9),  .TD(20.0),   .SPH(0.0),  .DPH(5.3),  .SEED(8))  s7  (.done(d[7]),  .checks(c[7]),  .errors(e[7]),  .ndeliv(v[7]),  .niso(q[7]));
    snap_case #(.W(80),  .TS(10.0),  .TD(3.0),    .SPH(0.0),  .DPH(0.4),  .SEED(9))  s8  (.done(d[8]),  .checks(c[8]),  .errors(e[8]),  .ndeliv(v[8]),  .niso(q[8]));
    snap_case #(.W(96),  .TS(3.0),   .TD(10.0),   .SPH(0.2),  .DPH(0.0),  .SEED(10)) s9  (.done(d[9]),  .checks(c[9]),  .errors(e[9]),  .ndeliv(v[9]),  .niso(q[9]));
    snap_case #(.W(32),  .TS(13.468), .TD(13.468), .SPH(0.0),  .DPH(6.1),  .SEED(11)) s10 (.done(d[10]), .checks(c[10]), .errors(e[10]), .ndeliv(v[10]), .niso(q[10]));
    snap_case #(.W(72),  .TS(10.0),  .TD(10.007), .SPH(0.0),  .DPH(9.9),  .SEED(12)) s11 (.done(d[11]), .checks(c[11]), .errors(e[11]), .ndeliv(v[11]), .niso(q[11]));
    snap_case #(.W(32),  .TS(20.0),  .TD(20.0),   .SPH(0.0),  .DPH(7.3),  .SEED(13)) s12 (.done(d[12]), .checks(c[12]), .errors(e[12]), .ndeliv(v[12]), .niso(q[12]));
    snap_case #(.W(128), .TS(10.0),  .TD(13.333), .SPH(0.0),  .DPH(4.4),  .SEED(14)) s13 (.done(d[13]), .checks(c[13]), .errors(e[13]), .ndeliv(v[13]), .niso(q[13]));

    // eits_vid_snap không ghi đè WIDTH: mặc định phải là 32 bit (độ rộng cổng) và hoạt động
    reg dclk = 1'b0, sclk = 1'b0;
    always #5.0 sclk = ~sclk;
    always #6.5 dclk = ~dclk;
    reg  [31:0] dsd = 32'd0;
    wire [31:0] ddd;
    wire        dvl;
    eits_vid_snap u_def (.src_clk(sclk), .src_data(dsd), .dst_clk(dclk), .dst_data(ddd), .dst_valid(dvl));
    integer def_err = 0, def_chk = 0;

    // eits_vid_sync1 và eits_vid_tog_x
    wire [7:0] sd_d;
    wire [31:0] sc [0:7], se [0:7];
    sync1_case #(.INIT_VAL(1'b0), .TC(10.0), .SEED(1))             y0 (.done(sd_d[0]), .checks(sc[0]), .errors(se[0]));
    sync1_case #(.INIT_VAL(1'b1), .TC(10.0), .SEED(2))             y1 (.done(sd_d[1]), .checks(sc[1]), .errors(se[1]));
    sync1_case #(.USE_DEF(1),     .TC(13.0), .SEED(3))             y2 (.done(sd_d[2]), .checks(sc[2]), .errors(se[2]));
    sync1_case #(.INIT_VAL(1'b1), .TC(7.0),  .SEED(4))             y3 (.done(sd_d[3]), .checks(sc[3]), .errors(se[3]));
    togx_case  #(.TC(10.0), .SEED(1)) t0 (.done(sd_d[4]), .checks(sc[4]), .errors(se[4]));
    togx_case  #(.TC(7.0),  .SEED(2)) t1 (.done(sd_d[5]), .checks(sc[5]), .errors(se[5]));
    stop_case  #(.TS(10.0), .TD(13.0)) k0 (.done(sd_d[6]), .checks(sc[6]), .errors(se[6]));
    stop_case  #(.TS(13.5), .TD(7.0))  k1 (.done(sd_d[7]), .checks(sc[7]), .errors(se[7]));

    integer i, step;
    reg [31:0] tc, te, nd, ni;
    integer cov_ok;
    initial begin
        // chạy trên instance mặc định (một vài thay đổi đơn lẻ), song song với các case
        #200;
        for (step = 0; step < 24; step = step + 1) begin
            @(posedge sclk);
            dsd <= {step[4:0], 5'b10101, step[4:0], 5'b01010, step[5:0], 6'd0, 4'hA} ^ (32'h0000_0001 << step);
            #(300);
            def_chk = def_chk + 1;
            if (ddd !== dsd) begin def_err = def_err + 1; $display("MISMATCH default-width snap: dst=%h src=%h", ddd, dsd); end
        end
        def_chk = def_chk + 1;
        if ($bits(u_def.dst_data) != 32) begin def_err = def_err + 1; $display("MISMATCH default WIDTH is %0d (expected 32)", $bits(u_def.dst_data)); end

        wait (&d && &sd_d);
        #100;
        tc = def_chk; te = def_err; nd = 0; ni = 0; cov_ok = 1;
        for (i = 0; i < NS; i = i + 1) begin
            tc = tc + c[i]; te = te + e[i]; nd = nd + v[i]; ni = ni + q[i];
            if (v[i] < 200 || q[i] < 20) begin cov_ok = 0; $display("coverage too low: snap case %0d deliveries=%0d isolated=%0d", i, v[i], q[i]); end
        end
        for (i = 0; i < 8; i = i + 1) begin tc = tc + sc[i]; te = te + se[i]; end
        if (te == 0 && cov_ok) $display("TB_VID_SNAP: PASS checks=%0d errors=0 (snap deliveries=%0d isolated changes=%0d, 14 clock pairs, sync1 x4, tog_x x2, clock stop/restart x2)", tc, nd, ni);
        else                   $display("TB_VID_SNAP: FAIL checks=%0d errors=%0d", tc, te);
        $finish;
    end
    initial begin
        #(32'd10_000_000);                  // 10 ms mô phỏng (bài chạy xong ở khoảng 1,4 ms)
        $display("TB_VID_SNAP: FAIL watchdog");
        $finish;
    end
endmodule
