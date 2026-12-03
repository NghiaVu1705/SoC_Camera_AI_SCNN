`timescale 1ns/1ps
// tb_vid_ddr_mon - testbench tự kiểm của eits_vid_ddr_mon (bộ giám sát THỤ ĐỘNG native UI giữa Gowin VFB và Gowin DDR3, ARCH_fast 4.2).
//
// Mô hình tham chiếu (module mon_model, trong tệp này) được viết từ đặc tả ở header RTL theo cách KHÁC với RTL: hàng đợi nhãn thời gian thay cho các bộ đếm dq/cq/age,
// độ trễ đọc tính bằng hiệu số số thứ tự chu kỳ thay cho bộ đếm lat_t. Mô hình dùng cùng quy ước thời gian của header: mọi tín hiệu vào được giải mã một lần (tầng 0, trễ một nhịp),
// thống kê cập nhật ở tầng 1 (en và clr được lấy ở chính cạnh clock của tầng 1, không bị trễ), đầu ra chậm hơn đầu vào hai nhịp. Ba instance dùng chung kích thích:
// A (WIN_LOG2 = 5, cửa sổ 32 chu kỳ), B (WIN_LOG2 = 2, cửa sổ 4 chu kỳ) và C (mặc định, kiểm hằng số mặc định 26 qua độ rộng của bộ đếm cửa sổ). MỌI đầu ra (313 bit) của cả
// ba được so với mô hình ở MỌI chu kỳ, 0,1 ns sau cạnh lên clk.
//
// Kích thích: (1) các khối có hướng với kết quả tính tay độc lập với mô hình (đếm độ lệch đồng thời / dẫn trước 1 / chậm 1 / khác, biên ghép cặp 16 và 17 nhịp rảnh, mỗi cờ với
// trường hợp âm và biên địa chỉ 0x17FFF8 / 0x180000, từng bit của mask, các tình huống của cờ 5, quan sát, độ trễ L = 1 .. 1024, đọc gối đầu, en = 0, clr giữa chừng,
// cửa sổ 32 chu kỳ liên tục); (2) bão hoà bằng gán trực tiếp vào thanh ghi của DUT và của mô hình (độ lệch 32 bit, lat_cnt, lat_sum tràn, win_cnt 16 bit quay vòng,
// L bão hoà ở 0xFFFF sau 65.535 chu kỳ, 255 lệnh đọc đang chờ, hàng đợi ghi đầy 7); (3) lưu lượng ngẫu nhiên kiểu VFB + DDR3 (lệnh/dữ liệu lệch -3..+3, ready/rdy ngẫu nhiên,
// độ trễ đọc ngẫu nhiên, giao dịch gối đầu, tiêm lỗi giao thức, en tắt bật, clr ngẫu nhiên); (4) lưu lượng ngẫu nhiên hoàn toàn trong giới hạn mà mô hình giả định
// (<= 7 phần tử ghi đang chờ, < 255 lệnh đọc đang chờ).
// Chạy: sim/run_vid_unit.sh OUT vid_ddr_mon      (+QUICK: bỏ kịch bản L bão hoà ~70.000 chu kỳ, rút ngắn lưu lượng ngẫu nhiên)
// In "TB_VID_DDR_MON: PASS checks=N errors=0" hoặc FAIL.

// ====================================================================================================================================
module mon_model #(
    parameter integer WL = 5
) (
    input  wire        clk,
    input  wire        en,
    input  wire        clr,
    input  wire [2:0]  cmd,
    input  wire        cmd_en,
    input  wire [28:0] addr,
    input  wire        cmd_ready,
    input  wire        wr_data_en,
    input  wire        wr_data_rdy,
    input  wire        wr_data_end,
    input  wire [31:0] wr_data_mask,
    input  wire        rd_data_valid,
    input  wire        rd_data_end,
    output reg  [5:0]  flags,
    output reg  [2:0]  obs,
    output reg  [31:0] skew_lead,
    output reg  [31:0] skew_coinc,
    output reg  [31:0] skew_lag,
    output reg  [31:0] skew_other,
    output reg  [15:0] lat_min,
    output reg  [15:0] lat_max,
    output reg  [31:0] lat_sum,
    output reg  [31:0] lat_cnt,
    output reg  [31:0] win_rd,
    output reg  [31:0] win_wr,
    output reg  [15:0] win_cnt,
    output reg  [31:0] pend_n,        // số phần tử ghi đang chờ ghép (mô hình)
    output reg  [31:0] pend_kind,     // 0 không có, 1 dữ liệu đang chờ lệnh, 2 lệnh đang chờ dữ liệu
    output reg  [31:0] ro_n           // số lệnh đọc đang chờ (mô hình)
);
    // ---- tầng 0 (sự kiện của cạnh trước)
    reg s_wc, s_rc, s_wd, s_rv, s_wp, s_ecmd, s_eal, s_ernd, s_emask, s_ewend, s_erend;
    // ---- ghép cặp ghi: một hàng đợi nhãn thời gian của loại phần tử đang chờ
    integer pk, pc, wid, tcyc;
    integer pq [0:7];
    // ---- đọc
    integer ro, ridle, m_active, m_start;
    // ---- cửa sổ
    integer wt, rdr, wrr;
    // ---- bộ đếm độ phủ (cho testbench)
    integer cv_coinc, cv_lead, cv_lag, cv_other, cv_lat, cv_win, cv_unsol, cv_lost, cv_drop;
    integer cv_flag [0:5];
    integer k;
    initial begin
        s_wc = 0; s_rc = 0; s_wd = 0; s_rv = 0; s_wp = 0; s_ecmd = 0; s_eal = 0; s_ernd = 0; s_emask = 0; s_ewend = 0; s_erend = 0;
        pk = 0; pc = 0; wid = 0; tcyc = 0; ro = 0; ridle = 0; m_active = 0; m_start = 0; wt = 0; rdr = 0; wrr = 0;
        flags = 0; obs = 0; skew_lead = 0; skew_coinc = 0; skew_lag = 0; skew_other = 0; lat_min = 16'hFFFF; lat_max = 0; lat_sum = 0; lat_cnt = 0;
        win_rd = 0; win_wr = 0; win_cnt = 0; pend_n = 0; pend_kind = 0; ro_n = 0;
        cv_coinc = 0; cv_lead = 0; cv_lag = 0; cv_other = 0; cv_lat = 0; cv_win = 0; cv_unsol = 0; cv_lost = 0; cv_drop = 0;
        for (k = 0; k < 6; k = k + 1) cv_flag[k] = 0;
    end

    function [31:0] sinc(input [31:0] v);
        begin sinc = (v == 32'hFFFF_FFFF) ? v : v + 32'd1; end
    endfunction

    integer i, diff, cls, hit, dq_nz, cq_nz, rd_zero, eff_zero, lat_done, lat_start, ridle_hit, lat_val, full;
    reg [5:0]  fev;
    reg [32:0] sumn;
    reg [31:0] wmask_full;
    always @(posedge clk) begin
        tcyc = tcyc + 1;
        // ================= tầng 1 với sự kiện của tầng 0 =================
        dq_nz = (pk == 1) && (pc > 0);
        cq_nz = (pk == 2) && (pc > 0);
        hit   = (wid == 15) && !s_wp;
        fev   = {(s_rc && dq_nz), s_ewend, s_emask, s_ernd, s_eal, s_ecmd};

        // ---- ghép cặp lệnh ghi / dữ liệu ghi: cls 0 không, 1 đồng thời, 2 dữ liệu dẫn 1, 3 dữ liệu chậm 1, 4 khác
        cls = 0;
        if (!dq_nz && !cq_nz) begin
            if (s_wc && s_wd) cls = 1;
            else if (s_wc) begin pk = 2; pc = 1; pq[0] = tcyc; end
            else if (s_wd) begin pk = 1; pc = 1; pq[0] = tcyc; end
        end else if (dq_nz) begin
            if (s_wc) begin
                diff = tcyc - pq[0];
                cls = (diff == 1) ? 2 : 4;
                for (i = 0; i < 7; i = i + 1) pq[i] = pq[i + 1];
                pc = pc - 1;
            end
            if (s_wd) begin
                if (pc < 7) begin pq[pc] = tcyc; pc = pc + 1; end
            end
        end else begin
            if (s_wd) begin
                diff = tcyc - pq[0];
                cls = (diff == 1) ? 3 : 4;
                for (i = 0; i < 7; i = i + 1) pq[i] = pq[i + 1];
                pc = pc - 1;
            end
            if (s_wc) begin
                if (pc < 7) begin pq[pc] = tcyc; pc = pc + 1; end
            end
        end
        if (pc == 0) pk = 0;
        if (hit) begin pk = 0; pc = 0; cv_drop = cv_drop + ((dq_nz || cq_nz) ? 1 : 0); end
        if (s_wp) wid = 0; else if (wid != 16) wid = wid + 1;

        // ---- đọc
        rd_zero   = (ro == 0);
        eff_zero  = rd_zero || ((ro == 1) && s_rv);
        lat_done  = m_active && s_rv;
        lat_start = s_rc && eff_zero && (!m_active || s_rv);
        ridle_hit = (ridle == 1022) && !s_rc && !s_rv;
        lat_val   = tcyc - m_start;
        if (lat_val > 65535) lat_val = 65535;
        if (s_rc || s_rv) ridle = 0; else if (ridle != 1023) ridle = ridle + 1;
        if (ridle_hit) begin
            if (ro != 0) cv_lost = cv_lost + 1;
            ro = 0; m_active = 0;
        end else begin
            if (rd_zero) ro = s_rc ? 1 : 0;
            else begin
                ro = ro + (s_rc ? 1 : 0) - (s_rv ? 1 : 0);
                if (ro > 255) ro = 255;
            end
            if (lat_start) begin m_active = 1; m_start = tcyc; end
            else if (m_active && s_rv) m_active = 0;
        end

        // ---- thống kê (en và clr của chính cạnh này)
        if (clr) begin
            flags = 0; obs = 0; skew_lead = 0; skew_coinc = 0; skew_lag = 0; skew_other = 0;
            lat_min = 16'hFFFF; lat_max = 0; lat_sum = 0; lat_cnt = 0;
        end else if (en) begin
            for (i = 0; i < 6; i = i + 1) if (fev[i]) cv_flag[i] = cv_flag[i] + 1;
            flags = flags | fev;
            if (s_erend) obs[0] = 1'b1;
            if (s_rv && rd_zero) begin obs[1] = 1'b1; cv_unsol = cv_unsol + 1; end
            case (cls)
                1: begin skew_coinc = sinc(skew_coinc); cv_coinc = cv_coinc + 1; end
                2: begin skew_lead  = sinc(skew_lead);  cv_lead  = cv_lead + 1; end
                3: begin skew_lag   = sinc(skew_lag);   cv_lag   = cv_lag + 1; end
                4: begin skew_other = sinc(skew_other); cv_other = cv_other + 1; end
                default: ;
            endcase
            if (lat_done) begin
                sumn = {1'b0, lat_sum} + lat_val;
                full = (lat_cnt == 32'hFFFF_FFFF) || sumn[32];
                if (full) obs[2] = 1'b1;
                else begin
                    lat_cnt = lat_cnt + 1;
                    lat_sum = sumn[31:0];
                    if (lat_val < lat_min) lat_min = lat_val;
                    if (lat_val > lat_max) lat_max = lat_val;
                    cv_lat = cv_lat + 1;
                end
            end
        end

        // ---- cửa sổ
        if (clr) begin
            wt = 0; rdr = 0; wrr = 0; win_rd = 0; win_wr = 0; win_cnt = 0;
        end else if (en) begin
            if (wt == (1 << WL) - 1) begin
                win_rd = rdr + (s_rc ? 1 : 0);
                win_wr = wrr + (s_wc ? 1 : 0);
                win_cnt = win_cnt + 16'd1;
                cv_win = cv_win + 1;
                rdr = 0; wrr = 0; wt = 0;
            end else begin
                rdr = rdr + (s_rc ? 1 : 0);
                wrr = wrr + (s_wc ? 1 : 0);
                wt = wt + 1;
            end
        end
        pend_n = pc; pend_kind = pk; ro_n = ro;

        // ================= giải mã vào tầng 0 =================
        s_wc    = cmd_en & cmd_ready & (cmd == 3'b000);
        s_rc    = cmd_en & cmd_ready & (cmd == 3'b001);
        s_wd    = wr_data_en & wr_data_rdy;
        s_rv    = rd_data_valid;
        s_wp    = (cmd_en & (cmd == 3'b000)) | wr_data_en;
        s_ecmd  = cmd_en & (cmd[2:1] != 2'b00);
        s_eal   = cmd_en & (addr[2:0] != 3'b000);
        s_ernd  = cmd_en & (addr >= 29'h0180000);
        s_emask = wr_data_en & (wr_data_mask != 32'd0);
        s_ewend = wr_data_end ^ wr_data_en;
        s_erend = rd_data_valid ^ rd_data_end;
    end
endmodule

// ====================================================================================================================================
module tb_vid_ddr_mon;
    reg clk = 1'b0;
    always #5 clk = ~clk;                       // 100 MHz, cạnh lên ở 5, 15, 25 ns; các đầu vào đổi ở cạnh xuống

    reg         en = 1'b0, clr = 1'b0;
    reg  [2:0]  cmd = 3'd0;
    reg         cmd_en = 1'b0;
    reg  [28:0] addr = 29'd0;
    reg         cmd_ready = 1'b0;
    reg         wr_data_en = 1'b0, wr_data_rdy = 1'b0, wr_data_end = 1'b0;
    reg  [31:0] wr_data_mask = 32'd0;
    reg         rd_data_valid = 1'b0, rd_data_end = 1'b0;

    // ---- DUT: A (WIN_LOG2 = 5), B (WIN_LOG2 = 2), C (mặc định)
    wire [5:0]  a_flags, b_flags, c_flags;
    wire [2:0]  a_obs, b_obs, c_obs;
    wire [31:0] a_sl, a_sc, a_sg, a_so, a_ls, a_lc, a_wr, a_ww;
    wire [31:0] b_sl, b_sc, b_sg, b_so, b_ls, b_lc, b_wr, b_ww;
    wire [31:0] c_sl, c_sc, c_sg, c_so, c_ls, c_lc, c_wr, c_ww;
    wire [15:0] a_lmin, a_lmax, a_wc, b_lmin, b_lmax, b_wc, c_lmin, c_lmax, c_wc;
    eits_vid_ddr_mon #(.WIN_LOG2(5)) dutA (.clk(clk), .en(en), .clr(clr), .cmd(cmd), .cmd_en(cmd_en), .addr(addr), .cmd_ready(cmd_ready),
        .wr_data_en(wr_data_en), .wr_data_rdy(wr_data_rdy), .wr_data_end(wr_data_end), .wr_data_mask(wr_data_mask),
        .rd_data_valid(rd_data_valid), .rd_data_end(rd_data_end),
        .flags(a_flags), .obs(a_obs), .skew_lead(a_sl), .skew_coinc(a_sc), .skew_lag(a_sg), .skew_other(a_so),
        .lat_min(a_lmin), .lat_max(a_lmax), .lat_sum(a_ls), .lat_cnt(a_lc), .win_rd(a_wr), .win_wr(a_ww), .win_cnt(a_wc));
    eits_vid_ddr_mon #(.WIN_LOG2(2)) dutB (.clk(clk), .en(en), .clr(clr), .cmd(cmd), .cmd_en(cmd_en), .addr(addr), .cmd_ready(cmd_ready),
        .wr_data_en(wr_data_en), .wr_data_rdy(wr_data_rdy), .wr_data_end(wr_data_end), .wr_data_mask(wr_data_mask),
        .rd_data_valid(rd_data_valid), .rd_data_end(rd_data_end),
        .flags(b_flags), .obs(b_obs), .skew_lead(b_sl), .skew_coinc(b_sc), .skew_lag(b_sg), .skew_other(b_so),
        .lat_min(b_lmin), .lat_max(b_lmax), .lat_sum(b_ls), .lat_cnt(b_lc), .win_rd(b_wr), .win_wr(b_ww), .win_cnt(b_wc));
    eits_vid_ddr_mon dutC (.clk(clk), .en(en), .clr(clr), .cmd(cmd), .cmd_en(cmd_en), .addr(addr), .cmd_ready(cmd_ready),
        .wr_data_en(wr_data_en), .wr_data_rdy(wr_data_rdy), .wr_data_end(wr_data_end), .wr_data_mask(wr_data_mask),
        .rd_data_valid(rd_data_valid), .rd_data_end(rd_data_end),
        .flags(c_flags), .obs(c_obs), .skew_lead(c_sl), .skew_coinc(c_sc), .skew_lag(c_sg), .skew_other(c_so),
        .lat_min(c_lmin), .lat_max(c_lmax), .lat_sum(c_ls), .lat_cnt(c_lc), .win_rd(c_wr), .win_wr(c_ww), .win_cnt(c_wc));

    // ---- mô hình
    wire [5:0]  ma_flags, mb_flags, mc_flags;
    wire [2:0]  ma_obs, mb_obs, mc_obs;
    wire [31:0] ma_sl, ma_sc, ma_sg, ma_so, ma_ls, ma_lc, ma_wr, ma_ww, ma_pn, ma_pk, ma_ro;
    wire [31:0] mb_sl, mb_sc, mb_sg, mb_so, mb_ls, mb_lc, mb_wr, mb_ww, mb_pn, mb_pk, mb_ro;
    wire [31:0] mc_sl, mc_sc, mc_sg, mc_so, mc_ls, mc_lc, mc_wr, mc_ww, mc_pn, mc_pk, mc_ro;
    wire [15:0] ma_lmin, ma_lmax, ma_wc, mb_lmin, mb_lmax, mb_wc, mc_lmin, mc_lmax, mc_wc;
    mon_model #(.WL(5)) mdlA (.clk(clk), .en(en), .clr(clr), .cmd(cmd), .cmd_en(cmd_en), .addr(addr), .cmd_ready(cmd_ready),
        .wr_data_en(wr_data_en), .wr_data_rdy(wr_data_rdy), .wr_data_end(wr_data_end), .wr_data_mask(wr_data_mask),
        .rd_data_valid(rd_data_valid), .rd_data_end(rd_data_end),
        .flags(ma_flags), .obs(ma_obs), .skew_lead(ma_sl), .skew_coinc(ma_sc), .skew_lag(ma_sg), .skew_other(ma_so),
        .lat_min(ma_lmin), .lat_max(ma_lmax), .lat_sum(ma_ls), .lat_cnt(ma_lc), .win_rd(ma_wr), .win_wr(ma_ww), .win_cnt(ma_wc),
        .pend_n(ma_pn), .pend_kind(ma_pk), .ro_n(ma_ro));
    mon_model #(.WL(2)) mdlB (.clk(clk), .en(en), .clr(clr), .cmd(cmd), .cmd_en(cmd_en), .addr(addr), .cmd_ready(cmd_ready),
        .wr_data_en(wr_data_en), .wr_data_rdy(wr_data_rdy), .wr_data_end(wr_data_end), .wr_data_mask(wr_data_mask),
        .rd_data_valid(rd_data_valid), .rd_data_end(rd_data_end),
        .flags(mb_flags), .obs(mb_obs), .skew_lead(mb_sl), .skew_coinc(mb_sc), .skew_lag(mb_sg), .skew_other(mb_so),
        .lat_min(mb_lmin), .lat_max(mb_lmax), .lat_sum(mb_ls), .lat_cnt(mb_lc), .win_rd(mb_wr), .win_wr(mb_ww), .win_cnt(mb_wc),
        .pend_n(mb_pn), .pend_kind(mb_pk), .ro_n(mb_ro));
    mon_model #(.WL(26)) mdlC (.clk(clk), .en(en), .clr(clr), .cmd(cmd), .cmd_en(cmd_en), .addr(addr), .cmd_ready(cmd_ready),
        .wr_data_en(wr_data_en), .wr_data_rdy(wr_data_rdy), .wr_data_end(wr_data_end), .wr_data_mask(wr_data_mask),
        .rd_data_valid(rd_data_valid), .rd_data_end(rd_data_end),
        .flags(mc_flags), .obs(mc_obs), .skew_lead(mc_sl), .skew_coinc(mc_sc), .skew_lag(mc_sg), .skew_other(mc_so),
        .lat_min(mc_lmin), .lat_max(mc_lmax), .lat_sum(mc_ls), .lat_cnt(mc_lc), .win_rd(mc_wr), .win_wr(mc_ww), .win_cnt(mc_wc),
        .pend_n(mc_pn), .pend_kind(mc_pk), .ro_n(mc_ro));

    // ------------------------------------------------------------------ so sánh mọi đầu ra, 0,1 ns sau mỗi cạnh lên
    integer checks = 0, errors = 0;
    task c1(input [127:0] name, input [31:0] got, input [31:0] exp);
        begin
            checks = checks + 1;
            if (got !== exp) begin
                errors = errors + 1;
                if (errors < 30) $display("MISMATCH mon %0s got=%h exp=%h t=%0t", name, got, exp, $time);
            end
        end
    endtask
    always @(posedge clk) begin
        #0.1;
        c1("A.flags", a_flags, ma_flags);   c1("A.obs", a_obs, ma_obs);
        c1("A.skew_lead", a_sl, ma_sl);     c1("A.skew_coinc", a_sc, ma_sc);   c1("A.skew_lag", a_sg, ma_sg);   c1("A.skew_other", a_so, ma_so);
        c1("A.lat_min", a_lmin, ma_lmin);   c1("A.lat_max", a_lmax, ma_lmax);  c1("A.lat_sum", a_ls, ma_ls);    c1("A.lat_cnt", a_lc, ma_lc);
        c1("A.win_rd", a_wr, ma_wr);        c1("A.win_wr", a_ww, ma_ww);       c1("A.win_cnt", a_wc, ma_wc);
        c1("B.flags", b_flags, mb_flags);   c1("B.obs", b_obs, mb_obs);
        c1("B.skew_lead", b_sl, mb_sl);     c1("B.skew_coinc", b_sc, mb_sc);   c1("B.skew_lag", b_sg, mb_sg);   c1("B.skew_other", b_so, mb_so);
        c1("B.lat_min", b_lmin, mb_lmin);   c1("B.lat_max", b_lmax, mb_lmax);  c1("B.lat_sum", b_ls, mb_ls);    c1("B.lat_cnt", b_lc, mb_lc);
        c1("B.win_rd", b_wr, mb_wr);        c1("B.win_wr", b_ww, mb_ww);       c1("B.win_cnt", b_wc, mb_wc);
        c1("C.flags", c_flags, mc_flags);   c1("C.obs", c_obs, mc_obs);
        c1("C.skew_lead", c_sl, mc_sl);     c1("C.skew_coinc", c_sc, mc_sc);   c1("C.skew_lag", c_sg, mc_sg);   c1("C.skew_other", c_so, mc_so);
        c1("C.lat_min", c_lmin, mc_lmin);   c1("C.lat_max", c_lmax, mc_lmax);  c1("C.lat_sum", c_ls, mc_ls);    c1("C.lat_cnt", c_lc, mc_lc);
        c1("C.win_rd", c_wr, mc_wr);        c1("C.win_wr", c_ww, mc_ww);       c1("C.win_cnt", c_wc, mc_wc);
    end

    // ------------------------------------------------------------------ PRNG
    reg [31:0] rs = 32'hD00DFEED;
    function [31:0] urand(input integer dummy);
        begin
            rs = rs ^ (rs << 13); rs = rs ^ (rs >> 17); rs = rs ^ (rs << 5);
            urand = rs;
        end
    endfunction

    // ------------------------------------------------------------------ nguyên tố điều khiển
    reg  g_en = 1'b0;
    task setin(input [2:0] c, input ce, input [28:0] a, input cr, input we, input wr, input wend, input [31:0] mk,
               input rv, input re, input e, input cl);
        begin
            @(negedge clk);
            cmd = c; cmd_en = ce; addr = a; cmd_ready = cr; wr_data_en = we; wr_data_rdy = wr; wr_data_end = wend; wr_data_mask = mk;
            rd_data_valid = rv; rd_data_end = re; en = e; clr = cl;
        end
    endtask
    task idle(input integer n);
        integer q;
        begin for (q = 0; q < n; q = q + 1) setin(3'd0, 1'b0, 29'd0, 1'b0, 1'b0, 1'b0, 1'b0, 32'd0, 1'b0, 1'b0, g_en, 1'b0); end
    endtask
    // một chu kỳ có hướng: wc/wd/rc/rv = 1 là lệnh ghi được chấp nhận / dữ liệu ghi được chấp nhận / lệnh đọc được chấp nhận / rd_data_valid (và end)
    task st(input integer wc, input integer wd, input integer rc, input integer rv);
        begin
            setin((rc != 0 && wc == 0) ? 3'd1 : 3'd0, (wc != 0) || (rc != 0), 29'h000100, 1'b1,
                  (wd != 0), (wd != 0), (wd != 0), 32'd0, (rv != 0), (rv != 0), g_en, 1'b0);
        end
    endtask
    // xả việc theo dõi lệnh đọc đang chờ: sau 1023 chu kỳ rảnh liên tiếp bộ giám sát tự đồng bộ lại (lệnh đọc không có dữ liệu ở các khối trước không được ảnh hưởng phép đo sau)
    task flush_tracking;
        begin idle(1030); end
    endtask
    task clr_pulse;
        begin
            setin(3'd0, 1'b0, 29'd0, 1'b0, 1'b0, 1'b0, 1'b0, 32'd0, 1'b0, 1'b0, g_en, 1'b1);
            idle(3);
        end
    endtask

    // so với hằng số tính tay (độc lập với mô hình), instance A, 1 chu kỳ sau khi yên
    task x32(input [511:0] name, input [31:0] got, input [31:0] exp);
        begin
            checks = checks + 1;
            if (got !== exp) begin
                errors = errors + 1;
                $display("MISMATCH mon(hand) %0s got=%h exp=%h t=%0t", name, got, exp, $time);
            end
        end
    endtask

    // ------------------------------------------------------------------ khối có hướng
    integer i, j, k, n, rep;
    reg [28:0] aa;
    reg [31:0] mk;
    task d_skew;
        begin
            g_en = 1'b1;
            clr_pulse;
            // D1: đồng thời x5
            for (i = 0; i < 5; i = i + 1) begin st(1, 1, 0, 0); idle(20); end
            idle(3);
            x32("D1 coinc", a_sc, 5); x32("D1 lead", a_sl, 0); x32("D1 lag", a_sg, 0); x32("D1 other", a_so, 0); x32("D1 flags", a_flags, 0);
            // D2: dữ liệu dẫn 1 nhịp x3
            for (i = 0; i < 3; i = i + 1) begin st(0, 1, 0, 0); st(1, 0, 0, 0); idle(20); end
            idle(3);
            x32("D2 lead", a_sl, 3); x32("D2 coinc", a_sc, 5);
            // D3: dữ liệu chậm 1 nhịp x4
            for (i = 0; i < 4; i = i + 1) begin st(1, 0, 0, 0); st(0, 1, 0, 0); idle(20); end
            idle(3);
            x32("D3 lag", a_sg, 4); x32("D3 lead", a_sl, 3);
            // D4: các độ lệch khác
            for (i = 0; i < 2; i = i + 1) begin st(0, 1, 0, 0); idle(2); st(1, 0, 0, 0); idle(20); end          // dữ liệu dẫn 3
            for (i = 0; i < 2; i = i + 1) begin st(1, 0, 0, 0); idle(1); st(0, 1, 0, 0); idle(20); end          // dữ liệu chậm 2
            st(1, 0, 0, 0); idle(15); st(0, 1, 0, 0); idle(20);                                                 // chậm 16: vẫn ghép (khác)
            idle(3);
            x32("D4 other(16 lag)", a_so, 5);
            st(1, 0, 0, 0); idle(16); st(0, 1, 0, 0); idle(25);                                                 // chậm 17: không ghép
            x32("D4 other(17 lag)", a_so, 5);
            st(0, 1, 0, 0); idle(16); st(1, 0, 0, 0); idle(25);                                                 // dẫn 17: không ghép
            x32("D4 other(17 lead)", a_so, 5);
            st(0, 1, 0, 0); idle(15); st(1, 0, 0, 0); idle(25);                                                 // dẫn 16: ghép (khác)
            x32("D4 other(16 lead)", a_so, 6);
            x32("D4 coinc", a_sc, 5); x32("D4 lead", a_sl, 3); x32("D4 lag", a_sg, 4);
            // D5: dừng (ready = 0): độ lệch đo giữa các sự kiện được CHẤP NHẬN
            // dữ liệu chấp nhận ở chu kỳ 0, lệnh bị từ chối 3 chu kỳ rồi chấp nhận ở chu kỳ 3: dữ liệu dẫn 3 -> khác
            setin(3'd0, 1'b1, 29'h100, 1'b0, 1'b1, 1'b1, 1'b1, 32'd0, 1'b0, 1'b0, 1'b1, 1'b0);
            setin(3'd0, 1'b1, 29'h100, 1'b0, 1'b0, 1'b0, 1'b0, 32'd0, 1'b0, 1'b0, 1'b1, 1'b0);
            setin(3'd0, 1'b1, 29'h100, 1'b0, 1'b0, 1'b0, 1'b0, 32'd0, 1'b0, 1'b0, 1'b1, 1'b0);
            setin(3'd0, 1'b1, 29'h100, 1'b1, 1'b0, 1'b0, 1'b0, 32'd0, 1'b0, 1'b0, 1'b1, 1'b0);
            idle(25);
            x32("D5 other", a_so, 7);
            // lệnh chấp nhận ở chu kỳ 0, dữ liệu bị từ chối 1 chu kỳ (rdy = 0) rồi chấp nhận ở chu kỳ 1: chậm 1
            setin(3'd0, 1'b1, 29'h100, 1'b1, 1'b1, 1'b0, 1'b1, 32'd0, 1'b0, 1'b0, 1'b1, 1'b0);
            setin(3'd0, 1'b0, 29'h100, 1'b0, 1'b1, 1'b1, 1'b1, 32'd0, 1'b0, 1'b0, 1'b1, 1'b0);
            idle(25);
            x32("D5 lag", a_sg, 5);
            x32("D5 lead", a_sl, 3);
        end
    endtask

    task flag_case(input [511:0] name, input [5:0] exp);
        begin
            idle(22);
            x32(name, a_flags, exp);
        end
    endtask
    task d_flags;
        begin
            g_en = 1'b1;
            // (a) cmd không thuộc {0,1}
            for (i = 0; i < 8; i = i + 1) begin
                clr_pulse;
                setin(i[2:0], 1'b1, 29'h100, (i % 2), 1'b0, 1'b0, 1'b0, 32'd0, 1'b0, 1'b0, 1'b1, 1'b0);
                flag_case("F0 cmd", (i >= 2) ? 6'b000001 : 6'b000000);
            end
            clr_pulse; setin(3'd5, 1'b0, 29'h100, 1'b1, 1'b0, 1'b0, 1'b0, 32'd0, 1'b0, 1'b0, 1'b1, 1'b0); flag_case("F0 cmd_en=0", 6'b000000);
            // (b) addr[2:0] != 0
            for (i = 0; i < 8; i = i + 1) begin
                clr_pulse;
                setin(3'd1, 1'b1, 29'h000100 + i, 1'b1, 1'b0, 1'b0, 1'b0, 32'd0, 1'b0, 1'b0, 1'b1, 1'b0);
                flag_case("F1 align", (i != 0) ? 6'b000010 : 6'b000000);
            end
            // (c) addr >= 0x180000 (biên)
            clr_pulse; setin(3'd1, 1'b1, 29'h17FFF8, 1'b1, 1'b0, 1'b0, 1'b0, 32'd0, 1'b0, 1'b0, 1'b1, 1'b0); flag_case("F2 0x17FFF8", 6'b000000);
            clr_pulse; setin(3'd1, 1'b1, 29'h180000, 1'b1, 1'b0, 1'b0, 1'b0, 32'd0, 1'b0, 1'b0, 1'b1, 1'b0); flag_case("F2 0x180000", 6'b000100);
            clr_pulse; setin(3'd0, 1'b1, 29'h180008, 1'b0, 1'b0, 1'b0, 1'b0, 32'd0, 1'b0, 1'b0, 1'b1, 1'b0); flag_case("F2 0x180008 (not accepted)", 6'b000100);
            clr_pulse; setin(3'd1, 1'b1, 29'h1FFFFFF8, 1'b1, 1'b0, 1'b0, 1'b0, 32'd0, 1'b0, 1'b0, 1'b1, 1'b0); flag_case("F2 0x1FFFFFF8", 6'b000100);
            clr_pulse; setin(3'd1, 1'b1, 29'h17FFFF, 1'b1, 1'b0, 1'b0, 1'b0, 32'd0, 1'b0, 1'b0, 1'b1, 1'b0); flag_case("F1 0x17FFFF", 6'b000010);
            clr_pulse; setin(3'd1, 1'b1, 29'h180007, 1'b1, 1'b0, 1'b0, 1'b0, 32'd0, 1'b0, 1'b0, 1'b1, 1'b0); flag_case("F1+F2 0x180007", 6'b000110);
            clr_pulse; setin(3'd1, 1'b0, 29'h1FFFFFFF, 1'b1, 1'b0, 1'b0, 1'b0, 32'd0, 1'b0, 1'b0, 1'b1, 1'b0); flag_case("F2 cmd_en=0", 6'b000000);
            // (d) mask != 0: từng bit
            for (i = 0; i < 32; i = i + 1) begin
                clr_pulse;
                mk = 32'd1 << i;
                setin(3'd0, 1'b0, 29'd0, 1'b0, 1'b1, 1'b1, 1'b1, mk, 1'b0, 1'b0, 1'b1, 1'b0);
                flag_case("F3 mask bit", 6'b001000);
            end
            clr_pulse; setin(3'd0, 1'b0, 29'd0, 1'b0, 1'b0, 1'b0, 1'b0, 32'hFFFF_FFFF, 1'b0, 1'b0, 1'b1, 1'b0); flag_case("F3 mask, wr_data_en=0", 6'b000000);
            // (e) wr_data_end != wr_data_en
            clr_pulse; setin(3'd0, 1'b0, 29'd0, 1'b0, 1'b1, 1'b1, 1'b0, 32'd0, 1'b0, 1'b0, 1'b1, 1'b0); flag_case("F4 en=1 end=0", 6'b010000);
            clr_pulse; setin(3'd0, 1'b0, 29'd0, 1'b0, 1'b0, 1'b0, 1'b1, 32'd0, 1'b0, 1'b0, 1'b1, 1'b0); flag_case("F4 en=0 end=1", 6'b010000);
            clr_pulse; setin(3'd0, 1'b0, 29'd0, 1'b0, 1'b1, 1'b1, 1'b1, 32'd0, 1'b0, 1'b0, 1'b1, 1'b0); flag_case("F4 en=1 end=1", 6'b000000);
            clr_pulse; setin(3'd0, 1'b0, 29'd0, 1'b0, 1'b1, 1'b0, 1'b1, 32'd0, 1'b0, 1'b0, 1'b1, 1'b0); flag_case("F4 en=1 rdy=0 end=1 (not accepted)", 6'b000000);
            // (f) cờ 5: lệnh đọc được chấp nhận khi dữ liệu ghi đã được chấp nhận mà lệnh ghi chưa đến
            clr_pulse; st(0, 1, 0, 0); idle(1); st(0, 0, 1, 0); flag_case("F5 data, idle, read", 6'b100000);
            clr_pulse; st(0, 1, 0, 0); st(0, 0, 1, 0); flag_case("F5 data, read next cycle", 6'b100000);
            clr_pulse; st(0, 1, 0, 0); idle(6); st(0, 0, 1, 0); flag_case("F5 data, 6 idle, read", 6'b100000);
            clr_pulse; setin(3'd1, 1'b1, 29'h100, 1'b1, 1'b1, 1'b1, 1'b1, 32'd0, 1'b0, 1'b0, 1'b1, 1'b0); flag_case("F5 read same cycle as data (cmd channel = read)", 6'b000000);
            clr_pulse; st(1, 0, 0, 0); st(0, 0, 1, 0); flag_case("F5 write cmd, then read (data lags)", 6'b000000);
            clr_pulse; st(0, 0, 1, 0); flag_case("F5 read with nothing pending", 6'b000000);
            clr_pulse; st(0, 1, 0, 0); st(1, 0, 0, 0); st(0, 0, 1, 0); flag_case("F5 pair completed before the read", 6'b000000);
            clr_pulse; st(0, 1, 0, 0); idle(17); st(0, 0, 1, 0); flag_case("F5 pending data dropped after 16 idle", 6'b000000);
            // (g) en = 0: không đặt cờ
            g_en = 1'b0;
            clr_pulse;
            setin(3'd3, 1'b1, 29'h180001, 1'b1, 1'b1, 1'b1, 1'b0, 32'h1, 1'b1, 1'b0, 1'b0, 1'b0);
            flag_case("F en=0", 6'b000000);
            x32("F en=0 obs", a_obs, 0);
            g_en = 1'b1;
            idle(2);
        end
    endtask

    task d_obs_lat;
        begin
            g_en = 1'b1;
            flush_tracking;
            // quan sát
            clr_pulse; setin(3'd0, 1'b0, 29'd0, 1'b0, 1'b0, 1'b0, 1'b0, 32'd0, 1'b1, 1'b0, 1'b1, 1'b0); idle(5);
            x32("OBS0 valid=1 end=0", a_obs, 3'b011);                       // [0] valid != end, [1] valid không có lệnh đọc
            clr_pulse; setin(3'd0, 1'b0, 29'd0, 1'b0, 1'b0, 1'b0, 1'b0, 32'd0, 1'b0, 1'b1, 1'b1, 1'b0); idle(5);
            x32("OBS0 valid=0 end=1", a_obs, 3'b001);
            clr_pulse; setin(3'd0, 1'b0, 29'd0, 1'b0, 1'b0, 1'b0, 1'b0, 32'd0, 1'b1, 1'b1, 1'b1, 1'b0); idle(5);
            x32("OBS1 unsolicited valid=end=1", a_obs, 3'b010);
            clr_pulse; st(0, 0, 1, 0); idle(2); st(0, 0, 0, 1); idle(10);
            x32("OBS none for a matched read", a_obs, 3'b000);
            // độ trễ đọc
            clr_pulse;
            x32("LAT reset min", a_lmin, 32'hFFFF); x32("LAT reset max", a_lmax, 0); x32("LAT reset sum", a_ls, 0); x32("LAT reset cnt", a_lc, 0);
            st(0, 0, 1, 0); st(0, 0, 0, 1); idle(30);                                  // L = 1
            st(0, 0, 1, 0); idle(1); st(0, 0, 0, 1); idle(30);                         // L = 2
            st(0, 0, 1, 0); idle(4); st(0, 0, 0, 1); idle(30);                         // L = 5
            st(0, 0, 1, 0); idle(8); st(0, 0, 0, 1); idle(30);                         // L = 9
            st(0, 0, 1, 0); idle(19); st(0, 0, 0, 1); idle(30);                        // L = 20
            x32("LAT cnt", a_lc, 5); x32("LAT sum", a_ls, 37); x32("LAT min", a_lmin, 1); x32("LAT max", a_lmax, 20);
            // ba lệnh đọc gối đầu (t, t+1, t+2), dữ liệu về ở t+9, t+10, t+11: chỉ đo cái đầu (L = 9)
            st(0, 0, 1, 0); st(0, 0, 1, 0); st(0, 0, 1, 0); idle(6); st(0, 0, 0, 1); st(0, 0, 0, 1); st(0, 0, 0, 1); idle(30);
            x32("LAT pipelined cnt", a_lc, 6); x32("LAT pipelined sum", a_ls, 46);
            // dữ liệu của lệnh trước về đúng nhịp lệnh mới được chấp nhận: L = 3 rồi L = 4
            st(0, 0, 1, 0); idle(2); setin(3'd1, 1'b1, 29'h100, 1'b1, 1'b0, 1'b0, 1'b0, 32'd0, 1'b1, 1'b1, 1'b1, 1'b0); idle(3); st(0, 0, 0, 1); idle(30);
            x32("LAT back-to-back cnt", a_lc, 8); x32("LAT back-to-back sum", a_ls, 53); x32("LAT back-to-back min", a_lmin, 1);
            // L = 1023 vẫn ghép; L = 1024 thì dữ liệu bị coi là không có lệnh (obs[1]) và không có mẫu
            st(0, 0, 1, 0); idle(1022); st(0, 0, 0, 1); idle(30);
            x32("LAT 1023 cnt", a_lc, 9); x32("LAT 1023 max", a_lmax, 1023); x32("LAT 1023 sum", a_ls, 1076); x32("LAT 1023 obs", a_obs, 0);
            st(0, 0, 1, 0); idle(1023); st(0, 0, 0, 1); idle(30);
            x32("LAT 1024 cnt (not sampled)", a_lc, 9); x32("LAT 1024 obs[1]", a_obs, 3'b010); x32("LAT 1024 max", a_lmax, 1023);
            // lệnh đọc đang chờ khi clr: dữ liệu về sau clr vẫn được ghép (tracking không bị xoá) nhưng thống kê đã về 0 rồi mới cộng mẫu
            clr_pulse;
            st(0, 0, 1, 0); idle(2); clr_pulse; st(0, 0, 0, 1); idle(10);
            x32("LAT after clr: tracking kept (cnt)", a_lc, 1);
        end
    endtask

    task d_en_clr;
        begin
            // en = 0: không ghi nhận nhưng việc theo dõi vẫn chạy
            g_en = 1'b0;
            clr_pulse;
            st(1, 1, 0, 0); idle(3);
            st(0, 0, 1, 0); idle(2); st(0, 0, 0, 1); idle(3);
            setin(3'd4, 1'b1, 29'h180001, 1'b1, 1'b0, 1'b0, 1'b0, 32'd0, 1'b0, 1'b0, 1'b0, 1'b0); idle(25);
            x32("EN0 coinc", a_sc, 0); x32("EN0 lat_cnt", a_lc, 0); x32("EN0 flags", a_flags, 0); x32("EN0 obs", a_obs, 0);
            x32("EN0 win_cnt", a_wc, 0);
            // lệnh ghi chấp nhận khi en = 0; bật en rồi dữ liệu đến sau 3 nhịp -> ghép (chậm 3 = khác)
            st(1, 0, 0, 0);
            g_en = 1'b1;
            idle(2); st(0, 1, 0, 0); idle(25);
            x32("EN0->1 other", a_so, 1); x32("EN0->1 lag", a_sg, 0);
            // clr giữa chừng: lệnh ghi chờ, clr, dữ liệu đến: vẫn ghép (chậm 3), thống kê sau clr
            clr_pulse;
            st(1, 0, 0, 0); setin(3'd0, 1'b0, 29'd0, 1'b0, 1'b0, 1'b0, 1'b0, 32'd0, 1'b0, 1'b0, 1'b1, 1'b1); st(0, 1, 0, 0); idle(25);
            x32("CLR keeps pairing: other", a_so, 1);
            // clr cùng chu kỳ ĐẦU VÀO với sự kiện: sự kiện đã được giải mã ở tầng 0 nên VẪN được ghi nhận ở tầng 1 (clr đã xảy ra một nhịp trước đó)
            clr_pulse;
            setin(3'd0, 1'b1, 29'h180001, 1'b1, 1'b0, 1'b0, 1'b0, 32'd0, 1'b0, 1'b0, 1'b1, 1'b1);
            idle(25);
            x32("CLR at the input edge of the event: flags survive", a_flags, 6'b000110);
            // clr đúng nhịp tầng 1 của sự kiện (một chu kỳ sau): clr thắng, sự kiện bị xoá
            clr_pulse;
            setin(3'd0, 1'b1, 29'h180001, 1'b1, 1'b0, 1'b0, 1'b0, 32'd0, 1'b0, 1'b0, 1'b1, 1'b0);
            setin(3'd0, 1'b0, 29'd0, 1'b0, 1'b0, 1'b0, 1'b0, 32'd0, 1'b0, 1'b0, 1'b1, 1'b1);
            idle(25);
            x32("CLR at the stage-1 edge of the event: clr wins", a_flags, 0);
        end
    endtask

    task d_window;
        begin
            g_en = 1'b1;
            // lệnh đọc liên tục 10 chu kỳ trước clr và 135 chu kỳ sau: 4 cửa sổ đầy đủ, mỗi cửa sổ 32 lệnh đọc, 0 lệnh ghi
            for (i = 0; i < 10; i = i + 1) st(0, 0, 1, 0);
            setin(3'd1, 1'b1, 29'h100, 1'b1, 1'b0, 1'b0, 1'b0, 32'd0, 1'b0, 1'b0, 1'b1, 1'b1);
            for (i = 0; i < 135; i = i + 1) st(0, 0, 1, 0);
            x32("WIN cnt (reads)", a_wc, 4); x32("WIN rd", a_wr, 32); x32("WIN wr", a_ww, 0);
            // chuyển sang lệnh ghi liên tục sau một clr: cửa sổ lệnh ghi
            clr_pulse;
            for (i = 0; i < 100; i = i + 1) st(1, 0, 0, 0);
            x32("WIN cnt (writes)", a_wc, 3); x32("WIN rd2", a_wr, 0); x32("WIN wr2", a_ww, 32);
            // en = 0 làm cửa sổ đứng yên: đếm đúng số chu kỳ ghi nhận
            clr_pulse;
            for (i = 0; i < 20; i = i + 1) st(1, 0, 0, 0);
            g_en = 1'b0;
            for (i = 0; i < 50; i = i + 1) st(1, 0, 0, 0);
            g_en = 1'b1;
            for (i = 0; i < 40; i = i + 1) st(1, 0, 0, 0);
            idle(4);
            x32("WIN en-gated cnt", a_wc, 2);
            // cửa sổ 4 chu kỳ của instance B với lưu lượng xen kẽ
            idle(10);
        end
    endtask

    // ------------------------------------------------------------------ bão hoà bằng gán trực tiếp (DUT và mô hình cùng lúc)
    task d_sat;
        begin
            g_en = 1'b1;
            clr_pulse; idle(20);
            // độ lệch 32 bit bão hoà ở 0xFFFFFFFF
            @(negedge clk);
            dutA.sk_lead = 32'hFFFF_FFFE;  mdlA.skew_lead  = 32'hFFFF_FFFE;
            dutA.sk_coinc = 32'hFFFF_FFFF; mdlA.skew_coinc = 32'hFFFF_FFFF;
            dutA.sk_lag = 32'hFFFF_FFFD;   mdlA.skew_lag   = 32'hFFFF_FFFD;
            dutA.sk_other = 32'hFFFF_FFFF; mdlA.skew_other = 32'hFFFF_FFFF;
            dutB.sk_lead = 32'hFFFF_FFFE;  mdlB.skew_lead  = 32'hFFFF_FFFE;
            dutB.sk_coinc = 32'hFFFF_FFFF; mdlB.skew_coinc = 32'hFFFF_FFFF;
            dutB.sk_lag = 32'hFFFF_FFFD;   mdlB.skew_lag   = 32'hFFFF_FFFD;
            dutB.sk_other = 32'hFFFF_FFFF; mdlB.skew_other = 32'hFFFF_FFFF;
            dutC.sk_lead = 32'hFFFF_FFFE;  mdlC.skew_lead  = 32'hFFFF_FFFE;
            dutC.sk_coinc = 32'hFFFF_FFFF; mdlC.skew_coinc = 32'hFFFF_FFFF;
            dutC.sk_lag = 32'hFFFF_FFFD;   mdlC.skew_lag   = 32'hFFFF_FFFD;
            dutC.sk_other = 32'hFFFF_FFFF; mdlC.skew_other = 32'hFFFF_FFFF;
            for (i = 0; i < 3; i = i + 1) begin st(0, 1, 0, 0); st(1, 0, 0, 0); idle(20); end      // lead x3
            for (i = 0; i < 2; i = i + 1) begin st(1, 1, 0, 0); idle(20); end                      // coinc x2
            for (i = 0; i < 4; i = i + 1) begin st(1, 0, 0, 0); st(0, 1, 0, 0); idle(20); end      // lag x4
            for (i = 0; i < 2; i = i + 1) begin st(1, 0, 0, 0); idle(2); st(0, 1, 0, 0); idle(20); end  // other x2
            x32("SAT lead", a_sl, 32'hFFFF_FFFF); x32("SAT coinc", a_sc, 32'hFFFF_FFFF); x32("SAT lag", a_sg, 32'hFFFF_FFFF); x32("SAT other", a_so, 32'hFFFF_FFFF);
            // lat_cnt = 0xFFFFFFFE rồi hai mẫu: mẫu đầu đưa lat_cnt lên 0xFFFFFFFF, mẫu hai không cập nhật mà đặt obs[2]
            flush_tracking;
            clr_pulse;
            @(negedge clk);
            dutA.lcnt_r = 32'hFFFF_FFFE; mdlA.lat_cnt = 32'hFFFF_FFFE; dutA.lsum_r = 32'd100; mdlA.lat_sum = 32'd100;
            dutB.lcnt_r = 32'hFFFF_FFFE; mdlB.lat_cnt = 32'hFFFF_FFFE; dutB.lsum_r = 32'd100; mdlB.lat_sum = 32'd100;
            dutC.lcnt_r = 32'hFFFF_FFFE; mdlC.lat_cnt = 32'hFFFF_FFFE; dutC.lsum_r = 32'd100; mdlC.lat_sum = 32'd100;
            st(0, 0, 1, 0); idle(4); st(0, 0, 0, 1); idle(20);
            x32("SAT lat_cnt step1", a_lc, 32'hFFFF_FFFF); x32("SAT lat_sum step1", a_ls, 105); x32("SAT obs step1", a_obs, 0);
            st(0, 0, 1, 0); idle(4); st(0, 0, 0, 1); idle(20);
            x32("SAT lat_cnt step2", a_lc, 32'hFFFF_FFFF); x32("SAT lat_sum step2", a_ls, 105); x32("SAT obs step2", a_obs, 3'b100);
            // lat_sum tràn 32 bit: cộng L = 5 vào 0xFFFFFFFC
            clr_pulse;
            @(negedge clk);
            dutA.lcnt_r = 32'd10; mdlA.lat_cnt = 32'd10; dutA.lsum_r = 32'hFFFF_FFFC; mdlA.lat_sum = 32'hFFFF_FFFC;
            dutB.lcnt_r = 32'd10; mdlB.lat_cnt = 32'd10; dutB.lsum_r = 32'hFFFF_FFFC; mdlB.lat_sum = 32'hFFFF_FFFC;
            dutC.lcnt_r = 32'd10; mdlC.lat_cnt = 32'd10; dutC.lsum_r = 32'hFFFF_FFFC; mdlC.lat_sum = 32'hFFFF_FFFC;
            st(0, 0, 1, 0); idle(4); st(0, 0, 0, 1); idle(20);
            x32("SAT sum overflow: cnt unchanged", a_lc, 10); x32("SAT sum overflow: sum unchanged", a_ls, 32'hFFFF_FFFC); x32("SAT sum overflow: obs[2]", a_obs, 3'b100);
            // cộng vừa chạm 0xFFFFFFFF thì chưa tràn: 0xFFFFFFFA + 5 = 0xFFFFFFFF
            clr_pulse;
            @(negedge clk);
            dutA.lcnt_r = 32'd10; mdlA.lat_cnt = 32'd10; dutA.lsum_r = 32'hFFFF_FFFA; mdlA.lat_sum = 32'hFFFF_FFFA;
            dutB.lcnt_r = 32'd10; mdlB.lat_cnt = 32'd10; dutB.lsum_r = 32'hFFFF_FFFA; mdlB.lat_sum = 32'hFFFF_FFFA;
            dutC.lcnt_r = 32'd10; mdlC.lat_cnt = 32'd10; dutC.lsum_r = 32'hFFFF_FFFA; mdlC.lat_sum = 32'hFFFF_FFFA;
            st(0, 0, 1, 0); idle(4); st(0, 0, 0, 1); idle(20);
            x32("SAT sum exact: cnt", a_lc, 11); x32("SAT sum exact: sum", a_ls, 32'hFFFF_FFFF); x32("SAT sum exact: obs", a_obs, 0);
            // win_cnt 16 bit quay vòng (instance A: cửa sổ 32 chu kỳ)
            clr_pulse;
            @(negedge clk);
            dutA.win_cnt_r = 16'hFFFE; mdlA.win_cnt = 16'hFFFE;
            dutB.win_cnt_r = 16'hFFFE; mdlB.win_cnt = 16'hFFFE;
            dutC.win_cnt_r = 16'hFFFE; mdlC.win_cnt = 16'hFFFE;
            for (i = 0; i < 4 * 32 + 5; i = i + 1) st(1, 0, 0, 0);
            x32("SAT win_cnt wraps", a_wc, 2);
            // 300 lệnh đọc liên tục không có dữ liệu: bộ đếm chờ bão hoà ở 255, rồi 300 dữ liệu: 255 ghép + 45 không có lệnh
            flush_tracking;
            clr_pulse; idle(20);
            for (i = 0; i < 300; i = i + 1) st(0, 0, 1, 0);
            for (i = 0; i < 300; i = i + 1) st(0, 0, 0, 1);
            idle(10);
            x32("SAT rd_out: lat_cnt", a_lc, 1); x32("SAT rd_out: L of first", a_lmax, 300); x32("SAT rd_out: obs[1] (45 unsolicited)", a_obs, 3'b010);
            // hàng đợi ghi đầy 7: 10 dữ liệu rồi 10 lệnh (đặc tả không nói phần tử thứ 8 trở đi: đặc trưng hoá hành vi hiện có, mô hình mang đúng kẹp 7 như RTL)
            clr_pulse; idle(20);
            for (i = 0; i < 10; i = i + 1) st(0, 1, 0, 0);
            for (i = 0; i < 10; i = i + 1) st(1, 0, 0, 0);
            idle(20);
            for (i = 0; i < 10; i = i + 1) st(1, 0, 0, 0);
            for (i = 0; i < 10; i = i + 1) st(0, 1, 0, 0);
            idle(20);
            // đồng thời đẩy và bật cùng chu kỳ khi hàng đợi đầy
            for (i = 0; i < 9; i = i + 1) st(0, 1, 0, 0);
            for (i = 0; i < 6; i = i + 1) st(1, 1, 0, 0);
            for (i = 0; i < 9; i = i + 1) st(1, 0, 0, 0);
            idle(25);
        end
    endtask

    // lệnh đọc bị mất: bộ đếm L bão hoà ở 0xFFFF (cần 65.535 chu kỳ liên tục, lệnh đọc mới mỗi 1000 chu kỳ để tránh đồng bộ lại)
    task d_lost;
        begin
            g_en = 1'b1;
            clr_pulse; idle(20);
            st(0, 0, 1, 0);
            for (i = 0; i < 70; i = i + 1) begin idle(999); st(0, 0, 1, 0); end
            for (i = 0; i < 71; i = i + 1) st(0, 0, 0, 1);
            idle(10);
            x32("LOST L saturates at 0xFFFF", a_lmax, 32'hFFFF);
            x32("LOST L saturates (min)", a_lmin, 32'hFFFF);
            x32("LOST cnt", a_lc, 1);
            x32("LOST sum", a_ls, 32'hFFFF);
        end
    endtask

    // ------------------------------------------------------------------ lưu lượng ngẫu nhiên kiểu VFB + DDR3
    // tham số của bộ tạo (đơn vị 1/256 hoặc 1/1024)
    integer p_w, p_r, p_cr, p_dr, skew_max, lat_max_g, p_viol, p_en_off, p_clr, max_open_w, max_open_r;
    integer gnow;
    // FIFO các thời điểm sẵn sàng
    integer wc_at [0:63]; integer wc_h, wc_t;
    integer wd_at [0:63]; integer wd_h, wd_t;
    integer rc_n;                     // số lệnh đọc đang chờ được trình bày
    integer rv_at [0:255]; integer rv_h, rv_t;
    integer last_rv;
    integer en_off_left;
    reg [28:0] a_rand;
    reg [31:0] r;
    integer viol, w_pres, d_pres, r_pres, cmd_done, drain_n;
    reg        o_cmd_en, o_cr, o_we, o_wr, o_wend, o_rv, o_re, o_en, o_clr;
    reg [2:0]  o_cmd;
    reg [28:0] o_addr;
    reg [31:0] o_mask;
    task gen_reset;
        begin
            wc_h = 0; wc_t = 0; wd_h = 0; wd_t = 0; rc_n = 0; rv_h = 0; rv_t = 0; last_rv = -1000; gnow = 0; en_off_left = 0;
        end
    endtask
    task gen_step;
        reg [31:0] rr;
        integer s, sk, unit_open_w;
        begin
            gnow = gnow + 1;
            r = urand(0);
            // tạo đơn vị ghi / đọc
            unit_open_w = (wc_t - wc_h > wd_t - wd_h) ? (wc_t - wc_h) : (wd_t - wd_h);
            if (r[7:0] < p_w && unit_open_w < max_open_w) begin
                s = 0;
                if (skew_max > 0) s = (r[11:8] % (2 * skew_max + 1)) - skew_max;
                wc_at[wc_t % 64] = gnow + ((s > 0) ? s : 0);
                wd_at[wd_t % 64] = gnow + ((s < 0) ? -s : 0);
                wc_t = wc_t + 1; wd_t = wd_t + 1;
            end
            r = urand(0);
            if (r[7:0] < p_r && (rc_n + (rv_t - rv_h)) < max_open_r) rc_n = rc_n + 1;

            // trình bày
            r = urand(0);
            o_cmd = 3'd0; o_cmd_en = 1'b0; o_addr = 29'h000100 + {r[12:3], 3'b000}; o_cr = (r[23:16] < p_cr);
            o_we = 1'b0; o_wr = (r[31:24] < p_dr); o_wend = 1'b0; o_mask = 32'd0; o_rv = 1'b0; o_re = 1'b0;
            viol = 0;
            rr = urand(0);
            if (rr[9:0] < p_viol) viol = 1 + (rr[12:10] % 7);
            w_pres = (wc_h < wc_t) && (wc_at[wc_h % 64] <= gnow);
            d_pres = (wd_h < wd_t) && (wd_at[wd_h % 64] <= gnow);
            r_pres = (rc_n > 0);
            cmd_done = 0;
            if (viol == 1) begin
                // lệnh có mã sai
                o_cmd_en = 1'b1; o_cmd = 3'd2 + (rr[15:13] % 6); cmd_done = 1;
            end else if (w_pres && r_pres) begin
                if (r[0]) begin o_cmd_en = 1'b1; o_cmd = 3'd0; end
                else      begin o_cmd_en = 1'b1; o_cmd = 3'd1; end
            end else if (w_pres) begin o_cmd_en = 1'b1; o_cmd = 3'd0; end
            else if (r_pres)     begin o_cmd_en = 1'b1; o_cmd = 3'd1; end
            if (d_pres) begin o_we = 1'b1; o_wend = 1'b1; end
            // lỗi giao thức khác
            if (viol == 2 && o_cmd_en) o_addr[2:0] = 1 + (rr[15:13] % 7);
            if (viol == 3 && o_cmd_en) o_addr = (rr[16]) ? 29'h0180000 : ((rr[17]) ? 29'h17FFF8 : (29'h0180000 + {rr[28:18], 3'b000}));
            if (viol == 4 && o_we)     o_mask = 32'd1 << rr[20:16];
            if (viol == 4 && !o_we && rr[21]) begin o_mask = 32'hFFFF_0000; end
            if (viol == 5) begin
                if (o_we) o_wend = 1'b0; else o_wend = 1'b1;
            end
            // chấp nhận: lệnh đọc/ghi hợp lệ đã được trình bày và ready
            if (o_cmd_en && o_cmd == 3'd0 && o_cr && viol != 1) begin wc_h = wc_h + 1; end
            if (o_cmd_en && o_cmd == 3'd1 && o_cr && viol != 1) begin
                rc_n = rc_n - 1;
                rr = urand(0);
                sk = gnow + 1 + (rr[7:0] % lat_max_g);
                if (sk <= last_rv) sk = last_rv + 1;
                rv_at[rv_t % 256] = sk; rv_t = rv_t + 1; last_rv = sk;
            end
            if (o_we && o_wr) wd_h = wd_h + 1;
            // dữ liệu đọc trả về
            if (rv_h < rv_t && rv_at[rv_h % 256] == gnow) begin
                o_rv = 1'b1; o_re = 1'b1; rv_h = rv_h + 1;
                if (viol == 6) o_re = 1'b0;
            end else if (viol == 7) begin
                // dữ liệu đọc không có lệnh, hoặc end không có valid
                if (rr[22]) begin o_rv = 1'b1; o_re = rr[23]; end else begin o_re = 1'b1; end
            end
            // en / clr
            if (en_off_left > 0) begin en_off_left = en_off_left - 1; o_en = 1'b0; end
            else begin
                o_en = 1'b1;
                rr = urand(0);
                if (rr[11:0] < p_en_off) en_off_left = 3 + (rr[19:12] % 90);
            end
            rr = urand(0);
            o_clr = (rr[9:0] < p_clr);
        end
    endtask
    task gen_apply;
        begin
            @(negedge clk);
            cmd = o_cmd; cmd_en = o_cmd_en; addr = o_addr; cmd_ready = o_cr; wr_data_en = o_we; wr_data_rdy = o_wr; wr_data_end = o_wend;
            wr_data_mask = o_mask; rd_data_valid = o_rv; rd_data_end = o_re; en = o_en; clr = o_clr;
        end
    endtask
    task run_vfb(input integer ncyc);
        integer q;
        begin
            for (q = 0; q < ncyc; q = q + 1) begin gen_step; gen_apply; end
            // xả: ngừng tạo đơn vị mới, đợi mọi thứ trở về
            p_w = 0; p_r = 0; p_viol = 0; p_clr = 0; p_en_off = 0;
            for (q = 0; q < 400 && (wc_h < wc_t || wd_h < wd_t || rc_n > 0 || rv_h < rv_t); q = q + 1) begin gen_step; gen_apply; end
            idle(25);
        end
    endtask

    // ------------------------------------------------------------------ lưu lượng ngẫu nhiên hoàn toàn (trong giới hạn của mô hình)
    task run_wild(input integer ncyc, input integer pa, input integer pb);
        integer q;
        reg ce, we, wd2, rv2;
        begin
            for (q = 0; q < ncyc; q = q + 1) begin
                r = urand(0);
                o_cmd_en = (r[7:0] < pa);
                o_cmd = (r[11:8] < 4'd13) ? {2'b00, r[12]} : r[15:13];
                o_addr = (r[19:16] < 4'd2) ? (29'h17FFF0 + r[24:20]) : ((r[19:16] < 4'd4) ? {r[28:20], r[19:0]} : (29'h000100 + {r[27:20], 3'b000}));
                o_cr = r[23];
                o_we = (r[31:24] < pb);
                r = urand(0);
                o_wr = r[0];
                o_wend = (r[3:1] == 3'd0) ? ~o_we : o_we;
                o_mask = (r[7:4] == 4'd0) ? (32'd1 << r[12:8]) : 32'd0;
                o_rv = 1'b0; o_re = 1'b0;
                if (ma_ro > 0 && r[18:13] < 6'd12) begin o_rv = 1'b1; o_re = 1'b1; end
                if (r[26:19] == 8'd0) begin o_rv = r[27]; o_re = r[28]; end                // đôi khi không có lệnh / end không khớp
                // giới hạn của mô hình
                if (ma_pn >= 5 && ma_pk == 1) begin o_we = 1'b0; o_wend = 1'b0; end         // đã có nhiều dữ liệu chờ: không thêm dữ liệu
                if (ma_pn >= 5 && ma_pk == 2 && o_cmd == 3'd0) begin o_cmd_en = 1'b0; end  // nhiều lệnh chờ: không thêm lệnh ghi
                if (ma_ro >= 230 && o_cmd == 3'd1) begin o_cmd_en = 1'b0; end
                r = urand(0);
                o_en = (r[7:0] > 8'd10);
                o_clr = (r[17:8] < 10'd5);
                gen_apply;
            end
            idle(30);
        end
    endtask

    integer seg;
    integer vbad;
    initial begin
        gen_reset;
        // C: hằng số mặc định WIN_LOG2 = 26 (độ rộng của bộ đếm cửa sổ)
        #1;
        c1("C default window width", $bits(dutC.win_t), 26);
        c1("A window width", $bits(dutA.win_t), 5);
        c1("power-up flags", a_flags, 0);
        c1("power-up lat_min", a_lmin, 32'hFFFF);

        idle(5);
        d_skew;
        d_flags;
        d_obs_lat;
        d_en_clr;
        d_window;
        d_sat;
        if (!$test$plusargs("QUICK")) d_lost;

        // lưu lượng kiểu VFB: nhiều bộ tham số
        g_en = 1'b1;
        // 1: kịch bản bình thường, độ lệch 0..1
        p_w = 90; p_r = 60; p_cr = 230; p_dr = 230; skew_max = 1; lat_max_g = 12; p_viol = 0; p_en_off = 0; p_clr = 0; max_open_w = 3; max_open_r = 8;
        gen_reset; run_vfb(6000);
        // 2: độ lệch -3..+3, ready/rdy thấp, độ trễ lớn, tiêm lỗi, en tắt bật, clr
        p_w = 120; p_r = 90; p_cr = 160; p_dr = 140; skew_max = 3; lat_max_g = 40; p_viol = 20; p_en_off = 40; p_clr = 6; max_open_w = 4; max_open_r = 20;
        gen_reset; run_vfb($test$plusargs("QUICK") ? 15000 : 60000);
        // 3: giao dịch rất dày (mỗi chu kỳ), độ trễ 1..4
        p_w = 255; p_r = 255; p_cr = 255; p_dr = 255; skew_max = 2; lat_max_g = 4; p_viol = 8; p_en_off = 10; p_clr = 3; max_open_w = 5; max_open_r = 30;
        gen_reset; run_vfb($test$plusargs("QUICK") ? 10000 : 40000);
        // 4: thưa (khe dài làm đồng bộ lại), độ trễ đến 200
        p_w = 6; p_r = 5; p_cr = 120; p_dr = 120; skew_max = 3; lat_max_g = 200; p_viol = 30; p_en_off = 20; p_clr = 2; max_open_w = 2; max_open_r = 6;
        gen_reset; run_vfb($test$plusargs("QUICK") ? 15000 : 60000);
        // 5: độ lệch lớn (đến 3) và đọc dày, đọc đang chờ nhiều
        p_w = 200; p_r = 220; p_cr = 90; p_dr = 90; skew_max = 3; lat_max_g = 80; p_viol = 15; p_en_off = 0; p_clr = 1; max_open_w = 6; max_open_r = 60;
        gen_reset; run_vfb($test$plusargs("QUICK") ? 8000 : 30000);

        // lưu lượng hoàn toàn ngẫu nhiên (trong giới hạn)
        clr_pulse;
        for (seg = 0; seg < ($test$plusargs("QUICK") ? 4 : 12); seg = seg + 1)
            run_wild(10000, 40 + 20 * (seg % 5), 40 + 25 * (seg % 4));
        idle(40);

        // ---- kết quả
        vbad = 0;
        if (mdlA.cv_coinc < 500 || mdlA.cv_lead < 200 || mdlA.cv_lag < 200 || mdlA.cv_other < 200 || mdlA.cv_lat < 500 || mdlA.cv_win < 200 ||
            mdlA.cv_unsol < 20 || mdlA.cv_lost < 1 || mdlA.cv_drop < 20 ||
            mdlA.cv_flag[0] < 20 || mdlA.cv_flag[1] < 20 || mdlA.cv_flag[2] < 20 || mdlA.cv_flag[3] < 20 || mdlA.cv_flag[4] < 20 || mdlA.cv_flag[5] < 20) begin
            vbad = 1;
            $display("coverage too low: coinc=%0d lead=%0d lag=%0d other=%0d lat=%0d win=%0d unsol=%0d lost=%0d drop=%0d flags=%0d/%0d/%0d/%0d/%0d/%0d",
                     mdlA.cv_coinc, mdlA.cv_lead, mdlA.cv_lag, mdlA.cv_other, mdlA.cv_lat, mdlA.cv_win, mdlA.cv_unsol, mdlA.cv_lost, mdlA.cv_drop,
                     mdlA.cv_flag[0], mdlA.cv_flag[1], mdlA.cv_flag[2], mdlA.cv_flag[3], mdlA.cv_flag[4], mdlA.cv_flag[5]);
        end
        if (errors == 0 && vbad == 0)
            $display("TB_VID_DDR_MON: PASS checks=%0d errors=0 (coinc=%0d lead=%0d lag=%0d other=%0d lat samples=%0d windows=%0d)", checks,
                     mdlA.cv_coinc, mdlA.cv_lead, mdlA.cv_lag, mdlA.cv_other, mdlA.cv_lat, mdlA.cv_win);
        else $display("TB_VID_DDR_MON: FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end

    initial begin
        #(32'd30_000_000);                  // 30 ms mô phỏng (bài chạy xong ở khoảng 4 ms, 1 ms với +QUICK)
        $display("TB_VID_DDR_MON: FAIL watchdog");
        $finish;
    end
endmodule
