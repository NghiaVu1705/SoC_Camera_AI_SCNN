// Independent DV testbench for eits_p10_preprocess (Verification Plan VM-03b; preprocess part of VM-11/VM-12).
//
// Written from Spec v2.4 (Appendix D "PRE_*", CR-P0-02, Table p0-pre) and src/rtl_p10/INTEGRATION_ADDENDUM.md
// section 17 only.  Expected data come from Verification/p10/p10_preproc_ref.py (own reference, cross-checked
// against Verification/oracle/preprocess_ref.py); the DUT body and its author testbench were not used to derive
// any expectation.
//
// Plusargs (the vector directory is mandatory: a missing plusarg or file is a FAIL, never a default path):
//   +VECDIR=<dir>   output directory of "p10_preproc_ref.py gen" (cases.txt, frame_<k>.hex, exp_<i>.hex, scr_<i>.hex)
//   +SHARD=<k> +NSHARD=<n>   run only the case groups with grp % n == k (directed tests run in shard 0)
//   +ONLY=<i> | +FROM=<a> +TO=<b>   case range (debug);  +RSTEACH=1 reset before every case
//   +NODIRECTED=1 skip the directed tests;  +DIRECTEDONLY=1 run only them
//   +WD=<mult>      multiply the per-job cycle watchdog;  +VERBOSE=1 print one line per case
//
// The DDR side is a behavioural model of the arbiter client protocol (eits_p10_ddr_arb header, INTERFACE 4.5, 17.8):
//   client 2 (read):  req_valid/req_ready, in-order beats on rdata_valid (no ready), rsp_done once per request
//                     at least one cycle after its last beat; at most 2 requests (1 active + 1 waiting) outstanding
//   client 3 (write): req_valid/req_ready, separate wdata_valid/wdata_ready staging (data may precede, accompany or
//                     follow the request), byte-enable wmask, rsp_done after command AND data of the last beat
// with randomised latency, gaps, ready duty cycles and response delays (8 profiles).
`timescale 1ns/1ps
module tb_p10_preproc;
    // ================================================================== constants
    localparam integer MAXC      = 2048;
    localparam integer NW        = 24;               // words per record of cases.txt
    localparam integer NFRM      = 6;
    localparam integer SRC_BEATS = 57600;            // 1280*720*2 / 32
    localparam [32:0]  SRC_BYTES = 33'd1843200;
    localparam integer WIN_BEATS = 32768;            // 1 MiB destination window
    localparam [32:0]  WIN_BYTES = 33'h1_00000;
    localparam [32:0]  SCR_OFF   = 33'h2_0000;
    localparam [32:0]  SCR_BYTES = 33'd786432;
    localparam integer SCR_BEAT0 = 4096;
    localparam integer MAXSHOW   = 80;
    localparam integer IDLE_CYC  = 24;
    localparam [7:0] A_CTRL = 8'h00, A_SRC = 8'h04, A_DST = 8'h08, A_SHAPE = 8'h0C, A_CROP0 = 8'h10,
                     A_CROP1 = 8'h14, A_SCALE = 8'h18, A_HOMO = 8'h20, A_STATUS = 8'h40, A_DONE = 8'h44;
    localparam integer FL_POLL = 1, FL_SCRIBBLE = 2, FL_NOCLEAR = 4, FL_B2B = 8, FL_POLLFAST = 16;

    // ================================================================== clock / reset / DUT
    reg clk = 1'b0;
    always #5 clk = ~clk;
    reg rst_n = 1'b0;

    reg         psel = 1'b0, penable = 1'b0, pwrite = 1'b0;
    reg  [7:0]  paddr = 8'd0;
    reg  [31:0] pwdata = 32'd0;
    wire [31:0] prdata;
    wire        pready, pslverr;

    wire         src_req_valid;
    reg          src_req_ready = 1'b0;
    wire [31:0]  src_req_addr;
    wire [7:0]   src_req_beats, src_req_tag;
    reg          src_rdata_valid = 1'b0;
    reg  [255:0] src_rdata = 256'd0;
    reg          src_rdata_last = 1'b0;
    reg  [7:0]   src_rdata_tag = 8'd0;
    reg          src_rsp_done = 1'b0;

    wire         dst_req_valid;
    reg          dst_req_ready = 1'b0;
    wire [31:0]  dst_req_addr;
    wire [7:0]   dst_req_beats, dst_req_tag;
    wire         dst_wdata_valid;
    reg          dst_wdata_ready = 1'b0;
    wire [255:0] dst_wdata;
    wire [31:0]  dst_wmask;
    reg          dst_rsp_done = 1'b0;

    wire busy, done, error, done_pulse, error_pulse;

    eits_p10_preprocess u_dut (
        .clk(clk), .rst_n(rst_n),
        .psel(psel), .penable(penable), .pwrite(pwrite), .paddr(paddr), .pwdata(pwdata),
        .prdata(prdata), .pready(pready), .pslverr(pslverr),
        .src_req_valid(src_req_valid), .src_req_ready(src_req_ready), .src_req_addr(src_req_addr),
        .src_req_beats(src_req_beats), .src_req_tag(src_req_tag),
        .src_rdata_valid(src_rdata_valid), .src_rdata(src_rdata), .src_rdata_last(src_rdata_last),
        .src_rdata_tag(src_rdata_tag), .src_rsp_done(src_rsp_done),
        .dst_req_valid(dst_req_valid), .dst_req_ready(dst_req_ready), .dst_req_addr(dst_req_addr),
        .dst_req_beats(dst_req_beats), .dst_req_tag(dst_req_tag),
        .dst_wdata_valid(dst_wdata_valid), .dst_wdata_ready(dst_wdata_ready), .dst_wdata(dst_wdata),
        .dst_wmask(dst_wmask), .dst_rsp_done(dst_rsp_done),
        .busy(busy), .done(done), .error(error), .done_pulse(done_pulse), .error_pulse(error_pulse));

    // ================================================================== bookkeeping
    integer checks, errors, notes, shown, cur_case, obs_errs;
    reg     obs_mode;                       // observation tests: checker findings become NOTEs
    initial begin checks = 0; errors = 0; notes = 0; shown = 0; cur_case = -1; obs_errs = 0; obs_mode = 1'b0; end

    task bump_err;
        begin
            if (obs_mode) obs_errs = obs_errs + 1;
            else errors = errors + 1;
        end
    endtask
    // an error is counted once per (case, message): a systematic bug is reported once per job, not once per beat/cycle
    reg [8*96-1:0] err_tab [0:63];
    integer        err_n, err_case, err_suppressed;
    initial begin err_n = 0; err_case = -999999; err_suppressed = 0; end
    task tb_err(input [8*96-1:0] msg);
        integer q;
        reg dup;
        begin
            if (err_case != cur_case) begin err_n = 0; err_case = cur_case; end
            dup = 1'b0;
            for (q = 0; q < err_n; q = q + 1) if (err_tab[q] == msg) dup = 1'b1;
            if (dup) err_suppressed = err_suppressed + 1;
            else begin
                if (err_n < 64) begin err_tab[err_n] = msg; err_n = err_n + 1; end
                bump_err;
                if (!obs_mode && shown < MAXSHOW) begin
                    shown = shown + 1;
                    $display("TB_P10_PREPROC: MISMATCH [case %0d] %0s", cur_case, msg);
                    $fflush;
                end
            end
        end
    endtask
    task check_no_x(input [31:0] v, input [8*96-1:0] msg);
        begin
            checks = checks + 1;
            if ((^v) === 1'bx) begin
                tb_err(msg);
                if (!obs_mode) $display("TB_P10_PREPROC:   value (binary) = %b", v);
            end
        end
    endtask
    task check(input cond, input [8*96-1:0] msg);
        begin
            checks = checks + 1;
            if (!cond) tb_err(msg);
        end
    endtask
    // spec-silent behaviour: reported once per distinct message with its first value and an occurrence counter,
    // never counted as an error
    reg [8*96-1:0] note_msg [0:127];
    reg [63:0]     note_first [0:127];
    integer        note_cnt [0:127];
    integer        note_n;
    initial note_n = 0;
    task note(input [8*96-1:0] msg, input [63:0] v);
        integer q, f;
        begin
            f = -1;
            for (q = 0; q < note_n; q = q + 1) if (note_msg[q] == msg) f = q;
            if (f < 0 && note_n < 128) begin
                f = note_n; note_n = note_n + 1;
                note_msg[f] = msg; note_first[f] = v; note_cnt[f] = 0;
                $display("TB_P10_PREPROC: NOTE [case %0d] %0s = %0h", cur_case, msg, v);
                $fflush;
            end
            if (f >= 0) note_cnt[f] = note_cnt[f] + 1;
            notes = note_n;
        end
    endtask
    task note_summary;
        integer q;
        begin
            for (q = 0; q < note_n; q = q + 1)
                $display("TB_P10_PREPROC: NOTE-SUMMARY %0s : %0d occurrence(s), first value %0h", note_msg[q], note_cnt[q], note_first[q]);
        end
    endtask

    function [31:0] xsh(input [31:0] s);
        reg [31:0] t;
        begin t = s ^ (s << 13); t = t ^ (t >> 17); t = t ^ (t << 5); xsh = t; end
    endfunction

    // ================================================================== memories and job context
    reg [255:0] smem [0:NFRM*SRC_BEATS-1];
    reg [255:0] dmem [0:WIN_BEATS-1];
    reg [255:0] expm [0:23039];
    reg [255:0] scrm [0:24575];
    reg [1:0]   wcnt [0:WIN_BEATS-1];
    integer     row_last [0:1151];
    reg [NFRM-1:0] frame_ok;

    reg [31:0]  ctx_src_base, ctx_win_base;      // written by the main thread at negedge only
    integer     ctx_model, ctx_frame, ctx_dw, ctx_ntens, ctx_nscr;
    reg         ctx_idle, ctx_cfgjob, ctx_run;
    reg         fl_idle_rd, fl_idle_wr, fl_idle_st, fl_cfg_wr;   // once-per-window flags: a bug is reported once, not every cycle
    initial begin fl_idle_rd = 1'b0; fl_idle_wr = 1'b0; fl_idle_st = 1'b0; fl_cfg_wr = 1'b0; end
    initial begin ctx_src_base = 0; ctx_win_base = 0; ctx_model = 0; ctx_frame = 0; ctx_dw = 96; ctx_ntens = 0;
        ctx_nscr = 0; ctx_idle = 1'b0; ctx_cfgjob = 1'b0; ctx_run = 1'b0; end

    // ---------------- timing profile (written at negedge by the main thread)
    integer p_rlat_min, p_rlat_max, p_gap_pct, p_gap_max, p_rreq_pct, p_rmax_out;
    integer p_wreq_pct, p_wdat_pct, p_wgo_pct, p_wmax_out, p_rsp_min, p_rsp_max;
    integer p_dead;      // 0 normal; 1 reads stop being answered after 2 requests; 2 write responses never come; 3 writes never accepted
    task set_profile(input integer p);
        begin
            case (p)
                0: begin p_rlat_min = 2; p_rlat_max = 2;  p_gap_pct = 0;  p_gap_max = 0;  p_rreq_pct = 100; p_rmax_out = 2;
                         p_wreq_pct = 100; p_wdat_pct = 100; p_wgo_pct = 100; p_wmax_out = 2; p_rsp_min = 1; p_rsp_max = 1; end
                1: begin p_rlat_min = 0; p_rlat_max = 6;  p_gap_pct = 20; p_gap_max = 2;  p_rreq_pct = 80;  p_rmax_out = 2;
                         p_wreq_pct = 80;  p_wdat_pct = 80;  p_wgo_pct = 90;  p_wmax_out = 2; p_rsp_min = 1; p_rsp_max = 4; end
                2: begin p_rlat_min = 3; p_rlat_max = 30; p_gap_pct = 40; p_gap_max = 10; p_rreq_pct = 40;  p_rmax_out = 1;
                         p_wreq_pct = 100; p_wdat_pct = 100; p_wgo_pct = 100; p_wmax_out = 2; p_rsp_min = 1; p_rsp_max = 10; end
                3: begin p_rlat_min = 1; p_rlat_max = 3;  p_gap_pct = 5;  p_gap_max = 2;  p_rreq_pct = 100; p_rmax_out = 2;
                         p_wreq_pct = 40;  p_wdat_pct = 40;  p_wgo_pct = 50;  p_wmax_out = 1; p_rsp_min = 1; p_rsp_max = 20; end
                4: begin p_rlat_min = 5; p_rlat_max = 40; p_gap_pct = 50; p_gap_max = 12; p_rreq_pct = 30;  p_rmax_out = 1;
                         p_wreq_pct = 30;  p_wdat_pct = 30;  p_wgo_pct = 30;  p_wmax_out = 1; p_rsp_min = 1; p_rsp_max = 30; end
                5: begin p_rlat_min = 20; p_rlat_max = 60; p_gap_pct = 10; p_gap_max = 40; p_rreq_pct = 15; p_rmax_out = 1;
                         p_wreq_pct = 15;  p_wdat_pct = 10;  p_wgo_pct = 10;  p_wmax_out = 1; p_rsp_min = 5; p_rsp_max = 60; end
                6: begin p_rlat_min = 1; p_rlat_max = 4;  p_gap_pct = 10; p_gap_max = 3;  p_rreq_pct = 100; p_rmax_out = 2;
                         p_wreq_pct = 100; p_wdat_pct = 15;  p_wgo_pct = 100; p_wmax_out = 2; p_rsp_min = 1; p_rsp_max = 8; end
                7: begin p_rlat_min = 2; p_rlat_max = 8;  p_gap_pct = 10; p_gap_max = 3;  p_rreq_pct = 12; p_rmax_out = 2;
                         p_wreq_pct = 12;  p_wdat_pct = 100; p_wgo_pct = 100; p_wmax_out = 2; p_rsp_min = 1; p_rsp_max = 6; end
                // 8: long but finite DDR stalls (arbiter starvation by the isochronous video clients, refresh)
                default: begin p_rlat_min = 100; p_rlat_max = 400; p_gap_pct = 3; p_gap_max = 300; p_rreq_pct = 20; p_rmax_out = 1;
                         p_wreq_pct = 3;   p_wdat_pct = 3;   p_wgo_pct = 5;   p_wmax_out = 1; p_rsp_min = 50; p_rsp_max = 300; end
            endcase
        end
    endtask
    initial begin p_dead = 0; set_profile(0); end

    // ================================================================== read port model (arbiter client 2)
    integer    rq_cnt, rd_wait, rd_left, rd_outst, rdq_n;
    reg [31:0] rq_a [0:1];
    reg [7:0]  rq_n [0:1];
    reg [7:0]  rq_t [0:1];
    reg        rd_act;
    reg [32:0] rd_addr;
    reg [7:0]  rd_tg;
    integer    rdq_v [0:3];
    reg [31:0] rs_rd;
    integer    rd_req_cnt, rd_beat_cnt, rd_done_cnt, rd_bad_cnt, rd_cfg_req, rd_pend_at_done;
    reg        rd_pv, rd_prdy, rd_pbusy;
    reg [31:0] rd_pa;
    reg [7:0]  rd_pn, rd_pt;
    initial begin rs_rd = 32'h1357_9BDF; rd_req_cnt = 0; rd_beat_cnt = 0; rd_done_cnt = 0; rd_bad_cnt = 0; rd_cfg_req = 0;
        rd_pend_at_done = 0; rd_pv = 0; rd_prdy = 0; rd_pa = 0; rd_pn = 0; rd_pt = 0; rd_pbusy = 0; end

    task rd_fetch(input [32:0] a, output [255:0] d);
        reg [32:0] off;
        begin
            d = {8{32'hBAD0_BAD0}};
            if (a >= {1'b0, ctx_src_base} && a < {1'b0, ctx_src_base} + SRC_BYTES) begin
                off = a - {1'b0, ctx_src_base};
                d = smem[ctx_frame * SRC_BEATS + (off >> 5)];
            end else if (ctx_model == 2 && a >= {1'b0, ctx_win_base} + SCR_OFF &&
                         a < {1'b0, ctx_win_base} + SCR_OFF + SCR_BYTES) begin
                off = a - {1'b0, ctx_win_base};
                d = dmem[off >> 5];
            end else begin
                rd_bad_cnt = rd_bad_cnt + 1;
                if (!ctx_cfgjob) begin
                    tb_err("source read outside the frame (and outside the plate scratch area)");
                    if (!obs_mode) $display("TB_P10_PREPROC:   addr=%08h src_base=%08h win_base=%08h model=%0d", a[31:0],
                                            ctx_src_base, ctx_win_base, ctx_model);
                end
            end
        end
    endtask

    always @(posedge clk) begin : p_read
        reg [255:0] dat;
        reg         lastb;
        integer     extra, nout;
        if (!rst_n) begin
            rq_cnt = 0; rd_act = 1'b0; rd_wait = 0; rd_outst = 0; rdq_n = 0; rd_left = 0; rd_addr = 33'd0; rd_tg = 8'd0;
            rd_pv = 1'b0; rd_prdy = 1'b0; rd_pbusy = 1'b0;
            src_req_ready <= 1'b0; src_rdata_valid <= 1'b0; src_rdata_last <= 1'b0; src_rsp_done <= 1'b0;
            src_rdata <= 256'd0; src_rdata_tag <= 8'd0;
        end else begin
            // ---- request channel protocol: valid and payload stay put until ready
            if (rd_pv && !rd_prdy) begin
                if (src_req_valid !== 1'b1) tb_err("src_req_valid dropped before src_req_ready");
                else if (src_req_addr !== rd_pa || src_req_beats !== rd_pn || src_req_tag !== rd_pt)
                    tb_err("src_req payload changed while stalled");
            end
            rd_pv = (src_req_valid === 1'b1); rd_prdy = src_req_ready;
            rd_pa = src_req_addr; rd_pn = src_req_beats; rd_pt = src_req_tag;
            if (src_req_valid === 1'bx) tb_err("src_req_valid is X");
            if (ctx_idle && src_req_valid === 1'b1 && !fl_idle_rd) begin
                fl_idle_rd = 1'b1; tb_err("src_req_valid while the block must be idle");
            end
            // ---- completion: a source read may still be pending when BUSY falls (observation)
            if (busy !== 1'b1 && rd_pbusy && ctx_run && (rq_cnt != 0 || rd_act || rd_outst != 0))
                rd_pend_at_done = rd_pend_at_done + 1;
            rd_pbusy = (busy === 1'b1);
            // ---- response pulses that are due (queue entries pushed in an earlier cycle)
            for (nout = 0; nout < rdq_n; nout = nout + 1)
                if (rdq_v[nout] > 0) rdq_v[nout] = rdq_v[nout] - 1;
            src_rdata_valid <= 1'b0; src_rdata_last <= 1'b0; src_rsp_done <= 1'b0;
            if (rdq_n > 0 && rdq_v[0] == 0 && !(p_dead == 1 && rd_req_cnt > 2)) begin
                src_rsp_done <= 1'b1; rd_done_cnt = rd_done_cnt + 1; rd_outst = rd_outst - 1;
                rdq_v[0] = rdq_v[1]; rdq_v[1] = rdq_v[2]; rdq_v[2] = rdq_v[3]; rdq_n = rdq_n - 1;
            end
            // ---- accept a request
            if (src_req_valid === 1'b1 && src_req_ready === 1'b1) begin
                rd_req_cnt = rd_req_cnt + 1;
                if (ctx_cfgjob) rd_cfg_req = rd_cfg_req + 1;
                if (src_req_addr[4:0] !== 5'd0) tb_err("src_req_addr not 32-byte aligned");
                if (src_req_beats === 8'd0 || src_req_beats > 8'd8) tb_err("src_req_beats outside 1..8");
                if (^{src_req_addr, src_req_beats} === 1'bx) tb_err("src_req payload has X");
                if (ctx_model == 2 && {1'b0, src_req_addr} >= {1'b0, ctx_win_base} + SCR_OFF &&
                    {1'b0, src_req_addr} < {1'b0, ctx_win_base} + SCR_OFF + SCR_BYTES && src_req_beats !== 8'd1 && !ctx_cfgjob)
                    tb_err("plate scratch read is not a single beat");
                rq_a[rq_cnt] = src_req_addr; rq_n[rq_cnt] = (src_req_beats == 8'd0) ? 8'd1 : src_req_beats;
                rq_t[rq_cnt] = src_req_tag; rq_cnt = rq_cnt + 1; rd_outst = rd_outst + 1;
            end
            // ---- start servicing the oldest request (p_dead == 1: the memory stops answering after two requests)
            if (!rd_act && rq_cnt > 0 && !(p_dead == 1 && rd_req_cnt > 2)) begin
                rd_addr = {1'b0, rq_a[0]}; rd_left = rq_n[0]; rd_tg = rq_t[0];
                rq_a[0] = rq_a[1]; rq_n[0] = rq_n[1]; rq_t[0] = rq_t[1]; rq_cnt = rq_cnt - 1;
                rd_act = 1'b1;
                rs_rd = xsh(rs_rd);
                rd_wait = p_rlat_min + ((p_rlat_max > p_rlat_min) ? (rs_rd % (p_rlat_max - p_rlat_min + 1)) : 0);
            end
            if (rd_act) begin
                if (rd_wait > 0) rd_wait = rd_wait - 1;
                else begin
                    rd_fetch(rd_addr, dat);
                    src_rdata <= dat; src_rdata_valid <= 1'b1; src_rdata_tag <= rd_tg;
                    lastb = (rd_left == 1);
                    src_rdata_last <= lastb;
                    rd_addr = rd_addr + 33'd32; rd_left = rd_left - 1; rd_beat_cnt = rd_beat_cnt + 1;
                    if (lastb) begin
                        rd_act = 1'b0;
                        rs_rd = xsh(rs_rd);
                        extra = (p_rsp_max > p_rsp_min) ? (rs_rd % (p_rsp_max - p_rsp_min + 1)) : 0;
                        rdq_v[rdq_n] = p_rsp_min - 1 + extra; rdq_n = rdq_n + 1;
                    end else if (p_gap_pct > 0) begin
                        rs_rd = xsh(rs_rd);
                        if ((rs_rd % 100) < p_gap_pct) begin
                            rs_rd = xsh(rs_rd);
                            rd_wait = 1 + (rs_rd % p_gap_max);
                        end
                    end
                end
            end
            // ---- ready for the next cycle
            if (rd_outst < p_rmax_out) begin
                if (p_rreq_pct >= 100) src_req_ready <= 1'b1;
                else begin rs_rd = xsh(rs_rd); src_req_ready <= ((rs_rd % 100) < p_rreq_pct); end
            end else src_req_ready <= 1'b0;
        end
    end

    // ================================================================== write port model (arbiter client 3)
    integer    wq_cnt, wd_cnt, wq_idx, wr_outst, wdq_n;
    reg [31:0] wq_a [0:1];
    reg [7:0]  wq_n [0:1];
    reg [255:0] wd_d [0:1];
    reg [31:0] wd_m [0:1];
    integer    wdq_v [0:3];
    reg [31:0] rs_wr;
    integer    wr_req_cnt, wr_beat_cnt, wr_rsp_cnt, wr_bad_cnt, wr_dup_cnt;
    reg        wr_pv, wr_prdy, wr_dv, wr_drdy, wr_pbusy;
    reg [31:0] wr_pa, wr_pm;
    reg [7:0]  wr_pn;
    reg [255:0] wr_pd;
    initial begin rs_wr = 32'h2468_ACE1; wr_req_cnt = 0; wr_beat_cnt = 0; wr_rsp_cnt = 0; wr_bad_cnt = 0; wr_dup_cnt = 0;
        wr_pv = 0; wr_prdy = 0; wr_dv = 0; wr_drdy = 0; wr_pa = 0; wr_pm = 0; wr_pn = 0; wr_pd = 0; wr_pbusy = 0; end

    // apply one granted beat to the destination window, with the region/ordering checks
    task wr_apply(input [31:0] a, input [255:0] d, input [31:0] m);
        reg [32:0]  rel;
        integer     beat, row, kk, i;
        reg [255:0] tmp;
        begin
            rel = {1'b0, a} - {1'b0, ctx_win_base};
            if ({1'b0, a} < {1'b0, ctx_win_base} || rel >= WIN_BYTES) begin
                wr_bad_cnt = wr_bad_cnt + 1;
                tb_err("destination write outside the 1 MiB arena window");
                if (!obs_mode) $display("TB_P10_PREPROC:   addr=%08h win_base=%08h", a, ctx_win_base);
            end else begin
                beat = rel >> 5;
                if (rel < ctx_ntens * 32) begin                      // tensor region: order inside a row
                    row = rel / ctx_dw;
                    kk  = (rel % ctx_dw) >> 5;
                    if (row_last[row] >= kk) begin
                        wr_bad_cnt = wr_bad_cnt + 1;
                        tb_err("tensor beats not in increasing address order inside a row");
                    end
                    row_last[row] = kk;
                end else if (ctx_model == 2 && rel >= SCR_OFF && rel < SCR_OFF + ctx_nscr * 32) begin
                    // plate scratch beat: legal
                end else begin
                    wr_bad_cnt = wr_bad_cnt + 1;
                    tb_err("destination write outside the tensor/scratch region of this job");
                    if (!obs_mode) $display("TB_P10_PREPROC:   rel=%0h ntens=%0d nscr=%0d", rel, ctx_ntens, ctx_nscr);
                    beat = -1;
                end
                if (beat >= 0) begin
                    if (wcnt[beat] != 2'd0) wr_dup_cnt = wr_dup_cnt + 1;
                    if (wcnt[beat] != 2'd3) wcnt[beat] = wcnt[beat] + 2'd1;
                    if (m == 32'hFFFF_FFFF) dmem[beat] = d;
                    else begin
                        tmp = dmem[beat];
                        for (i = 0; i < 32; i = i + 1) if (m[i]) tmp[8*i +: 8] = d[8*i +: 8];
                        dmem[beat] = tmp;
                    end
                end
            end
        end
    endtask

    always @(posedge clk) begin : p_write
        integer nout, extra;
        reg [31:0] r;
        if (!rst_n) begin
            wq_cnt = 0; wd_cnt = 0; wq_idx = 0; wr_outst = 0; wdq_n = 0;
            wr_pv = 1'b0; wr_prdy = 1'b0; wr_dv = 1'b0; wr_drdy = 1'b0; wr_pbusy = 1'b0;
            dst_req_ready <= 1'b0; dst_wdata_ready <= 1'b0; dst_rsp_done <= 1'b0;
        end else begin
            // ---- channel protocol checks
            if (wr_pv && !wr_prdy) begin
                if (dst_req_valid !== 1'b1) tb_err("dst_req_valid dropped before dst_req_ready");
                else if (dst_req_addr !== wr_pa || dst_req_beats !== wr_pn) tb_err("dst_req payload changed while stalled");
            end
            if (wr_dv && !wr_drdy) begin
                if (dst_wdata_valid !== 1'b1) tb_err("dst_wdata_valid dropped before dst_wdata_ready");
                else if (dst_wdata !== wr_pd || dst_wmask !== wr_pm) tb_err("dst_wdata payload changed while stalled");
            end
            wr_pv = (dst_req_valid === 1'b1); wr_prdy = dst_req_ready; wr_pa = dst_req_addr; wr_pn = dst_req_beats;
            wr_dv = (dst_wdata_valid === 1'b1); wr_drdy = dst_wdata_ready; wr_pd = dst_wdata; wr_pm = dst_wmask;
            if (dst_req_valid === 1'bx || dst_wdata_valid === 1'bx) tb_err("dst valid is X");
            if (ctx_idle && (dst_req_valid === 1'b1 || dst_wdata_valid === 1'b1) && !fl_idle_wr) begin
                fl_idle_wr = 1'b1; tb_err("destination valid while the block must be idle");
            end
            if (ctx_cfgjob && (dst_req_valid === 1'b1 || dst_wdata_valid === 1'b1) && !fl_cfg_wr) begin
                fl_cfg_wr = 1'b1; tb_err("CFG_ERROR job drives the DDR write channel");
            end
            // ---- Addendum 17.8: BUSY drops (DONE rises) only after the write FIFO is empty and the last response returned
            if (busy !== 1'b1 && wr_pbusy && ctx_run) begin
                if (!(wq_cnt == 0 && wd_cnt == 0 && wdq_n == 0 && wr_outst == 0))
                    tb_err("BUSY dropped before the write FIFO was empty / last write response returned");
            end
            wr_pbusy = (busy === 1'b1);
            // ---- response pulses that are due
            for (nout = 0; nout < wdq_n; nout = nout + 1)
                if (wdq_v[nout] > 0) wdq_v[nout] = wdq_v[nout] - 1;
            dst_rsp_done <= 1'b0;
            if (wdq_n > 0 && wdq_v[0] == 0 && p_dead != 2) begin
                dst_rsp_done <= 1'b1; wr_rsp_cnt = wr_rsp_cnt + 1; wr_outst = wr_outst - 1;
                wdq_v[0] = wdq_v[1]; wdq_v[1] = wdq_v[2]; wdq_v[2] = wdq_v[3]; wdq_n = wdq_n - 1;
            end
            // ---- accept a request / a data beat
            if (dst_req_valid === 1'b1 && dst_req_ready === 1'b1) begin
                wr_req_cnt = wr_req_cnt + 1;
                if (dst_req_addr[4:0] !== 5'd0) tb_err("dst_req_addr not 32-byte aligned");
                if (dst_req_beats !== 8'd1) tb_err("dst_req_beats is not 1 (one single-beat write per beat)");
                if (^{dst_req_addr, dst_req_beats} === 1'bx) tb_err("dst_req payload has X");
                wq_a[wq_cnt] = dst_req_addr; wq_n[wq_cnt] = (dst_req_beats == 8'd0) ? 8'd1 : dst_req_beats;
                wq_cnt = wq_cnt + 1; wr_outst = wr_outst + 1;
            end
            if (dst_wdata_valid === 1'b1 && dst_wdata_ready === 1'b1) begin
                if (dst_wmask !== 32'hFFFF_FFFF) tb_err("dst_wmask is not the full 32-byte mask");
                if (^{dst_wdata, dst_wmask} === 1'bx) tb_err("dst_wdata/dst_wmask has X");
                wd_d[wd_cnt] = dst_wdata; wd_m[wd_cnt] = dst_wmask; wd_cnt = wd_cnt + 1;
            end
            // ---- grant: command and data both present
            if (wq_cnt > 0 && wd_cnt > 0) begin
                if (p_wgo_pct >= 100) r = 0; else begin rs_wr = xsh(rs_wr); r = rs_wr % 100; end
                if (r < p_wgo_pct) begin
                    wr_apply(wq_a[0] + 32 * wq_idx, wd_d[0], wd_m[0]);
                    wr_beat_cnt = wr_beat_cnt + 1;
                    wd_d[0] = wd_d[1]; wd_m[0] = wd_m[1]; wd_cnt = wd_cnt - 1;
                    wq_idx = wq_idx + 1;
                    if (wq_idx == wq_n[0]) begin
                        wq_a[0] = wq_a[1]; wq_n[0] = wq_n[1]; wq_cnt = wq_cnt - 1; wq_idx = 0;
                        rs_wr = xsh(rs_wr);
                        extra = (p_rsp_max > p_rsp_min) ? (rs_wr % (p_rsp_max - p_rsp_min + 1)) : 0;
                        wdq_v[wdq_n] = p_rsp_min - 1 + extra; wdq_n = wdq_n + 1;
                    end
                end
            end
            // ---- ready for the next cycle
            if (p_dead == 3) begin dst_req_ready <= 1'b0; dst_wdata_ready <= 1'b0; end
            else if (wq_cnt < 2 && wr_outst < p_wmax_out) begin
                if (p_wreq_pct >= 100) dst_req_ready <= 1'b1;
                else begin rs_wr = xsh(rs_wr); dst_req_ready <= ((rs_wr % 100) < p_wreq_pct); end
            end else dst_req_ready <= 1'b0;
            if (p_dead == 3) begin end
            else if (wd_cnt < 2) begin
                if (p_wdat_pct >= 100) dst_wdata_ready <= 1'b1;
                else begin rs_wr = xsh(rs_wr); dst_wdata_ready <= ((rs_wr % 100) < p_wdat_pct); end
            end else dst_wdata_ready <= 1'b0;
        end
    end

    // ================================================================== status monitor
    reg     pm_b, pm_d, pm_e, pm_dp, pm_ep;
    integer pm_done_rise, pm_err_rise, pm_busy_rise, pm_dp_cnt, pm_ep_cnt, pm_busy_cyc, pm_eb_cnt;
    reg     stale_done;
    initial begin pm_b = 0; pm_d = 0; pm_e = 0; pm_dp = 0; pm_ep = 0; pm_done_rise = 0; pm_err_rise = 0; pm_busy_rise = 0;
        pm_dp_cnt = 0; pm_ep_cnt = 0; pm_busy_cyc = 0; pm_eb_cnt = 0; stale_done = 1'b0; end
    always @(posedge clk) begin : p_status
        if (!rst_n) begin
            pm_b = 1'b0; pm_d = 1'b0; pm_e = 1'b0; pm_dp = 1'b0; pm_ep = 1'b0;
        end else begin
            if ((^{busy, done, error, done_pulse, error_pulse}) === 1'bx) tb_err("status output busy/done/error/pulse is X");
            if (busy === 1'b1) pm_busy_cyc = pm_busy_cyc + 1;
            if (busy === 1'b1 && pm_b === 1'b0) pm_busy_rise = pm_busy_rise + 1;
            if (done === 1'b1 && pm_d === 1'b0) begin
                pm_done_rise = pm_done_rise + 1;
                if (ctx_run && busy !== 1'b0) tb_err("BUSY did not drop in the cycle DONE rose");
                if (ctx_run && pm_b !== 1'b1) tb_err("DONE rose without BUSY in the previous cycle");
            end
            if (busy !== 1'b1 && pm_b === 1'b1 && ctx_run && done !== 1'b1)
                tb_err("BUSY dropped but DONE is not set in the same cycle");
            if (error === 1'b1 && pm_e === 1'b0) pm_err_rise = pm_err_rise + 1;
            if (error === 1'b1 && busy === 1'b1) pm_eb_cnt = pm_eb_cnt + 1;      // ERROR with BUSY still set (observation)
            if (done_pulse === 1'b1) begin
                pm_dp_cnt = pm_dp_cnt + 1;
                if (pm_dp === 1'b1) tb_err("done_pulse is wider than one cycle");
            end
            if (error_pulse === 1'b1) begin
                pm_ep_cnt = pm_ep_cnt + 1;
                if (pm_ep === 1'b1) tb_err("error_pulse is wider than one cycle");
            end
            if (ctx_idle && (busy === 1'b1 || done_pulse === 1'b1 || error_pulse === 1'b1) && !fl_idle_st) begin
                fl_idle_st = 1'b1; tb_err("busy/done_pulse/error_pulse active while the block must be idle");
            end
            pm_b = (busy === 1'b1); pm_d = (done === 1'b1); pm_e = (error === 1'b1);
            pm_dp = (done_pulse === 1'b1); pm_ep = (error_pulse === 1'b1);
        end
    end

    // ================================================================== APB master
    reg chk_slverr;                         // pslverr is only checked on mapped registers
    reg last_slverr;
    initial begin chk_slverr = 1'b1; last_slverr = 1'b0; end
    task apb_write(input [7:0] a, input [31:0] d);
        integer w;
        begin
            @(posedge clk);
            psel <= 1'b1; penable <= 1'b0; pwrite <= 1'b1; paddr <= a; pwdata <= d;
            @(posedge clk);
            penable <= 1'b1;
            @(posedge clk);
            w = 0;
            while (pready !== 1'b1 && w < 64) begin w = w + 1; @(posedge clk); end
            check(pready === 1'b1, "APB write: pready never asserted");
            last_slverr = (pslverr === 1'b1);
            if (chk_slverr) check(pslverr !== 1'b1, "APB write: pslverr on a mapped register");
            psel <= 1'b0; penable <= 1'b0; pwrite <= 1'b0;
        end
    endtask
    task apb_read(input [7:0] a, output [31:0] d);
        integer w;
        begin
            @(posedge clk);
            psel <= 1'b1; penable <= 1'b0; pwrite <= 1'b0; paddr <= a;
            @(posedge clk);
            penable <= 1'b1;
            @(posedge clk);
            w = 0;
            while (pready !== 1'b1 && w < 64) begin w = w + 1; @(posedge clk); end
            check(pready === 1'b1, "APB read: pready never asserted");
            last_slverr = (pslverr === 1'b1);
            if (chk_slverr) check(pslverr !== 1'b1, "APB read: pslverr on a mapped register");
            d = prdata;
            psel <= 1'b0; penable <= 1'b0;
        end
    endtask
    task rw_exact(input [7:0] a, input [31:0] wv);
        reg [31:0] rv;
        begin
            apb_write(a, wv);
            apb_read(a, rv);
            checks = checks + 1;
            if (rv !== wv) begin
                tb_err("register readback differs from the written value");
                if (!obs_mode) $display("TB_P10_PREPROC:   reg=%02h wrote=%08h read=%08h", a, wv, rv);
            end
        end
    endtask
    // expected readback of PRE_CTRL for a START=0 write: [6] IRQ_EN, [4] DST_ARENA, [3:1] MODEL kept; [5], [31:7] read 0
    function [31:0] ctrl_rb(input [31:0] w);
        begin ctrl_rb = {25'd0, w[6], 1'b0, w[4:1], 1'b0}; end
    endfunction

    // ================================================================== case table
    reg [31:0] cw [0:MAXC*NW-1];
    integer    ncases, shard_k, shard_n, only_idx, from_idx, to_idx, rst_each, verbose, no_directed, directed_only, wd_mult;
    integer    prof_force;
    reg        force_obs;
    string     vecdir;
    reg [31:0] rs_main;
    reg        pending_idle;
    integer    cases_run, cfg_run, tot_cycles;
    integer    cov_run [0:3], cov_cfg [0:7], cov_prof [0:8];     // executed jobs per model / CFG jobs per model field / profile
    integer    cov_i;
    initial begin
        for (cov_i = 0; cov_i < 4; cov_i = cov_i + 1) cov_run[cov_i] = 0;
        for (cov_i = 0; cov_i < 8; cov_i = cov_i + 1) cov_cfg[cov_i] = 0;
        for (cov_i = 0; cov_i < 9; cov_i = cov_i + 1) cov_prof[cov_i] = 0;
    end
    integer    ord [0:14];

    // fields of the case under execution
    integer    g_idx, g_kind, g_model, g_arena, g_frame, g_prof, g_flags, g_ntens, g_nscr, g_grp;
    reg [31:0] g_src, g_dst, g_shape, g_crop0, g_crop1, g_scale, g_ctrl;
    reg [31:0] g_h [0:7];

    function [31:0] cfield(input integer i, input integer k);
        begin cfield = cw[i * NW + k]; end
    endfunction

    task load_case(input integer i);
        integer k;
        begin
            g_idx = cfield(i, 0); g_kind = cfield(i, 1); g_model = cfield(i, 2); g_arena = cfield(i, 3);
            g_frame = cfield(i, 4); g_prof = cfield(i, 5); g_flags = cfield(i, 6);
            g_src = cfield(i, 7); g_dst = cfield(i, 8); g_shape = cfield(i, 9);
            g_crop0 = cfield(i, 10); g_crop1 = cfield(i, 11); g_scale = cfield(i, 12);
            for (k = 0; k < 8; k = k + 1) g_h[k] = cfield(i, 13 + k);
            g_ntens = cfield(i, 21); g_nscr = cfield(i, 22); g_grp = cfield(i, 23);
            if (prof_force >= 0) g_prof = prof_force;
        end
    endtask

    // fill the window regions of this job with a recognisable sentinel and clear the bookkeeping (negedge only)
    task init_window;
        integer b;
        begin
            for (b = 0; b < g_ntens; b = b + 1) begin dmem[b] = {8{32'hDEC0_0000 | b[15:0]}}; wcnt[b] = 2'd0; end
            for (b = 0; b < g_nscr; b = b + 1) begin
                dmem[SCR_BEAT0 + b] = {8{32'h5C00_0000 | b[15:0]}}; wcnt[SCR_BEAT0 + b] = 2'd0;
            end
            for (b = 0; b < 1152; b = b + 1) row_last[b] = -1;
        end
    endtask

    task clear_counters;
        begin
            rd_req_cnt = 0; rd_beat_cnt = 0; rd_done_cnt = 0; rd_bad_cnt = 0; rd_cfg_req = 0; rd_pend_at_done = 0;
            wr_req_cnt = 0; wr_beat_cnt = 0; wr_rsp_cnt = 0; wr_bad_cnt = 0; wr_dup_cnt = 0;
            pm_done_rise = 0; pm_err_rise = 0; pm_busy_rise = 0; pm_dp_cnt = 0; pm_ep_cnt = 0; pm_busy_cyc = 0; pm_eb_cnt = 0;
            fl_cfg_wr = 1'b0;
        end
    endtask

    // context seen by the models (negedge only)
    task set_context;
        begin
            ctx_src_base = g_src;
            ctx_win_base = g_dst + (g_arena ? 32'h0010_0000 : 32'd0);
            ctx_model = g_model; ctx_frame = g_frame;
            ctx_dw = g_shape[15:0];
            if (ctx_dw == 0) ctx_dw = 32;
            ctx_ntens = g_ntens; ctx_nscr = g_nscr;
            ctx_cfgjob = (g_kind == 1);
            set_profile(g_prof);
        end
    endtask

    task idle_window(input integer n);
        begin
            @(negedge clk);
            fl_idle_rd = 1'b0; fl_idle_wr = 1'b0; fl_idle_st = 1'b0;
            ctx_idle = 1'b1;
            repeat (n) @(negedge clk);
            ctx_idle = 1'b0;
        end
    endtask

    task do_reset(input integer n);
        begin
            @(negedge clk);
            ctx_run = 1'b0; ctx_idle = 1'b0;
            rst_n = 1'b0;
            repeat (n) @(negedge clk);
            rst_n = 1'b1;
            repeat (3) @(negedge clk);
            pending_idle = 1'b0; stale_done = 1'b0;
        end
    endtask

    // program the registers of the loaded case in a shuffled order (CTRL carries noise in the reserved bits)
    task program_case;
        integer k, j, t;
        reg [7:0]  ad;
        reg [31:0] dv;
        begin
            rs_main = xsh(rs_main);
            g_ctrl = (rs_main[0] ? {rs_main[31:8], 7'd0} : 32'd0) | (rs_main[1] ? 32'h20 : 32'h0) |
                     (rs_main[2] ? 32'h40 : 32'h0) | (g_arena ? 32'h10 : 32'h0) | ((g_model & 7) << 1);
            for (k = 0; k < 15; k = k + 1) ord[k] = k;
            rs_main = xsh(rs_main);
            if (rs_main[3:0] < 4'd6) begin
                for (k = 14; k > 0; k = k - 1) begin
                    rs_main = xsh(rs_main);
                    j = rs_main % (k + 1);
                    t = ord[k]; ord[k] = ord[j]; ord[j] = t;
                end
            end else if (rs_main[3:0] < 4'd9) begin
                for (k = 0; k < 15; k = k + 1) ord[k] = 14 - k;
            end
            for (k = 0; k < 15; k = k + 1) begin
                t = ord[k];
                if (t == 0)      begin ad = A_CTRL;  dv = g_ctrl;  end
                else if (t == 1) begin ad = A_SRC;   dv = g_src;   end
                else if (t == 2) begin ad = A_DST;   dv = g_dst;   end
                else if (t == 3) begin ad = A_SHAPE; dv = g_shape; end
                else if (t == 4) begin ad = A_CROP0; dv = g_crop0; end
                else if (t == 5) begin ad = A_CROP1; dv = g_crop1; end
                else if (t == 6) begin ad = A_SCALE; dv = g_scale; end
                else begin ad = A_HOMO + 4 * (t - 7); dv = g_h[t - 7]; end
                apb_write(ad, dv);
            end
        end
    endtask

    task readback_case;
        reg [31:0] rv, ex;
        integer k;
        begin
            apb_read(A_CTRL, rv);
            ex = ctrl_rb(g_ctrl);
            checks = checks + 1;
            if ({rv[6], rv[4:0]} !== {ex[6], ex[4:0]}) begin
                tb_err("PRE_CTRL readback (MODEL/DST_ARENA/IRQ_EN/START) wrong");
                if (!obs_mode) $display("TB_P10_PREPROC:   wrote=%08h read=%08h", g_ctrl, rv);
            end
            if (rv[5] !== g_ctrl[5] || rv[31:7] !== g_ctrl[31:7]) note("PRE_CTRL reserved bits [5],[31:7] do not read back as written", rv ^ g_ctrl);
            else if (g_ctrl[5] || g_ctrl[31:7] != 0) note("PRE_CTRL reserved bits [5],[31:7] are stored and read back as written", rv);
            apb_read(A_SRC, rv);   check(rv === g_src,   "PRE_SRC readback");
            apb_read(A_DST, rv);   check(rv === g_dst,   "PRE_DST readback");
            apb_read(A_SHAPE, rv); check(rv === g_shape, "PRE_SHAPE readback");
            apb_read(A_CROP0, rv); check(rv === g_crop0, "PRE_CROP (0x10) readback");
            apb_read(A_CROP1, rv); check(rv === g_crop1, "PRE_CROP (0x14) readback");
            apb_read(A_SCALE, rv); check(rv === g_scale, "PRE_SCALE readback");
            for (k = 0; k < 8; k = k + 1) begin
                apb_read(A_HOMO + 4 * k, rv);
                checks = checks + 1;
                if (rv !== g_h[k]) begin
                    tb_err("PRE_HOMO readback");
                    if (!obs_mode) $display("TB_P10_PREPROC:   h%0d wrote=%08h read=%08h", k, g_h[k], rv);
                end
            end
        end
    endtask

    // ---------------------------------------------------------------- the job
    integer    j_cyc;
    reg        j_timeout;
    reg [31:0] j_st0;
    reg [15:0] phase_mask;                      // PRE_STATUS.PHASE values seen while polling (observation)
    integer    cfg_busy_max;                    // longest BUSY time of a CFG_ERROR job (observation)
    initial begin phase_mask = 16'd0; cfg_busy_max = 0; end

    function job_finished(input stale);
        begin
            if (stale) job_finished = (pm_busy_rise > 0) && (busy === 1'b0);
            else       job_finished = (done === 1'b1) || (error === 1'b1);
        end
    endfunction

    function integer job_budget(input integer model, input integer prof);
        integer b;
        begin
            case (model)
                0: b = 30000000;
                2: b = 9000000;
                default: b = 1500000;
            endcase
            if (prof == 5) b = b * 3;
            else if (prof == 8) b = b * 12;
            else if (prof == 4 || prof == 2) b = b * 2;
            if (g_kind == 1) b = 20000;                 // a CFG_ERROR job must end after a few dozen cycles (no DDR traffic)
            job_budget = b * wd_mult;
        end
    endfunction

    // start the loaded case, wait for completion (polling over APB when asked)
    task start_and_wait(input integer pollmode, input scribble);
        reg [31:0] rv;
        integer nxt, tmo;
        begin
            @(negedge clk);
            ctx_idle = 1'b0; ctx_run = (g_kind == 0);
            clear_counters;
            tmo = job_budget(g_model, g_prof);
            apb_write(A_CTRL, g_ctrl | 32'h1);
            apb_read(A_CTRL, rv);
            check(rv[0] === 1'b0, "PRE_CTRL.START did not self-clear");
            apb_read(A_STATUS, j_st0);
            if (!stale_done && g_kind == 0 && (j_st0[2:0] === 3'b000))
                tb_err("PRE_STATUS looks idle (BUSY=DONE=ERROR=0) right after START");
            if (stale_done) note("STATUS right after START with a stale DONE: DONE bit", j_st0[1]);
            j_cyc = 0; j_timeout = 1'b0;
            nxt = 20 + (rs_main[7:0] % 60);
            while (!job_finished(stale_done) && j_cyc < tmo) begin
                @(negedge clk);
                j_cyc = j_cyc + 1;
                if (pollmode != 0 && j_cyc >= nxt && !job_finished(stale_done)) begin
                    apb_read(A_STATUS, rv);
                    j_cyc = j_cyc + 3;
                    checks = checks + 1;
                    if ((^rv[15:12]) !== 1'bx) phase_mask[rv[15:12]] = 1'b1;
                    if (rv[2:0] === 3'b000) tb_err("PRE_STATUS shows BUSY=DONE=ERROR=0 while the job runs");
                    if (g_kind == 0 && rv[0] === 1'b1 && rv[11:8] !== (g_model & 15)) tb_err("PRE_STATUS.MODEL wrong while BUSY");
                    rs_main = xsh(rs_main);
                    if (rs_main[9] && !job_finished(stale_done)) begin          // PRE_DONE mirrors BUSY/DONE/ERROR
                        apb_read(A_DONE, rv);
                        j_cyc = j_cyc + 3;
                        checks = checks + 1;
                        if (rv[2:0] === 3'b000) tb_err("PRE_DONE shows BUSY=DONE=ERROR=0 while the job runs");
                    end
                    nxt = j_cyc + ((pollmode == 2) ? (1 + rs_main % 5) : (20 + (rs_main % 400)));
                end
                if (scribble && j_cyc == 50) begin
                    // observation only: change configuration registers while the job runs
                    apb_write(A_SRC, g_src ^ 32'h0000_0400);
                    apb_write(A_CROP0, g_crop0 ^ 32'h0001_0001);
                    apb_write(A_CROP1, g_crop1 ^ 32'h0003_0003);
                    apb_write(A_SCALE, g_scale ^ 32'h0010_0010);
                    apb_write(A_DST, g_dst ^ 32'h0000_2000);
                    apb_write(A_SHAPE, 32'h0020_0040);
                    apb_write(A_HOMO, 32'h0000_0001);
                    j_cyc = j_cyc + 30;
                end
            end
            if (!job_finished(stale_done)) begin
                j_timeout = 1'b1;
                tb_err("job did not finish (watchdog)");
                $display("TB_P10_PREPROC:   rd_req=%0d rd_beats=%0d wr_req=%0d wr_beats=%0d busy=%b", rd_req_cnt, rd_beat_cnt,
                         wr_req_cnt, wr_beat_cnt, busy);
            end
            tot_cycles = tot_cycles + j_cyc;
        end
    endtask

    // post-job checks for a RUN case
    task finish_run;
        reg [31:0] st, dn;
        integer b, lane, mism, c, y, x, off, dup, miss;
        reg [255:0] gtr, etr;
        begin
            @(negedge clk);
            ctx_run = 1'b0;
            apb_read(A_STATUS, st);
            apb_read(A_DONE, dn);
            check(st[0] === 1'b0, "PRE_STATUS.BUSY still set after DONE");
            check(st[1] === 1'b1, "PRE_STATUS.DONE not set");
            check(st[2] === 1'b0, "PRE_STATUS.ERROR set on a valid job");
            check(st[3] === 1'b0, "PRE_STATUS.SRC_FAULT set");
            check(st[4] === 1'b0, "PRE_STATUS.DST_FAULT set");
            check(st[5] === 1'b0, "PRE_STATUS.CFG_ERROR set on a valid job");
            check(st[11:8] === (g_model & 15), "PRE_STATUS.MODEL does not hold the job model");
            check(dn[2:0] === 3'b001, "PRE_DONE is not DONE=1 ERROR=0 BUSY=0");
            check(done === 1'b1 && error === 1'b0 && busy === 1'b0, "done/error/busy outputs inconsistent after the job");
            if (!j_timeout) begin
                if (!stale_done) check(pm_done_rise == 1, "DONE did not rise exactly once");
                if (pm_dp_cnt != 1) note("done_pulse count per job (expected 1)", pm_dp_cnt);
                check(pm_ep_cnt == 0, "error_pulse during a valid job");
            end
            if (rd_pend_at_done != 0) note("BUSY dropped while a source read response was still pending", rd_pend_at_done);
            check(rd_req_cnt > 0, "no source read at all");
            check(rd_done_cnt == rd_req_cnt || rd_pend_at_done != 0, "source requests / responses unbalanced at job end");
            check(wr_rsp_cnt == wr_req_cnt, "write requests / responses unbalanced at job end");
            check(wr_beat_cnt == g_ntens + g_nscr, "number of written beats != tensor (+scratch) beats");
            check(rd_bad_cnt == 0 && wr_bad_cnt == 0, "illegal read/write address seen");
            // tensor content, one check per beat, plus one write-once check per beat; a case with differing beats is
            // ONE error (the number of differing beats is printed)
            mism = 0; dup = 0; miss = 0;
            for (b = 0; b < g_ntens; b = b + 1) begin
                gtr = dmem[b]; etr = expm[b];
                checks = checks + 2;
                if (gtr !== etr) begin
                    mism = mism + 1;
                    if (mism <= 3 && shown < MAXSHOW && !obs_mode) begin
                        shown = shown + 1;
                        for (lane = 0; lane < 32; lane = lane + 1)
                            if (gtr[8*lane +: 8] !== etr[8*lane +: 8]) begin
                                off = b * 32 + lane;
                                c = off / (ctx_dw * g_shape[31:16]);
                                y = (off % (ctx_dw * g_shape[31:16])) / ctx_dw;
                                x = off % ctx_dw;
                                $display("TB_P10_PREPROC: MISMATCH [case %0d] tensor beat %0d (c=%0d y=%0d x=%0d): got %02h exp %02h",
                                         cur_case, b, c, y, x, gtr[8*lane +: 8], etr[8*lane +: 8]);
                                lane = 32;
                            end
                    end
                end
                if (wcnt[b] != 2'd1) begin if (wcnt[b] == 2'd0) miss = miss + 1; else dup = dup + 1; end
            end
            if (mism != 0) begin
                bump_err;
                if (!obs_mode) $display("TB_P10_PREPROC: MISMATCH [case %0d] %0d of %0d tensor beats differ", cur_case, mism, g_ntens);
            end
            if (miss != 0 || dup != 0) begin
                bump_err;
                if (!obs_mode) $display("TB_P10_PREPROC: MISMATCH [case %0d] tensor beats never written=%0d written more than once=%0d", cur_case, miss, dup);
            end
            if (g_nscr != 0) begin
                mism = 0; dup = 0; miss = 0;
                for (b = 0; b < g_nscr; b = b + 1) begin
                    checks = checks + 2;
                    if (dmem[SCR_BEAT0 + b] !== scrm[b]) begin
                        mism = mism + 1;
                        if (mism <= 2 && shown < MAXSHOW && !obs_mode) begin
                            shown = shown + 1;
                            $display("TB_P10_PREPROC: MISMATCH [case %0d] plate scratch beat %0d (iy=%0d ix=%0d): got %0h exp %0h",
                                     cur_case, b, b / 192, b % 192, dmem[SCR_BEAT0 + b], scrm[b]);
                        end
                    end
                    if (wcnt[SCR_BEAT0 + b] != 2'd1) begin if (wcnt[SCR_BEAT0 + b] == 2'd0) miss = miss + 1; else dup = dup + 1; end
                end
                if (mism != 0) begin
                    bump_err;
                    if (!obs_mode) $display("TB_P10_PREPROC: MISMATCH [case %0d] %0d of %0d scratch beats differ", cur_case, mism, g_nscr);
                end
                if (miss != 0 || dup != 0) begin
                    bump_err;
                    if (!obs_mode) $display("TB_P10_PREPROC: MISMATCH [case %0d] scratch beats never written=%0d written more than once=%0d", cur_case, miss, dup);
                end
            end
        end
    endtask

    // post-job checks for a CFG_ERROR case
    task finish_cfg;
        reg [31:0] st, dn;
        begin
            @(negedge clk);
            ctx_run = 1'b0;
            apb_read(A_STATUS, st);
            apb_read(A_DONE, dn);
            check(st[0] === 1'b0, "CFG_ERROR job: BUSY still set");
            check(st[2] === 1'b1, "CFG_ERROR job: PRE_STATUS.ERROR not set");
            check(st[5] === 1'b1, "CFG_ERROR job: PRE_STATUS.CFG_ERROR not set");
            check(st[3] === 1'b0 && st[4] === 1'b0, "CFG_ERROR job: SRC_FAULT/DST_FAULT set");
            check(dn[1] === 1'b1, "CFG_ERROR job: PRE_DONE.ERROR not set");
            check(dn[2] === 1'b0, "CFG_ERROR job: PRE_DONE.BUSY set");
            check(error === 1'b1 && busy === 1'b0, "CFG_ERROR job: error/busy outputs inconsistent");
            check(wr_req_cnt == 0 && wr_beat_cnt == 0, "CFG_ERROR job wrote to DDR");
            if (st[1] !== 1'b0) note("CFG_ERROR job: PRE_STATUS.DONE also set (bit1)", st[1]);
            if (st[11:8] !== (g_model & 15)) note("CFG_ERROR job: PRE_STATUS.MODEL", st[11:8]);
            if (pm_ep_cnt != 1) note("error_pulse count for a CFG_ERROR job (expected 1)", pm_ep_cnt);
            if (pm_dp_cnt != 0) note("done_pulse count for a CFG_ERROR job", pm_dp_cnt);
            if (rd_cfg_req != 0) note("CFG_ERROR job issued source reads", rd_cfg_req);
            if (pm_busy_rise != 0) note("CFG_ERROR job raised BUSY (rising count)", pm_busy_rise);
            if (pm_eb_cnt != 0) note("CFG_ERROR job: cycles with ERROR and BUSY both set", pm_eb_cnt);
            if (pm_busy_cyc > cfg_busy_max) cfg_busy_max = pm_busy_cyc;
        end
    endtask

    task clear_status(input expect_err);
        reg [31:0] st, dn;
        begin
            apb_write(A_DONE, 32'h0000_0001);
            apb_read(A_DONE, dn);
            apb_read(A_STATUS, st);
            check(dn[1:0] === 2'b00, "PRE_DONE W1C did not clear DONE/ERROR");
            check(st[1] === 1'b0 && st[2] === 1'b0, "PRE_STATUS DONE/ERROR still set after W1C");
            check(done === 1'b0 && error === 1'b0, "done/error outputs still set after W1C");
            if (expect_err && st[5] !== 1'b0) note("CFG_ERROR bit survives the W1C of DONE/ERROR", st[5]);
            if (!expect_err) check(st[5:3] === 3'b000, "fault bits set after W1C of a valid job");
        end
    endtask

    task run_case(input integer i);
        begin
            cur_case = i;
            load_case(i);
            if (rst_each) do_reset(2);
            // idle window of the previous job (skipped for back-to-back jobs)
            if (pending_idle && !(g_flags & FL_B2B)) begin
                idle_window(IDLE_CYC);
                check(pm_dp_cnt <= 1 && pm_ep_cnt <= 1, "late done/error pulses after the job");
            end
            pending_idle = 1'b0;
            if (!frame_ok[g_frame]) tb_err("case needs a frame file that was not generated");
            @(negedge clk);
            set_context;
            init_window;
            if (g_kind == 0) begin
                $readmemh($sformatf("%s/exp_%0d.hex", vecdir, g_idx), expm, 0, g_ntens - 1);
                if (g_nscr != 0) $readmemh($sformatf("%s/scr_%0d.hex", vecdir, g_idx), scrm, 0, g_nscr - 1);
            end
            rs_rd = 32'h1357_9BDF ^ (g_idx * 32'h9E37_79B1);
            rs_wr = 32'h2468_ACE1 ^ (g_idx * 32'h85EB_CA6B);
            rs_main = 32'h0F1E_2D3C ^ (g_idx * 32'hC2B2_AE35);
            if (rs_rd == 0) rs_rd = 1;
            if (rs_wr == 0) rs_wr = 1;
            if (rs_main == 0) rs_main = 1;
            obs_mode = ((g_flags & FL_SCRIBBLE) != 0) || force_obs;
            obs_errs = 0;
            program_case;
            readback_case;
            if (!stale_done) begin
                apb_read(A_STATUS, j_st0);
                check(j_st0[5:0] === 6'd0, "PRE_STATUS not clear before START");
            end
            start_and_wait(((g_flags & FL_POLLFAST) != 0) ? 2 : (((g_flags & FL_POLL) != 0) ? 1 : 0), (g_flags & FL_SCRIBBLE) != 0);
            if (j_timeout) begin
                do_reset(3);
            end else begin
                if (g_kind == 0) finish_run; else finish_cfg;
                if (g_flags & FL_NOCLEAR) stale_done = (g_kind == 0);
                else begin clear_status(g_kind == 1); stale_done = 1'b0; end
                pending_idle = 1'b1;
            end
            if (obs_mode) begin
                if (force_obs) begin
                    note("long-stall job: completed without checker findings (1 = yes)", (obs_errs == 0) && !j_timeout);
                    if (obs_errs != 0) note("long-stall job: checker findings", obs_errs);
                end else
                    note("config registers written while BUSY: checker findings (0 = registers are latched at START)", obs_errs);
                obs_mode = 1'b0;
            end
            cases_run = cases_run + 1;
            if (g_kind == 1) begin cfg_run = cfg_run + 1; cov_cfg[g_model & 7] = cov_cfg[g_model & 7] + 1; end
            else cov_run[g_model & 3] = cov_run[g_model & 3] + 1;
            cov_prof[(g_prof > 8) ? 8 : g_prof] = cov_prof[(g_prof > 8) ? 8 : g_prof] + 1;
            if (verbose) $display("TB_P10_PREPROC: case %0d kind=%0d model=%0d prof=%0d cycles=%0d rd=%0d wr=%0d", i, g_kind, g_model,
                                  g_prof, j_cyc, rd_req_cnt, wr_req_cnt);
            if ((cases_run % 8) == 0) $fflush;
        end
    endtask

    // ================================================================== directed tests
    task t_reset_values;
        reg [31:0] rv;
        integer k;
        begin
            cur_case = -10;
            apb_read(A_STATUS, rv);
            check_no_x(rv, "reset: PRE_STATUS reads X/Z (uninitialised field after reset)");
            check(rv[5:0] === 6'd0, "reset: PRE_STATUS flags not clear");
            if (rv[15:6] !== 10'd0 && (^rv) !== 1'bx) note("reset: PRE_STATUS MODEL/PHASE/reserved non-zero", rv);
            apb_read(A_DONE, rv);
            check_no_x(rv, "reset: PRE_DONE reads X/Z");
            check(rv[2:0] === 3'd0, "reset: PRE_DONE not clear");
            for (k = 0; k < 8; k = k + 1) begin
                apb_read(A_HOMO + 4 * k, rv);
                check(rv === ((k == 0 || k == 4) ? 32'h0001_0000 : 32'd0), "reset: PRE_HOMO is not the identity");
            end
            apb_read(A_CTRL, rv);
            check_no_x(rv, "reset: PRE_CTRL reads X/Z");
            check(rv[0] === 1'b0, "reset: PRE_CTRL.START set");
            if (rv !== 32'd0 && (^rv) !== 1'bx) note("reset: PRE_CTRL", rv);
            apb_read(A_SRC, rv);   check_no_x(rv, "reset: PRE_SRC reads X/Z");   if (rv !== 0 && (^rv) !== 1'bx) note("reset: PRE_SRC is not 0", rv);
            apb_read(A_DST, rv);   check_no_x(rv, "reset: PRE_DST reads X/Z");   if (rv !== 0 && (^rv) !== 1'bx) note("reset: PRE_DST is not 0", rv);
            apb_read(A_SHAPE, rv); check_no_x(rv, "reset: PRE_SHAPE reads X/Z"); if (rv !== 0 && (^rv) !== 1'bx) note("reset: PRE_SHAPE is not 0", rv);
            apb_read(A_CROP0, rv); check_no_x(rv, "reset: PRE_CROP0 reads X/Z"); if (rv !== 0 && (^rv) !== 1'bx) note("reset: PRE_CROP0 is not 0", rv);
            apb_read(A_CROP1, rv); check_no_x(rv, "reset: PRE_CROP1 reads X/Z"); if (rv !== 0 && (^rv) !== 1'bx) note("reset: PRE_CROP1 is not 0", rv);
            apb_read(A_SCALE, rv); check_no_x(rv, "reset: PRE_SCALE reads X/Z"); if (rv !== 0 && (^rv) !== 1'bx) note("reset: PRE_SCALE is not 0", rv);
            check(busy === 1'b0 && done === 1'b0 && error === 1'b0, "reset: busy/done/error outputs not clear");
            check(src_req_valid === 1'b0 && dst_req_valid === 1'b0 && dst_wdata_valid === 1'b0, "reset: DDR valids not clear");
        end
    endtask

    task t_reg_rw;
        reg [31:0] rv, wv;
        integer k, r;
        reg [7:0] regs [0:13];
        begin
            cur_case = -11;
            regs[0] = A_SRC; regs[1] = A_DST; regs[2] = A_SHAPE; regs[3] = A_CROP0; regs[4] = A_CROP1; regs[5] = A_SCALE;
            for (k = 0; k < 8; k = k + 1) regs[6 + k] = A_HOMO + 4 * k;
            rs_main = 32'hC0FF_EE11;
            for (r = 0; r < 14; r = r + 1) begin
                rw_exact(regs[r], 32'h0000_0000);
                rw_exact(regs[r], 32'hFFFF_FFFF);
                rw_exact(regs[r], 32'hAAAA_AAAA);
                rw_exact(regs[r], 32'h5555_5555);
                for (k = 0; k < 32; k = k + 1) rw_exact(regs[r], 32'd1 << k);
                for (k = 0; k < 32; k = k + 1) rw_exact(regs[r], ~(32'd1 << k));
                for (k = 0; k < 6; k = k + 1) begin rs_main = xsh(rs_main); rw_exact(regs[r], rs_main); end
            end
            // aliasing: unique values everywhere, then re-write one register at a time
            for (r = 0; r < 14; r = r + 1) apb_write(regs[r], 32'hFEED_0000 + r);
            for (r = 0; r < 14; r = r + 1) begin
                apb_read(regs[r], rv);
                check(rv === 32'hFEED_0000 + r, "register aliasing: value of another register changed");
            end
            for (r = 0; r < 14; r = r + 1) begin
                apb_write(regs[r], 32'hBEEF_0000 + r);
                for (k = 0; k < 14; k = k + 1) begin
                    apb_read(regs[k], rv);
                    wv = (k <= r) ? (32'hBEEF_0000 + k) : (32'hFEED_0000 + k);
                    check(rv === wv, "register aliasing: a write disturbed another register");
                end
            end
        end
    endtask

    task rw_exact_ctrl(input [31:0] w);
        reg [31:0] rv, ex;
        begin
            apb_write(A_CTRL, w & ~32'h1);
            apb_read(A_CTRL, rv);
            ex = ctrl_rb(w);
            checks = checks + 1;
            if ({rv[6], rv[4:0]} !== {ex[6], ex[4:0]}) begin
                tb_err("PRE_CTRL field readback");
                $display("TB_P10_PREPROC:   wrote=%08h read=%08h", w, rv);
            end
            if (rv[5] !== w[5] || rv[31:7] !== w[31:7]) note("PRE_CTRL reserved bits [5],[31:7] do not read back as written", rv ^ w);
            else if (w[5] || w[31:7] != 0) note("PRE_CTRL reserved bits [5],[31:7] are stored and read back as written", rv);
        end
    endtask

    task t_ctrl_fields;
        reg [31:0] rv;
        integer m, a, q;
        begin
            cur_case = -12;
            for (m = 0; m < 8; m = m + 1)
                for (a = 0; a < 2; a = a + 1)
                    for (q = 0; q < 2; q = q + 1) begin
                        rv = {25'd0, q[0], 1'b0, a[0], m[2:0], 1'b0};
                        rw_exact_ctrl(rv);
                        rw_exact_ctrl(rv | 32'hFFFF_FF80 | 32'h20);        // reserved bits written 1
                    end
            apb_write(A_CTRL, 32'h0);
        end
    endtask

    // undefined offsets inside the 0x00..0x4F window must not disturb anything; read-only registers ignore writes
    task t_unmapped;
        reg [31:0] rv;
        integer k;
        reg [7:0] ua [0:2];
        begin
            cur_case = -13;
            ua[0] = 8'h1C; ua[1] = 8'h48; ua[2] = 8'h4C;
            apb_write(A_SRC, 32'h1111_1120); apb_write(A_DST, 32'h2222_2240); apb_write(A_SCALE, 32'h0102_0304);
            apb_write(A_HOMO, 32'h0000_1234); apb_write(A_CROP1, 32'h00AB_00CD);
            chk_slverr = 1'b0;
            for (k = 0; k < 3; k = k + 1) begin
                apb_read(ua[k], rv);
                note("read of an undefined offset: data", {24'd0, rv});
                note("read of an undefined offset: pslverr", {63'd0, last_slverr});
                apb_write(ua[k], 32'hFFFF_FFFE);
                note("write to an undefined offset: pslverr", {63'd0, last_slverr});
            end
            chk_slverr = 1'b1;
            apb_read(A_SRC, rv);   check(rv === 32'h1111_1120, "undefined-offset write disturbed PRE_SRC");
            apb_read(A_DST, rv);   check(rv === 32'h2222_2240, "undefined-offset write disturbed PRE_DST");
            apb_read(A_SCALE, rv); check(rv === 32'h0102_0304, "undefined-offset write disturbed PRE_SCALE");
            apb_read(A_HOMO, rv);  check(rv === 32'h0000_1234, "undefined-offset write disturbed PRE_HOMO0");
            apb_read(A_CROP1, rv); check(rv === 32'h00AB_00CD, "undefined-offset write disturbed PRE_CROP1");
            apb_read(A_STATUS, rv); check(rv[5:0] === 6'd0, "undefined-offset write raised a status bit");
            apb_read(A_CTRL, rv);  check(rv[0] === 1'b0 && busy === 1'b0, "undefined-offset write started a job");
            apb_write(A_STATUS, 32'hFFFF_FFFF);
            apb_write(A_DONE, 32'hFFFF_FFFE);
            apb_read(A_STATUS, rv); check(rv[5:0] === 6'd0, "write to PRE_STATUS / PRE_DONE(bit0=0) raised a status bit");
            apb_read(A_DONE, rv);   check(rv[2:0] === 3'd0, "write to PRE_DONE(bit0=0) changed PRE_DONE");
        end
    endtask

    // W1C semantics, DONE held until cleared, status read-only behaviour
    task t_done_semantics(input integer ci);
        reg [31:0] dn;
        begin
            cur_case = -20;
            load_case(ci);
            @(negedge clk);
            if (pending_idle) begin idle_window(IDLE_CYC); pending_idle = 1'b0; end
            set_context; init_window;
            $readmemh($sformatf("%s/exp_%0d.hex", vecdir, g_idx), expm, 0, g_ntens - 1);
            program_case;
            start_and_wait(0, 1'b0);
            if (!j_timeout) begin
                finish_run;
                apb_write(A_DONE, 32'h0000_0000);
                apb_read(A_DONE, dn); check(dn[0] === 1'b1, "PRE_DONE.DONE cleared by a write of 0");
                apb_write(A_STATUS, 32'h0000_0002);
                apb_read(A_DONE, dn); check(dn[0] === 1'b1, "PRE_DONE.DONE cleared by a write to PRE_STATUS");
                repeat (40) @(negedge clk);
                check(done === 1'b1 && busy === 1'b0, "done output not held until W1C");
                clear_status(1'b0);
                apb_write(A_DONE, 32'h0000_0001);               // clearing twice is harmless
                apb_read(A_DONE, dn); check(dn[1:0] === 2'b00, "second W1C changed PRE_DONE");
                pending_idle = 1'b1;
            end else do_reset(3);
            cases_run = cases_run + 1;
        end
    endtask

    // reset in the middle of a job, then the same job again from scratch
    task t_reset_mid(input integer ci, input integer trig, input integer nrst);
        reg [31:0] rv, st, dn;
        integer k, guard;
        reg hit;
        begin
            cur_case = -30 - trig;
            load_case(ci);
            @(negedge clk);
            if (pending_idle) begin idle_window(IDLE_CYC); pending_idle = 1'b0; end
            set_context; init_window;
            $readmemh($sformatf("%s/exp_%0d.hex", vecdir, g_idx), expm, 0, g_ntens - 1);
            if (g_nscr != 0) $readmemh($sformatf("%s/scr_%0d.hex", vecdir, g_idx), scrm, 0, g_nscr - 1);
            program_case;
            @(negedge clk);
            ctx_run = 1'b0; ctx_idle = 1'b0; clear_counters;
            apb_write(A_CTRL, g_ctrl | 32'h1);
            hit = 1'b0; guard = 0;
            while (!hit && guard < 4000000 && !done && !error) begin
                @(negedge clk); guard = guard + 1;
                case (trig)
                    0: hit = (guard >= 2);
                    1: hit = (rd_req_cnt >= 1);
                    2: hit = (rd_beat_cnt >= 3);
                    3: hit = (rd_req_cnt >= 5);
                    4: hit = (wr_req_cnt >= 1);
                    5: hit = (wr_req_cnt >= 9);
                    6: hit = (wr_req_cnt >= (g_ntens + g_nscr) / 2);
                    7: hit = (g_nscr != 0) ? (wr_req_cnt >= g_nscr + 3) : (wr_req_cnt >= g_ntens - 1);
                    default: hit = (wr_beat_cnt >= g_ntens + g_nscr);
                endcase
            end
            check(hit, "reset trigger point was not reached");
            if (trig == 8) repeat (3) @(negedge clk);
            do_reset(nrst);
            check(busy === 1'b0 && done === 1'b0 && error === 1'b0, "after reset: busy/done/error not clear");
            check(src_req_valid === 1'b0 && dst_req_valid === 1'b0 && dst_wdata_valid === 1'b0, "after reset: DDR valids not clear");
            apb_read(A_STATUS, st);
            apb_read(A_DONE, dn);
            check_no_x(st, "after reset: PRE_STATUS reads X/Z");
            check_no_x(dn, "after reset: PRE_DONE reads X/Z");
            check(st[5:0] === 6'd0 && dn[2:0] === 3'd0, "after reset: PRE_STATUS/PRE_DONE not clear");
            for (k = 0; k < 8; k = k + 1) begin
                apb_read(A_HOMO + 4 * k, rv);
                check(rv === ((k == 0 || k == 4) ? 32'h0001_0000 : 32'd0), "after reset: PRE_HOMO is not the identity");
            end
            idle_window(30);
            // the same job again from scratch; the aborted run must leave nothing behind
            @(negedge clk);
            set_context; init_window;
            program_case;
            start_and_wait(0, 1'b0);
            if (!j_timeout) begin finish_run; clear_status(1'b0); pending_idle = 1'b1; end
            else do_reset(3);
            cases_run = cases_run + 1;
        end
    endtask

    // START written while the block is busy (observation; the Spec does not define it)
    task t_start_busy(input integer ci);
        integer mism, b;
        begin
            cur_case = -40;
            load_case(ci);
            @(negedge clk);
            if (pending_idle) begin idle_window(IDLE_CYC); pending_idle = 1'b0; end
            set_context; init_window;
            $readmemh($sformatf("%s/exp_%0d.hex", vecdir, g_idx), expm, 0, g_ntens - 1);
            program_case;
            @(negedge clk);
            obs_mode = 1'b1; obs_errs = 0;
            ctx_run = 1'b1; clear_counters;
            apb_write(A_CTRL, g_ctrl | 32'h1);
            repeat (60) @(negedge clk);
            apb_write(A_CTRL, g_ctrl | 32'h1);                  // second START while BUSY
            j_cyc = 0;
            while (!(done === 1'b1) && !(error === 1'b1) && j_cyc < job_budget(g_model, 0)) begin @(negedge clk); j_cyc = j_cyc + 1; end
            repeat (2 * IDLE_CYC) @(negedge clk);
            ctx_run = 1'b0;
            note("START while BUSY: beats written", wr_beat_cnt);
            note("START while BUSY: tensor beats expected", g_ntens);
            note("START while BUSY: done_pulse count", pm_dp_cnt);
            note("START while BUSY: DONE rising edges", pm_done_rise);
            note("START while BUSY: checker findings", obs_errs);
            obs_mode = 1'b0;
            if (j_cyc >= job_budget(g_model, 0)) do_reset(3);
            else begin
                mism = 0;
                for (b = 0; b < g_ntens; b = b + 1) if (dmem[b] !== expm[b]) mism = mism + 1;
                note("START while BUSY: tensor beats that differ", mism);
                clear_status(1'b0);
                pending_idle = 1'b1;
            end
            cases_run = cases_run + 1;
        end
    endtask

    // the same job under every timing profile: results must be identical to the reference
    task t_profile_sweep(input integer ci);
        integer p;
        begin
            for (p = 0; p < 8; p = p + 1) begin
                prof_force = p;
                run_case(ci);
            end
            prof_force = -1;
        end
    endtask

    // a DDR that stops answering: observation of the fault reporting (the Spec names SRC_FAULT/DST_FAULT but does not say when)
    task t_dead_ddr(input integer ci, input integer mode);
        reg [31:0] st, dn;
        integer tmo2;
        begin
            cur_case = -50 - mode;
            load_case(ci);
            @(negedge clk);
            if (pending_idle) begin idle_window(IDLE_CYC); pending_idle = 1'b0; end
            set_context; init_window;
            program_case;
            @(negedge clk);
            obs_mode = 1'b1; obs_errs = 0;
            p_dead = mode; ctx_run = 1'b0; clear_counters;
            apb_write(A_CTRL, g_ctrl | 32'h1);
            j_cyc = 0; tmo2 = 3000000 * wd_mult;
            while (!(done === 1'b1) && !(error === 1'b1) && j_cyc < tmo2) begin @(negedge clk); j_cyc = j_cyc + 1; end
            apb_read(A_STATUS, st);
            apb_read(A_DONE, dn);
            if (error === 1'b1) begin
                if (mode == 1) begin
                    note("dead DDR, reads unanswered: ERROR raised after this many cycles", j_cyc);
                    note("dead DDR, reads unanswered: PRE_STATUS[5:2] CFG_ERROR/DST_FAULT/SRC_FAULT/ERROR", st[5:2]);
                    note("dead DDR, reads unanswered: BUSY still set after the error (1 = yes)", st[0]);
                end else if (mode == 2) begin
                    note("dead DDR, write responses missing: ERROR raised after this many cycles", j_cyc);
                    note("dead DDR, write responses missing: PRE_STATUS[5:2] CFG_ERROR/DST_FAULT/SRC_FAULT/ERROR", st[5:2]);
                    note("dead DDR, write responses missing: BUSY still set after the error (1 = yes)", st[0]);
                end else begin
                    note("dead DDR, writes never accepted: ERROR raised after this many cycles", j_cyc);
                    note("dead DDR, writes never accepted: PRE_STATUS[5:2] CFG_ERROR/DST_FAULT/SRC_FAULT/ERROR", st[5:2]);
                    note("dead DDR, writes never accepted: BUSY still set after the error (1 = yes)", st[0]);
                end
            end else if (done === 1'b1) begin
                if (mode == 1) note("dead DDR, reads unanswered: the job reported DONE", 1);
                else if (mode == 2) note("dead DDR, write responses missing: the job reported DONE", 1);
                else note("dead DDR, writes never accepted: the job reported DONE", 1);
            end else begin
                if (mode == 1) note("dead DDR, reads unanswered: no DONE/ERROR within 3 million cycles, BUSY =", st[0]);
                else if (mode == 2) note("dead DDR, write responses missing: no DONE/ERROR within 3 million cycles, BUSY =", st[0]);
                else note("dead DDR, writes never accepted: no DONE/ERROR within 3 million cycles, BUSY =", st[0]);
            end
            obs_mode = 1'b0;
            p_dead = 0;
            do_reset(3);
            cases_run = cases_run + 1;
        end
    endtask

    // long (finite) DDR stalls: observation of how the block behaves when the memory answers very late
    task t_long_stall(input integer ci);
        begin
            prof_force = 8; force_obs = 1'b1;
            run_case(ci);
            prof_force = -1; force_obs = 1'b0;
        end
    endtask

    // ================================================================== main sequence
    integer ci, fdc, nr, fid, smoke_idx, ocr_idx, plate_idx;
    reg [31:0] a0, a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11, a12, a13, a14, a15, a16, a17, a18, a19, a20, a21, a22, a23;

    task finish_test;
        begin
            if (pending_idle) idle_window(IDLE_CYC);
            if (phase_mask != 16'd0) note("PRE_STATUS.PHASE values seen while polling jobs (bit n = value n)", phase_mask);
            if (cfg_busy_max != 0) note("CFG_ERROR jobs: longest BUSY time before the error was flagged (cycles)", cfg_busy_max);
            note_summary;
            $display("TB_P10_PREPROC: COVERAGE run jobs per model coarse/helmet/plate/ocr = %0d/%0d/%0d/%0d; CFG jobs per MODEL field 0..7 = %0d/%0d/%0d/%0d/%0d/%0d/%0d/%0d; jobs per timing profile 0..8 = %0d/%0d/%0d/%0d/%0d/%0d/%0d/%0d/%0d; suppressed duplicate errors = %0d",
                     cov_run[0], cov_run[1], cov_run[2], cov_run[3],
                     cov_cfg[0], cov_cfg[1], cov_cfg[2], cov_cfg[3], cov_cfg[4], cov_cfg[5], cov_cfg[6], cov_cfg[7],
                     cov_prof[0], cov_prof[1], cov_prof[2], cov_prof[3], cov_prof[4], cov_prof[5], cov_prof[6], cov_prof[7], cov_prof[8], err_suppressed);
            if (errors == 0)
                $display("TB_P10_PREPROC: PASS checks=%0d errors=0 cases=%0d cfg_cases=%0d notes=%0d cycles=%0d shard=%0d/%0d",
                         checks, cases_run, cfg_run, notes, tot_cycles, shard_k, shard_n);
            else begin
                $display("TB_P10_PREPROC: FAIL checks=%0d errors=%0d cases=%0d cfg_cases=%0d notes=%0d cycles=%0d shard=%0d/%0d",
                         checks, errors, cases_run, cfg_run, notes, tot_cycles, shard_k, shard_n);
                $fatal(1, "TB_P10_PREPROC: FAIL");
            end
            $finish;
        end
    endtask

    initial begin
        cases_run = 0; cfg_run = 0; tot_cycles = 0; pending_idle = 1'b0; stale_done = 1'b0; prof_force = -1; force_obs = 1'b0;
        rs_main = 32'h0F1E_2D3C;
        if (!$value$plusargs("VECDIR=%s", vecdir)) begin
            $display("TB_P10_PREPROC: FAIL missing +VECDIR (run p10_preproc_ref.py gen first)");
            $fatal(1, "missing +VECDIR");
        end
        if (!$value$plusargs("SHARD=%d", shard_k)) shard_k = 0;
        if (!$value$plusargs("NSHARD=%d", shard_n)) shard_n = 1;
        if (!$value$plusargs("ONLY=%d", only_idx)) only_idx = -1;
        if (!$value$plusargs("FROM=%d", from_idx)) from_idx = 0;
        if (!$value$plusargs("TO=%d", to_idx)) to_idx = 1000000;
        if (!$value$plusargs("RSTEACH=%d", rst_each)) rst_each = 0;
        if (!$value$plusargs("VERBOSE=%d", verbose)) verbose = 0;
        if (!$value$plusargs("NODIRECTED=%d", no_directed)) no_directed = 0;
        if (!$value$plusargs("DIRECTEDONLY=%d", directed_only)) directed_only = 0;
        if (!$value$plusargs("WD=%d", wd_mult)) wd_mult = 1;
        // ---- case table
        fdc = $fopen($sformatf("%s/cases.txt", vecdir), "r");
        if (fdc == 0) begin
            $display("TB_P10_PREPROC: FAIL cannot open %0s/cases.txt", vecdir);
            $fatal(1, "missing cases.txt");
        end
        nr = $fscanf(fdc, "%d\n", ncases);
        if (nr != 1 || ncases <= 0 || ncases > MAXC) begin
            $display("TB_P10_PREPROC: FAIL bad case count in cases.txt");
            $fatal(1, "bad cases.txt");
        end
        for (ci = 0; ci < ncases; ci = ci + 1) begin
            nr = $fscanf(fdc, "%h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h\n",
                         a0, a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11, a12, a13, a14, a15, a16, a17, a18, a19, a20, a21, a22, a23);
            if (nr != NW) begin
                $display("TB_P10_PREPROC: FAIL malformed record %0d in cases.txt (%0d fields)", ci, nr);
                $fatal(1, "bad cases.txt");
            end
            cw[ci*NW+0] = a0;   cw[ci*NW+1] = a1;   cw[ci*NW+2] = a2;   cw[ci*NW+3] = a3;   cw[ci*NW+4] = a4;
            cw[ci*NW+5] = a5;   cw[ci*NW+6] = a6;   cw[ci*NW+7] = a7;   cw[ci*NW+8] = a8;   cw[ci*NW+9] = a9;
            cw[ci*NW+10] = a10; cw[ci*NW+11] = a11; cw[ci*NW+12] = a12; cw[ci*NW+13] = a13; cw[ci*NW+14] = a14;
            cw[ci*NW+15] = a15; cw[ci*NW+16] = a16; cw[ci*NW+17] = a17; cw[ci*NW+18] = a18; cw[ci*NW+19] = a19;
            cw[ci*NW+20] = a20; cw[ci*NW+21] = a21; cw[ci*NW+22] = a22; cw[ci*NW+23] = a23;
        end
        $fclose(fdc);
        // ---- frames present in VECDIR
        frame_ok = {NFRM{1'b0}};
        for (fid = 0; fid < NFRM; fid = fid + 1) begin
            fdc = $fopen($sformatf("%s/frame_%0d.hex", vecdir, fid), "r");
            if (fdc != 0) begin
                $fclose(fdc);
                $readmemh($sformatf("%s/frame_%0d.hex", vecdir, fid), smem, fid * SRC_BEATS, (fid + 1) * SRC_BEATS - 1);
                frame_ok[fid] = 1'b1;
            end
        end
        if (frame_ok == {NFRM{1'b0}}) begin
            $display("TB_P10_PREPROC: FAIL no frame_<k>.hex in %0s", vecdir);
            $fatal(1, "missing frames");
        end
        // ---- power-on reset
        repeat (6) @(negedge clk);
        rst_n = 1'b1;
        repeat (4) @(negedge clk);
        smoke_idx = 0; ocr_idx = 1; plate_idx = -1;
        for (ci = 0; ci < ncases; ci = ci + 1)
            if (plate_idx < 0 && cfield(ci, 1) == 0 && cfield(ci, 2) == 2) plate_idx = ci;
        // ---- directed register tests
        if (!no_directed && shard_k == 0 && only_idx < 0) begin
            t_reset_values;
            t_reg_rw;
            t_ctrl_fields;
            t_unmapped;
        end
        // ---- case-driven jobs
        if (!directed_only)
            for (ci = 0; ci < ncases; ci = ci + 1)
                if (only_idx >= 0 ? (ci == only_idx) : (ci >= from_idx && ci <= to_idx && (cfield(ci, 23) % shard_n) == shard_k))
                    run_case(ci);
        // ---- directed job-level tests: group A in shard 0, group B in shard 1 (shard 0 when there is only one shard)
        if (!no_directed && only_idx < 0 && shard_k == 0) begin
            t_done_semantics(ocr_idx);
            t_reset_mid(smoke_idx, 0, 1);
            t_reset_mid(smoke_idx, 1, 2);
            t_reset_mid(smoke_idx, 2, 3);
            t_reset_mid(smoke_idx, 3, 1);
            t_reset_mid(smoke_idx, 4, 2);
            t_reset_mid(smoke_idx, 5, 1);
            t_reset_mid(smoke_idx, 6, 3);
            t_reset_mid(smoke_idx, 7, 1);
            t_reset_mid(smoke_idx, 8, 2);
            t_reset_mid(ocr_idx, 4, 1);
            if (plate_idx >= 0) begin
                t_reset_mid(plate_idx, 1, 2);
                t_reset_mid(plate_idx, 6, 1);
                t_reset_mid(plate_idx, 7, 3);
            end
        end
        if (!no_directed && only_idx < 0 && shard_k == ((shard_n > 1) ? 1 : 0)) begin
            t_profile_sweep(smoke_idx);
            t_profile_sweep(ocr_idx);
            t_long_stall(ocr_idx);
            t_long_stall(smoke_idx);
            t_start_busy(ocr_idx);
            t_dead_ddr(ocr_idx, 1);
            t_dead_ddr(ocr_idx, 2);
            t_dead_ddr(ocr_idx, 3);
        end
        finish_test;
    end
endmodule
