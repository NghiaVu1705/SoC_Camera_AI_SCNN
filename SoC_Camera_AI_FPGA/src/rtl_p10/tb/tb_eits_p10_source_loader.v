// tb_eits_p10_source_loader - author smoke testbench of eits_p10_source_loader (P12-04, VM-15).
//
// DUT   : eits_p10_source_loader (parameters SLOTS / INIT_SWEEP are overridable with -P).
// Around: the REAL canonical eits_source_hub (legacy shell) with eits_source_pool on the vendor
//         Gowin DPB model (prim_sim.v, GSR instance below) and an engine-master DDR model that
//         lives in this file (request/return handshake of the R2 requester, configurable latency,
//         random return stalls, random request-ready, error / hang injection, address sniffer).
// DDR   : synthetic content byte(seed, address) = mix32 hash (same function as
//         source_loader_ref.py); every address returns data, so a wrong address, a wrong
//         alignment or an un-masked neighbour byte can never produce the expected pool image.
//
// Checks (each counted):
//   T1 pool image of ALL 2,296 real loads (+ the synthetic edge-case loads of the vector file):
//      every hub word (unit,row,data16) is compared with a first-principles oracle written in
//      this file from Spec D.12 (inverse placement: unit,row -> channel,y,x), no (unit,row) is
//      written twice per job, the word count and the sum of word signatures equal the values
//      computed by source_loader_ref.py (independent Python implementation of D.12, itself
//      checked against gen_case.py src_image), the DDR request sequence (aligned address, beats)
//      of every job equals the generator order of S3.2.1 (chained signature, request/beat count);
//   T3 hub-port protocol on every cycle: load_ready=1 and hub fault=0 while load_valid, flags of
//      the loaded pool (known, lease_active, mode_load=1, loaded=0, generation == load_lease),
//      CE confined to the pool, CE != 0 iff load_valid, byte enable 2'b11 on CE'd units, no X on
//      control, flag transitions only at activation / commit (flags set in one cycle -> beats ->
//      valid drops -> commit one cycle later), jobs commit in order;
//   T4 DDR latency / random return stalls / random request ready (plusargs);
//   T5 cycle bounds: T_load = first DDR request -> pool_loaded visible, per job <= tbound of the
//      vector file (1.05 x slot-model maximum of the layout class, STEM_RGB hard 312); enforced for
//      DDR latencies up to the model's 12 cycles and, above that, with the extra latency added;
//      not enforced when random stalls are on;
//   T6 pool_free ordering: a job for a pool that is not free waits and activates in the cycle
//      after the free pulse; two jobs in flight complete in order;
//   T7 reset sweep: flags, 2 x 1024 zero beats (all 32 units), commit, sl_init_done;
//   directed tests: geometry (0x02), DDR error / hang (0x07), hub not ready (0x09), same pool
//      twice / free pulse during a load / rd_last missing / beat nobody asked for (0x0B); T6 job parked
//      on a busy pool for longer than DMA_TIMEOUT (no request, no flag change, no fault) that starts in
//      the cycle after the free pulse; DMA timeout measured from the request after an idle period; a job
//      and a free pulse presented during the reset sweep; reset in the middle of a job and recovery.
//
// Plusargs: +VECDIR=<dir with sl_jobs.txt/sl_selftest.txt> (required)  +LAT=<cycles, default 12>
//   +STALL=<% idle cycles between returned beats>  +RQSTALL=<% request-not-ready cycles>
//   +CDELAY=<max cycles between a load's done and its free pulse>  +DDELAY=<done-pop stall>
//   +NJOBS=<limit of vector jobs>  +NODIRECTED=1  +NOTIMING=1  +VERBOSE=1  +NOORACLE=1  +SERIAL=1 (one load at a time)
// Prints 'TB_P10_SOURCE_LOADER: PASS checks=N errors=0' or 'TB_P10_SOURCE_LOADER: FAIL ...',
// $fatal(1) on failure.
`timescale 1ns/1ps
module tb_eits_p10_source_loader;
    parameter integer SLOTS      = 12;
    parameter integer INIT_SWEEP = 1;
    parameter integer MAXW       = 20;      // 17: all 84 nodes (wp <= 34), use vectors made with --max-wp 34
    localparam integer NJMAX     = 4096;
    localparam integer DMA_TMO   = 1024;

    reg clk = 1'b0;
    always #5 clk = ~clk;
    reg rst_n = 1'b0;
`ifndef SL_TB_NOHUB
    GSR GSR (.GSRI(1'b1));
`endif

    integer cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;
    integer errors = 0;
    integer checks = 0;
    reg     verbose = 1'b0;
    reg     timing_en = 1'b1;
    reg     oracle_en = 1'b1;
    reg     serial_mode = 1'b0;
    integer lat = 12;
    integer stall_pct = 0;
    integer rqstall_pct = 0;
    integer cdelay_max = 0;
    integer ddelay_max = 0;
    integer njobs_lim = 0;
    reg [1023:0] vecdir_s;
    reg [1023:0] path_s;

    task err(input [1023:0] msg);
        begin
            errors = errors + 1;
            if (errors <= 30) $display("TB_P10_SOURCE_LOADER: ERROR cyc=%0d %0s", cyc, msg);
        end
    endtask

    task ok_check(input cond, input [1023:0] msg);
        begin
            checks = checks + 1;
            if (!cond) err(msg);
        end
    endtask

    task die(input [1023:0] msg);
        begin
            $display("TB_P10_SOURCE_LOADER: FAIL %0s (cycle %0d, checks=%0d errors=%0d)", msg, cyc, checks, errors + 1);
            $fatal(1, "TB_P10_SOURCE_LOADER: verdict FAIL");
        end
    endtask

    // ------------------------------------------------------------------ hash functions (= source_loader_ref.py)
    function [31:0] mix32(input [31:0] x);
        reg [31:0] t;
        begin
            t = x ^ (x >> 16);
            t = t * 32'h7FEB352D;
            t = t ^ (t >> 15);
            t = t * 32'h846CA68B;
            t = t ^ (t >> 16);
            mix32 = t;
        end
    endfunction
    function [63:0] mix64(input [63:0] x);
        reg [63:0] z;
        begin
            z = x + 64'h9E3779B97F4A7C15;
            z = (z ^ (z >> 30)) * 64'hBF58476D1CE4E5B9;
            z = (z ^ (z >> 27)) * 64'h94D049BB133111EB;
            mix64 = z ^ (z >> 31);
        end
    endfunction
    function [31:0] ddr_word(input [31:0] seed, input [31:0] widx);
        ddr_word = mix32(widx ^ (seed * 32'h9E3779B1));
    endfunction
    function [7:0] ddr_byte(input [31:0] seed, input [31:0] addr);
        reg [31:0] w;
        begin
            w = ddr_word(seed, addr >> 2);
            ddr_byte = w >> (8 * addr[1:0]);
        end
    endfunction
    function [255:0] ddr_beat(input [31:0] seed, input [31:0] addr);
        integer i;
        begin
            for (i = 0; i < 8; i = i + 1)
                ddr_beat[32*i +: 32] = ddr_word(seed, (addr >> 2) + i);
        end
    endfunction

    reg [31:0] rng = 32'h2545F491;
    function [31:0] rnd32(input dummy);
        begin
            rng = rng ^ (rng << 13);
            rng = rng ^ (rng >> 17);
            rng = rng ^ (rng << 5);
            rnd32 = rng;
        end
    endfunction

    // ------------------------------------------------------------------ job table (sl_jobs.txt)
    reg [31:0] j_node   [0:NJMAX-1];
    reg        j_ustart [0:NJMAX-1];
    reg [2:0]  j_layout [0:NJMAX-1];
    reg [7:0]  j_nchan  [0:NJMAX-1];
    reg [7:0]  j_cbase  [0:NJMAX-1];
    reg [5:0]  j_hp     [0:NJMAX-1];
    reg [5:0]  j_wp     [0:NJMAX-1];
    reg [15:0] j_oy     [0:NJMAX-1];
    reg [15:0] j_ox     [0:NJMAX-1];
    reg [9:0]  j_inh    [0:NJMAX-1];
    reg [9:0]  j_inw    [0:NJMAX-1];
    reg [31:0] j_base   [0:NJMAX-1];
    reg [31:0] j_seed   [0:NJMAX-1];
    reg [31:0] j_words  [0:NJMAX-1];
    reg [63:0] j_sig    [0:NJMAX-1];
    reg [31:0] j_nreq   [0:NJMAX-1];
    reg [31:0] j_nbeats [0:NJMAX-1];
    reg [63:0] j_rsig   [0:NJMAX-1];
    reg [31:0] j_tmodel [0:NJMAX-1];
    reg [31:0] j_tbound [0:NJMAX-1];
    reg [31:0] j_tmodel8 [0:NJMAX-1];
    reg [31:0] j_tbound8 [0:NJMAX-1];
    reg [3:0]  j_cls    [0:NJMAX-1];
    reg        j_pool   [0:NJMAX-1];
    // accumulators per job
    reg [31:0] a_words  [0:NJMAX-1];
    reg [63:0] a_sig    [0:NJMAX-1];
    reg [31:0] a_rcnt   [0:NJMAX-1];
    reg [31:0] a_rbeats [0:NJMAX-1];
    reg [63:0] a_rsig   [0:NJMAX-1];
    integer    a_treq0  [0:NJMAX-1];
    integer    a_tact   [0:NJMAX-1];
    integer    a_tcom   [0:NJMAX-1];
    integer    a_tacc   [0:NJMAX-1];
    integer    nvec = 0;
    reg [31:0] stamp [0:65535];           // {pool, unit, row} -> job + 1 of the last write

    integer fd, nr, ii;
    reg [31:0] f_idx, f_node, f_ustart, f_layout, f_nchan, f_cbase, f_hp, f_wp, f_oy, f_ox, f_inh, f_inw;
    reg [31:0] f_base, f_seed, f_words, f_nreq, f_nbeats, f_tmodel, f_tbound, f_tm8, f_tb8, f_cls;
    reg [63:0] f_sig, f_rsig;

    task load_vectors;
        reg [31:0] s_seed, s_addr, s_exp;
        reg [63:0] s_x, s_y;
        integer n2, bad;
        reg [7:0] tag;
        begin
            $sformat(path_s, "%0s/sl_jobs.txt", vecdir_s);
            fd = $fopen(path_s, "r");
            if (fd == 0) die("cannot open sl_jobs.txt");
            nvec = 0;
            nr = 24;
            while (nr == 24 && nvec < NJMAX) begin
                nr = $fscanf(fd, "%h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h\n",
                    f_idx, f_node, f_ustart, f_layout, f_nchan, f_cbase, f_hp, f_wp, f_oy, f_ox, f_inh, f_inw,
                    f_base, f_seed, f_words, f_sig, f_nreq, f_nbeats, f_rsig, f_tmodel, f_tbound, f_tm8, f_tb8, f_cls);
                if (nr == 24) begin
                    if (f_idx != nvec) die("sl_jobs.txt index sequence");
                    j_node[nvec] = f_node; j_ustart[nvec] = f_ustart[0]; j_layout[nvec] = f_layout[2:0];
                    j_nchan[nvec] = f_nchan[7:0]; j_cbase[nvec] = f_cbase[7:0]; j_hp[nvec] = f_hp[5:0];
                    j_wp[nvec] = f_wp[5:0]; j_oy[nvec] = f_oy[15:0]; j_ox[nvec] = f_ox[15:0];
                    j_inh[nvec] = f_inh[9:0]; j_inw[nvec] = f_inw[9:0]; j_base[nvec] = f_base;
                    j_seed[nvec] = f_seed; j_words[nvec] = f_words; j_sig[nvec] = f_sig;
                    j_nreq[nvec] = f_nreq; j_nbeats[nvec] = f_nbeats; j_rsig[nvec] = f_rsig;
                    j_tmodel[nvec] = f_tmodel; j_tbound[nvec] = f_tbound;
                    j_tmodel8[nvec] = f_tm8; j_tbound8[nvec] = f_tb8; j_cls[nvec] = f_cls[3:0];
                    nvec = nvec + 1;
                end
            end
            $fclose(fd);
            if (nvec == 0) die("no jobs in sl_jobs.txt");
            // hash self-test against the Python reference
            $sformat(path_s, "%0s/sl_selftest.txt", vecdir_s);
            fd = $fopen(path_s, "r");
            if (fd == 0) die("cannot open sl_selftest.txt");
            n2 = 0; bad = 0;
            nr = 1;
            while (nr > 0) begin
                nr = $fscanf(fd, "%s", tag);
                if (nr > 0) begin
                    if (tag == "M") begin
                        nr = $fscanf(fd, "%h %h\n", s_x, s_y);
                        if (nr == 2) begin
                            n2 = n2 + 1;
                            if (mix64(s_x) !== s_y) bad = bad + 1;
                        end
                    end else begin
                        nr = $fscanf(fd, "%h %h %h\n", s_seed, s_addr, s_exp);
                        if (nr == 3) begin
                            n2 = n2 + 1;
                            if (ddr_byte(s_seed, s_addr) !== s_exp[7:0]) bad = bad + 1;
                        end
                    end
                end
            end
            $fclose(fd);
            ok_check(bad == 0 && n2 >= 16, "hash functions differ from source_loader_ref.py");
            $display("TB_P10_SOURCE_LOADER: %0d vector jobs loaded from %0s (%0d hash self-test items, %0d bad)", nvec, vecdir_s, n2, bad);
        end
    endtask

    // ------------------------------------------------------------------ DUT inputs (driven with <=)
    reg          sl_req_valid = 1'b0;
    reg [2:0]    sl_layout = 3'd0;
    reg          sl_pool = 1'b0;
    reg [63:0]   sl_gen = 64'd0;
    reg [31:0]   sl_src_base = 32'd0;
    reg [9:0]    sl_in_h = 10'd0, sl_in_w = 10'd0;
    reg [7:0]    sl_cbase = 8'd0, sl_nchan = 8'd0;
    reg [5:0]    sl_hp = 6'd0, sl_wp = 6'd0;
    reg [15:0]   sl_oy = 16'd0, sl_ox = 16'd0;
    reg          sl_done_ready = 1'b0;
    reg [1:0]    sl_pool_free_pulse = 2'b00;
    reg          kill_ready = 1'b0;

    wire         sl_req_ready, sl_done_valid, sl_init_done, sl_busy;
    wire         sl_fault, sl_progress;
    wire [7:0]   sl_fault_code;
    wire [1:0]   pool_mode_known, pool_mode_load, pool_lease_active, pool_loaded;
    wire [127:0] pool_generation;
    wire         load_valid, load_pool;
    wire [63:0]  load_lease, load_a_ce;
    wire [639:0] load_a_row;
    wire [127:0] load_a_byte_enable;
    wire [1023:0] load_a_write_data;
    wire         hub_load_ready;
    wire         load_ready_dut = hub_load_ready & ~kill_ready;
    wire         rq_valid, rd_ready;
    wire [31:0]  rq_addr;
    wire [7:0]   rq_beats;
    reg          rq_ready = 1'b0;
    reg          rd_valid = 1'b0, rd_last = 1'b0, rd_error = 1'b0;
    reg [255:0]  rd_data = 256'd0;
    wire         hub_fault;
    wire [3:0]   hub_fault_code;

    eits_p10_source_loader #(.SLOTS(SLOTS), .INIT_SWEEP(INIT_SWEEP), .MAXW(MAXW), .DMA_TIMEOUT(DMA_TMO)) dut (
        .clk(clk), .rst_n(rst_n),
        .sl_req_valid(sl_req_valid), .sl_req_ready(sl_req_ready),
        .sl_layout(sl_layout), .sl_pool(sl_pool), .sl_gen(sl_gen), .sl_src_base(sl_src_base),
        .sl_in_h(sl_in_h), .sl_in_w(sl_in_w), .sl_cbase(sl_cbase), .sl_nchan(sl_nchan),
        .sl_hp(sl_hp), .sl_wp(sl_wp), .sl_oy(sl_oy), .sl_ox(sl_ox),
        .sl_done_valid(sl_done_valid), .sl_done_ready(sl_done_ready),
        .sl_pool_free_pulse(sl_pool_free_pulse), .sl_init_done(sl_init_done), .sl_busy(sl_busy),
        .fault(sl_fault), .fault_code(sl_fault_code), .progress(sl_progress),
        .pool_mode_known(pool_mode_known), .pool_mode_load(pool_mode_load),
        .pool_lease_active(pool_lease_active), .pool_loaded(pool_loaded),
        .pool_generation(pool_generation),
        .load_valid(load_valid), .load_ready(load_ready_dut), .load_pool(load_pool),
        .load_lease(load_lease), .load_a_ce(load_a_ce), .load_a_row(load_a_row),
        .load_a_byte_enable(load_a_byte_enable), .load_a_write_data(load_a_write_data),
        .rq_valid(rq_valid), .rq_ready(rq_ready), .rq_addr(rq_addr), .rq_beats(rq_beats),
        .rd_valid(rd_valid), .rd_ready(rd_ready), .rd_data(rd_data), .rd_last(rd_last),
        .rd_error(rd_error)
    );

`ifdef SL_TB_NOHUB
    assign hub_load_ready = 1'b1;
    assign hub_fault = 1'b0;
    assign hub_fault_code = 4'd0;
`else
    eits_source_hub u_hub (
        .clk(clk), .rst_n(rst_n),
        .pool_mode_known(pool_mode_known), .pool_mode_load(pool_mode_load),
        .pool_lease_active(pool_lease_active), .pool_loaded(pool_loaded),
        .pool_generation(pool_generation),
        .ctl_valid(1'b0), .ctl_ready(), .ctl_op(2'd0), .ctl_pool(1'b0), .ctl_kind(2'd0),
        .ctl_lease(64'd0), .ctl_job(64'd0), .ctl_corr(32'd0), .ctl_expected_rsp(16'd0),
        .ctl_base_tag(32'd0), .ctl_dw_oh(4'd0), .ctl_dw_ow(5'd0), .ctl_dw_sh2(1'b0),
        .ctl_dw_sw2(1'b0), .ctl_dw_tail_valid(12'd0), .ctl_stem_gray(1'b0), .ctl_ocr_edge8(1'b0),
        .ctl_dense_packed_s1(1'b0),
        .ctl_rsp_valid(), .ctl_rsp_ready(1'b0), .ctl_rsp_type(), .ctl_rsp_pool(), .ctl_rsp_kind(),
        .ctl_rsp_lease(), .ctl_rsp_job(), .ctl_rsp_corr(),
        .dense_req_valid(1'b0), .dense_req_ready(), .dense_req_pool(1'b0), .dense_req_lease(64'd0),
        .dense_req_job(64'd0), .dense_req_depth_a(2'd0), .dense_req_depth_b(2'd0),
        .dense_req_row_a(10'd0), .dense_req_row_b(10'd0), .dense_req_selector(4'd0),
        .dense_req_packed_s1(1'b0), .dense_req_tail_valid(16'd0), .dense_req_tag(32'd0),
        .rsp_valid(), .rsp_ready(1'b0), .rsp_kind(), .rsp_pool(), .rsp_lease(), .rsp_job(),
        .rsp_shared(), .rsp_dw(), .rsp_dense_tail_valid(), .rsp_dw_tail_valid(), .rsp_y(), .rsp_x(),
        .rsp_k_block(), .rsp_first(), .rsp_last(), .rsp_gray(), .rsp_edge8(), .rsp_tag(),
        .load_valid(load_valid), .load_ready(hub_load_ready), .load_pool(load_pool),
        .load_lease(load_lease), .load_a_ce(load_a_ce), .load_a_row(load_a_row),
        .load_a_byte_enable(load_a_byte_enable), .load_a_write_data(load_a_write_data),
        .cancel_valid(1'b0), .cancel_pool(1'b0), .cancel_lease(64'd0), .cancel_job(64'd0),
        .fault(hub_fault), .fault_code(hub_fault_code),
        .raw_native_a_read_data(), .raw_native_b_read_data()
    );
`endif

    // ------------------------------------------------------------------ DDR model (engine-master, R2 requester)
    reg [31:0] q_addr  [0:63];
    reg [1:0]  q_beats [0:63];
    reg [31:0] q_seed  [0:63];
    integer    q_t     [0:63];
    integer    q_id    [0:63];
    integer    q_head = 0, q_tail = 0, q_cnt = 0, q_beat = 0;
    integer    req_id = 0;
    integer    inj_err_req = -1;         // request id whose first beat carries rd_error
    integer    inj_hang_req = -1;        // request id from which no data is returned
    integer    inj_last_req = -1;        // request id whose first beat carries the wrong rd_last
    reg        inj_stray    = 1'b0;      // one beat that no request asked for
    reg        hold_rq = 1'b0;           // request-ready forced low
    reg        map_en = 1'b0;            // map requests to vector jobs (seed, signatures)
    reg [31:0] dir_seed = 32'd0;
    integer    rqj_cur = 0, rqj_cnt = 0, rqj_last = 0;
    integer    max_outst = 0;
    integer    n_req_total = 0, n_beats_total = 0, n_cross4k = 0;
    reg        rq_prev_v = 1'b0;
    reg [31:0] rq_prev_a = 32'd0;
    reg [7:0]  rq_prev_b = 8'd0;

    wire rq_hs = rq_valid && rq_ready;

    always @(posedge clk) begin : ddr_model
        reg [31:0] req_word;
        reg [31:0] r1;
        reg        accept;
        if (!rst_n) begin
            q_head = 0; q_tail = 0; q_cnt = 0; q_beat = 0; req_id = 0;
            rd_valid <= 1'b0; rd_last <= 1'b0; rd_error <= 1'b0; rd_data <= 256'd0;
            rq_ready <= 1'b0;
            rq_prev_v = 1'b0;
        end else begin
            accept = rd_valid && rd_ready;
            if (accept) begin
                rd_valid <= 1'b0;
                n_beats_total = n_beats_total + 1;
                if (q_beat + 1 == q_beats[q_head]) begin
                    q_beat = 0; q_head = (q_head + 1) % 64; q_cnt = q_cnt - 1;
                end else q_beat = q_beat + 1;
            end
            // protocol checks of the request channel: valid held with stable payload until ready
            if (rq_prev_v && !rq_valid && !sl_fault) err("DDR: rq_valid dropped without a handshake");
            if (rq_prev_v && rq_valid && !sl_fault && (rq_addr !== rq_prev_a || rq_beats !== rq_prev_b)) err("DDR: request payload changed while valid");
            rq_prev_v = rq_valid && !rq_ready;
            rq_prev_a = rq_addr;
            rq_prev_b = rq_beats;
            if (rq_hs) begin
                n_req_total = n_req_total + 1;
                if ((rq_addr >> 12) != ((rq_addr + 32 * rq_beats - 1) >> 12)) n_cross4k = n_cross4k + 1;
                if (rq_addr[4:0] != 5'd0) err("DDR: request address not 32 B aligned");
                if (rq_beats != 8'd1 && rq_beats != 8'd2) err("DDR: request beats not 1..2");
                if (rq_addr < 32'h10000000 || rq_addr >= 32'h10400000) err("DDR: request address outside the heap window");
                if (map_en) begin
                    while (rqj_cur < rqj_last && rqj_cnt == j_nreq[rqj_cur]) begin rqj_cur = rqj_cur + 1; rqj_cnt = 0; end
                    if (rqj_cur >= rqj_last) err("DDR: request beyond the expected request count");
                    else begin
                        req_word = ((rq_addr >> 5) << 1) | (rq_beats - 1);
                        a_rsig[rqj_cur] = mix64(a_rsig[rqj_cur] + {32'd0, req_word} + 64'd1);
                        a_rcnt[rqj_cur] = a_rcnt[rqj_cur] + 1;
                        a_rbeats[rqj_cur] = a_rbeats[rqj_cur] + rq_beats;
                        if (rqj_cnt == 0) a_treq0[rqj_cur] = cyc;
                        q_seed[q_tail] = j_seed[rqj_cur];
                        rqj_cnt = rqj_cnt + 1;
                    end
                end else q_seed[q_tail] = dir_seed;
                q_addr[q_tail]  = rq_addr;
                q_beats[q_tail] = rq_beats[1:0];
                q_t[q_tail]     = cyc;
                q_id[q_tail]    = req_id;
                req_id = req_id + 1;
                q_tail = (q_tail + 1) % 64;
                q_cnt = q_cnt + 1;
                if (q_cnt > max_outst) max_outst = q_cnt;
            end
            // present the next beat (in order, one per cycle, `lat` cycles after the request)
            if ((!rd_valid || accept) && q_cnt > 0) begin
                r1 = rnd32(0);
                if (cyc >= q_t[q_head] + lat - 1 && (stall_pct == 0 || (r1 % 100) >= stall_pct) &&
                    !(inj_hang_req >= 0 && q_id[q_head] >= inj_hang_req)) begin
                    rd_valid <= 1'b1;
                    rd_data  <= ddr_beat(q_seed[q_head], q_addr[q_head] + 32 * q_beat);
                    rd_last  <= (q_beat + 1 == q_beats[q_head]) ^ (inj_last_req >= 0 && q_id[q_head] == inj_last_req && q_beat == 0);
                    rd_error <= (inj_err_req >= 0 && q_id[q_head] == inj_err_req && q_beat == 0);
                end
            end
            // injected stray beat (no request outstanding)
            if (inj_stray && q_cnt == 0 && !rd_valid) begin
                inj_stray = 1'b0;
                rd_valid <= 1'b1; rd_last <= 1'b1; rd_error <= 1'b0; rd_data <= 256'd0;
            end
            // request ready: at most 24 requests outstanding (R2 cap of the mux)
            r1 = rnd32(0);
            rq_ready <= !hold_rq && (q_cnt < 24) && (rqstall_pct == 0 || (r1 % 100) >= rqstall_pct);
        end
    end

    // ------------------------------------------------------------------ oracle (Spec D.12, inverse placement)
    function integer sx16(input [15:0] v);
        sx16 = {{16{v[15]}}, v};
    endfunction
    function [7:0] val8(input integer j, input integer c, input integer py, input integer px);
        integer y, x;
        begin
            y = sx16(j_oy[j]) + py;
            x = sx16(j_ox[j]) + px;
            if (y < 0 || x < 0 || y >= j_inh[j] || x >= j_inw[j]) val8 = 8'd0;
            else val8 = ddr_byte(j_seed[j], j_base[j] + c * j_inh[j] * j_inw[j] + y * j_inw[j] + x);
        end
    endfunction
    function val1(input integer j, input integer c, input integer py, input integer px);
        integer y, x, pitch;
        reg [7:0] b;
        begin
            y = sx16(j_oy[j]) + py;
            x = sx16(j_ox[j]) + px;
            pitch = j_inw[j] / 8;
            if (y < 0 || x < 0 || y >= j_inh[j] || x >= j_inw[j]) val1 = 1'b0;
            else begin
                b = ddr_byte(j_seed[j], j_base[j] + c * j_inh[j] * pitch + y * pitch + (x / 8));
                val1 = b[x % 8];
            end
        end
    endfunction
    // returns {inside the patch domain, expected word}
    function [16:0] oracle(input integer j, input integer unit, input integer row);
        integer lay, nchan, hp, wp, wr, pw, lane, gp, rem, py, jj, c, ys, par, ww, ysh, b;
        reg [15:0] e;
        reg        ok;
        begin
            lay = j_layout[j]; nchan = j_nchan[j]; hp = j_hp[j]; wp = j_wp[j];
            ok = 1'b1; e = 16'd0;
            if (lay == 2) begin
                ww = (wp + 1) / 2;
                lane = unit / 2; par = unit % 2;
                ysh = row / ww; jj = row % ww;
                ys = 2 * ysh + par;
                c = j_cbase[j] + lane;
                if (lane >= nchan || ys >= hp) ok = 1'b0;
                else begin
                    e[7:0] = val8(j, c, ys, 2 * jj);
                    e[15:8] = (2 * jj + 1 < wp) ? val8(j, c, ys, 2 * jj + 1) : 8'd0;
                end
            end else begin
                wr = (lay == 1) ? (wp + 15) / 16 : (wp + 1) / 2;
                pw = hp * wr;
                lane = unit / 4;
                if ((unit % 4) != 0) ok = 1'b0;
                else begin
                    gp = row / pw; rem = row % pw; py = rem / wr; jj = rem % wr;
                    c = 8 * gp + lane;
                    if (c >= nchan) ok = 1'b0;
                    else if (lay == 1) begin
                        for (b = 0; b < 16; b = b + 1)
                            if (16 * jj + b < wp) e[b] = val1(j, c, py, 16 * jj + b);
                    end else begin
                        e[7:0] = val8(j, c, py, 2 * jj);
                        e[15:8] = (2 * jj + 1 < wp) ? val8(j, c, py, 2 * jj + 1) : 8'd0;
                    end
                end
            end
            oracle = {ok, e};
        end
    endfunction

    // ------------------------------------------------------------------ hub-port monitor
    reg        mon_en = 1'b0;            // jobs phase: image capture
    integer    run_first = 0, run_last = 0;
    reg [1:0]  p_mload = 2'b00, p_loaded = 2'b00;
    reg        p_valid = 1'b0;
    reg        p_pool = 1'b0;
    integer    last_commit_job = -1;
    integer    jobs_checked = 0;
    integer    words_checked = 0;
    integer    beats_seen = 0;
    integer    last_free_cyc [0:1];
    integer    fcredit [0:1];
    integer    t_max_by_layout [0:7];
    integer    t_over_model_max = -1000;
    integer    t_over_model_min = 1000;
    integer    t_viol = 0;
    // sweep monitor state
    reg        sw_mon = 1'b0;
    integer    sw_beats = 0;
    integer    sw_phase = 0;             // 0 waiting for the first beat, 1 beats, 2 after the last beat, 3 finished
    integer    sweeps_ok = 0;
    integer    sweep_start_cyc = 0;

    integer    jid_m, mu, lp_m, t_job, t_ref, t_mod, t_bnd, pp, cl_m;
    integer    cl_cnt [0:8], cl_tmin [0:8], cl_tmax [0:8], cl_mmax [0:8], cl_tsum [0:8], cl_bound [0:8];
    reg [31:0] ce32_m;
    reg [16:0] orc_m;
    reg [15:0] wd_m;
    reg [9:0]  row_m;
    reg [63:0] g64;
    reg        act_p, com_p;

    always @(posedge clk) begin : monitor
        if (rst_n) begin
            if (pool_mode_known !== 2'b11 || pool_lease_active !== 2'b11) err("flags: known/lease_active must stay 1");
            if (hub_fault) err("hub fault asserted");
            if (mon_en && sl_fault) err("loader fault during the job run");
            if (load_valid !== 1'b0 && load_valid !== 1'b1) err("load_valid is X");
            if (^load_a_ce === 1'bx) err("load_a_ce has X");
            if (!load_valid && load_a_ce !== 64'd0) err("CE without valid");
            if (load_valid) begin
                lp_m = load_pool;
                beats_seen = beats_seen + 1;
                ok_check(hub_load_ready === 1'b1, "hub load_ready low during a beat");
                ok_check(load_a_ce !== 64'd0, "empty beat with valid");
                if (lp_m == 0 && load_a_ce[63:32] !== 32'd0) err("CE outside pool 0");
                if (lp_m == 1 && load_a_ce[31:0] !== 32'd0) err("CE outside pool 1");
                ok_check(pool_mode_known[lp_m] && pool_lease_active[lp_m] && pool_mode_load[lp_m] && !pool_loaded[lp_m],
                         "beat while the pool flags are not in load state");
                ok_check(load_lease === pool_generation[lp_m*64 +: 64], "load_lease != pool_generation");
                ok_check(load_a_byte_enable === {64{2'b11}}, "byte enable not 2'b11");
                ce32_m = lp_m ? load_a_ce[63:32] : load_a_ce[31:0];
            end
            // ---------------- reset sweep
            if (sw_mon) begin
                case (sw_phase)
                    0: begin
                        if (INIT_SWEEP == 0) begin
                            ok_check(sl_init_done === 1'b1 && pool_mode_load === 2'b00 && !load_valid, "INIT_SWEEP=0: init_done at once, mode_load=0");
                            sw_phase = 3; sw_mon = 1'b0;
                        end else if (load_valid) begin
                            sw_phase = 1; sw_beats = 0; sweep_start_cyc = cyc;
                        end else begin
                            ok_check(!sl_init_done && pool_mode_load === 2'b11 && pool_loaded === 2'b00 &&
                                     pool_generation === {64'd1, 64'd1}, "sweep: flags before the first beat");
                            ok_check(sl_req_ready === 1'b0, "sweep: sl_req_ready must be low");
                        end
                    end
                    default: ;
                endcase
                if (sw_phase == 1) begin
                    if (!load_valid) begin
                        ok_check(sw_beats == 2048, "sweep: beat count 2 x 1024");
                        sw_phase = 2;
                    end else begin
                        ok_check(load_pool === ((sw_beats >= 1024) ? 1'b1 : 1'b0), "sweep: pool order");
                        ok_check(ce32_m === 32'hFFFFFFFF, "sweep: all 32 units written");
                        for (mu = 0; mu < 32; mu = mu + 1) begin
                            if (load_a_row[(lp_m*32 + mu)*10 +: 10] !== (sw_beats % 1024)) err("sweep: row");
                            if (load_a_write_data[(lp_m*32 + mu)*16 +: 16] !== 16'd0) err("sweep: data not zero");
                        end
                        ok_check(load_lease === 64'd1 && pool_mode_load === 2'b11 && pool_loaded === 2'b00 && !sl_init_done,
                                 "sweep: lease/flags during the sweep");
                        ok_check(sl_req_ready === 1'b0, "sweep: sl_req_ready must stay low");
                        sw_beats = sw_beats + 1;
                    end
                end else if (sw_phase == 2) begin
                    // valid dropped; the commit follows one cycle later
                    ok_check(!load_valid && load_a_ce === 64'd0, "sweep: valid/CE low after the last beat");
                    if (sl_init_done) begin
                        ok_check(pool_mode_load === 2'b00 && pool_loaded === 2'b00 && pool_generation === {64'd1, 64'd1},
                                 "sweep: flags after the sweep");
                        sw_phase = 3; sw_mon = 1'b0; sweeps_ok = sweeps_ok + 1;
                    end else begin
                        ok_check(pool_mode_load === 2'b11, "sweep: mode_load drops only with init_done");
                    end
                end
            end
            // ---------------- jobs
            if (mon_en) begin
                if (load_valid) begin
                    jid_m = load_lease[32:1];
                    if (load_lease[0] !== 1'b1 || load_lease[63:33] !== 31'd0 || jid_m < run_first || jid_m >= run_last)
                        err("beat with a lease outside the run");
                    else begin
                        ok_check(j_pool[jid_m] === load_pool, "beat for the wrong pool");
                        for (mu = 0; mu < 32; mu = mu + 1) begin
                            if (ce32_m[mu]) begin
                                wd_m  = load_a_write_data[(lp_m*32 + mu)*16 +: 16];
                                row_m = load_a_row[(lp_m*32 + mu)*10 +: 10];
                                if ((^wd_m) === 1'bx || (^row_m) === 1'bx) err("X on a CE'd word");
                                if (stamp[{load_pool, mu[4:0], row_m}] == jid_m + 1) begin
                                    err("duplicate (unit,row) in one job");
                                    if (verbose) $display("   job %0d unit %0d row %0d", jid_m, mu, row_m);
                                end
                                stamp[{load_pool, mu[4:0], row_m}] = jid_m + 1;
                                orc_m = oracle_en ? oracle(jid_m, mu, row_m) : {1'b1, wd_m};
                                if (!orc_m[16]) begin
                                    err("word outside the patch domain");
                                    if (errors < 12) $display("   job %0d unit %0d row %0d data %h", jid_m, mu, row_m, wd_m);
                                end else if (orc_m[15:0] !== wd_m) begin
                                    err("pool word differs from the oracle");
                                    if (errors < 12) $display("   job %0d layout %0d unit %0d row %0d got %h exp %h", jid_m, j_layout[jid_m], mu, row_m, wd_m, orc_m[15:0]);
                                end
                                a_words[jid_m] = a_words[jid_m] + 1;
                                a_sig[jid_m]   = a_sig[jid_m] + mix64({32'd0, mu[5:0], row_m, wd_m});
                                words_checked = words_checked + 1;
                            end
                        end
                    end
                end
                for (pp = 0; pp < 2; pp = pp + 1) begin
                    act_p = pool_mode_load[pp] && !p_mload[pp];
                    com_p = pool_loaded[pp] && !p_loaded[pp];
                    if (act_p) begin
                        g64 = pool_generation[pp*64 +: 64];
                        jid_m = g64[32:1];
                        ok_check(g64[0] === 1'b1 && jid_m >= run_first && jid_m < run_last, "activation with an unexpected generation");
                        if (g64[0] === 1'b1 && jid_m >= run_first && jid_m < run_last) begin
                            a_tact[jid_m] = cyc;
                            ok_check(!pool_loaded[pp], "activation: loaded not cleared");
                            ok_check(j_pool[jid_m] === pp[0], "activation on the wrong pool");
                            if (a_tacc[jid_m] >= 0 && a_tacc[jid_m] < last_free_cyc[pp]) begin
                                ok_check(cyc == last_free_cyc[pp] + 1, "T6: waiting job did not start in the cycle after the free pulse");
                                if (cyc != last_free_cyc[pp] + 1)
                                    $display("   T6 job %0d pool %0d accepted at %0d, free pulse at %0d, activation visible at %0d", jid_m, pp, a_tacc[jid_m], last_free_cyc[pp], cyc);
                            end
                            ok_check(fcredit[pp] == 1, "T6: activation without a free pulse");
                            fcredit[pp] = 0;
                            ok_check(!(p_valid && p_pool == pp[0]), "activation while a beat for the pool is on the bus");
                        end
                    end
                    if (com_p) begin
                        g64 = pool_generation[pp*64 +: 64];
                        jid_m = g64[32:1];
                        ok_check(jid_m >= run_first && jid_m < run_last, "commit with an unexpected generation");
                        if (jid_m >= run_first && jid_m < run_last) begin
                            a_tcom[jid_m] = cyc;
                            ok_check(!pool_mode_load[pp], "commit: mode_load not cleared with loaded");
                            ok_check(sl_done_valid === 1'b1, "commit: sl_done_valid must rise with pool_loaded");
                            ok_check(!p_valid && !load_valid, "commit while a beat is on the bus (valid must drop first)");
                            ok_check(jid_m == last_commit_job + 1, "jobs committed out of order");
                            last_commit_job = jid_m;
                            ok_check(a_words[jid_m] === j_words[jid_m], "pool word count differs from the reference");
                            ok_check(a_sig[jid_m] === j_sig[jid_m], "pool image signature differs from the reference");
                            ok_check(a_rcnt[jid_m] === j_nreq[jid_m] && a_rbeats[jid_m] === j_nbeats[jid_m] && a_rsig[jid_m] === j_rsig[jid_m],
                                     "DDR request sequence differs from the reference");
                            if (a_words[jid_m] !== j_words[jid_m])
                                $display("   job %0d words %0d expected %0d", jid_m, a_words[jid_m], j_words[jid_m]);
                            if (a_rcnt[jid_m] !== j_nreq[jid_m] || a_rbeats[jid_m] !== j_nbeats[jid_m])
                                $display("   job %0d req %0d/%0d beats %0d/%0d", jid_m, a_rcnt[jid_m], j_nreq[jid_m], a_rbeats[jid_m], j_nbeats[jid_m]);
                            // T_load: first DDR request -> pool_loaded visible; when the job's requests overlapped the
                            // previous load the clock starts at that load's commit (T_eff, never larger than the isolated T)
                            t_ref = (j_nreq[jid_m] != 0) ? a_treq0[jid_m] : a_tact[jid_m];
                            if (jid_m > run_first && a_tcom[jid_m - 1] > t_ref) t_ref = a_tcom[jid_m - 1];
                            t_job = a_tcom[jid_m] - t_ref;
                            if (t_job > t_max_by_layout[j_layout[jid_m]]) t_max_by_layout[j_layout[jid_m]] = t_job;
                            t_mod = (SLOTS == 8) ? j_tmodel8[jid_m] : j_tmodel[jid_m];
                            t_bnd = (SLOTS == 8) ? j_tbound8[jid_m] : j_tbound[jid_m];
                            cl_m = j_cls[jid_m];
                            if (cl_cnt[cl_m] == 0 || t_job < cl_tmin[cl_m]) cl_tmin[cl_m] = t_job;
                            if (t_job > cl_tmax[cl_m]) cl_tmax[cl_m] = t_job;
                            if (t_mod > cl_mmax[cl_m]) cl_mmax[cl_m] = t_mod;
                            cl_tsum[cl_m] = cl_tsum[cl_m] + t_job;
                            cl_bound[cl_m] = t_bnd;
                            cl_cnt[cl_m] = cl_cnt[cl_m] + 1;
                            if (t_job - t_mod > t_over_model_max) t_over_model_max = t_job - t_mod;
                            if (t_job - t_mod < t_over_model_min) t_over_model_min = t_job - t_mod;
                            if (timing_en) begin
                                checks = checks + 1;
                                // the slot model and the vector bounds assume a first-beat latency of 12 cycles: a longer
                                // DDR latency may add at most the extra latency to the load of a job
                                if (t_job > t_bnd + ((lat > 12) ? (lat - 12) : 0)) begin
                                    t_viol = t_viol + 1;
                                    err("T5: T_load above the bound");
                                    if (errors < 12) $display("   job %0d layout %0d T=%0d model=%0d bound=%0d (+%0d latency)", jid_m, j_layout[jid_m], t_job, j_tmodel[jid_m], t_bnd, (lat > 12) ? (lat - 12) : 0);
                                end
                            end
                            jobs_checked = jobs_checked + 1;
                            if (verbose) $display("   job %0d node %0d layout %0d T=%0d (model %0d) words %0d", jid_m, j_node[jid_m], j_layout[jid_m], t_job, j_tmodel[jid_m], a_words[jid_m]);
                        end
                    end
                end
            end
            if (sl_pool_free_pulse[0]) begin last_free_cyc[0] = cyc; fcredit[0] = 1; end
            if (sl_pool_free_pulse[1]) begin last_free_cyc[1] = cyc; fcredit[1] = 1; end
            p_mload = pool_mode_load; p_loaded = pool_loaded; p_valid = load_valid; p_pool = load_pool;
        end else begin
            p_mload = 2'b00; p_loaded = 2'b00; p_valid = 1'b0; p_pool = 1'b0;
        end
    end

    // ------------------------------------------------------------------ drivers
    integer dptr = 0;                    // jobs whose done has been popped (= oldest incomplete job)
    integer fc [0:1];                    // free-pulse countdown per pool (-1 idle)
    reg     node_pulse = 1'b0;
    reg     run_active = 1'b0;
    reg     free_busy_r = 1'b0;

    task reset_all;
        begin
            @(posedge clk);
            rst_n <= 1'b0;
            sl_req_valid <= 1'b0; sl_done_ready <= 1'b0; sl_pool_free_pulse <= 2'b00; kill_ready <= 1'b0;
            hold_rq <= 1'b0; inj_err_req = -1; inj_hang_req = -1; inj_last_req = -1; inj_stray = 1'b0; map_en = 1'b0; mon_en = 1'b0;
            repeat (12) @(posedge clk);
            sw_mon = 1'b1; sw_phase = 0; sw_beats = 0;
            rst_n <= 1'b1;
            @(posedge clk);
        end
    endtask

    task node_start;                      // 2'b11 free pulse (node start), as node_exec does
        begin
            sl_pool_free_pulse <= 2'b11;
            @(posedge clk);
            sl_pool_free_pulse <= 2'b00;
            @(posedge clk);
        end
    endtask

    task wait_init(input integer maxc);
        integer k;
        begin
            k = 0;
            while (!sl_init_done && k < maxc && !sl_fault) begin @(posedge clk); k = k + 1; end
            if (!sl_init_done) die("sl_init_done not reached");
            repeat (3) @(posedge clk);
        end
    endtask

    // present one job payload and wait for the handshake (returns the cycle of the handshake)
    task present_job(input [2:0] lay, input pool, input [63:0] gen, input [31:0] base, input [9:0] inh, input [9:0] inw,
                     input [7:0] cb, input [7:0] nch, input [5:0] hp, input [5:0] wp, input [15:0] oy, input [15:0] ox,
                     input integer maxw, output integer hs_cyc, output integer okflag);
        integer w;
        begin
            sl_layout <= lay; sl_pool <= pool; sl_gen <= gen; sl_src_base <= base; sl_in_h <= inh; sl_in_w <= inw;
            sl_cbase <= cb; sl_nchan <= nch; sl_hp <= hp; sl_wp <= wp; sl_oy <= oy; sl_ox <= ox;
            sl_req_valid <= 1'b1;
`ifdef SL_TB_DBG
            $display("DBG present lay=%0d pool=%0d cyc=%0d", lay, pool, cyc);
`endif
            w = 0; okflag = 0; hs_cyc = -1;
            while (okflag == 0 && w < maxw) begin
                @(posedge clk);
                w = w + 1;
                if (sl_req_ready) begin okflag = 1; hs_cyc = cyc; end
            end
            // sl_req_valid stays asserted: the caller drops it (drop_req) or presents the next job at once
        end
    endtask
    task drop_req;
        begin
            sl_req_valid <= 1'b0;
        end
    endtask

    task issue_thread(input integer first, input integer last);
        integer j, unit, hs, okf;
        reg [31:0] r;
        begin
            unit = 0;
            for (j = first; j < last; j = j + 1) begin
                if (j_ustart[j] || j == first) begin
                    sl_req_valid <= 1'b0;
                    while (dptr < j || free_busy_r || node_pulse) @(posedge clk);
                    r = rnd32(0);
                    repeat (r[2:0]) @(posedge clk);
                    node_pulse = 1'b1;                 // 2'b11 free pulse (node start)
                    while (node_pulse) @(posedge clk);
                    unit = 0;
                end
                j_pool[j] = unit % 2;
                unit = unit + 1;
`ifdef SL_TB_DBG
                $display("DBG issue j=%0d unit=%0d dptr=%0d cyc=%0d", j, unit, dptr, cyc);
`endif
                if (j - dptr > (serial_mode ? 0 : 1) || (serial_mode && free_busy_r)) sl_req_valid <= 1'b0;
                while (j - dptr > (serial_mode ? 0 : 1) || (serial_mode && free_busy_r)) @(posedge clk);
                if (serial_mode) repeat (4) @(posedge clk);
                present_job(j_layout[j], j_pool[j], {31'd0, j[31:0], 1'b1}, j_base[j], j_inh[j], j_inw[j], j_cbase[j],
                            j_nchan[j], j_hp[j], j_wp[j], j_oy[j], j_ox[j], 200000, hs, okf);
                if (!okf) die("job request never accepted");
                a_tacc[j] = hs;
            end
            sl_req_valid <= 1'b0;
        end
    endtask

    task done_thread(input integer last);
        reg [31:0] r;
        begin
            while (dptr < last) begin
                @(posedge clk);
                if (sl_done_valid && sl_done_ready) begin
                    fc[j_pool[dptr]] = (cdelay_max == 0) ? 0 : (rnd32(0) % (cdelay_max + 1));
                    dptr = dptr + 1;
                end
                r = rnd32(0);
                sl_done_ready <= (ddelay_max == 0) ? 1'b1 : ((r % (ddelay_max + 2)) == 0);
            end
            sl_done_ready <= 1'b0;
            repeat (30) @(posedge clk);
            run_active = 1'b0;
        end
    endtask

    task free_thread;
        reg [1:0] np;
        begin
            while (run_active) begin
                @(posedge clk);
                np = 2'b00;
                if (node_pulse) begin
                    np = 2'b11; node_pulse = 1'b0; fc[0] = -1; fc[1] = -1;
                end else begin
                    if (fc[0] == 0) begin np[0] = 1'b1; fc[0] = -1; end else if (fc[0] > 0) fc[0] = fc[0] - 1;
                    if (fc[1] == 0) begin np[1] = 1'b1; fc[1] = -1; end else if (fc[1] > 0) fc[1] = fc[1] - 1;
                end
                sl_pool_free_pulse <= np;
                free_busy_r = (fc[0] >= 0) || (fc[1] >= 0);
            end
            sl_pool_free_pulse <= 2'b00;
        end
    endtask

    // run the vector jobs [first,last) to completion
    task run_vector_jobs(input integer first, input integer last);
        integer k;
        begin
            for (k = first; k < last; k = k + 1) begin
                a_words[k] = 0; a_sig[k] = 64'd0; a_rcnt[k] = 0; a_rbeats[k] = 0; a_rsig[k] = 64'd0;
                a_treq0[k] = -1; a_tact[k] = -1; a_tcom[k] = -1; a_tacc[k] = -1;
            end
            run_first = first; run_last = last; dptr = first; last_commit_job = first - 1;
            rqj_cur = first; rqj_cnt = 0; rqj_last = last; map_en = 1'b1; mon_en = 1'b1;
            fc[0] = -1; fc[1] = -1; node_pulse = 1'b0; free_busy_r = 1'b0; run_active = 1'b1;
            last_free_cyc[0] = -1000; last_free_cyc[1] = -1000; fcredit[0] = 0; fcredit[1] = 0;
            for (k = 0; k < 65536; k = k + 1) stamp[k] = 32'd0;
            fork
                issue_thread(first, last);
                done_thread(last);
                free_thread;
            join
            @(posedge clk);
            mon_en = 1'b0; map_en = 1'b0;
        end
    endtask

    // ------------------------------------------------------------------ directed fault helpers
    task expect_fault(input [7:0] code, input integer maxc, input [1023:0] name);
        integer k;
        begin
            k = 0;
            while (!sl_fault && k < maxc) begin @(posedge clk); k = k + 1; end
            checks = checks + 1;
            if (!sl_fault) begin err(name); $display("   no fault within %0d cycles", maxc); end
            else begin
                ok_check(sl_fault_code === code, name);
                if (sl_fault_code !== code) $display("   fault code %h expected %h (%0s)", sl_fault_code, code, name);
                repeat (4) @(posedge clk);
                ok_check(!rq_valid && !load_valid && load_a_ce === 64'd0, "after a fault: no request, no load beat");
                ok_check(rd_ready === 1'b1, "after a fault: rd_ready stays 1 (drain)");
                ok_check(!hub_fault, "fault test: the hub must not fault");
            end
        end
    endtask

    integer hsd, okd, kk, ndir;

    task geom_fault(input [2:0] lay, input [7:0] cb, input [7:0] nch, input [5:0] hp, input [5:0] wp,
                    input [15:0] oy, input [15:0] ox, input [9:0] inw, input [1023:0] name);
        begin
            reset_all;
            wait_init(5000);
            dir_seed = 32'h1234;
            node_start;
            present_job(lay, 1'b0, 64'd5, 32'h10000000, 10'd20, inw, cb, nch, hp, wp, oy, ox, 50, hsd, okd); drop_req;
            expect_fault(8'h02, 3000, name);
            ndir = ndir + 1;
        end
    endtask

    task directed_tests;
        integer j0, k2, gap;
        begin
            ndir = 0;
            $display("TB_P10_SOURCE_LOADER: directed fault / reset tests");
            // ---- geometry faults (0x02)
            geom_fault(3'd0, 8'd0, 8'd8, 6'd25, 6'd8,  16'd0, 16'd0, 10'd32, "geometry: hp=25");
            geom_fault(3'd0, 8'd0, 8'd8, 6'd4,  6'd41, 16'd0, 16'd0, 10'd64, "geometry: wp=41");
            geom_fault(3'd0, 8'd0, 8'd8, 6'd0,  6'd8,  16'd0, 16'd0, 10'd32, "geometry: hp=0");
            geom_fault(3'd0, 8'd0, 8'd8, 6'd4,  6'd0,  16'd0, 16'd0, 10'd32, "geometry: wp=0");
            geom_fault(3'd0, 8'd0, 8'd0, 6'd4,  6'd8,  16'd0, 16'd0, 10'd32, "geometry: nchan=0");
            geom_fault(3'd2, 8'd0, 8'd13, 6'd4, 6'd8,  16'd0, 16'd0, 10'd32, "geometry: DW nchan=13");
            geom_fault(3'd0, 8'd0, 8'd129, 6'd4, 6'd8, 16'd0, 16'd0, 10'd32, "geometry: nchan=129");
            geom_fault(3'd3, 8'd0, 8'd9, 6'd17, 6'd33, 16'd0, 16'd0, 10'd64, "geometry: STEM nchan=9");
            geom_fault(3'd7, 8'd0, 8'd8, 6'd4,  6'd8,  16'd0, 16'd0, 10'd32, "geometry: layout 7");
            geom_fault(3'd0, 8'd0, 8'd8, 6'd4,  6'd8,  16'd0, 16'hFFFD, 10'd32, "geometry: pad left 3");
            geom_fault(3'd1, 8'd0, 8'd8, 6'd4,  6'd12, 16'd0, 16'd0, 10'd40, "geometry: S1 wp not multiple of 8");
            geom_fault(3'd1, 8'd0, 8'd8, 6'd4,  6'd8,  16'd0, 16'd3, 10'd40, "geometry: S1 ox not multiple of 8");
            geom_fault(3'd1, 8'd0, 8'd8, 6'd4,  6'd8,  16'd0, 16'd0, 10'd44, "geometry: S1 in_w not multiple of 8");
            // rows >= 1024: 128 channels x hp 24 x 8 words
            geom_fault(3'd0, 8'd0, 8'd128, 6'd24, 6'd16, 16'd0, 16'd0, 10'd64, "geometry: row >= 1024");
            // 3-beat segment: 40 bytes starting at byte offset 25 of a beat
            reset_all; wait_init(5000); dir_seed = 32'h77; node_start;
            present_job(3'd0, 1'b0, 64'd7, 32'h10000019, 10'd8, 10'd64, 8'd0, 8'd1, 6'd1, 6'd40, 16'd0, 16'd0, 50, hsd, okd); drop_req;
            expect_fault(8'h02, 400, "geometry: segment needing 3 beats");
            ndir = ndir + 1;
            // ---- DDR error: rd_error on the first beat of request 3
            reset_all; wait_init(5000); dir_seed = 32'h99; inj_err_req = 3; node_start;
            present_job(3'd0, 1'b0, 64'd9, 32'h10001000, 10'd16, 10'd64, 8'd0, 8'd8, 6'd8, 6'd16, 16'd0, 16'd0, 50, hsd, okd); drop_req;
            expect_fault(8'h07, 400, "DDR rd_error");
            ndir = ndir + 1;
            // ---- DDR hang: no data from request 5 on -> timeout after DMA_TIMEOUT cycles
            reset_all; wait_init(5000); dir_seed = 32'h9A; inj_hang_req = 5; inj_err_req = -1; node_start;
            present_job(3'd0, 1'b0, 64'd11, 32'h10001000, 10'd16, 10'd64, 8'd0, 8'd8, 6'd8, 6'd16, 16'd0, 16'd0, 50, hsd, okd); drop_req;
            k2 = cyc;
            expect_fault(8'h07, 3000, "DDR timeout");
            gap = cyc - k2;
            checks = checks + 1;
            if (gap < DMA_TMO - 60 || gap > DMA_TMO + 120) begin err("DDR timeout latency out of range"); $display("   timeout after %0d cycles", gap); end
            ndir = ndir + 1;
            // ---- hub not ready during a beat -> 0x09
            reset_all; wait_init(5000); dir_seed = 32'h9B; inj_hang_req = -1; node_start;
            present_job(3'd0, 1'b0, 64'd13, 32'h10001000, 10'd16, 10'd64, 8'd0, 8'd8, 6'd8, 6'd16, 16'd0, 16'd0, 50, hsd, okd); drop_req;
            k2 = 0;
            while (!load_valid && k2 < 400) begin @(posedge clk); k2 = k2 + 1; end
            if (!load_valid) die("hub-not-ready test: no beat seen");
            kill_ready <= 1'b1;
            expect_fault(8'h09, 20, "hub load_ready low");
            ndir = ndir + 1;
            // ---- same pool requested twice without a free pulse -> 0x0B (first job still loading)
            reset_all; wait_init(5000); dir_seed = 32'h9C; node_start;
            present_job(3'd0, 1'b0, 64'd15, 32'h10001000, 10'd4, 10'd16, 8'd0, 8'd1, 6'd1, 6'd2, 16'd0, 16'd0, 50, hsd, okd);
            okd = 0;
            sl_layout <= 3'd0; sl_pool <= 1'b0; sl_gen <= 64'd17; sl_src_base <= 32'h10001000; sl_in_h <= 10'd4; sl_in_w <= 10'd16;
            sl_cbase <= 8'd0; sl_nchan <= 8'd1; sl_hp <= 6'd1; sl_wp <= 6'd2; sl_oy <= 16'd0; sl_ox <= 16'd0; sl_req_valid <= 1'b1;
            k2 = 0;
            while (!sl_fault && k2 < 200) begin @(posedge clk); k2 = k2 + 1; end
            sl_req_valid <= 1'b0;
            expect_fault(8'h0B, 10, "same pool requested twice while loading");
            ndir = ndir + 1;
            // ---- free pulse for a pool while a job on it is loading -> 0x0B
            reset_all; wait_init(5000); dir_seed = 32'h9D; node_start;
            present_job(3'd0, 1'b0, 64'd19, 32'h10001000, 10'd16, 10'd64, 8'd0, 8'd8, 6'd8, 6'd16, 16'd0, 16'd0, 50, hsd, okd); drop_req;
            repeat (30) @(posedge clk);
            sl_pool_free_pulse <= 2'b01; @(posedge clk); sl_pool_free_pulse <= 2'b00;
            expect_fault(8'h0B, 10, "free pulse during a load");
            ndir = ndir + 1;
            // ---- internal inconsistency -> 0x0B: rd_last missing on a single-beat request, and a beat nobody asked for
            reset_all; wait_init(5000); dir_seed = 32'hA8; inj_last_req = 2; node_start;
            present_job(3'd0, 1'b0, 64'd41, 32'h10001000, 10'd16, 10'd64, 8'd0, 8'd8, 6'd8, 6'd16, 16'd0, 16'd0, 50, hsd, okd); drop_req;
            expect_fault(8'h0B, 600, "rd_last missing on a single-beat request");
            ndir = ndir + 1;
            reset_all; wait_init(5000); node_start;
            inj_stray = 1'b1;
            expect_fault(8'h0B, 20, "beat without an outstanding request");
            ndir = ndir + 1;
            // ---- T6 directed: a job for a pool that is not free parks inside the loader (no DDR request, no flag
            //      change, no DMA timeout although it waits longer than DMA_TIMEOUT), starts in the cycle after
            //      the free pulse and then completes
            reset_all; wait_init(5000); dir_seed = 32'h9E; inj_hang_req = -1; inj_err_req = -1;
            present_job(3'd0, 1'b1, 64'd23, 32'h10001000, 10'd16, 10'd64, 8'd0, 8'd8, 6'd8, 6'd16, 16'd0, 16'd0, 50, hsd, okd); drop_req;
            ok_check(okd == 1, "T6 directed: a job for a busy pool is accepted");
            repeat (DMA_TMO + 500) @(posedge clk);
            ok_check(!sl_fault && !rq_valid && !load_valid && load_a_ce === 64'd0 && pool_mode_load === 2'b00 &&
                     pool_generation[127:64] === 64'h1, "T6 directed: a job for a busy pool must park (no request, no flag change, no fault)");
            sl_pool_free_pulse <= 2'b10; @(posedge clk); sl_pool_free_pulse <= 2'b00; @(posedge clk);
            ok_check(pool_mode_load === 2'b10 && pool_loaded === 2'b00 && pool_generation[127:64] === 64'd23 && pool_generation[63:0] === 64'h1,
                     "T6 directed: the waiting job starts in the cycle after the free pulse");
            k2 = 0;
            while (!sl_done_valid && k2 < 3000) begin @(posedge clk); k2 = k2 + 1; end
            ok_check(sl_done_valid === 1'b1 && pool_loaded === 2'b10 && pool_mode_load === 2'b00 && !sl_fault,
                     "T6 directed: the parked job completes");
            sl_done_ready <= 1'b1; @(posedge clk); sl_done_ready <= 1'b0; repeat (4) @(posedge clk);
            ok_check(!sl_done_valid && !sl_busy && !sl_fault, "T6 directed: done popped, loader idle");
            ndir = ndir + 1;
            // ---- the DMA timeout is measured from the request, not from the last returned beat: after one job and an
            //      idle period of 300 cycles a hung request must time out DMA_TIMEOUT cycles after it was issued
            reset_all; wait_init(5000); dir_seed = 32'h9F; inj_hang_req = -1; inj_err_req = -1; node_start;
            present_job(3'd0, 1'b0, 64'd29, 32'h10001000, 10'd4, 10'd16, 8'd0, 8'd1, 6'd1, 6'd2, 16'd0, 16'd0, 50, hsd, okd); drop_req;
            k2 = 0;
            while (!sl_done_valid && k2 < 3000) begin @(posedge clk); k2 = k2 + 1; end
            ok_check(sl_done_valid === 1'b1 && !sl_fault, "timeout after idle: the first job completes");
            sl_done_ready <= 1'b1; @(posedge clk); sl_done_ready <= 1'b0;
            repeat (300) @(posedge clk);
            ok_check(!sl_fault, "timeout after idle: no fault while idle");
            inj_hang_req = req_id;                                    // the next request never gets data
            present_job(3'd0, 1'b1, 64'd31, 32'h10001000, 10'd4, 10'd16, 8'd0, 8'd1, 6'd1, 6'd2, 16'd0, 16'd0, 50, hsd, okd); drop_req;
            k2 = cyc;
            expect_fault(8'h07, 3000, "DDR timeout after an idle period");
            gap = cyc - k2;
            checks = checks + 1;
            if (gap < DMA_TMO - 60 || gap > DMA_TMO + 120) begin err("DDR timeout after idle: latency out of range"); $display("   timeout after %0d cycles", gap); end
            ndir = ndir + 1;
            // ---- T7 directed: a free pulse and a job presented while the reset sweep is running: sl_req_ready stays
            //      low until sl_init_done, the sweep is undisturbed (sweep monitor), then the job is accepted and completes
            reset_all; dir_seed = 32'hA7; inj_hang_req = -1; inj_err_req = -1;
            node_start;
            sl_layout <= 3'd0; sl_pool <= 1'b0; sl_gen <= 64'd37; sl_src_base <= 32'h10001000; sl_in_h <= 10'd4; sl_in_w <= 10'd16;
            sl_cbase <= 8'd0; sl_nchan <= 8'd1; sl_hp <= 6'd1; sl_wp <= 6'd2; sl_oy <= 16'd0; sl_ox <= 16'd0; sl_req_valid <= 1'b1;
            k2 = 0; kk = 1; okd = 0;
            while (okd == 0 && k2 < 6000 && !sl_fault) begin
                @(posedge clk); k2 = k2 + 1;
                if (sl_req_ready && !sl_init_done) kk = 0;
                if (sl_req_ready) okd = 1;
            end
            drop_req;
            ok_check(kk == 1 && okd == 1 && sl_init_done === 1'b1, "T7 directed: a job presented during the sweep is accepted only after sl_init_done");
            k2 = 0;
            while (!sl_done_valid && k2 < 3000 && !sl_fault) begin @(posedge clk); k2 = k2 + 1; end
            ok_check(sl_done_valid === 1'b1 && pool_loaded === 2'b01 && !sl_fault, "T7 directed: the job presented during the sweep completes");
            sl_done_ready <= 1'b1; @(posedge clk); sl_done_ready <= 1'b0; repeat (4) @(posedge clk);
            ok_check(!sl_busy && !sl_fault && !hub_fault, "T7 directed: loader idle, no fault");
            ndir = ndir + 1;
            // ---- reset in the middle of a job at several points, then clean recovery on vector jobs
            for (k2 = 0; k2 < 6; k2 = k2 + 1) begin
                reset_all; wait_init(5000); dir_seed = 32'hA0 + k2; inj_hang_req = -1;
                node_start;
                present_job(3'd0, 1'b0, 64'd21, 32'h10002000, 10'd16, 10'd64, 8'd0, 8'd64, 6'd8, 6'd16, 16'd0, 16'd0, 50, hsd, okd); drop_req;
                repeat (15 + k2 * 60 + ((k2 * 5) % 7)) @(posedge clk);    // abort in different states
                ok_check(!sl_fault && !hub_fault, "reset test: no fault before the reset");
                reset_all; wait_init(5000);
                ok_check(!sl_fault && !sl_busy && !load_valid, "reset test: clean state after the reset");
                ndir = ndir + 1;
            end
            // after the last reset: run vector jobs to prove the recovery (fresh job indices)
            j0 = (nvec > 8) ? 2 : 0;
            if (nvec >= j0 + 4) begin
                run_vector_jobs(j0, j0 + 4);
                ok_check(jobs_checked > 0, "recovery after reset: jobs verified");
            end
        end
    endtask

    task print_classes;
        integer c;
        begin
            for (c = 0; c < 9; c = c + 1)
                if (cl_cnt[c] != 0) begin
                    if (c == 8)
                        $display("TB_P10_SOURCE_LOADER: CLASS synthetic loads %4d T_load min %4d avg %4d max %4d | slot-model max %4d bound per job (1.05*model+4)",
                                 cl_cnt[c], cl_tmin[c], cl_tsum[c] / cl_cnt[c], cl_tmax[c], cl_mmax[c]);
                    else
                        $display("TB_P10_SOURCE_LOADER: CLASS %0s loads %4d T_load min %4d avg %4d max %4d | slot-model max %4d bound %4d",
                                 (c == 0) ? "DENSE_S8" : (c == 1) ? "DENSE_S1" : (c == 2) ? "DW_s1" : (c == 3) ? "DW_s2" :
                                 (c == 4) ? "STEM_RGB" : (c == 5) ? "STEM_GRAY" : (c == 6) ? "OCR16" : "OCR8",
                                 cl_cnt[c], cl_tmin[c], cl_tsum[c] / cl_cnt[c], cl_tmax[c], cl_mmax[c], cl_bound[c]);
                end
        end
    endtask

    // ------------------------------------------------------------------ main
    integer nmain, idxl, jj2;
    reg [31:0] pa;
    initial begin
        for (ii = 0; ii < 65536; ii = ii + 1) stamp[ii] = 32'd0;
        for (ii = 0; ii < 8; ii = ii + 1) t_max_by_layout[ii] = 0;
        for (ii = 0; ii < 9; ii = ii + 1) begin cl_cnt[ii] = 0; cl_tmin[ii] = 0; cl_tmax[ii] = 0; cl_mmax[ii] = 0; cl_tsum[ii] = 0; cl_bound[ii] = 0; end
        last_free_cyc[0] = -1000; last_free_cyc[1] = -1000; fcredit[0] = 0; fcredit[1] = 0; fc[0] = -1; fc[1] = -1;
        if (!$value$plusargs("VECDIR=%s", vecdir_s)) die("missing +VECDIR");
        if ($value$plusargs("LAT=%d", lat)) ;
        if ($value$plusargs("STALL=%d", stall_pct)) ;
        if ($value$plusargs("RQSTALL=%d", rqstall_pct)) ;
        if ($value$plusargs("CDELAY=%d", cdelay_max)) ;
        if ($value$plusargs("DDELAY=%d", ddelay_max)) ;
        if ($value$plusargs("NJOBS=%d", njobs_lim)) ;
        if ($test$plusargs("NOTIMING")) timing_en = 1'b0;
        if (stall_pct != 0 || rqstall_pct != 0) timing_en = 1'b0;
        if ($test$plusargs("VERBOSE")) verbose = 1'b1;
        if ($test$plusargs("NOORACLE")) oracle_en = 1'b0;
        if ($test$plusargs("SERIAL")) serial_mode = 1'b1;
        load_vectors;
        nmain = (njobs_lim != 0 && njobs_lim < nvec) ? njobs_lim : nvec;
        $display("TB_P10_SOURCE_LOADER: SLOTS=%0d INIT_SWEEP=%0d MAXW=%0d LAT=%0d STALL=%0d%% RQSTALL=%0d%% CDELAY=%0d DDELAY=%0d jobs=%0d timing=%0d",
                 SLOTS, INIT_SWEEP, MAXW, lat, stall_pct, rqstall_pct, cdelay_max, ddelay_max, nmain, timing_en);
        // ------------------------------------------------ reset + sweep (T7)
        rst_n = 1'b0; repeat (4) @(posedge clk);
        reset_all;
        wait_init(6000);
        ok_check(sweeps_ok == ((INIT_SWEEP != 0) ? 1 : 0) || INIT_SWEEP == 0, "reset sweep monitor completed");
        // ------------------------------------------------ vector jobs (T1, T3-T6)
        run_vector_jobs(0, nmain);
        ok_check(jobs_checked == nmain, "all vector jobs verified");
        print_classes;
        ok_check(!sl_fault, "main run: no fault");
        ok_check(!sl_busy && !sl_done_valid, "main run: loader idle at the end");
        ok_check(q_cnt == 0, "main run: DDR queue drained");
        if (nmain >= 1000) ok_check(n_cross4k >= 500, "main run: 4 KiB-crossing requests covered");
        // ------------------------------------------------ directed tests
        if (!$test$plusargs("NODIRECTED")) directed_tests;
        // ------------------------------------------------ summary
        $display("TB_P10_SOURCE_LOADER: loads verified %0d, hub words checked %0d, hub beats %0d, DDR requests %0d, beats %0d (max outstanding %0d, requests crossing 4 KiB %0d)",
                 jobs_checked, words_checked, beats_seen, n_req_total, n_beats_total, max_outst, n_cross4k);
        $display("TB_P10_SOURCE_LOADER: T_load max per layout: S8=%0d S1=%0d DW=%0d RGB=%0d GRAY=%0d OCR16=%0d OCR8=%0d ; T - model: max %0d min %0d ; bound violations %0d",
                 t_max_by_layout[0], t_max_by_layout[1], t_max_by_layout[2], t_max_by_layout[3], t_max_by_layout[4],
                 t_max_by_layout[5], t_max_by_layout[6], t_over_model_max, t_over_model_min, t_viol);

        if (errors == 0 && checks > 0 && jobs_checked > 0) begin
            $display("TB_P10_SOURCE_LOADER: PASS checks=%0d errors=0", checks);
            $finish;
        end else begin
            $display("TB_P10_SOURCE_LOADER: FAIL checks=%0d errors=%0d", checks, errors);
            $fatal(1, "TB_P10_SOURCE_LOADER: verdict FAIL");
        end
    end

`ifdef SL_TB_DBG
    integer dbg_lo = 2300, dbg_hi = 2310;
    always @(posedge clk) if (cyc >= dbg_lo && cyc < dbg_hi)
        $display("DBG cyc=%0d valid=%b ready=%b g_st=%0d settled=%b vcnt=%0d free=%b fault=%b init=%b dptr=%0d done_v=%b busy=%b fc=%0d/%0d run=%b np=%b",
            cyc, sl_req_valid, sl_req_ready, dut.g_st_q, dut.settled, dut.vcnt_q, dut.f_free_q, dut.fault_q, dut.init_done_q,
            dptr, sl_done_valid, sl_busy, fc[0], fc[1], run_active, node_pulse);
`endif
    // progress watchdog of the job runs: a load takes <= ~1,500 cycles, free pulses are delayed by <= CDELAY
    integer wd_last = -1, wd_idle = 0;
    always @(posedge clk) begin
        if (!run_active) begin wd_last = -1; wd_idle = 0; end
        else if (dptr != wd_last) begin wd_last = dptr; wd_idle = 0; end
        else begin
            wd_idle = wd_idle + 1;
            if (wd_idle > 50000 + 4 * cdelay_max) die("no job completed for 50,000 cycles (loader hang)");
        end
    end
    // global watchdog
    initial begin
        #2000000000;
        $display("TB_P10_SOURCE_LOADER: FAIL watchdog (cycle %0d)", cyc);
        $fatal(1, "TB_P10_SOURCE_LOADER: watchdog");
    end
endmodule
