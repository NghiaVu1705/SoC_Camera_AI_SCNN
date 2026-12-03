`timescale 1ns/1ps
// tb_ddr_shell_min - testbench tự kiểm của biến thể MIN của bộ tuần tự DDR3 (eits_ddr_seq_min) và của vỏ eits_ddr3_exact_shell chứa nó (ARCH_fast 4.3).
//
// Hai phần:
//  1. seq_case: eits_ddr_seq_min với tham số thời gian rút ngắn (ba bộ tham số) và với hằng số THẬT (mặc định, 50 MHz: PLL_RESET 256 nhịp, lock 100.000 mẫu, timeout 2.500.000
//     và 12.500.000 nhịp). Mỗi instance có một MÔ HÌNH THAM CHIẾU theo bảng FSM của header (seq_model: HOLD, PLL_RESET, LOCK_WAIT, CORE_RELEASE, CALIB_WAIT, RUN, các nguyên nhân
//     khởi động lại 2, 3, 5, 7, 0xA và các bit chi tiết) được so với MỌI đầu ra ở mọi chu kỳ ref_clk (và các đầu ra miền ddr_clk ở mọi chu kỳ ddr_clk).
//     Kích thích: glitch của lock (rộng một chu kỳ / hẹp hơn một chu kỳ, trước / đúng / sau điểm đạt chuẩn), mất lock ở CORE, CALIB, RUN, timeout lock và timeout hiệu chỉnh,
//     mất hiệu chỉnh, hiệu chỉnh "cũ" (đã cao lúc nhả reset lõi), ddr_rst và pll_stop phát xung (kể cả xung ngắn một chu kỳ ddr_clk), w1c, reset hệ thống bất đồng bộ ở mọi trạng thái,
//     mã trạng thái bất hợp lệ (gán trực tiếp vào state), và môi trường PLL/DDR3 phản ứng với độ trễ ngẫu nhiên, lock chập chờn, hỗn loạn hoàn toàn.
//     Có kèm kiểm tính toán tay độc lập với mô hình: độ dài mỗi trạng thái theo hằng số của header (PLL_RESET = T+1 nhịp; CORE_RELEASE đúng một nhịp; RUN sau 3 nhịp kể từ
//     khi init_calib_complete thấy mức cao; ddr_resetn nhả đúng sau 3 cạnh ddr_clk; nguồn reset chung đúng sau 3 cạnh ref_clk; timeout lock = T+1 nhịp; ...). Với hằng số thật: lõi DDR3
//     nhận generated_core_resetn ở cạnh E0 + 100.001 (E0 = cạnh đầu tiên thấy lock cao), timeout lock 2.500.000 nhịp (T + 1, T = 2.499.999). (Timeout lock thật 2,5 triệu nhịp và timeout hiệu chỉnh thật 12,5 triệu nhịp chỉ chạy khi có +LONG; +NOREAL bỏ cả instance hằng số thật.)
//  2. shell_wiring_case: eits_ddr3_exact_shell với mô hình thay thế của Gowin_PLL và EITS_DDR3_HYNIX_400M (sim/models/unit_*.v): mọi cổng native UI, chân DDR3, clock và các
//     tín hiệu quan sát nối đúng cổng của lõi (600 vector ngẫu nhiên hai chiều), ddr_addr[15] = 0, enclk0/1 = 1, enclk2 = pll_stop, reset của PLL = pll_reset, rst_n của lõi =
//     generated_core_resetn, các đầu ra tắt (restart_req_ready, adapter_diag_*) bằng 0, cộng một lần chạy tới RUN qua vỏ.
// Chạy: sim/run_vid_unit.sh OUT ddr_shell_min      In "TB_DDR_SHELL_MIN: PASS checks=N errors=0" hoặc FAIL.

// ====================================================================================================================================
module seq_model #(
    parameter integer PR = 255,
    parameter integer LH = 99999,
    parameter integer LT = 2499999,
    parameter integer CT = 12499999
) (
    input  wire ref_clk,
    input  wire sys_rstn,
    input  wire ddr_clk,
    input  wire lock_raw,
    input  wire pll_stop,
    input  wire ddr_rst,
    input  wire calib_raw,
    input  wire w1c_ref,
    input  wire w1c_ddr,
    output reg  pll_reset,
    output reg  core,
    output reg  ddr_resetn,
    output reg  com,
    output reg  ready,
    output reg  [3:0] state,
    output reg  sticky,
    output reg  [3:0] cause,
    output reg  [7:0] detail
);
    integer st, timer, lcnt, cs;
    reg l1, l2, c1, c2, runq, coreq, pllr;
    reg [2:0] rel, comp;
    reg cs1, cs2, seen_rst, seen_stop;
    reg [1:0] o1, o2;
    integer evst;
    reg multi, stale;
    // độ phủ
    integer cv_cause [0:15];
    integer cv_cause_state [0:15];
    integer cv_run, cv_restart;
    integer q;
    initial begin
        for (q = 0; q < 16; q = q + 1) begin cv_cause[q] = 0; cv_cause_state[q] = 0; end
        cv_run = 0; cv_restart = 0;
        st = 0; timer = 0; lcnt = 0; cs = 0; l1 = 0; l2 = 0; c1 = 0; c2 = 0; runq = 0; coreq = 0; pllr = 1; rel = 0; comp = 0; cs1 = 0; cs2 = 0;
        seen_rst = 0; seen_stop = 0; o1 = 0; o2 = 0; evst = 0; multi = 0; stale = 0;
        publish;
    end
    task publish;
        begin
            pll_reset = pllr; core = coreq; ddr_resetn = rel[2]; com = comp[2]; ready = runq; state = st; sticky = (cs != 0); cause = cs;
            detail = {evst[3:0], multi, stale, o2[1], o2[0]};
        end
    endtask
    task async_reset;
        begin
            st = 0; timer = 0; lcnt = 0; cs = 0; l1 = 0; l2 = 0; c1 = 0; c2 = 0; runq = 0; coreq = 0; pllr = 1; rel = 0; comp = 0; cs1 = 0; cs2 = 0;
            seen_rst = 0; seen_stop = 0; o1 = 0; o2 = 0; evst = 0; multi = 0; stale = 0;
            publish;
        end
    endtask
    always @(negedge sys_rstn) async_reset;

    integer nxt, evc, lock_ok, calib_ok, timed, ev;
    reg run_pre, rel2_pre;
    always @(posedge ref_clk) if (sys_rstn) begin
        lock_ok = l2; calib_ok = c2; run_pre = runq;
        nxt = st; ev = 0; evc = 0;
        case (st)
            0: nxt = 1;
            1: if (timer == PR) nxt = 2;
            2: begin
                if (lock_ok && lcnt == LH) nxt = 4;
                else if (timer == LT) begin nxt = 1; ev = 1; evc = 2; end
            end
            4: begin
                if (!lock_ok) begin nxt = 1; ev = 1; evc = 3; end else nxt = 5;
            end
            5: begin
                if (!lock_ok) begin nxt = 1; ev = 1; evc = 3; end
                else if (calib_ok) nxt = 7;
                else if (timer == CT) begin nxt = 1; ev = 1; evc = 5; end
            end
            7: begin
                if (!lock_ok) begin nxt = 1; ev = 1; evc = 3; end
                else if (!calib_ok) begin nxt = 1; ev = 1; evc = 7; end
            end
            default: begin nxt = 1; ev = 1; evc = 10; end
        endcase
        timed = (st == 1) || (st == 2) || (st == 5);
        // đồng bộ hoá lock / calib (giá trị của chân ở cạnh này)
        // thứ tự: dùng giá trị cũ của l1/c1 cho tầng hai
        if (ev) begin cv_cause[evc] = cv_cause[evc] + 1; cv_cause_state[evc] = cv_cause_state[evc] | (1 << ((st > 15) ? 15 : st)); cv_restart = cv_restart + 1; end
        // chẩn đoán
        if (ev && (cs == 0 || w1c_ref)) begin cs = evc; evst = st; multi = 0; end
        else if (ev) multi = 1;
        else if (w1c_ref) begin cs = 0; evst = 0; multi = 0; end
        if (w1c_ref) stale = 0;
        else if (st == 4 && calib_ok) stale = 1;
        // bộ đếm
        if (nxt != st) timer = 0; else if (timed) timer = timer + 1;
        if (st != 2) lcnt = 0;
        else if (!lock_ok || lcnt == LH) lcnt = 0;
        else lcnt = lcnt + 1;
        // đầu ra đăng ký theo trạng thái kế tiếp
        pllr  = (nxt == 0) || (nxt == 1);
        coreq = (nxt == 4) || (nxt == 5) || (nxt == 7);
        runq  = (nxt == 7);
        if (nxt == 7 && st != 7) cv_run = cv_run + 1;
        st = nxt;
        // 2-FF
        l2 = l1; l1 = lock_raw; c2 = c1; c1 = calib_raw;
        // ống nhả miền ref và quan sát đồng bộ vào miền ref
        if (run_pre) comp = {comp[1:0], 1'b1}; else comp = 3'b000;
        o2 = o1; o1 = {seen_stop, seen_rst};
        if (!runq) begin rel = 3'b000; comp = 3'b000; end
        publish;
    end

    always @(posedge ddr_clk) if (sys_rstn) begin
        rel2_pre = rel[2];
        if (runq) rel = {rel[1:0], 1'b1};
        if (w1c_ddr) begin seen_rst = 0; seen_stop = 0; end
        else begin
            if (cs2 && ddr_rst) seen_rst = 1;
            if (rel2_pre && !pll_stop) seen_stop = 1;
        end
        cs2 = cs1; cs1 = coreq;
        publish;
    end
endmodule

// ====================================================================================================================================
module seq_case #(
    parameter integer PR   = 3,
    parameter integer LH   = 5,
    parameter integer LT   = 40,
    parameter integer CT   = 60,
    parameter integer REAL = 0,       // 1: DUT với hằng số mặc định (thật)
    parameter integer SEED = 1,
    parameter integer NFUZZ = 6000
) (
    input  wire        ref_clk,
    input  wire        ddr_clk,
    output reg         done,
    output reg  [31:0] checks,
    output reg  [31:0] errors,
    output reg  [31:0] covbad
);
    reg sys_rstn = 1'b0;
    reg lock_raw = 1'b0, calib_raw = 1'b0, pll_stop_in = 1'b1, ddr_rst_in = 1'b0, w1c_ref = 1'b0, w1c_ddr = 1'b0;
    wire pll_reset, pll_enclk2, core_rstn, ddr_resetn, fresh, fab, mpll, cnn_c, cnn_r, shell_ready, qual, vfa, sticky;
    wire [3:0] state, cause;
    wire [7:0] detail;

    generate
        if (REAL != 0) begin : g_d
            eits_ddr_seq_min dut (
                .ref_clk_50m(ref_clk), .system_resetn(sys_rstn), .ddr_clk(ddr_clk), .raw_pll_lock_async(lock_raw),
                .generated_pll_stop(pll_stop_in), .generated_ddr_rst(ddr_rst_in), .generated_calib_complete(calib_raw),
                .diag_w1c_ref(w1c_ref), .diag_w1c_ddr(w1c_ddr),
                .pll_reset(pll_reset), .pll_enclk2(pll_enclk2), .generated_core_resetn(core_rstn), .ddr_resetn(ddr_resetn),
                .fresh_calib_valid_ddr(fresh), .ddr_fabric_epoch_resetn_src(fab), .main_pll_epoch_resetn_src(mpll),
                .cnn_common_resetn_src(cnn_c), .cnn_resetn(cnn_r), .shell_ready(shell_ready), .qualified_pll_lock(qual),
                .vendor_fault_armed(vfa), .shell_state(state), .shell_diag_sticky_ref(sticky), .shell_diag_cause_ref(cause),
                .shell_diag_detail_ref(detail));
        end else begin : g_p
            eits_ddr_seq_min #(.T_PLLRST_LAST(PR), .T_LOCK_HIGH_LAST(LH), .T_LOCK_TO_LAST(LT), .T_CALIB_TO_LAST(CT)) dut (
                .ref_clk_50m(ref_clk), .system_resetn(sys_rstn), .ddr_clk(ddr_clk), .raw_pll_lock_async(lock_raw),
                .generated_pll_stop(pll_stop_in), .generated_ddr_rst(ddr_rst_in), .generated_calib_complete(calib_raw),
                .diag_w1c_ref(w1c_ref), .diag_w1c_ddr(w1c_ddr),
                .pll_reset(pll_reset), .pll_enclk2(pll_enclk2), .generated_core_resetn(core_rstn), .ddr_resetn(ddr_resetn),
                .fresh_calib_valid_ddr(fresh), .ddr_fabric_epoch_resetn_src(fab), .main_pll_epoch_resetn_src(mpll),
                .cnn_common_resetn_src(cnn_c), .cnn_resetn(cnn_r), .shell_ready(shell_ready), .qualified_pll_lock(qual),
                .vendor_fault_armed(vfa), .shell_state(state), .shell_diag_sticky_ref(sticky), .shell_diag_cause_ref(cause),
                .shell_diag_detail_ref(detail));
        end
    endgenerate

    wire        m_pll_reset, m_core, m_ddr_resetn, m_com, m_ready, m_sticky;
    wire [3:0]  m_state, m_cause;
    wire [7:0]  m_detail;
    seq_model #(.PR((REAL != 0) ? 255 : PR), .LH((REAL != 0) ? 99999 : LH), .LT((REAL != 0) ? 2499999 : LT), .CT((REAL != 0) ? 12499999 : CT)) mdl (
        .ref_clk(ref_clk), .sys_rstn(sys_rstn), .ddr_clk(ddr_clk), .lock_raw(lock_raw), .pll_stop(pll_stop_in), .ddr_rst(ddr_rst_in),
        .calib_raw(calib_raw), .w1c_ref(w1c_ref), .w1c_ddr(w1c_ddr),
        .pll_reset(m_pll_reset), .core(m_core), .ddr_resetn(m_ddr_resetn), .com(m_com), .ready(m_ready), .state(m_state), .sticky(m_sticky),
        .cause(m_cause), .detail(m_detail));

    initial begin done = 1'b0; checks = 0; errors = 0; covbad = 0; end

    // ------------------------------------------------------------------ so sánh
    task c1x(input [255:0] name, input [31:0] got, input [31:0] exp);
        begin
            checks = checks + 1;
            if (got !== exp) begin
                errors = errors + 1;
                if (errors < 25) $display("MISMATCH seq(PR=%0d LH=%0d REAL=%0d) %0s got=%h exp=%h t=%0t", PR, LH, REAL, name, got, exp, $time);
            end
        end
    endtask
    // so sánh nhanh bằng một vector rộng; chỉ khi lệch mới in từng trường
    wire [45:0] dut_v = {pll_reset, core_rstn, state, shell_ready, qual, mpll, fab, cnn_c, sticky, cause, detail, ddr_resetn, fresh, cnn_r, vfa, pll_enclk2};
    wire [45:0] exp_v = {m_pll_reset, m_core, m_state, m_ready, m_core, m_core, m_com, m_com, m_sticky, m_cause, m_detail, m_ddr_resetn, m_ddr_resetn, m_ddr_resetn, m_ddr_resetn, pll_stop_in};
    task cmp_ref;
        begin
            checks = checks + 1;
            if (dut_v !== exp_v) begin
                c1x("pll_reset", pll_reset, m_pll_reset);
                c1x("core_resetn", core_rstn, m_core);
                c1x("shell_state", state, m_state);
                c1x("shell_ready", shell_ready, m_ready);
                c1x("qualified_lock", qual, m_core);
                c1x("main_pll_epoch", mpll, m_core);
                c1x("fabric_epoch", fab, m_com);
                c1x("cnn_common", cnn_c, m_com);
                c1x("sticky", sticky, m_sticky);
                c1x("cause", cause, m_cause);
                c1x("detail", detail, m_detail);
                c1x("ddr_resetn(ref)", ddr_resetn, m_ddr_resetn);
                c1x("fresh(ref)", fresh, m_ddr_resetn);
                c1x("cnn_resetn(ref)", cnn_r, m_ddr_resetn);
                c1x("vendor_fault_armed(ref)", vfa, m_ddr_resetn);
                c1x("pll_enclk2", pll_enclk2, pll_stop_in);
            end
        end
    endtask
    always @(posedge ref_clk) begin #1; cmp_ref; end
    always @(posedge ddr_clk) begin
        #1;
        checks = checks + 1;
        if ({ddr_resetn, fresh, cnn_r, vfa} !== {4{m_ddr_resetn}}) begin
            c1x("ddr_resetn", ddr_resetn, m_ddr_resetn);
            c1x("fresh", fresh, m_ddr_resetn);
            c1x("cnn_resetn", cnn_r, m_ddr_resetn);
            c1x("vendor_fault_armed", vfa, m_ddr_resetn);
        end
    end
    always @(negedge sys_rstn) begin #1; cmp_ref; end

    // ------------------------------------------------------------------ PRNG và tiện ích
    reg [31:0] rs;
    function [31:0] urand(input integer dummy);
        begin rs = rs ^ (rs << 13); rs = rs ^ (rs >> 17); rs = rs ^ (rs << 5); urand = rs; end
    endfunction
    task ec(input integer n); begin repeat (n) @(posedge ref_clk); end endtask       // n cạnh lên ref_clk
    task at_off(input real off); begin @(posedge ref_clk); #(off); end endtask         // sau cạnh ref_clk kế tiếp off ns (13,5 an toàn với cả ddr_clk)

    // ------------------------------------------------------------------ môi trường PLL/DDR3 phản ứng
    reg    env_on = 1'b0;
    integer env_lock_delay = 10, env_calib_delay = 8;
    reg    env_lock_en = 1'b1, env_calib_en = 1'b1;
    integer env_lt = 0, env_ct = 0;
    integer env_glitch = 0;            // xác suất (1/1024) mỗi chu kỳ để lock tụt một chu kỳ
    integer env_calib_glitch = 0;
    integer env_pulse = 0;             // xác suất (1/1024) phát xung ddr_rst / pll_stop
    integer env_w1c = 0;
    integer env_rst = 0;               // xác suất (1/4096) reset hệ thống
    reg [31:0] er;
    always @(posedge ref_clk) if (env_on) begin
        #13.5;
        er = urand(0);
        if (!sys_rstn) begin lock_raw = 1'b0; calib_raw = 1'b0; env_lt = 0; env_ct = 0; end
        else begin
            if (pll_reset) begin lock_raw = 1'b0; env_lt = 0; end
            else begin
                env_lt = env_lt + 1;
                if (env_lock_en && env_lt >= env_lock_delay) lock_raw = 1'b1;
            end
            if (!core_rstn || !lock_raw) begin calib_raw = 1'b0; env_ct = 0; end
            else begin
                env_ct = env_ct + 1;
                if (env_calib_en && env_ct >= env_calib_delay) calib_raw = 1'b1;
            end
            if (lock_raw && er[9:0] < env_glitch) begin
                // lock tụt: một chu kỳ hoặc dài hơn, hoặc rất hẹp (không có cạnh nào thấy)
                case (er[11:10])
                    0: begin lock_raw = 1'b0; #3; lock_raw = 1'b1; end                // hẹp 3 ns: không cạnh ref_clk nào thấy
                    1: begin lock_raw = 1'b0; #20; lock_raw = 1'b1; end               // đúng một cạnh ref_clk thấy mức thấp
                    2: begin lock_raw = 1'b0; #50; lock_raw = 1'b1; end
                    default: begin lock_raw = 1'b0; end                               // mất lock cho tới khi PLL reset
                endcase
            end
            if (calib_raw && er[19:10] < env_calib_glitch) begin
                case (er[21:20])
                    0: begin calib_raw = 1'b0; #3; calib_raw = 1'b1; end
                    1: begin calib_raw = 1'b0; #20; calib_raw = 1'b1; end
                    default: calib_raw = 1'b0;
                endcase
            end
            if (er[29:20] < env_pulse) begin
                if (er[30]) begin ddr_rst_in = 1'b1; #(3 + 8 * er[31]); ddr_rst_in = 1'b0; end
                else        begin pll_stop_in = 1'b0; #(3 + 8 * er[31]); pll_stop_in = 1'b1; end
            end
            if (er[15:6] < env_w1c) begin
                if (er[16]) begin w1c_ref = 1'b1; #20; w1c_ref = 1'b0; end
                else        begin w1c_ddr = 1'b1; #10; w1c_ddr = 1'b0; end
            end
        end
    end
    // reset hệ thống ngẫu nhiên (môi trường)
    always @(posedge ref_clk) if (env_on && env_rst != 0) begin
        #6.5;
        if (urand(0) % 4096 < env_rst) begin sys_rstn = 1'b0; #(25 + (urand(0) % 80)); sys_rstn = 1'b1; end
    end

    // ------------------------------------------------------------------ đo thời gian độc lập (tính tay theo header)
    integer tick = 0;                    // số cạnh ref_clk
    integer t_enter [0:15];
    integer prev_state_obs = 0;
    integer ddr_tick = 0;
    integer t_run_ddr = -1, t_run_ref = -1;
    always @(posedge ref_clk) tick = tick + 1;
    always @(posedge ddr_clk) ddr_tick = ddr_tick + 1;

    // ------------------------------------------------------------------ kịch bản
    integer i, j, k, wait_n;
    integer d_pr, d_core, run_edge, calib_first, enter_lock, lock_first_edge, core_edge;
    integer ref_at_run, ddr_at_run;
    reg [31:0] r;
    task expect_eq(input [255:0] name, input [31:0] got, input [31:0] exp);
        begin
            checks = checks + 1;
            if (got !== exp) begin
                errors = errors + 1;
                $display("MISMATCH seq(hand)(PR=%0d LH=%0d REAL=%0d) %0s got=%0d exp=%0d t=%0t", PR, LH, REAL, name, got, exp, $time);
            end
        end
    endtask
    // chờ shell_state == s sau một cạnh ref_clk (tối đa maxn cạnh); trả về số cạnh đã chờ qua biến wait_n
    task wait_state(input [3:0] s, input integer maxn);
        begin
            wait_n = 0;
            while (state !== s && wait_n < maxn) begin @(posedge ref_clk); #1; wait_n = wait_n + 1; end
        end
    endtask

    // chạy một lần khởi động sạch và đo thời gian
    task clean_boot(input integer lock_after, input integer calib_after);
        integer n_pr, n_core, e0, base;
        begin
            env_on = 1'b0;
            sys_rstn = 1'b0; lock_raw = 1'b0; calib_raw = 1'b0; pll_stop_in = 1'b1; ddr_rst_in = 1'b0; w1c_ref = 1'b0; w1c_ddr = 1'b0;
            ec(3); #13.5;
            // nhả reset hệ thống: sau đúng một cạnh sang PLL_RESET (state 0 -> 1)
            sys_rstn = 1'b1;
            @(posedge ref_clk); #1;
            expect_eq("HOLD lasts one edge: state after first edge", state, 4'd1);
            // PLL_RESET kéo dài PR + 1 nhịp (bộ đếm 0..PR): đếm số mẫu sau cạnh có state == 1
            n_pr = 1;
            while (state === 4'd1 && n_pr < 400) begin @(posedge ref_clk); #1; if (state === 4'd1) n_pr = n_pr + 1; end
            expect_eq("PLL_RESET duration (edges)", n_pr, ((REAL != 0) ? 255 : PR) + 1);
            expect_eq("state after PLL_RESET", state, 4'd2);
            expect_eq("pll_reset low in LOCK_WAIT", pll_reset, 1'b0);
            // lock lên lock_after cạnh sau khi vào LOCK_WAIT (lock_after = 0: đã cao từ trước, set ngay bây giờ)
            enter_lock = tick;
            repeat (lock_after) @(posedge ref_clk);
            #13.5;
            lock_raw = 1'b1;
            lock_first_edge = tick + 1;                              // cạnh ref_clk kế tiếp là cạnh đầu tiên thấy lock cao (E0)
            // chờ generated_core_resetn lên
            wait_n = 0;
            while (core_rstn !== 1'b1 && wait_n < ((REAL != 0) ? 200000 : (LT + LH + 100))) begin @(posedge ref_clk); #1; wait_n = wait_n + 1; end
            core_edge = tick;
            expect_eq("state at core release", state, 4'd4);
            // độc lập: lõi nhận rst_n sau (LH + 1) cạnh có mẫu lock đã đồng bộ cao liên tiếp; mẫu đồng bộ đầu tiên là E2 (hai cạnh cho 2-FF)
            // E0 = lock_first_edge, thành công ở cạnh E0 + 2 + LH nếu trạng thái đã là LOCK_WAIT từ trước
            base = lock_first_edge + 2 + ((REAL != 0) ? 99999 : LH);
            if (enter_lock + ((REAL != 0) ? 99999 : LH) + 1 > base) base = enter_lock + ((REAL != 0) ? 99999 : LH) + 1;
            expect_eq("core release edge", core_edge, base);
            // CORE_RELEASE đúng một nhịp rồi sang CALIB_WAIT
            @(posedge ref_clk); #1;
            expect_eq("CALIB_WAIT after one edge of CORE_RELEASE", state, 4'd5);
            expect_eq("core resetn stays high in CALIB_WAIT", core_rstn, 1'b1);
            // init_calib_complete lên calib_after cạnh sau
            repeat (calib_after) @(posedge ref_clk);
            #13.5;
            calib_raw = 1'b1;
            calib_first = tick + 1;                                  // E0' của hiệu chỉnh
            wait_n = 0;
            while (state !== 4'd7 && wait_n < 40) begin @(posedge ref_clk); #1; wait_n = wait_n + 1; end
            run_edge = tick;
            expect_eq("RUN reached 3 edges after the first edge that sees calib high", run_edge, calib_first + 2);
            ref_at_run = tick;
            ddr_at_run = ddr_tick;
            // ống nhả: ddr_resetn lên đúng sau 3 cạnh ddr_clk, nguồn reset chung đúng sau 3 cạnh ref_clk kể từ khi vào RUN
            expect_eq("ddr_resetn low right after RUN", ddr_resetn, 1'b0);
            wait_n = 0;
            while (ddr_resetn !== 1'b1 && wait_n < 20) begin @(posedge ddr_clk); #1; wait_n = wait_n + 1; end
            expect_eq("ddr_resetn rises after 3 ddr_clk edges", ddr_tick - ddr_at_run, 3);
            expect_eq("fresh_calib_valid_ddr equals ddr_resetn", fresh, ddr_resetn);
            wait_n = 0;
            while (fab !== 1'b1 && wait_n < 20) begin @(posedge ref_clk); #1; wait_n = wait_n + 1; end
            expect_eq("common reset rises after 3 ref_clk edges", tick - ref_at_run, 3);
            expect_eq("shell_ready in RUN", shell_ready, 1'b1);
            expect_eq("qualified lock in RUN", qual, 1'b1);
            expect_eq("no cause after a clean boot", cause, 4'd0);
            expect_eq("sticky clear after a clean boot", sticky, 1'b0);
            expect_eq("detail clear after a clean boot", detail, 8'd0);
        end
    endtask

    // lock không bao giờ lên: LOCK_WAIT kéo dài đúng LT + 1 nhịp rồi PLL_RESET với nguyên nhân 2
    task lock_timeout_test;
        integer n;
        begin
            env_on = 1'b0;
            sys_rstn = 1'b0; lock_raw = 1'b0; calib_raw = 1'b0; ec(3); #13.5;
            sys_rstn = 1'b1;
            wait_state(4'd2, 1000);
            n = 1;
            while (state === 4'd2 && n < ((REAL != 0) ? 2600000 : (3 * LT + 100))) begin @(posedge ref_clk); #1; if (state === 4'd2) n = n + 1; end
            expect_eq("LOCK_WAIT timeout duration (edges)", n, ((REAL != 0) ? 2499999 : LT) + 1);
            expect_eq("state after lock timeout", state, 4'd1);
            expect_eq("cause lock timeout", cause, 4'd2);
            expect_eq("detail[7:4] = LOCK_WAIT", detail[7:4], 4'd2);
        end
    endtask

    integer cyc_ct;
    task calib_timeout_test;
        integer n;
        begin
            env_on = 1'b0;
            sys_rstn = 1'b0; lock_raw = 1'b0; calib_raw = 1'b0; ec(3); #13.5;
            sys_rstn = 1'b1;
            wait_state(4'd2, 1000);
            #13.5; lock_raw = 1'b1;
            wait_state(4'd5, (REAL != 0) ? 200000 : (LT + LH + 200));
            n = 1;
            while (state === 4'd5 && n < ((REAL != 0) ? 13000000 : (3 * CT + 100))) begin @(posedge ref_clk); #1; if (state === 4'd5) n = n + 1; end
            expect_eq("CALIB_WAIT timeout duration (edges)", n, ((REAL != 0) ? 12499999 : CT) + 1);
            expect_eq("state after calib timeout", state, 4'd1);
            expect_eq("cause calib timeout", cause, 4'd5);
            expect_eq("detail[7:4] = CALIB_WAIT", detail[7:4], 4'd5);
        end
    endtask

    // lock glitch trong LOCK_WAIT: không có sự kiện khởi động lại; thời điểm qua chuẩn bị đẩy lùi
    task glitch_lock_test(input integer pos, input integer kind);
        integer n;
        begin
            env_on = 1'b0;
            sys_rstn = 1'b0; lock_raw = 1'b0; calib_raw = 1'b0; pll_stop_in = 1'b1; ec(3); #13.5;
            sys_rstn = 1'b1;
            wait_state(4'd2, 1000);
            #13.5; lock_raw = 1'b1;
            // chờ pos cạnh rồi đặt glitch
            ec(pos);
            case (kind)
                0: begin #6; lock_raw = 1'b0; #3; lock_raw = 1'b1; end         // hẹp, không cạnh nào thấy
                1: begin #6; lock_raw = 1'b0; #20; lock_raw = 1'b1; end        // đúng một cạnh thấy mức thấp
                default: begin #6; lock_raw = 1'b0; ec(3); #4; lock_raw = 1'b1; end
            endcase
            ec(LH + 12);                                  // đủ để cả việc đếm lại lẫn mất lock (nếu có) được xử lý, chưa tới timeout lock / hiệu chỉnh
            // lock thấp được thấy bởi cạnh E_pos (E0 là cạnh đầu tiên thấy lock cao); mẫu đồng bộ thấp tới tầng hai ở cạnh E_(pos+2); mẫu đạt chuẩn là cạnh E_(2+LH).
            // pos <= LH: trước điểm đạt chuẩn -> chỉ đếm lại, KHÔNG có sự kiện; pos >= LH + 1: lúc đó đã ở CORE_RELEASE / CALIB_WAIT -> mất lock (nguyên nhân 3);
            // kiểu 0 (hẹp hơn một chu kỳ, không cạnh nào thấy) không bao giờ có tác dụng
            expect_eq("glitch in LOCK_WAIT: restart cause", cause, (kind != 0 && pos >= LH + 1) ? 4'd3 : 4'd0);
            if (kind != 0 && pos == LH + 1) expect_eq("loss exactly at the CORE_RELEASE edge: detail[7:4]", detail[7:4], 4'd4);
            if (kind != 0 && pos == LH + 2) expect_eq("loss one edge after the CORE_RELEASE edge (CALIB_WAIT): detail[7:4]", detail[7:4], 4'd5);
            wait_state(4'd5, 400);
            expect_eq("glitch in LOCK_WAIT: reaches CALIB_WAIT again or still", state, 4'd5);
        end
    endtask

    // trễ lớn nhất không gây timeout: lock phải được thấy (đồng bộ hai cạnh) và đạt chuẩn LH + 1 mẫu trong LT + 1 nhịp; hiệu chỉnh trong CT + 1 nhịp
    function integer clip_lock(input integer v);
        begin clip_lock = (v > LT - LH - 3) ? ((LT - LH - 3 < 0) ? 0 : (LT - LH - 3)) : v; end
    endfunction
    function integer clip_calib(input integer v);
        begin clip_calib = (v > CT - 5) ? ((CT - 5 < 0) ? 0 : (CT - 5)) : v; end
    endfunction
    task force_state(input integer s);
        begin
            if (REAL == 0) begin
                @(negedge ref_clk);
                g_p.dut.state = s;
                mdl.st = s;
            end
        end
    endtask

    integer fz, mode;
    initial begin
        rs = 32'h5EEDBEEF ^ (SEED * 32'h9E3779B1);
        for (i = 0; i < 16; i = i + 1) t_enter[i] = 0;
        // giá trị cấp nguồn (sys_rstn = 0 từ đầu, không có cạnh xuống): các flip-flop có giá trị nạp sẵn bằng giá trị reset
        #1;
        c1x("power-up state", state, 4'd0);
        c1x("power-up pll_reset", pll_reset, 1'b1);
        c1x("power-up core_resetn", core_rstn, 1'b0);
        c1x("power-up ddr_resetn", ddr_resetn, 1'b0);
        c1x("power-up cause", cause, 4'd0);

        if (REAL != 0) begin
            // ---- hằng số thật: khởi động sạch; timeout lock (2.500.000 nhịp) và timeout hiệu chỉnh (12,5 triệu nhịp) chỉ với +LONG
            if (!$test$plusargs("NOREAL")) begin
                clean_boot(10, 20);
                ec(50);
                if ($test$plusargs("LONG")) begin
                    lock_timeout_test;
                    ec(20);
                    calib_timeout_test;
                    ec(20);
                end
            end
        end else begin
            // ---- A. khởi động sạch ở nhiều độ trễ (lock sớm / muộn, hiệu chỉnh sớm / muộn)
            for (j = 0; j < 4; j = j + 1) begin
                clean_boot(clip_lock(j * (LH + 3)), clip_calib(j * 3));
                ec(30);
            end
            clean_boot(0, 0); ec(20);
            clean_boot(clip_lock(1), clip_calib(1)); ec(20);
            // lock đã cao sẵn trước khi vào LOCK_WAIT: set từ sớm (không phụ thuộc state)
            // ---- B. timeout lock và timeout hiệu chỉnh
            lock_timeout_test; ec(10);
            calib_timeout_test; ec(10);
            // ---- C. glitch của lock ở nhiều vị trí và kiểu, quanh ngưỡng
            if (LT >= LH + 14) begin
                for (j = 0; j < 3; j = j + 1) begin
                    for (k = 0; k < 4; k = k + 1) begin
                        glitch_lock_test(1 + k * (LH + 2) / 3 + j, j);
                    end
                end
                for (k = 0; k <= LH + 5; k = k + 1) glitch_lock_test(k, 1);
                for (k = 0; k <= LH + 5; k = k + 1) glitch_lock_test(k, 2);
            end
            // ---- D. nhiều bộ điều kiện phản ứng + hỗn loạn
            env_on = 1'b1;
            for (mode = 0; mode < 6; mode = mode + 1) begin
                sys_rstn = 1'b0; ec(2); #13.5; sys_rstn = 1'b1;
                case (mode)
                    0: begin env_lock_delay = 3; env_calib_delay = 2; env_glitch = 0;   env_calib_glitch = 0;  env_pulse = 0;  env_w1c = 0;  env_rst = 0;  end
                    1: begin env_lock_delay = 1; env_calib_delay = 1; env_glitch = 40;  env_calib_glitch = 30; env_pulse = 30; env_w1c = 8;  env_rst = 0;  end
                    2: begin env_lock_delay = LH + 4; env_calib_delay = CT / 2; env_glitch = 15; env_calib_glitch = 10; env_pulse = 60; env_w1c = 12; env_rst = 6; end
                    3: begin env_lock_delay = 2 * LT; env_calib_delay = 2; env_glitch = 0; env_calib_glitch = 0; env_pulse = 20; env_w1c = 4;  env_rst = 0;  end
                    4: begin env_lock_delay = 2; env_calib_delay = 2 * CT; env_glitch = 25; env_calib_glitch = 5; env_pulse = 20; env_w1c = 4; env_rst = 2; end
                    default: begin env_lock_delay = 0; env_calib_delay = 0; env_glitch = 120; env_calib_glitch = 90; env_pulse = 100; env_w1c = 20; env_rst = 20; end
                endcase
                env_lock_en = 1'b1; env_calib_en = 1'b1;
                ec(NFUZZ);
            end
            // ---- E. mã trạng thái bất hợp lệ
            env_on = 1'b1;
            env_lock_delay = 3; env_calib_delay = 2; env_glitch = 0; env_calib_glitch = 0; env_pulse = 0; env_w1c = 0; env_rst = 0;
            sys_rstn = 1'b0; ec(2); #13.5; sys_rstn = 1'b1;
            for (j = 0; j < 16; j = j + 1) begin
                if (j != 0 && j != 1 && j != 2 && j != 4 && j != 5 && j != 7) begin
                    // chạy tới RUN rồi ép trạng thái bất hợp lệ
                    wait_state(4'd7, 2000);
                    ec(5);
                    force_state(j);
                    ec(2);
                    @(posedge ref_clk); #1;
                end
            end
            // ---- F. chạy hoàn toàn ngẫu nhiên (lock/calib/pll_stop/ddr_rst/w1c hoàn toàn độc lập), reset hệ thống ở mọi trạng thái
            env_on = 1'b0;
            for (fz = 0; fz < NFUZZ * 5; fz = fz + 1) begin
                @(posedge ref_clk);
                r = urand(0);
                #(1.0 + (r[7:0] % 16) * 1.0);
                // thời điểm đổi ở 1 .. 16 ns sau cạnh ref_clk: có thể rơi sau một cạnh ddr_clk, không bao giờ trùng cạnh ref_clk (cách >= 1 ns)
                if (r[11:8] < 4'd4 && !(((10.0 + (r[7:0] % 16)) - 7.0) < 1.0)) lock_raw = ~lock_raw;
                if (r[15:12] < 4'd3) calib_raw = ~calib_raw;
                if (r[19:16] < 4'd2) pll_stop_in = ~pll_stop_in;
                if (r[22:20] < 3'd2) ddr_rst_in = ~ddr_rst_in;
                w1c_ref = (r[27:24] == 4'd0);
                w1c_ddr = (r[31:28] == 4'd0);
                if (r[27:20] == 8'd7) begin sys_rstn = 1'b0; #7; sys_rstn = 1'b1; end
            end
            lock_raw = 1'b0; calib_raw = 1'b0; pll_stop_in = 1'b1; ddr_rst_in = 1'b0; w1c_ref = 1'b0; w1c_ddr = 1'b0;
            ec(20);
            // độ phủ nguyên nhân (cho mọi bộ tham số ngắn)
            if (mdl.cv_cause[2] < 5 || mdl.cv_cause[3] < 20 || mdl.cv_cause[5] < 5 || mdl.cv_cause[7] < 5 || mdl.cv_cause[10] < 8 || mdl.cv_run < 20) begin
                covbad = 1;
                $display("coverage too low (PR=%0d LH=%0d): cause2=%0d cause3=%0d cause5=%0d cause7=%0d causeA=%0d runs=%0d", PR, LH, mdl.cv_cause[2], mdl.cv_cause[3], mdl.cv_cause[5], mdl.cv_cause[7], mdl.cv_cause[10], mdl.cv_run);
            end
            // nguyên nhân 3 phải xảy ra ở CORE_RELEASE, CALIB_WAIT và RUN (mỗi trạng thái ít nhất một lần)
            if (!((mdl.cv_cause_state[3] & (1 << 4)) != 0) || !((mdl.cv_cause_state[3] & (1 << 5)) != 0) || !((mdl.cv_cause_state[3] & (1 << 7)) != 0)) begin
                covbad = 1;
                $display("coverage too low (PR=%0d LH=%0d): PLL loss states mask=%h (need 4, 5, 7)", PR, LH, mdl.cv_cause_state[3]);
            end
        end
        done = 1'b1;
    end
endmodule

// ====================================================================================================================================
module shell_wiring_case (
    input  wire        ref_clk,
    output reg         done,
    output reg  [31:0] checks,
    output reg  [31:0] errors
);
    reg         system_resetn = 1'b0;
    reg         restart_req_valid_ref = 1'b0, diag_w1c_ref = 1'b0, diag_w1c_ddr = 1'b0, adapter_fault = 1'b0, fabric_watchdog_fault = 1'b0;
    reg  [7:0]  adapter_fault_code = 8'd0, fabric_watchdog_code = 8'd0;
    reg  [2:0]  mi_cmd = 3'd0;
    reg         mi_cmd_en = 1'b0;
    reg  [28:0] mi_addr = 29'd0;
    reg  [255:0] mi_wr_data = 256'd0;
    reg         mi_wr_data_en = 1'b0, mi_wr_data_end = 1'b0;
    reg  [31:0] mi_wr_data_mask = 32'd0;
    reg         mi_burst = 1'b0, mi_sr_req = 1'b0, mi_ref_req = 1'b0;
    wire        restart_req_ready_ref, camera_clk_24m, snn_clk_40m, memory_clk, ddr_clk, pll_reset, pll_enclk2, generated_core_resetn;
    wire        ddr_resetn, fresh_calib_valid_ddr, ddr_fabric_epoch_resetn_src, main_pll_epoch_resetn_src, cnn_common_resetn_src, cnn_resetn, shell_ready;
    wire [3:0]  shell_state;
    wire        raw_pll_lock, qualified_pll_lock, generated_pll_stop, generated_ddr_rst, generated_calib_complete, vendor_fault_armed;
    wire        adapter_diag_sticky_ddr, shell_diag_sticky_ref;
    wire [7:0]  adapter_diag_code_ddr, shell_diag_detail_ref;
    wire [3:0]  shell_diag_cause_ref;
    wire        mi_cmd_ready, mi_wr_data_rdy, mi_rd_data_valid, mi_rd_data_end, mi_sr_ack, mi_ref_ack;
    wire [255:0] mi_rd_data;
    wire [15:0] ddr_addr;
    wire [2:0]  ddr_ba;
    wire        ddr_cs_n, ddr_ras_n, ddr_cas_n, ddr_we_n, ddr_ck_p, ddr_ck_n, ddr_cke, ddr_odt, ddr_reset_n;
    wire [3:0]  ddr_dm;
    wire [31:0] ddr_dq;
    wire [3:0]  ddr_dqs_p, ddr_dqs_n;

    eits_ddr3_exact_shell dut (
        .ref_clk_50m(ref_clk), .system_resetn(system_resetn),
        .restart_req_valid_ref(restart_req_valid_ref), .restart_req_ready_ref(restart_req_ready_ref),
        .diag_w1c_ref(diag_w1c_ref), .diag_w1c_ddr(diag_w1c_ddr),
        .adapter_fault(adapter_fault), .adapter_fault_code(adapter_fault_code), .fabric_watchdog_fault(fabric_watchdog_fault), .fabric_watchdog_code(fabric_watchdog_code),
        .camera_clk_24m(camera_clk_24m), .snn_clk_40m(snn_clk_40m), .memory_clk(memory_clk), .ddr_clk(ddr_clk),
        .pll_reset(pll_reset), .pll_enclk2(pll_enclk2), .generated_core_resetn(generated_core_resetn),
        .ddr_resetn(ddr_resetn), .fresh_calib_valid_ddr(fresh_calib_valid_ddr), .ddr_fabric_epoch_resetn_src(ddr_fabric_epoch_resetn_src),
        .main_pll_epoch_resetn_src(main_pll_epoch_resetn_src), .cnn_common_resetn_src(cnn_common_resetn_src), .cnn_resetn(cnn_resetn),
        .shell_ready(shell_ready), .shell_state(shell_state),
        .raw_pll_lock(raw_pll_lock), .qualified_pll_lock(qualified_pll_lock), .generated_pll_stop(generated_pll_stop), .generated_ddr_rst(generated_ddr_rst),
        .generated_calib_complete(generated_calib_complete), .vendor_fault_armed(vendor_fault_armed),
        .adapter_diag_sticky_ddr(adapter_diag_sticky_ddr), .adapter_diag_code_ddr(adapter_diag_code_ddr),
        .shell_diag_sticky_ref(shell_diag_sticky_ref), .shell_diag_cause_ref(shell_diag_cause_ref), .shell_diag_detail_ref(shell_diag_detail_ref),
        .mi_cmd_ready(mi_cmd_ready), .mi_cmd(mi_cmd), .mi_cmd_en(mi_cmd_en), .mi_addr(mi_addr),
        .mi_wr_data_rdy(mi_wr_data_rdy), .mi_wr_data(mi_wr_data), .mi_wr_data_en(mi_wr_data_en), .mi_wr_data_end(mi_wr_data_end), .mi_wr_data_mask(mi_wr_data_mask),
        .mi_rd_data(mi_rd_data), .mi_rd_data_valid(mi_rd_data_valid), .mi_rd_data_end(mi_rd_data_end),
        .mi_burst(mi_burst), .mi_sr_req(mi_sr_req), .mi_sr_ack(mi_sr_ack), .mi_ref_req(mi_ref_req), .mi_ref_ack(mi_ref_ack),
        .ddr_addr(ddr_addr), .ddr_ba(ddr_ba), .ddr_cs_n(ddr_cs_n), .ddr_ras_n(ddr_ras_n), .ddr_cas_n(ddr_cas_n), .ddr_we_n(ddr_we_n),
        .ddr_ck_p(ddr_ck_p), .ddr_ck_n(ddr_ck_n), .ddr_cke(ddr_cke), .ddr_odt(ddr_odt), .ddr_reset_n(ddr_reset_n), .ddr_dm(ddr_dm),
        .ddr_dq(ddr_dq), .ddr_dqs_p(ddr_dqs_p), .ddr_dqs_n(ddr_dqs_n));

    initial begin done = 1'b0; checks = 0; errors = 0; end
    task cw(input [255:0] name, input [255:0] got, input [255:0] exp);
        begin
            checks = checks + 1;
            if (got !== exp) begin
                errors = errors + 1;
                if (errors < 25) $display("MISMATCH wiring %0s got=%h exp=%h t=%0t", name, got, exp, $time);
            end
        end
    endtask

    reg [31:0] rs = 32'h3A11C0DE;
    function [31:0] urand(input integer dummy);
        begin rs = rs ^ (rs << 13); rs = rs ^ (rs >> 17); rs = rs ^ (rs << 5); urand = rs; end
    endfunction
    function [255:0] r256(input integer dummy);
        begin r256 = {urand(0), urand(0), urand(0), urand(0), urand(0), urand(0), urand(0), urand(0)}; end
    endfunction

    // tất cả cổng vào của vỏ phải tới đúng cổng của lõi và PLL; mọi cổng ra của lõi phải tới đúng cổng của vỏ
    task check_wiring;
        begin
            // đầu vào -> lõi DDR3
            cw("core.clk", dut.u_ddr3_exact.clk, ref_clk);
            cw("core.memory_clk", dut.u_ddr3_exact.memory_clk, memory_clk);
            cw("core.pll_lock", dut.u_ddr3_exact.pll_lock, raw_pll_lock);
            cw("core.rst_n", dut.u_ddr3_exact.rst_n, generated_core_resetn);
            cw("core.cmd", dut.u_ddr3_exact.cmd, mi_cmd);
            cw("core.cmd_en", dut.u_ddr3_exact.cmd_en, mi_cmd_en);
            cw("core.addr", dut.u_ddr3_exact.addr, mi_addr);
            cw("core.wr_data", dut.u_ddr3_exact.wr_data, mi_wr_data);
            cw("core.wr_data_en", dut.u_ddr3_exact.wr_data_en, mi_wr_data_en);
            cw("core.wr_data_end", dut.u_ddr3_exact.wr_data_end, mi_wr_data_end);
            cw("core.wr_data_mask", dut.u_ddr3_exact.wr_data_mask, mi_wr_data_mask);
            cw("core.sr_req", dut.u_ddr3_exact.sr_req, mi_sr_req);
            cw("core.ref_req", dut.u_ddr3_exact.ref_req, mi_ref_req);
            cw("core.burst", dut.u_ddr3_exact.burst, mi_burst);
            // lõi -> vỏ
            cw("shell.ddr_clk", ddr_clk, dut.u_ddr3_exact.clk_out);
            cw("shell.generated_pll_stop", generated_pll_stop, dut.u_ddr3_exact.pll_stop);
            cw("shell.generated_ddr_rst", generated_ddr_rst, dut.u_ddr3_exact.ddr_rst);
            cw("shell.generated_calib_complete", generated_calib_complete, dut.u_ddr3_exact.init_calib_complete);
            cw("shell.mi_cmd_ready", mi_cmd_ready, dut.u_ddr3_exact.cmd_ready);
            cw("shell.mi_wr_data_rdy", mi_wr_data_rdy, dut.u_ddr3_exact.wr_data_rdy);
            cw("shell.mi_rd_data", mi_rd_data, dut.u_ddr3_exact.rd_data);
            cw("shell.mi_rd_data_valid", mi_rd_data_valid, dut.u_ddr3_exact.rd_data_valid);
            cw("shell.mi_rd_data_end", mi_rd_data_end, dut.u_ddr3_exact.rd_data_end);
            cw("shell.mi_sr_ack", mi_sr_ack, dut.u_ddr3_exact.sr_ack);
            cw("shell.mi_ref_ack", mi_ref_ack, dut.u_ddr3_exact.ref_ack);
            cw("shell.ddr_addr[14:0]", ddr_addr[14:0], dut.u_ddr3_exact.O_ddr_addr);
            cw("shell.ddr_addr[15] tied low", ddr_addr[15], 1'b0);
            cw("shell.ddr_ba", ddr_ba, dut.u_ddr3_exact.O_ddr_ba);
            cw("shell.ddr_cs_n", ddr_cs_n, dut.u_ddr3_exact.O_ddr_cs_n);
            cw("shell.ddr_ras_n", ddr_ras_n, dut.u_ddr3_exact.O_ddr_ras_n);
            cw("shell.ddr_cas_n", ddr_cas_n, dut.u_ddr3_exact.O_ddr_cas_n);
            cw("shell.ddr_we_n", ddr_we_n, dut.u_ddr3_exact.O_ddr_we_n);
            cw("shell.ddr_ck_p", ddr_ck_p, dut.u_ddr3_exact.O_ddr_clk);
            cw("shell.ddr_ck_n", ddr_ck_n, dut.u_ddr3_exact.O_ddr_clk_n);
            cw("shell.ddr_cke", ddr_cke, dut.u_ddr3_exact.O_ddr_cke);
            cw("shell.ddr_odt", ddr_odt, dut.u_ddr3_exact.O_ddr_odt);
            cw("shell.ddr_reset_n", ddr_reset_n, dut.u_ddr3_exact.O_ddr_reset_n);
            cw("shell.ddr_dm", ddr_dm, dut.u_ddr3_exact.O_ddr_dqm);
            // chân hai chiều
            cw("shell.ddr_dq", ddr_dq, dut.u_ddr3_exact.tb_dq_oe ? dut.u_ddr3_exact.tb_dq : 32'bz);
            cw("shell.ddr_dqs_p", ddr_dqs_p, dut.u_ddr3_exact.tb_dqs_oe ? dut.u_ddr3_exact.tb_dqs : 4'bz);
            cw("shell.ddr_dqs_n", ddr_dqs_n, dut.u_ddr3_exact.tb_dqs_oe ? dut.u_ddr3_exact.tb_dqs_n : 4'bz);
            // PLL
            cw("pll.clkin", dut.u_main_pll.clkin, ref_clk);
            cw("pll.init_clk", dut.u_main_pll.init_clk, ref_clk);
            cw("pll.enclk0", dut.u_main_pll.enclk0, 1'b1);
            cw("pll.enclk1", dut.u_main_pll.enclk1, 1'b1);
            cw("pll.enclk2", dut.u_main_pll.enclk2, pll_enclk2);
            cw("pll.enclk2 == generated_pll_stop", pll_enclk2, generated_pll_stop);
            cw("pll.reset", dut.u_main_pll.reset, pll_reset);
            cw("shell.raw_pll_lock", raw_pll_lock, dut.u_main_pll.lock);
            cw("shell.camera_clk_24m", camera_clk_24m, dut.u_main_pll.clkout0);
            cw("shell.snn_clk_40m", snn_clk_40m, dut.u_main_pll.clkout1);
            cw("shell.memory_clk", memory_clk, dut.u_main_pll.clkout2);
            // đầu ra của vỏ buộc 0
            cw("restart_req_ready_ref", restart_req_ready_ref, 1'b0);
            cw("adapter_diag_sticky_ddr", adapter_diag_sticky_ddr, 1'b0);
            cw("adapter_diag_code_ddr", adapter_diag_code_ddr, 8'd0);
            // nối bộ tuần tự
            cw("seq.ref_clk", dut.u_reset_ctrl.ref_clk_50m, ref_clk);
            cw("seq.system_resetn", dut.u_reset_ctrl.system_resetn, system_resetn);
            cw("seq.ddr_clk", dut.u_reset_ctrl.ddr_clk, ddr_clk);
            cw("seq.raw_pll_lock_async", dut.u_reset_ctrl.raw_pll_lock_async, raw_pll_lock);
            cw("seq.generated_pll_stop", dut.u_reset_ctrl.generated_pll_stop, generated_pll_stop);
            cw("seq.generated_ddr_rst", dut.u_reset_ctrl.generated_ddr_rst, generated_ddr_rst);
            cw("seq.generated_calib_complete", dut.u_reset_ctrl.generated_calib_complete, generated_calib_complete);
            cw("seq.diag_w1c_ref", dut.u_reset_ctrl.diag_w1c_ref, diag_w1c_ref);
            cw("seq.diag_w1c_ddr", dut.u_reset_ctrl.diag_w1c_ddr, diag_w1c_ddr);
        end
    endtask

    integer i, n;
    integer e_ca, e_sn, e_mm;
    real t0a, t1a, t0b, t1b, t0c, t1c;
    reg [31:0] r;
    initial begin
        // các hằng số thời gian của bộ tuần tự MIN trong vỏ là hằng số THẬT (không có defparam)
        // (các hằng số thật đã được kiểm ở seq_case(REAL=1))
        #1;
        // ---- 1. các đường nối ngẫu nhiên: 600 vector, đầu vào và đầu ra của lõi
        system_resetn = 1'b1;
        for (i = 0; i < 600; i = i + 1) begin
            r = urand(0);
            mi_cmd = r[2:0]; mi_cmd_en = r[3]; mi_addr = {urand(0)} & 29'h1FFFFFFF; mi_wr_data = r256(0); mi_wr_data_en = r[4]; mi_wr_data_end = r[5];
            mi_wr_data_mask = urand(0); mi_burst = r[6]; mi_sr_req = r[7]; mi_ref_req = r[8];
            diag_w1c_ref = r[9]; diag_w1c_ddr = r[10]; restart_req_valid_ref = r[11]; adapter_fault = r[12]; fabric_watchdog_fault = r[13];
            adapter_fault_code = r[23:16]; fabric_watchdog_code = r[31:24];
            // đầu ra của lõi và PLL do testbench lái
            r = urand(0);
            dut.u_ddr3_exact.tb_cmd_ready = r[0]; dut.u_ddr3_exact.tb_wr_data_rdy = r[1]; dut.u_ddr3_exact.tb_rd_data_valid = r[2]; dut.u_ddr3_exact.tb_rd_data_end = r[3];
            dut.u_ddr3_exact.tb_sr_ack = r[4]; dut.u_ddr3_exact.tb_ref_ack = r[5];
            dut.u_ddr3_exact.tb_rd_data = r256(0);
            dut.u_ddr3_exact.tb_addr = r[20:6]; dut.u_ddr3_exact.tb_ba = r[23:21];
            dut.u_ddr3_exact.tb_cs_n = r[24]; dut.u_ddr3_exact.tb_ras_n = r[25]; dut.u_ddr3_exact.tb_cas_n = r[26]; dut.u_ddr3_exact.tb_we_n = r[27];
            dut.u_ddr3_exact.tb_cke = r[28]; dut.u_ddr3_exact.tb_odt = r[29]; dut.u_ddr3_exact.tb_rst_n = r[30]; dut.u_ddr3_exact.tb_ck = r[31];
            r = urand(0);
            dut.u_ddr3_exact.tb_ck_n = r[0]; dut.u_ddr3_exact.tb_dqm = r[4:1]; dut.u_ddr3_exact.tb_dq = urand(0); dut.u_ddr3_exact.tb_dq_oe = r[5];
            dut.u_ddr3_exact.tb_dqs = r[9:6]; dut.u_ddr3_exact.tb_dqs_n = r[13:10]; dut.u_ddr3_exact.tb_dqs_oe = r[14];
            dut.u_main_pll.tb_lock = r[15];
            // các tín hiệu quan sát của lõi và reset hệ thống cũng được lái ngẫu nhiên để thấy chúng tới đúng cổng (kể cả rst_n của lõi khác system_resetn)
            dut.u_ddr3_exact.tb_pll_stop = r[16]; dut.u_ddr3_exact.tb_ddr_rst = r[17]; dut.u_ddr3_exact.tb_calib = r[18];
            if (r[22:19] == 4'd0) system_resetn = ~system_resetn;
            #7;
            check_wiring;
        end
        // ---- 2. đếm cạnh ba clock của PLL qua vỏ (so với đầu ra của chính PLL)
        diag_w1c_ref = 1'b0; diag_w1c_ddr = 1'b0; restart_req_valid_ref = 1'b0; adapter_fault = 1'b0; fabric_watchdog_fault = 1'b0;
        adapter_fault_code = 8'd0; fabric_watchdog_code = 8'd0; mi_cmd_en = 1'b0; mi_wr_data_en = 1'b0;
        dut.u_main_pll.tb_lock = 1'b0;
        dut.u_ddr3_exact.tb_pll_stop = 1'b1; dut.u_ddr3_exact.tb_ddr_rst = 1'b0; dut.u_ddr3_exact.tb_calib = 1'b0;
        system_resetn = 1'b0; #50;
        system_resetn = 1'b1;
        #100;
        e_ca = 0; e_sn = 0; e_mm = 0;
        fork
            begin : cnt0 @(posedge camera_clk_24m); t0a = $realtime; repeat (40) begin @(posedge camera_clk_24m); e_ca = e_ca + 1; end t1a = $realtime; end
            begin : cnt1 @(posedge snn_clk_40m);    t0b = $realtime; repeat (40) begin @(posedge snn_clk_40m);    e_sn = e_sn + 1; end t1b = $realtime; end
            begin : cnt2 @(posedge memory_clk);     t0c = $realtime; repeat (40) begin @(posedge memory_clk);     e_mm = e_mm + 1; end t1c = $realtime; end
        join
        // (cả ba clock chỉ chạy khi PLL reset = 0, tức là sau PLL_RESET: đã xảy ra, vì system_resetn = 1.) Chu kỳ mô hình PLL: 41,666 / 25 / 12,5 ns
        cw("clock edges counted on camera_clk_24m", e_ca, 40);
        cw("clock edges counted on snn_clk_40m", e_sn, 40);
        cw("clock edges counted on memory_clk", e_mm, 40);
        cw("camera_clk_24m is clkout0 (41.666 ns period)", ((t1a - t0a) / 40.0 > 41.4) && ((t1a - t0a) / 40.0 < 41.9), 1'b1);
        cw("snn_clk_40m is clkout1 (25 ns period)",        ((t1b - t0b) / 40.0 > 24.8) && ((t1b - t0b) / 40.0 < 25.2), 1'b1);
        cw("memory_clk is clkout2 (12.5 ns period)",       ((t1c - t0c) / 40.0 > 12.3) && ((t1c - t0c) / 40.0 < 12.7), 1'b1);
        // ---- 3. chạy tới RUN qua vỏ với hằng số thật (lõi nhận reset sau 100.000 mẫu lock = 2 ms mô phỏng) và phản ứng của mô hình PLL/DDR3
        system_resetn = 1'b0;
        #100;
        dut.u_main_pll.tb_lock = 1'b0;
        dut.u_ddr3_exact.tb_calib = 1'b0;
        dut.u_ddr3_exact.tb_pll_stop = 1'b1;
        dut.u_ddr3_exact.tb_ddr_rst = 1'b0;
        // các tham số thời gian của bộ tuần tự giữ mặc định (= hằng số thật; vỏ cho phép ghi đè bằng defparam trên u_reset_ctrl, testbench này không ghi đè)
        // bộ tuần tự chạy bằng hằng số thật; lock giả lập lên một cạnh ref_clk (+13,5 ns) sau khi vào LOCK_WAIT, lõi nhận reset sau 100.000 mẫu lock = 2 ms mô phỏng
        #200;
        system_resetn = 1'b1;
        wait (dut.shell_state === 4'd2);
        @(posedge ref_clk); #13.5;
        dut.u_main_pll.tb_lock = 1'b1;
        wait (generated_core_resetn === 1'b1);
        cw("core resetn reaches the DDR3 core at core release", dut.u_ddr3_exact.rst_n, 1'b1);
        repeat (6) @(posedge ref_clk);
        #13.5;
        dut.u_ddr3_exact.tb_calib = 1'b1;
        wait (shell_state === 4'd7);
        cw("shell_state RUN through the wrapper", shell_state, 4'd7);
        repeat (6) @(posedge ref_clk);
        cw("ddr_resetn high in RUN", ddr_resetn, 1'b1);
        cw("shell_ready in RUN", shell_ready, 1'b1);
        cw("qualified lock in RUN", qualified_pll_lock, 1'b1);
        // quan sát: pll_stop thấp sau RUN và ddr_rst cao sau khi nhả lõi hiện trong detail (2-FF)
        dut.u_ddr3_exact.tb_pll_stop = 1'b0;
        #40; dut.u_ddr3_exact.tb_pll_stop = 1'b1;
        dut.u_ddr3_exact.tb_ddr_rst = 1'b1;
        #40; dut.u_ddr3_exact.tb_ddr_rst = 1'b0;
        repeat (6) @(posedge ref_clk);
        cw("detail[1] (pll_stop seen low after RUN) through the wrapper", shell_diag_detail_ref[1], 1'b1);
        cw("detail[0] (ddr_rst seen high after release) through the wrapper", shell_diag_detail_ref[0], 1'b1);
        diag_w1c_ddr = 1'b1; #20; diag_w1c_ddr = 1'b0;
        repeat (6) @(posedge ref_clk);
        cw("detail[1:0] cleared by diag_w1c_ddr through the wrapper", shell_diag_detail_ref[1:0], 2'b00);
        // mất lock: PLL reset (pll_reset lên) và lõi vào reset
        dut.u_main_pll.tb_lock = 1'b0;
        repeat (6) @(posedge ref_clk);
        cw("lock loss: shell left RUN", shell_ready, 1'b0);
        cw("lock loss: PLL reset requested", pll_reset, 1'b1);
        cw("lock loss: DDR3 core reset asserted", generated_core_resetn, 1'b0);
        cw("lock loss: cause 3 reported", shell_diag_cause_ref, 4'd3);
        done = 1'b1;
    end
endmodule

// ====================================================================================================================================
module tb_ddr_shell_min;
    reg ref_clk = 1'b0;
    reg ddr_clk = 1'b0;
    always #10 ref_clk = ~ref_clk;                         // 50 MHz, cạnh lên ở 10, 30, 50 ns
    initial begin #2; forever #5 ddr_clk = ~ddr_clk; end   // 100 MHz, cạnh lên ở 7, 17, 27 ns (lệch >= 3 ns so với ref_clk)

    localparam NC = 5;
    wire [NC-1:0] d;
    wire [31:0] c [0:NC-1];
    wire [31:0] e [0:NC-1];
    wire [31:0] cb [0:NC-1];
    seq_case #(.PR(3), .LH(5), .LT(40), .CT(60), .SEED(1), .NFUZZ(6000))   s0 (.ref_clk(ref_clk), .ddr_clk(ddr_clk), .done(d[0]), .checks(c[0]), .errors(e[0]), .covbad(cb[0]));
    seq_case #(.PR(0), .LH(0), .LT(3),  .CT(3),  .SEED(2), .NFUZZ(6000))   s1 (.ref_clk(ref_clk), .ddr_clk(ddr_clk), .done(d[1]), .checks(c[1]), .errors(e[1]), .covbad(cb[1]));
    seq_case #(.PR(7), .LH(9), .LT(25), .CT(30), .SEED(3), .NFUZZ(6000))   s2 (.ref_clk(ref_clk), .ddr_clk(ddr_clk), .done(d[2]), .checks(c[2]), .errors(e[2]), .covbad(cb[2]));
    seq_case #(.REAL(1), .SEED(4))                                         s3 (.ref_clk(ref_clk), .ddr_clk(ddr_clk), .done(d[3]), .checks(c[3]), .errors(e[3]), .covbad(cb[3]));
    shell_wiring_case                                                      w0 (.ref_clk(ref_clk), .done(d[4]), .checks(c[4]), .errors(e[4]));
    assign cb[4] = 32'd0;

    integer i;
    reg [31:0] tc, te, tcb;
    initial begin
        wait (&d);
        #100;
        tc = 0; te = 0; tcb = 0;
        for (i = 0; i < NC; i = i + 1) begin tc = tc + c[i]; te = te + e[i]; tcb = tcb + cb[i]; end
        if (te == 0 && tcb == 0) $display("TB_DDR_SHELL_MIN: PASS checks=%0d errors=0", tc);
        else                     $display("TB_DDR_SHELL_MIN: FAIL checks=%0d errors=%0d coverage-failures=%0d", tc, te, tcb);
        $finish;
    end
    initial begin
        #($test$plusargs("LONG") ? 32'd600_000_000 : 32'd12_000_000);   // 12 ms mô phỏng (bài chạy xong ở khoảng 2 ms); 600 ms với +LONG (xong ở khoảng 304 ms)
        $display("TB_DDR_SHELL_MIN: FAIL watchdog");
        $finish;
    end
endmodule
