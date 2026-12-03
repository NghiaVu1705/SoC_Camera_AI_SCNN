// tb_p10_source_loader - INDEPENDENT testbench of eits_p10_source_loader (block SL, RTL Plan P12-04,
// Verification Plan VM-15, contract S3.2 / S2.2 / S1.3 / S1.5 W4 / W10 / W15 / S5.x / S8).
//
// Written from the Phase-12 contract and Spec D.12 only.  The DUT is a black box: its ports are the only thing
// this bench knows.  Expected values come from Verification/oracle/p10_sl_ref.py (vectors in +VECDIR); the DDR
// content is a pure function of the byte address (the same hash lives in the Python reference), so the DDR
// model needs no memory.
//
//   DUT --load port--> real canonical eits_source_hub + eits_source_pool on the vendor BSRAM model (HUBREAL=1) or
//                      a model of the hub acceptance rule (HUBREAL=0: ~50x faster; the model is cross-checked
//                      against the real hub in every HUBREAL=1 run)
//   DUT --R2 port----> p10_sl_ddr_model (engine-master DDR: latency, jitter, request stalls, return gaps, errors)
//   One clocked monitor block (values sampled before the edge):
//     M1 flag protocol of the pool (Spec D.12 steps a-g, contract S3.2): known = lease = 1 always, activation in ONE
//        cycle (loaded 0, mode_load 1, generation = sl_gen) only after a free pulse, flags constant while loading,
//        commit = mode_load 0 + loaded 1 in one cycle after the last word, flags frozen until the next activation,
//        generation never 0, load_lease == pool_generation[load_pool]
//     M2 hub load port: valid/CE together, CE inside the pool of load_pool, byte enable 2'b11, hub load_ready 1,
//        hub fault 0, no beat outside an active load, first word of job k+1 only after the commit of job k, rows strictly
//        ascending per hub unit (per-lane in-order words), no duplicate (unit,row), every written word belongs to
//        the expected image
//     M3 image: at commit the set of written (unit,row,word16) equals the expected image (zero words included) and
//        (HUBREAL=1, +POOLCHK=1) the BSRAM content of the real hub equals it
//     M4 DDR requests: stream == expected list (S3.2.1 order, 32 B aligned, 1..2 beats, one per segment with data),
//        <= CAP outstanding, valid held until ready
//     M5 job channel: dones in order and held until popped, sl_busy, init sweep flags/beats (T7), fault monitor
//        (sticky, first cause wins), X check of the control outputs, progress = one pulse per unit of real work
//   Phases (+PHASE=): sweep real dir rand safe safe17 flt t6 fault reset.
// Verdict: 'TB_P10_SOURCE_LOADER: PASS checks=N errors=0' / 'TB_P10_SOURCE_LOADER: FAIL checks=N errors=M'; FAIL ends in $fatal.
`timescale 1ns/1ps
`ifndef DUT_MODULE
`define DUT_MODULE eits_p10_source_loader
`endif
// inline checks: no task call (and no 80-byte argument copy) on the hot path
`define CHK(c, m) begin checks = checks + 1; if (!(c)) err(m); end
`define CHKN(c, m, a, b, d) begin checks = checks + 1; if (!(c)) errn(m, a, b, d); end

module tb_p10_source_loader;
    parameter integer SLOTS       = 12;
    parameter integer MAXW        = 20;
    parameter integer INIT_SWEEP  = 1;
    parameter integer DMA_TIMEOUT = 1024;
    parameter integer HUBREAL     = 1;
    parameter integer ASZ         = 8192;       // accepted jobs per run
    parameter integer JOBS_MAX    = 4096;
    parameter integer ENT_MAX     = 3400000;
    parameter integer REQ_MAX     = 360000;
    parameter integer MAXPRINT    = 40;

    reg clk = 1'b0;
    always #5 clk = ~clk;
    reg rst_n = 1'b0;
    GSR GSR (.GSRI(1'b1));

    // ------------------------------------------------------------------ DUT and its environment
    reg          sl_req_valid;
    wire         sl_req_ready;
    reg  [2:0]   sl_layout;
    reg          sl_pool;
    reg  [63:0]  sl_gen;
    reg  [31:0]  sl_src_base;
    reg  [9:0]   sl_in_h, sl_in_w;
    reg  [7:0]   sl_cbase, sl_nchan;
    reg  [5:0]   sl_hp, sl_wp;
    reg  [15:0]  sl_oy, sl_ox;
    wire         sl_done_valid;
    reg          sl_done_ready;
    reg  [1:0]   sl_pool_free_pulse;
    wire         sl_init_done, sl_busy, fault, progress;
    wire [7:0]   fault_code;
    wire [1:0]   d_known, d_mload, d_lease, d_loaded;
    wire [127:0] d_gen;
    wire         d_load_valid, d_load_pool;
    wire [63:0]  d_load_lease, d_load_ce;
    wire [639:0] d_load_row;
    wire [127:0] d_load_be;
    wire [1023:0] d_load_data;
    wire         d_rq_valid;
    wire [31:0]  d_rq_addr;
    wire [7:0]   d_rq_beats;
    wire         rd_ready_dut;

    // interposed (possibly mutated, +MUT) versions seen by the hub, the monitors and the DDR model
    wire [1:0]   pool_mode_known, pool_mode_load, pool_lease_active, pool_loaded;
    wire [127:0] pool_generation;
    wire         load_valid, load_pool;
    wire [63:0]  load_lease, load_a_ce;
    wire [639:0] load_a_row;
    wire [127:0] load_a_byte_enable;
    wire [1023:0] load_a_write_data;
    wire         rq_valid, rq_ready;
    wire [31:0]  rq_addr;
    wire [7:0]   rq_beats;
    wire         rd_valid, rd_last, rd_error;
    wire [255:0] rd_data, rd_data_dut;
    wire         hub_load_ready;
    wire         model_ready;
    reg          force_lr0;                 // fault injection: load_ready low towards the DUT
    wire         load_ready_dut = hub_load_ready & ~force_lr0;

    `DUT_MODULE #(.SLOTS(SLOTS), .MAXW(MAXW), .INIT_SWEEP(INIT_SWEEP), .DMA_TIMEOUT(DMA_TIMEOUT)) dut (
        .clk(clk), .rst_n(rst_n),
        .sl_req_valid(sl_req_valid), .sl_req_ready(sl_req_ready), .sl_layout(sl_layout), .sl_pool(sl_pool),
        .sl_gen(sl_gen), .sl_src_base(sl_src_base), .sl_in_h(sl_in_h), .sl_in_w(sl_in_w), .sl_cbase(sl_cbase),
        .sl_nchan(sl_nchan), .sl_hp(sl_hp), .sl_wp(sl_wp), .sl_oy(sl_oy), .sl_ox(sl_ox),
        .sl_done_valid(sl_done_valid), .sl_done_ready(sl_done_ready), .sl_pool_free_pulse(sl_pool_free_pulse),
        .sl_init_done(sl_init_done), .sl_busy(sl_busy),
        .fault(fault), .fault_code(fault_code), .progress(progress),
        .pool_mode_known(d_known), .pool_mode_load(d_mload), .pool_lease_active(d_lease), .pool_loaded(d_loaded),
        .pool_generation(d_gen),
        .load_valid(d_load_valid), .load_ready(load_ready_dut), .load_pool(d_load_pool), .load_lease(d_load_lease),
        .load_a_ce(d_load_ce), .load_a_row(d_load_row), .load_a_byte_enable(d_load_be),
        .load_a_write_data(d_load_data),
        .rq_valid(d_rq_valid), .rq_ready(rq_ready), .rq_addr(d_rq_addr), .rq_beats(d_rq_beats),
        .rd_valid(rd_valid), .rd_ready(rd_ready_dut), .rd_data(rd_data_dut), .rd_last(rd_last), .rd_error(rd_error));

    // ------------------------------------------------------------------ port-level mutation of the DUT outputs
    // (+MUT=n: self-test of the checkers against a known-wrong DUT; the DUT itself is never edited)
    integer mut_id, mut_k, mut_cnt_beat, mut_cnt_rq, mut_cnt_rd;
    reg     mut_beat_hit, mut_rq_hit, mut_rd_hit;
    always @* begin
        mut_beat_hit = (mut_id != 0) && (d_load_valid === 1'b1) && (mut_cnt_beat == mut_k);
        mut_rq_hit   = (mut_id != 0) && (d_rq_valid === 1'b1) && (mut_cnt_rq == mut_k);
        mut_rd_hit   = (mut_id != 0) && (rd_valid === 1'b1) && (mut_cnt_rd == mut_k);
    end
    function [63:0] first_ce_bit(input [63:0] ce);
        integer i; reg got;
        begin first_ce_bit = 64'd0; got = 1'b0;
            for (i = 0; i < 64; i = i + 1) if (ce[i] && !got) begin first_ce_bit = 64'd1 << i; got = 1'b1; end
        end
    endfunction
    wire [63:0] mut_unit_bit = first_ce_bit(d_load_ce);
    assign load_valid = (mut_beat_hit && mut_id == 3) ? 1'b0 : d_load_valid;                  // 3: drop one beat
    assign load_pool  = d_load_pool;
    assign load_lease = (mut_beat_hit && mut_id == 7) ? (d_load_lease ^ 64'h1) : d_load_lease; // 7: lease bit
    assign load_a_ce  = (mut_beat_hit && mut_id == 3) ? 64'd0 :
                        (mut_beat_hit && mut_id == 5) ? (d_load_ce | (d_load_pool ? 64'h1 : 64'h8000_0000_0000_0000)) : d_load_ce; // 5: CE outside pool
    genvar gm;
    generate for (gm = 0; gm < 64; gm = gm + 1) begin : g_mut
        assign load_a_row[gm*10 +: 10] = (mut_beat_hit && mut_id == 2 && mut_unit_bit[gm]) ?
                                         (d_load_row[gm*10 +: 10] ^ 10'h1) : d_load_row[gm*10 +: 10];            // 2: row bit
        assign load_a_write_data[gm*16 +: 16] = (mut_beat_hit && mut_id == 1 && mut_unit_bit[gm]) ?
                                         (d_load_data[gm*16 +: 16] ^ 16'h0100) : d_load_data[gm*16 +: 16];        // 1: data bit
        assign load_a_byte_enable[gm*2 +: 2] = (mut_beat_hit && mut_id == 6 && mut_unit_bit[gm]) ?
                                         2'b01 : d_load_be[gm*2 +: 2];                                           // 6: byte enable
    end endgenerate
    assign pool_mode_known   = d_known;
    assign pool_lease_active = d_lease;
    assign pool_generation   = d_gen;
    assign pool_mode_load    = d_mload;
    assign pool_loaded       = d_loaded;
    assign rq_valid = d_rq_valid;
    assign rq_addr  = (mut_rq_hit && mut_id == 9) ? (d_rq_addr ^ 32'h20) : d_rq_addr;                            // 9: address
    assign rq_beats = (mut_rq_hit && mut_id == 10) ? (d_rq_beats ^ 8'h3) : d_rq_beats;                           // 10: beats
    assign rd_data_dut = (mut_rd_hit && mut_id == 11) ? (rd_data ^ 256'h1) : rd_data;                            // 11: returned data

    // ------------------------------------------------------------------ hub acceptance rule (model of Spec D.12 / hub header)
    // load_packet_ok = lease_active & known & mode_load & !loaded & generation match & |CE & CE inside the pool
    //                  & byte enable != 0 for every CE'd unit
    wire [63:0] be_nz;
    genvar gb;
    generate for (gb = 0; gb < 64; gb = gb + 1) begin : g_be
        assign be_nz[gb] = |load_a_byte_enable[gb*2 +: 2];
    end endgenerate
    wire [63:0] pool_mask = load_pool ? 64'hFFFFFFFF00000000 : 64'h00000000FFFFFFFF;
    assign model_ready = rst_n && pool_lease_active[load_pool] && pool_mode_known[load_pool] && pool_mode_load[load_pool]
                         && !pool_loaded[load_pool] && (load_lease == pool_generation[load_pool*64 +: 64])
                         && (|load_a_ce) && !(|(load_a_ce & ~pool_mask)) && !(|(load_a_ce & ~be_nz));

    wire        hub_fault;
    generate if (HUBREAL != 0) begin : g_hub
        wire [3:0] hub_fault_code;
        wire       real_ready;
        eits_source_hub u_hub (
            .clk(clk), .rst_n(rst_n),
            .pool_mode_known(pool_mode_known), .pool_mode_load(pool_mode_load),
            .pool_lease_active(pool_lease_active), .pool_loaded(pool_loaded), .pool_generation(pool_generation),
            .ctl_valid(1'b0), .ctl_ready(), .ctl_op(2'd0), .ctl_pool(1'b0), .ctl_kind(2'd0), .ctl_lease(64'd0),
            .ctl_job(64'd0), .ctl_corr(32'd0), .ctl_expected_rsp(16'd0), .ctl_base_tag(32'd0), .ctl_dw_oh(4'd0),
            .ctl_dw_ow(5'd0), .ctl_dw_sh2(1'b0), .ctl_dw_sw2(1'b0), .ctl_dw_tail_valid(12'd0), .ctl_stem_gray(1'b0),
            .ctl_ocr_edge8(1'b0), .ctl_dense_packed_s1(1'b0),
            .ctl_rsp_valid(), .ctl_rsp_ready(1'b1), .ctl_rsp_type(), .ctl_rsp_pool(), .ctl_rsp_kind(),
            .ctl_rsp_lease(), .ctl_rsp_job(), .ctl_rsp_corr(),
            .dense_req_valid(1'b0), .dense_req_ready(), .dense_req_pool(1'b0), .dense_req_lease(64'd0),
            .dense_req_job(64'd0), .dense_req_depth_a(2'd0), .dense_req_depth_b(2'd0), .dense_req_row_a(10'd0),
            .dense_req_row_b(10'd0), .dense_req_selector(4'd0), .dense_req_packed_s1(1'b0),
            .dense_req_tail_valid(16'd0), .dense_req_tag(32'd0),
            .rsp_valid(), .rsp_ready(1'b1), .rsp_kind(), .rsp_pool(), .rsp_lease(), .rsp_job(), .rsp_shared(),
            .rsp_dw(), .rsp_dense_tail_valid(), .rsp_dw_tail_valid(), .rsp_y(), .rsp_x(), .rsp_k_block(),
            .rsp_first(), .rsp_last(), .rsp_gray(), .rsp_edge8(), .rsp_tag(),
            .load_valid(load_valid), .load_ready(real_ready), .load_pool(load_pool), .load_lease(load_lease),
            .load_a_ce(load_a_ce), .load_a_row(load_a_row), .load_a_byte_enable(load_a_byte_enable),
            .load_a_write_data(load_a_write_data),
            .cancel_valid(1'b0), .cancel_pool(1'b0), .cancel_lease(64'd0), .cancel_job(64'd0),
            .fault(hub_fault), .fault_code(hub_fault_code),
            .raw_native_a_read_data(), .raw_native_b_read_data());
        assign hub_load_ready = real_ready;
    end else begin : g_nohub
        assign hub_fault = 1'b0;
        assign hub_load_ready = model_ready;
    end endgenerate

    // ------------------------------------------------------------------ DDR model
    reg [31:0] c_seed, c_lat, c_jit, c_cap, c_err, c_hole, c_rnd;
    reg [3:0]  c_dmode;
    reg [7:0]  c_rqs, c_gap;
    wire [31:0] m_nreq, m_nbeats, m_ndone, m_outst, m_maxo, m_nbad, m_badaddr, m_cycle;
    wire [7:0]  m_badkind;
    // Contract S3.2 (R2) permits any 32-bit DDR byte address.  The directed field-width stress jobs of
    // the independent reference (cbase up to 255, 1023x1023 planes) read up to 0x1FF8_0400, so the model
    // window is the full 32-bit space (the last beat must not wrap).  The DDR content is a pure hash of
    // the byte address, and M4 still compares every request and every returned word with the reference,
    // so widening the window removes a false failure without weakening any functional check.
    p10_sl_ddr_model #(.WIN_LO(32'h0000_0000), .WIN_HI(32'hFFFF_FFE0)) u_ddr (
        .clk(clk), .rst_n(rst_n),
        .rq_valid(rq_valid), .rq_ready(rq_ready), .rq_addr(rq_addr), .rq_beats(rq_beats),
        .rd_valid(rd_valid), .rd_ready(rd_ready_dut), .rd_data(rd_data), .rd_last(rd_last), .rd_error(rd_error),
        .cfg_seed(c_seed), .cfg_dmode(c_dmode), .cfg_mem(1'b0), .cfg_lat(c_lat), .cfg_jit(c_jit), .cfg_cap(c_cap),
        .cfg_rq_stall(c_rqs), .cfg_gap(c_gap), .cfg_err_req(c_err), .cfg_hole_req(c_hole), .cfg_rnd(c_rnd),
        .n_req(m_nreq), .n_beats(m_nbeats), .n_done(m_ndone), .outstanding(m_outst), .max_outst(m_maxo),
        .n_bad(m_nbad), .bad_kind(m_badkind), .bad_addr(m_badaddr), .cycle(m_cycle));

    // ------------------------------------------------------------------ vector memories (one suite at a time)
    reg [127:0] jobs_mem [0:JOBS_MAX-1];
    reg [159:0] meta_mem [0:JOBS_MAX-1];
    reg [31:0]  ent_mem  [0:ENT_MAX-1];
    reg [39:0]  req_mem  [0:REQ_MAX-1];
    reg [31:0]  cfg_mem_w [0:5];
    integer     suite_njobs, suite_nent, suite_nreq, suite_maxw;

    // ------------------------------------------------------------------ plusargs
    reg [8*256-1:0] vecdir_s;
    reg [8*64-1:0]  phase_s;
    integer pa_stride, pa_off, pa_maxsel, pa_lat, pa_jit, pa_rqs, pa_gap, pa_cap, pa_seed, pa_comp, pa_ddly, pa_pipe;
    integer pa_chk, pa_t5, pa_v, pa_garb, pa_igap, pa_stop, pa_nreset;

    // ------------------------------------------------------------------ result counters
    integer checks, errors, phases_run;
    integer cyc;
    initial begin checks = 0; errors = 0; phases_run = 0; cyc = 0; end

    task err(input [8*84-1:0] msg);
        begin
            errors = errors + 1;
            if (errors <= MAXPRINT) $display("TB: ERROR cyc=%0d: %0s", cyc, msg);
            if (pa_stop != 0) begin
                $display("TB_P10_SOURCE_LOADER: FAIL checks=%0d errors=%0d (+STOPFAIL)", checks, errors);
                $fatal(1, "TB_P10_SOURCE_LOADER: verdict FAIL");
            end
        end
    endtask
    task errn(input [8*84-1:0] msg, input integer a, input integer b, input integer c);
        begin
            errors = errors + 1;
            if (errors <= MAXPRINT) $display("TB: ERROR cyc=%0d: %0s [%0d %0d %0d]", cyc, msg, a, b, c);
            if (pa_stop != 0) begin
                $display("TB_P10_SOURCE_LOADER: FAIL checks=%0d errors=%0d (+STOPFAIL)", checks, errors);
                $fatal(1, "TB_P10_SOURCE_LOADER: verdict FAIL");
            end
        end
    endtask

    function [31:0] xs32(input [31:0] s);
        reg [31:0] x;
        begin x = s; x = x ^ (x << 13); x = x ^ (x >> 17); x = x ^ (x << 5); xs32 = x; end
    endfunction
    reg [31:0] rnd_s;
    function [31:0] rnd32(input dummy);
        begin rnd_s = xs32(rnd_s); rnd32 = rnd_s; end
    endfunction

    // ------------------------------------------------------------------ bookkeeping of accepted jobs
    integer    a_jid   [0:ASZ-1];
    reg [63:0] a_gen   [0:ASZ-1];
    reg        a_pool  [0:ASZ-1];
    integer    a_tacc  [0:ASZ-1];
    integer    a_tact  [0:ASZ-1];
    integer    a_treq  [0:ASZ-1];
    integer    a_tcom  [0:ASZ-1];
    reg        a_actd  [0:ASZ-1];
    reg        a_comd  [0:ASZ-1];
    integer    a_seen  [0:ASZ-1];
    integer    a_nreq  [0:ASZ-1];
    integer    a_tag   [0:ASZ-1];
    reg        a_noimg [0:ASZ-1];     // the contract defines no image for this job (safe-fail class): protocol checks only
    integer    acc_cnt, com_cnt, done_cnt, req_ser, req_pos, tag_ctr;
    integer    pq [0:2*ASZ-1];
    integer    pq_h [0:1];
    integer    pq_t [0:1];
    // expectation tables of the image check (index = (32*pool+unit)*1024 + row)
    reg [15:0] e_data [0:65535];
    integer    e_tag  [0:65535];
    integer    s_tag  [0:65535];
    integer    last_row [0:63];
    integer    chk_maxrow [0:1];
    reg        sw_seen [0:65535];

    localparam integer PS_SWEEP = 0, PS_IDLE = 1, PS_LOAD = 2, PS_LOADED = 3;
    integer    ps [0:1];
    integer    cur_ser [0:1];
    reg        free_seen [0:1];
    integer    t_pulse [0:1];
    reg [63:0] last_gen [0:1];
    reg        p_fault, p_done_valid, p_done_ready, p_init_done;
    reg [7:0]  p_fcode;
    integer    sw_cnt, rel_cyc;
    reg        mon_fault, mon_expect_fault, rel_pending;
    integer    fault_cyc, err_beat_cyc, last_rd_cyc, hole_cyc;
    reg [7:0]  fault_code_seen;
    integer    n_rd_beats, n_ld_beats, n_rq_hs, n_job_beats;
    integer    last_acc_cyc, last_pop_cyc, idle_run, mbad_prev, cur_jid, cur_wait;
    reg [2:0]  evw_h;
    reg [3:0]  prog_h, need_h;
    // statistics
    integer    cls_max [0:7];
    integer    cls_min [0:7];
    integer    cls_sum [0:7];
    integer    cls_n   [0:7];
    integer    act_lat_max, act_lat_min, act_lat_n, ready_wait_max, last_com_cyc;
    integer    ivl_max [0:7];
    integer    ivl_n [0:7];
    // BSRAM content check (hierarchical read of the vendor model; results collected one sample later)
    event      chk_ev;
    reg        chk_zero, chk_posted;
    integer    chk_pool, chk_tag, chk_bad, chk_n, chk_exp_n, chk_first_bad_unit, chk_first_bad_row;
    reg [15:0] chk_first_got;

    // ------------------------------------------------------------------ driver state
    reg        drv_run, auto_free, auto_done, pool_chk_en;
    integer    drv_n, drv_i, drv_maxfl, inflight, gap_cnt, comp_dly, gen_mode;
    integer    sel_idx [0:JOBS_MAX-1];
    integer    pool_busy [0:1];
    integer    ftimer [0:1];

    function [16383:0] fill(input [31:0] seed);
        integer i; reg [31:0] s;
        begin
            s = seed | 32'h1;
            for (i = 0; i < 512; i = i + 1) begin
                s = s ^ (s << 13); s = s ^ (s >> 17); s = s ^ (s << 5);
                fill[i*32 +: 32] = s;
            end
        end
    endfunction

    // ------------------------------------------------------------------ BSRAM peekers (one checker block per hub unit)
    generate if (HUBREAL != 0) begin : g_peek
        genvar gpi, gui;
        for (gpi = 0; gpi < 2; gpi = gpi + 1) begin : g_ck
            for (gui = 0; gui < 32; gui = gui + 1) begin : g_cu
                integer r;
                integer idx;
                reg [15:0] got;
                always @(chk_ev) begin
                    if (chk_zero || chk_pool == gpi) begin
                        if (chk_zero) begin
                            for (r = 0; r < 1024; r = r + 1) begin
                                got = g_hub.u_hub.u_guarded.u_source_pool.g_pool[gpi].g_unit[gui].u_source_dpb.ram_MEM[r*16 +: 16];
                                chk_n = chk_n + 1;
                                if (got !== 16'h0000) begin
                                    chk_bad = chk_bad + 1;
                                    if (chk_bad == 1) begin chk_first_bad_unit = gpi * 32 + gui; chk_first_bad_row = r; chk_first_got = got; end
                                end
                            end
                        end else begin
                            for (r = 0; r <= chk_maxrow[gpi]; r = r + 1) begin
                                idx = (gpi * 32 + gui) * 1024 + r;
                                if (e_tag[idx] == chk_tag) begin
                                    got = g_hub.u_hub.u_guarded.u_source_pool.g_pool[gpi].g_unit[gui].u_source_dpb.ram_MEM[r*16 +: 16];
                                    chk_n = chk_n + 1;
                                    if (got !== e_data[idx]) begin
                                        chk_bad = chk_bad + 1;
                                        if (chk_bad == 1) begin chk_first_bad_unit = gpi * 32 + gui; chk_first_bad_row = r; chk_first_got = got; end
                                    end
                                end
                            end
                        end
                    end
                end
                // garbage preload (+GARBAGE=0 disables): a missing sweep or a missing word shows up as stale data
                initial begin
                    #1;
                    if (pa_garb != 0) g_hub.u_hub.u_guarded.u_source_pool.g_pool[gpi].g_unit[gui].u_source_dpb.ram_MEM =
                        fill(32'h9E3779B9 ^ ((gpi * 64 + gui) * 32'h01000193));
                end
            end
        end
    end endgenerate

    // the checker blocks run in the same time step after the monitor yields (the BSRAM content they read is the
    // pre-edge content of the sample that posted the request); the monitor evaluates the result at the next sample
    task pool_content_post(input integer p, input integer tag, input zero_mode, input integer nexp);
        begin
            if (HUBREAL != 0) begin
                chk_pool = p; chk_tag = tag; chk_zero = zero_mode;
                if (!chk_posted) begin chk_bad = 0; chk_n = 0; chk_exp_n = 0; end
                chk_posted = 1'b1; chk_exp_n = chk_exp_n + nexp;
                -> chk_ev;
            end
        end
    endtask
    task pool_content_collect;
        begin
            if (chk_posted) begin
                `CHKN(chk_bad == 0, "BSRAM content of the real hub != expected image (unit,row,got)", chk_first_bad_unit, chk_first_bad_row, chk_first_got)
                `CHKN(chk_n == chk_exp_n, "BSRAM check visited a different number of words than expected", chk_n, chk_exp_n, 0)
                chk_posted = 1'b0;
            end
        end
    endtask

    // ------------------------------------------------------------------ job activation / commit bookkeeping
    task on_activation(input integer p);
        integer s, jn, k, e_off, e_n, idx, mr, u, row, lat;
        reg [31:0] ev;
        reg [159:0] mv;
        begin
            if (pq_h[p] == pq_t[p]) begin
                errn("pool activation without an accepted job for that pool", p, 0, 0);
                cur_ser[p] = -1;
            end else begin
                s = pq[p*ASZ + (pq_h[p] % ASZ)];
                pq_h[p] = pq_h[p] + 1;
                cur_ser[p] = s;
                tag_ctr = tag_ctr + 1; a_tag[s] = tag_ctr;
                a_actd[s] = 1'b1; a_tact[s] = cyc; a_seen[s] = 0;
                jn = a_jid[s];
                mv = meta_mem[jn];
                a_noimg[s] = !mv[137];
                `CHKN(pool_loaded[p] == 1'b0, "activation: pool_loaded must be 0", p, s, 0)
                `CHKN(pool_generation[p*64 +: 64] == a_gen[s], "activation: generation != sl_gen of the job", p, s, 0)
                `CHKN(free_seen[p], "activation of a job on a pool that was not freed (no sl_pool_free_pulse)", p, s, 0)
                if (free_seen[p] && t_pulse[p] >= 0 && a_tacc[s] <= t_pulse[p]) begin
                    lat = cyc - t_pulse[p];
                    if (lat > act_lat_max) act_lat_max = lat;
                    if (lat < act_lat_min) act_lat_min = lat;
                    act_lat_n = act_lat_n + 1;
                end
                free_seen[p] = 1'b0;
                if (mv[135:128] != 8'h00 && !mv[136]) errn("a job that must fault was activated", p, s, 0);
                e_off = mv[31:0]; e_n = mv[63:32]; mr = 0;
                for (k = 0; k < e_n; k = k + 1) begin
                    ev = ent_mem[e_off + k];
                    row = ev[25:16];
                    idx = (p * 32 + ev[30:26]) * 1024 + row;
                    e_tag[idx] = a_tag[s];
                    e_data[idx] = ev[15:0];
                    if (row > mr) mr = row;
                end
                chk_maxrow[p] = mr;
                for (u = 0; u < 32; u = u + 1) last_row[p*32 + u] = -1;
                if (pa_v != 0) $display("TB: cyc=%0d activate ser=%0d pool=%0d job=%0d ents=%0d", cyc, s, p, jn, e_n);
            end
            ps[p] = PS_LOAD;
        end
    endtask

    task on_commit(input integer p);
        integer s, jn, cls, T, e_n, n_req;
        reg [159:0] mv;
        reg ivl_ok;
        begin
            s = cur_ser[p];
            if (s >= 0) begin
                jn = a_jid[s];
                mv = meta_mem[jn];
                e_n = mv[63:32]; n_req = mv[127:96]; cls = mv[143:140];
                `CHKN(s == com_cnt, "commit out of order (job k+1 committed before job k)", s, com_cnt, 0)
                if (!a_noimg[s]) `CHKN(a_seen[s] == e_n, "commit: number of distinct words written != image size", a_seen[s], e_n, s)
                if (mv[137]) `CHKN(a_nreq[s] == n_req, "commit: number of DDR requests != expected", a_nreq[s], n_req, s)
                `CHKN(a_gen[s] == pool_generation[p*64 +: 64], "commit: generation changed", p, s, 0)
                if (pool_chk_en && mv[137] && !mon_fault) pool_content_post(p, a_tag[s], 1'b0, e_n);
                a_comd[s] = 1'b1; a_tcom[s] = cyc;
                com_cnt = com_cnt + 1;
                if (a_treq[s] >= 0 && cls < 8) begin
                    T = cyc - a_treq[s];
                    cls_sum[cls] = cls_sum[cls] + T; cls_n[cls] = cls_n[cls] + 1;
                    if (T > cls_max[cls]) cls_max[cls] = T;
                    if (T < cls_min[cls]) cls_min[cls] = T;
                    // bound check: serial mode (one job at a time, T = first request -> commit) applies the slot-model
                    // bound to T; pipelined mode (two jobs in flight) applies it to the commit-to-commit interval
                    // (the loader must sustain one load per bound cycles; T of a job overlaps its predecessor's tail)
                    // (consecutive jobs on the SAME pool cannot overlap: the second one needs the free pulse of the first one)
                    ivl_ok = (drv_maxfl > 1 && last_com_cyc >= 0 && s > 0 && a_pool[s] != a_pool[s-1]);
                    if (ivl_ok) begin
                        T = cyc - last_com_cyc;
                        if (T > ivl_max[cls]) ivl_max[cls] = T;
                        ivl_n[cls] = ivl_n[cls] + 1;
                    end
                    if (pa_t5 != 0 && (drv_maxfl == 1 || ivl_ok)) begin
                        case (cls)
                            0: `CHKN(T <= 1430 * 105 / 100, "T_load DENSE_S8 above bound+5%", T, jn, 0)
                            1: `CHKN(T <= 545 * 105 / 100,  "T_load DENSE_S1 above bound+5%", T, jn, 0)
                            2: `CHKN(T <= 265 * 105 / 100,  "T_load DW s1 above bound+5%", T, jn, 0)
                            3: `CHKN(T <= 440 * 105 / 100,  "T_load DW s2 above bound+5%", T, jn, 0)
                            4: `CHKN(T <= 312,              "T_load STEM_RGB above the hard bound 312", T, jn, 0)
                            5: `CHKN(T <= 305 * 105 / 100,  "T_load STEM_GRAY above bound+5%", T, jn, 0)
                            6: `CHKN(T <= 250 * 105 / 100,  "T_load OCR16 above bound+5%", T, jn, 0)
                            7: `CHKN(T <= 180 * 105 / 100,  "T_load OCR8 above bound+5%", T, jn, 0)
                            default: ;
                        endcase
                    end
                end
                last_com_cyc = cyc;
                if (pa_v != 0) $display("TB: cyc=%0d commit ser=%0d pool=%0d T=%0d", cyc, s, p, cyc - a_treq[s]);
                last_gen[p] = a_gen[s];
            end
            ps[p] = PS_LOADED;
        end
    endtask

    task mon_clear;
        integer p, k;
        begin
            acc_cnt = 0; com_cnt = 0; done_cnt = 0; req_ser = 0; req_pos = 0; inflight = 0; last_com_cyc = -1;
            for (p = 0; p < 2; p = p + 1) begin
                pq_h[p] = 0; pq_t[p] = 0; ps[p] = PS_SWEEP; cur_ser[p] = -1; free_seen[p] = 1'b0; pool_busy[p] = 0;
                last_gen[p] = 64'h1; t_pulse[p] = -1; ftimer[p] = -1;
            end
            sw_cnt = 0;
            for (k = 0; k < 65536; k = k + 1) sw_seen[k] = 1'b0;
            mon_fault = 1'b0; fault_cyc = -1; fault_code_seen = 8'h00; err_beat_cyc = -1; last_rd_cyc = -1; hole_cyc = -1;
            p_fault = 1'b0; p_fcode = 8'h00; p_done_valid = 1'b0; p_done_ready = 1'b0; p_init_done = 1'b0;
            prog_h = 4'd0; need_h = 4'd0; evw_h = 3'd0;
            last_acc_cyc = -100; last_pop_cyc = -100; idle_run = 0;
            n_rd_beats = 0; n_ld_beats = 0; n_rq_hs = 0; n_job_beats = 0;
            mut_cnt_beat = 0; mut_cnt_rq = 0; mut_cnt_rd = 0;
            chk_posted = 1'b0;
        end
    endtask

    // ------------------------------------------------------------------ the monitor + driver block
    initial begin cur_jid = 0; cur_wait = 0; mbad_prev = 0; rel_pending = 1'b1; chk_posted = 1'b0; chk_exp_n = 0; tag_ctr = 0; evw_h = 3'b0; end
    always @(posedge clk) begin : tb_main
        integer p, u, pb, s, k, idx, row, ee, nu;
        reg [159:0] mv;
        reg [63:0]  gp;
        reg         acc_ev, pop_ev, ev_work, ev_need, rq_hs, rd_hs;
        reg [39:0]  rqx;
        reg [31:0]  cep;
        reg [15:0]  wd;
        reg [1:0]   be2;
        cyc = cyc + 1;
        if (!rst_n) begin
            mon_clear;
            rel_pending = 1'b1;
        end else begin
            if (rel_pending) begin rel_cyc = cyc; rel_pending = 1'b0; end
            pool_content_collect;
            ev_work = 1'b0; ev_need = 1'b0;
            rq_hs = rq_valid && rq_ready;
            rd_hs = rd_valid && rd_ready_dut;
            acc_ev = sl_req_valid && sl_req_ready;
            pop_ev = sl_done_valid && sl_done_ready;
            // ---- X on control outputs
            if ((^{sl_req_ready, sl_done_valid, sl_init_done, sl_busy, fault, progress, pool_mode_known, pool_mode_load,
                   pool_lease_active, pool_loaded, load_valid, d_rq_valid, rd_ready_dut}) === 1'bx)
                err("X/Z on a control output of the DUT");
            // ---- fault monitor (sticky, first cause wins)
            if (p_fault && !fault) err("fault dropped without reset (must be sticky)");
            if (fault === 1'b1 && !p_fault) begin
                fault_cyc = cyc; fault_code_seen = fault_code; mon_fault = 1'b1;
                if (!mon_expect_fault) errn("unexpected fault", fault_code, 0, 0);
            end
            if (fault === 1'b1 && p_fault && fault_code !== p_fcode) errn("fault_code changed after the first cause", fault_code, p_fcode, 0);
            // ---- flag protocol per pool
            checks = checks + 1;
            for (p = 0; p < 2; p = p + 1) begin
                gp = pool_generation[p*64 +: 64];
                if (!(pool_mode_known[p] === 1'b1 && pool_lease_active[p] === 1'b1)) errn("known / lease_active must stay 1", p, 0, 0);
                if (gp == 64'd0) errn("pool_generation must never be 0", p, 0, 0);
                case (ps[p])
                    PS_SWEEP: begin
                        if (sl_init_done) begin
                            `CHKN(pool_mode_load[p] === 1'b0 && pool_loaded[p] === 1'b0, "after the sweep: mode_load 0 and loaded 0", p, 0, 0)
                            `CHKN(gp == 64'h1, "after the sweep: generation stays INIT_GEN 1", p, 0, 0)
                            ps[p] = PS_IDLE;
                        end else if (INIT_SWEEP != 0) begin
                            `CHKN(pool_mode_load[p] === 1'b1 && pool_loaded[p] === 1'b0, "during the sweep: mode_load 1 and loaded 0", p, 0, 0)
                            `CHKN(gp == 64'h1, "during the sweep: generation = INIT_GEN 1", p, 0, 0)
                        end
                    end
                    PS_IDLE, PS_LOADED: begin
                        if (pool_mode_load[p] === 1'b1) begin
                            on_activation(p);
                            ev_work = 1'b1;
                        end else begin
                            if (pool_loaded[p] !== (ps[p] == PS_LOADED)) errn("flags of an idle pool changed (loaded)", p, 0, 0);
                            if (gp != ((ps[p] == PS_LOADED) ? last_gen[p] : 64'h1)) errn("generation of an idle pool changed", p, 0, 0);
                        end
                    end
                    PS_LOAD: begin
                        if (pool_mode_load[p] === 1'b0) begin
                            `CHKN(pool_loaded[p] === 1'b1, "commit: loaded must rise together with the fall of mode_load", p, 0, 0)
                            `CHKN(!(load_valid === 1'b1 && load_pool == p), "commit visible while a beat of the pool is valid", p, 0, 0)
                            on_commit(p);
                            ev_work = 1'b1;
                        end else begin
                            if (pool_loaded[p] !== 1'b0) errn("loaded must stay 0 while mode_load is 1", p, 0, 0);
                            if (cur_ser[p] >= 0 && gp != a_gen[cur_ser[p]]) errn("generation changed during a load", p, 0, 0);
                        end
                    end
                endcase
            end
            // ---- the hub load port
            if (load_valid === 1'b1) begin
                pb = load_pool;
                ev_work = 1'b1; ev_need = 1'b1;
                n_ld_beats = n_ld_beats + 1;
                if (ps[pb] == PS_LOAD) n_job_beats = n_job_beats + 1;
                cep = pb ? load_a_ce[63:32] : load_a_ce[31:0];
                if (load_a_ce == 64'd0) err("load_valid with load_a_ce == 0 (empty beat)");
                if ((load_a_ce & (pb ? 64'h00000000FFFFFFFF : 64'hFFFFFFFF00000000)) != 64'd0) err("load_a_ce outside the pool of load_pool");
                if (load_lease !== pool_generation[pb*64 +: 64]) err("load_lease != pool_generation[load_pool]");
                if (hub_load_ready !== 1'b1) err("hub load_ready low during a beat (protocol violation seen by the hub)");
                if (model_ready !== 1'b1) err("hub acceptance rule (flags, generation, CE, byte enable) not met by a beat");
                if (hub_load_ready !== model_ready) err("real hub load_ready differs from the acceptance rule of the TB model");
                if (!(pool_mode_load[pb] === 1'b1 && pool_loaded[pb] === 1'b0)) err("beat while mode_load[pool] != 1 or loaded[pool] != 0");
                checks = checks + 6;
                if (ps[pb] == PS_SWEEP && cep != 32'hFFFFFFFF) err("sweep beat must write all 32 units of the pool (contract S1.3)");
                nu = 0;
                for (u = 0; u < 32; u = u + 1) begin
                    if (cep[u]) begin
                        nu = nu + 1;
                        row = load_a_row[(pb*32 + u)*10 +: 10];
                        wd  = load_a_write_data[(pb*32 + u)*16 +: 16];
                        be2 = load_a_byte_enable[(pb*32 + u)*2 +: 2];
                        if (be2 !== 2'b11) errn("byte enable of a CE'd unit != 2'b11", pb*32 + u, be2, 0);
                        if ((^{row, wd}) === 1'bx) errn("X in row/data of a CE'd unit", pb*32 + u, 0, 0);
                        else begin
                            idx = (pb*32 + u) * 1024 + row;
                            if (ps[pb] == PS_SWEEP) begin
                                sw_cnt = sw_cnt + 1;
                                if (sw_seen[idx]) errn("sweep: (unit,row) written twice", pb*32 + u, row, 0);
                                sw_seen[idx] = 1'b1;
                                if (wd !== 16'h0000) errn("sweep: data word != 0", pb*32 + u, row, wd);
                                if (load_lease !== 64'h1) err("sweep: load_lease != INIT_GEN 1");
                            end else if (ps[pb] == PS_LOAD && cur_ser[pb] >= 0) begin
                                s = cur_ser[pb];
                                if (s != com_cnt) errn("first word of job k+1 written before the commit of job k", s, com_cnt, 0);
                                if (load_lease !== a_gen[s]) errn("load_lease != sl_gen of the job", s, 0, 0);
                                if (a_noimg[s]) begin
                                    last_row[pb*32 + u] = row;           // no expected image: protocol checks only
                                end else begin
                                    if (row <= last_row[pb*32 + u]) errn("rows of one hub unit not strictly ascending (per-lane in-order words)", pb*32 + u, row, last_row[pb*32 + u]);
                                    last_row[pb*32 + u] = row;
                                    if (e_tag[idx] != a_tag[s]) begin
                                        errn("beat writes a (unit,row) that is not part of the expected image", pb*32 + u, row, wd);
                                    end else begin
                                        if (e_data[idx] !== wd) errn("beat data != expected word (unit,row,{exp,got})", pb*32 + u, row, (e_data[idx] << 16) | wd);
                                        if (s_tag[idx] == a_tag[s]) errn("(unit,row) written twice in one job", pb*32 + u, row, s);
                                        else begin s_tag[idx] = a_tag[s]; a_seen[s] = a_seen[s] + 1; end
                                    end
                                end
                            end else begin
                                errn("load beat outside an active load of the pool", pb, ps[pb], 0);
                            end
                        end
                    end
                end
                checks = checks + 6 * nu;
                if (nu == 0) err("load_valid but no CE bit inside the pool");
                if (d_load_valid === 1'b1) mut_cnt_beat = mut_cnt_beat + 1;
            end else begin
                if (load_a_ce != 64'd0) err("load_a_ce != 0 while load_valid == 0 (hub fault)");
                if (d_load_valid === 1'b1) mut_cnt_beat = mut_cnt_beat + 1;
            end
            if (hub_fault === 1'b1) err("the real source hub raised a fault");
            if (p_init_done && sl_init_done !== 1'b1) err("sl_init_done dropped without a reset");
            // ---- sweep completion
            if (!p_init_done && sl_init_done) begin
                if (INIT_SWEEP != 0) begin
                    `CHKN(sw_cnt == 2048 * 32, "sweep: total (unit,row) words != 2 pools x 1024 rows x 32 units", sw_cnt, 0, 0)
                    ee = 0;
                    for (k = 0; k < 65536; k = k + 1) if (!sw_seen[k]) ee = ee + 1;
                    `CHKN(ee == 0, "sweep: (unit,row) pairs never written", ee, 0, 0)
                    `CHKN(cyc - rel_cyc <= 2048 + 64, "sweep took more than 2048 + 64 cycles", cyc - rel_cyc, 0, 0)
                    `CHKN(cyc - rel_cyc >= 2048, "sweep finished in less than 2048 cycles", cyc - rel_cyc, 0, 0)
                    if (pool_chk_en) pool_content_post(0, 0, 1'b1, 65536);
                end else begin
                    `CHKN(sw_cnt == 0, "INIT_SWEEP=0: no sweep beat expected", sw_cnt, 0, 0)
                end
            end
            // ---- DDR requests (S3.2.1 order, one per segment with data)
            if (rq_hs) begin
                ev_work = 1'b1; ev_need = 1'b1;
                if (n_rq_hs == c_hole) hole_cyc = cyc;
                n_rq_hs = n_rq_hs + 1;
                if (!mon_fault) begin
                    k = 0;
                    while (req_ser < acc_cnt && k == 0) begin       // skip jobs without an expected request list
                        mv = meta_mem[a_jid[req_ser]];
                        if (!mv[137] || req_pos >= mv[127:96]) begin req_ser = req_ser + 1; req_pos = 0; end
                        else k = 1;
                    end
                    if (req_ser >= acc_cnt) begin
                        errn("DDR request without an accepted job that needs one", rq_addr, rq_beats, 0);
                    end else begin
                        mv = meta_mem[a_jid[req_ser]];
                        rqx = req_mem[mv[95:64] + req_pos];
                        checks = checks + 1;
                        if (rq_addr !== rqx[31:0] || rq_beats !== rqx[39:32])
                            errn("DDR request != expected (addr, beats) of S3.2.1", rq_addr, rq_beats, (rqx[31:0] == rq_addr) ? 1 : 0);
                        if (req_pos == 0) a_treq[req_ser] = cyc;
                        a_nreq[req_ser] = a_nreq[req_ser] + 1;
                        req_pos = req_pos + 1;
                    end
                end
                mut_cnt_rq = mut_cnt_rq + 1;
            end
            if (rd_hs) begin
                ev_work = 1'b1; ev_need = 1'b1; n_rd_beats = n_rd_beats + 1; mut_cnt_rd = mut_cnt_rd + 1;
                last_rd_cyc = cyc;
                if (rd_error === 1'b1 && err_beat_cyc < 0) err_beat_cyc = cyc;
            end
            // ---- job acceptance
            if (acc_ev) begin
                ev_work = 1'b1;
                if (acc_cnt >= ASZ) err("TB bookkeeping overflow");
                else begin
                    a_jid[acc_cnt] = cur_jid;
                    a_gen[acc_cnt] = sl_gen; a_pool[acc_cnt] = sl_pool; a_tacc[acc_cnt] = cyc;
                    a_actd[acc_cnt] = 1'b0; a_comd[acc_cnt] = 1'b0; a_treq[acc_cnt] = -1; a_nreq[acc_cnt] = 0; a_seen[acc_cnt] = 0;
                    pq[sl_pool*ASZ + (pq_t[sl_pool] % ASZ)] = acc_cnt;
                    pq_t[sl_pool] = pq_t[sl_pool] + 1;
                    pool_busy[sl_pool] = pool_busy[sl_pool] + 1;
                    inflight = inflight + 1;
                    acc_cnt = acc_cnt + 1;
                    last_acc_cyc = cyc;
                    if (cur_wait > ready_wait_max) ready_wait_max = cur_wait;
                end
                cur_wait = 0;
            end else if (sl_req_valid) cur_wait = cur_wait + 1;
            // ---- done channel
            if (p_done_valid && !p_done_ready && sl_done_valid !== 1'b1) err("sl_done_valid dropped before it was popped");
            if (sl_done_valid === 1'b1 && !mon_fault) begin
                if (!(done_cnt < acc_cnt && a_comd[done_cnt])) errn("sl_done_valid raised before the commit of its job", done_cnt, acc_cnt, 0);
            end
            if (pop_ev) begin
                ev_work = 1'b1;
                if (done_cnt >= acc_cnt) err("sl_done without an outstanding job");
                else begin
                    s = done_cnt;
                    if (!mon_fault) `CHKN(a_comd[s], "sl_done before the pool was committed (loaded=1)", s, 0, 0)
                    pool_busy[a_pool[s]] = pool_busy[a_pool[s]] - 1;
                    inflight = inflight - 1;
                    done_cnt = done_cnt + 1;
                    last_pop_cyc = cyc;
                    if (auto_free) ftimer[a_pool[s]] = (comp_dly == 0) ? 0 : (rnd32(0) % (comp_dly + 1));
                end
            end
            // ---- sl_busy
            if (acc_cnt > done_cnt && cyc >= last_acc_cyc + 3 && !mon_fault) `CHK(sl_busy === 1'b1, "sl_busy low while a job is in flight (or a done is pending)")
            if (acc_cnt == done_cnt && cyc >= last_pop_cyc + 4 && cyc >= last_acc_cyc + 4 && sl_init_done && !mon_fault)
                `CHK(sl_busy === 1'b0, "sl_busy high with no job in flight")
            // ---- free pulses seen by the DUT (after the flag checks: an activation needs an EARLIER pulse)
            for (p = 0; p < 2; p = p + 1) if (sl_pool_free_pulse[p]) begin free_seen[p] = 1'b1; t_pulse[p] = cyc; end
            // ---- progress: one pulse per unit of real work, no synthetic pulses
            prog_h = {prog_h[2:0], progress};
            need_h = {need_h[2:0], ev_need};
            if (need_h[2] && !(prog_h[0] || prog_h[1] || prog_h[2]) && !mon_fault) err("no progress pulse within 2 cycles of a DDR request / DDR beat / load beat");
            if (prog_h[0] && !(ev_work || evw_h[0] || evw_h[1] || evw_h[2] || !sl_init_done) && !mon_fault)
                err("progress pulse without any real work in the last 3 cycles (synthetic pulse)");
            evw_h = {evw_h[1:0], ev_work};
            // ---- DDR model sniffer
            if (m_nbad != mbad_prev && !(mon_fault && (m_badkind == 8'd4 || m_badkind == 8'd5)))
                errn("DDR model sniffer: request protocol/alignment/window violation (kind, addr)", m_badkind, m_badaddr, 0);
            mbad_prev = m_nbad;
            if (ev_work) idle_run = 0; else idle_run = idle_run + 1;
            // ---- driver
            if (drv_run) drive_step(acc_ev);
            p_fault = fault; p_fcode = fault_code; p_done_valid = sl_done_valid; p_done_ready = sl_done_ready;
            p_init_done = sl_init_done;
        end
    end

    // ------------------------------------------------------------------ automatic job driver (node_exec-like)
    function [63:0] mk_gen(input integer serial);
        reg [63:0] g;
        begin
            if (gen_mode == 0) g = {31'd0, serial[31:0], 1'b1};
            else begin
                g = {rnd32(0), rnd32(0)};
                if (g == 64'd0) g = 64'h5;
            end
            mk_gen = g;
        end
    endfunction

    task present_job(input integer si);
        integer jn;
        reg [127:0] jv;
        begin
            jn = sel_idx[si];
            jv = jobs_mem[jn];
            cur_jid <= jn;
            sl_layout <= jv[2:0]; sl_pool <= jv[3]; sl_src_base <= jv[35:4]; sl_in_h <= jv[45:36]; sl_in_w <= jv[55:46];
            sl_cbase <= jv[63:56]; sl_nchan <= jv[71:64]; sl_hp <= jv[77:72]; sl_wp <= jv[83:78];
            sl_oy <= jv[99:84]; sl_ox <= jv[115:100];
            sl_gen <= mk_gen(acc_cnt);
            sl_req_valid <= 1'b1;
        end
    endtask

    task drive_step(input acc_now);
        integer pj, jn, p;
        reg [1:0] pulse;
        begin
            if (acc_now) sl_req_valid <= 1'b0;
            if (gap_cnt > 0) gap_cnt = gap_cnt - 1;
            if (drv_i < drv_n && (!sl_req_valid || acc_now)) begin
                jn = sel_idx[drv_i];
                pj = jobs_mem[jn][3];
                if (inflight < drv_maxfl && pool_busy[pj] == 0 && gap_cnt == 0) begin
                    present_job(drv_i);
                    drv_i = drv_i + 1;
                    gap_cnt = (pa_igap == 0) ? 0 : (rnd32(0) % (pa_igap + 1));
                end
            end
            pulse = 2'b00;
            for (p = 0; p < 2; p = p + 1) begin
                if (ftimer[p] > 0) ftimer[p] = ftimer[p] - 1;
                else if (ftimer[p] == 0) begin pulse[p] = 1'b1; ftimer[p] = -1; end
            end
            if (auto_free) sl_pool_free_pulse <= pulse;
            if (auto_done) sl_done_ready <= (pa_ddly == 0) ? 1'b1 : ((rnd32(0) % 100) >= pa_ddly);
        end
    endtask

    // ------------------------------------------------------------------ sequencing helpers
    task get_plusargs;
        begin
            if (!$value$plusargs("VECDIR=%s", vecdir_s)) vecdir_s = "";
            if (!$value$plusargs("PHASE=%s", phase_s)) phase_s = "";
            if (!$value$plusargs("STRIDE=%d", pa_stride)) pa_stride = 1;
            if (!$value$plusargs("OFFSET=%d", pa_off)) pa_off = 0;
            if (!$value$plusargs("MAXSEL=%d", pa_maxsel)) pa_maxsel = 1000000;
            if (!$value$plusargs("LAT=%d", pa_lat)) pa_lat = 12;
            if (!$value$plusargs("JIT=%d", pa_jit)) pa_jit = 0;
            if (!$value$plusargs("RQSTALL=%d", pa_rqs)) pa_rqs = 0;
            if (!$value$plusargs("GAP=%d", pa_gap)) pa_gap = 0;
            if (!$value$plusargs("CAP=%d", pa_cap)) pa_cap = 24;
            if (!$value$plusargs("SEED=%d", pa_seed)) pa_seed = 1;
            if (!$value$plusargs("COMP=%d", pa_comp)) pa_comp = 0;
            if (!$value$plusargs("DONEDLY=%d", pa_ddly)) pa_ddly = 0;
            if (!$value$plusargs("PIPE=%d", pa_pipe)) pa_pipe = 1;
            if (!$value$plusargs("POOLCHK=%d", pa_chk)) pa_chk = 1;
            if (!$value$plusargs("T5=%d", pa_t5)) pa_t5 = 0;
            if (!$value$plusargs("V=%d", pa_v)) pa_v = 0;
            if (!$value$plusargs("GARBAGE=%d", pa_garb)) pa_garb = 1;
            if (!$value$plusargs("IGAP=%d", pa_igap)) pa_igap = 0;
            if (!$value$plusargs("STOPFAIL=%d", pa_stop)) pa_stop = 0;
            if (!$value$plusargs("MUT=%d", mut_id)) mut_id = 0;
            if (!$value$plusargs("MUTK=%d", mut_k)) mut_k = 100;
            if (!$value$plusargs("NRESET=%d", pa_nreset)) pa_nreset = 24;
        end
    endtask

    task ddr_defaults;
        begin
            c_lat = pa_lat; c_jit = pa_jit; c_cap = pa_cap; c_rqs = pa_rqs; c_gap = pa_gap;
            c_err = 32'hFFFFFFFF; c_hole = 32'hFFFFFFFF; c_rnd = 32'h2545F491 ^ pa_seed;
        end
    endtask

    task do_reset(input integer ncyc);
        integer i;
        begin
            drv_run = 1'b0;
            @(posedge clk);
            sl_req_valid <= 1'b0; sl_done_ready <= 1'b1; sl_pool_free_pulse <= 2'b00; force_lr0 <= 1'b0;
            rst_n <= 1'b0;
            for (i = 0; i < ncyc; i = i + 1) @(posedge clk);
            rst_n <= 1'b1;
            mon_expect_fault = 1'b0;
        end
    endtask

    task wait_init_done(input integer maxc);
        integer i;
        begin
            i = 0;
            @(posedge clk);
            while (!(sl_init_done === 1'b1) && i < maxc) begin @(posedge clk); i = i + 1; end
            `CHKN(sl_init_done === 1'b1, "sl_init_done not raised after reset", i, 0, 0)
            @(posedge clk); @(posedge clk);
        end
    endtask

    task bad_file(input [8*300-1:0] fname);
        begin
            $display("TB: ERROR: vector file missing or unreadable: %0s (+VECDIR=%0s)", fname, vecdir_s);
            errors = errors + 1;
            $display("TB_P10_SOURCE_LOADER: FAIL checks=%0d errors=%0d (missing vector file)", checks, errors);
            $fatal(1, "TB_P10_SOURCE_LOADER: verdict FAIL");
        end
    endtask

    task load_suite(input [8*16-1:0] name);
        reg [8*300-1:0] f;
        integer fd, k;
        begin
            for (k = 0; k < 5; k = k + 1) begin
                case (k)
                    0: $sformat(f, "%0s/%0s_cfg.hex", vecdir_s, name);
                    1: $sformat(f, "%0s/%0s_jobs.hex", vecdir_s, name);
                    2: $sformat(f, "%0s/%0s_meta.hex", vecdir_s, name);
                    3: $sformat(f, "%0s/%0s_ent.hex", vecdir_s, name);
                    default: $sformat(f, "%0s/%0s_req.hex", vecdir_s, name);
                endcase
                fd = $fopen(f, "r");
                if (fd == 0) bad_file(f);
                $fclose(fd);
            end
            $sformat(f, "%0s/%0s_cfg.hex", vecdir_s, name);   $readmemh(f, cfg_mem_w, 0, 5);
            c_seed = cfg_mem_w[0]; c_dmode = cfg_mem_w[1][3:0];
            suite_njobs = cfg_mem_w[2]; suite_nent = cfg_mem_w[3]; suite_nreq = cfg_mem_w[4]; suite_maxw = cfg_mem_w[5];
            `CHKN(suite_njobs > 0 && suite_njobs <= JOBS_MAX, "suite size outside the TB memories", suite_njobs, 0, 0)
            `CHKN(suite_nent <= ENT_MAX && suite_nreq <= REQ_MAX, "suite entries exceed the TB memories", suite_nent, suite_nreq, 0)
            $sformat(f, "%0s/%0s_jobs.hex", vecdir_s, name);  $readmemh(f, jobs_mem, 0, suite_njobs - 1);
            $sformat(f, "%0s/%0s_meta.hex", vecdir_s, name);  $readmemh(f, meta_mem, 0, suite_njobs - 1);
            if (suite_nent > 0) begin $sformat(f, "%0s/%0s_ent.hex", vecdir_s, name);  $readmemh(f, ent_mem, 0, suite_nent - 1); end
            if (suite_nreq > 0) begin $sformat(f, "%0s/%0s_req.hex", vecdir_s, name);  $readmemh(f, req_mem, 0, suite_nreq - 1); end
        end
    endtask

    task stats_clear;
        integer k;
        begin
            for (k = 0; k < 8; k = k + 1) begin cls_max[k] = 0; cls_min[k] = 1000000; cls_sum[k] = 0; cls_n[k] = 0; ivl_max[k] = 0; ivl_n[k] = 0; end
            last_com_cyc = -1;
            act_lat_max = 0; act_lat_min = 1000000; act_lat_n = 0; ready_wait_max = 0;
        end
    endtask

    task print_stats(input [8*16-1:0] tag);
        integer k;
        reg [8*10-1:0] nm;
        begin
            for (k = 0; k < 8; k = k + 1) if (cls_n[k] > 0) begin
                case (k)
                    0: nm = "DENSE_S8"; 1: nm = "DENSE_S1"; 2: nm = "DW_s1"; 3: nm = "DW_s2";
                    4: nm = "STEM_RGB"; 5: nm = "STEM_GRAY"; 6: nm = "OCR16"; default: nm = "OCR8";
                endcase
                $display("SL-T5 [%0s] %0s loads=%0d T_min=%0d T_avg=%0d T_max=%0d commit_interval_max=%0d (n=%0d)", tag, nm, cls_n[k], cls_min[k], cls_sum[k] / cls_n[k], cls_max[k], ivl_max[k], ivl_n[k]);
            end
            if (act_lat_n > 0) $display("SL-INFO [%0s] pulse->activation latency min=%0d max=%0d (n=%0d)", tag, act_lat_min, act_lat_max, act_lat_n);
            $display("SL-INFO [%0s] max wait for sl_req_ready=%0d  DDR max outstanding=%0d requests=%0d beats=%0d cycles=%0d", tag, ready_wait_max, m_maxo, m_nreq, m_nbeats, cyc);
        end
    endtask

    task select_jobs;
        integer j, n;
        begin
            n = 0;
            for (j = pa_off; j < suite_njobs; j = j + pa_stride) if (n < pa_maxsel) begin sel_idx[n] = j; n = n + 1; end
            drv_n = n; drv_i = 0;
        end
    endtask

    task start_auto(input integer pipe, input integer gmode, input integer comp);
        begin
            gen_mode = gmode; comp_dly = comp; drv_maxfl = pipe ? 2 : 1;
            auto_free = 1'b1; auto_done = 1'b1; gap_cnt = 0;
            ftimer[0] = 0; ftimer[1] = 0;
            drv_run = 1'b1;
        end
    endtask

    task run_selected(input integer pipe, input integer gmode, input integer comp, input integer maxwait);
        integer w;
        begin
            start_auto(pipe, gmode, comp);
            w = 0;
            while (done_cnt < drv_n && w < maxwait && !mon_fault) begin @(posedge clk); w = w + 1; end
            if (!mon_fault) `CHKN(done_cnt == drv_n, "suite did not complete (hang)", done_cnt, drv_n, w)
            drv_run = 1'b0;
            repeat (12) @(posedge clk);
            if (!mon_fault) begin
                `CHKN(acc_cnt == drv_n && com_cnt == drv_n && done_cnt == drv_n, "accepted/committed/done counts differ at the end", acc_cnt, com_cnt, done_cnt)
                `CHKN(m_outst == 0, "DDR requests still outstanding at the end of the suite", m_outst, 0, 0)
                `CHK(sl_busy === 1'b0, "sl_busy still high at the end of the suite")
            end
        end
    endtask

    // manual job channel (T6 / fault phases): all outputs through non-blocking assignments after an edge
    task man_present(input integer jn);
        integer w;
        reg acc;
        reg [127:0] jv;
        begin
            jv = jobs_mem[jn];
            @(posedge clk);
            cur_jid <= jn;
            sl_layout <= jv[2:0]; sl_pool <= jv[3]; sl_src_base <= jv[35:4]; sl_in_h <= jv[45:36]; sl_in_w <= jv[55:46];
            sl_cbase <= jv[63:56]; sl_nchan <= jv[71:64]; sl_hp <= jv[77:72]; sl_wp <= jv[83:78];
            sl_oy <= jv[99:84]; sl_ox <= jv[115:100];
            sl_gen <= mk_gen(acc_cnt);
            sl_req_valid <= 1'b1;
            acc = 1'b0; w = 0;
            while (!acc && w < 20000) begin
                @(posedge clk); w = w + 1;
                if (sl_req_valid && sl_req_ready) begin acc = 1'b1; sl_req_valid <= 1'b0; end
            end
            `CHKN(acc, "manual job was never accepted", jn, w, 0)
            if (!acc) sl_req_valid <= 1'b0;
        end
    endtask
    task man_pulse(input [1:0] mask);
        begin
            @(posedge clk); sl_pool_free_pulse <= mask;
            @(posedge clk); sl_pool_free_pulse <= 2'b00;
        end
    endtask
    task wait_done_cnt(input integer n, input integer maxc);
        integer w;
        begin
            w = 0;
            while (done_cnt < n && w < maxc && !mon_fault) begin @(posedge clk); w = w + 1; end
            `CHKN(done_cnt >= n || mon_fault, "manual wait: jobs did not complete", done_cnt, n, w)
        end
    endtask
    task wait_com_cnt(input integer n, input integer maxc);
        integer w;
        begin
            w = 0;
            while (com_cnt < n && w < maxc && !mon_fault) begin @(posedge clk); w = w + 1; end
            `CHKN(com_cnt >= n || mon_fault, "manual wait: jobs were not committed", com_cnt, n, w)
        end
    endtask
    task manual_begin(input [8*16-1:0] name);
        begin
            pool_chk_en = (pa_chk != 0);
            do_reset(5);
            wait_init_done(2048 + 400);
            load_suite(name);
            ddr_defaults;
            stats_clear;
            auto_free = 1'b0; auto_done = 1'b0; drv_run = 1'b0; gen_mode = 1;
            @(posedge clk); sl_done_ready <= 1'b1;
        end
    endtask

    // ------------------------------------------------------------------ phases
    task phase_sweep;
        integer i, pt;
        begin
            $display("SL-PHASE sweep: reset sweep, flags, reset at several points of the sweep, jobs presented during the sweep");
            pool_chk_en = (pa_chk != 0);
            do_reset(5);
            wait_init_done(2048 + 400);
            stats_clear;
            for (i = 0; i < 4; i = i + 1) begin
                do_reset(2);
                pt = 3 + i * 577;
                repeat (pt) @(posedge clk);
                do_reset(1 + (i % 3));
                wait_init_done(2048 + 400);
                `CHK(sl_init_done === 1'b1, "sweep after a reset in the middle of the sweep")
            end
            // a job presented DURING the sweep must neither disturb the sweep nor be lost
            do_reset(3);
            repeat (3) @(posedge clk);
            load_suite("dirA");
            ddr_defaults;
            sel_idx[0] = 4;  sel_idx[1] = 5;
            drv_n = 2; drv_i = 0;
            start_auto(1, 1, 0);
            i = 0;
            while (done_cnt < drv_n && i < 20000 && !mon_fault) begin @(posedge clk); i = i + 1; end
            `CHKN(done_cnt == drv_n, "jobs presented during the sweep did not complete", done_cnt, drv_n, 0)
            drv_run = 1'b0;
            repeat (10) @(posedge clk);
            print_stats("sweep");
            phases_run = phases_run + 1;
        end
    endtask

    task phase_suite(input [8*16-1:0] name, input integer pipe, input integer gmode);
        integer maxw;
        begin
            $display("SL-PHASE %0s: suite run (pipe=%0d genmode=%0d stride=%0d offset=%0d lat=%0d jit=%0d rqstall=%0d gap=%0d comp=%0d donedly=%0d igap=%0d)",
                     name, pipe, gmode, pa_stride, pa_off, pa_lat, pa_jit, pa_rqs, pa_gap, pa_comp, pa_ddly, pa_igap);
            pool_chk_en = (pa_chk != 0);
            do_reset(5);
            wait_init_done(2048 + 400);
            load_suite(name);
            ddr_defaults;
            select_jobs;
            stats_clear;
            maxw = 400000 + drv_n * 30000;
            run_selected(pipe, gmode, pa_comp, maxw);
            print_stats(name);
            phases_run = phases_run + 1;
        end
    endtask

    // single job per reset: kind 0 must fault 0x02, kind 1 exact image or fault 0x02
    task run_single(input integer jn, input integer kind);
        integer w;
        reg [159:0] mv;
        begin
            mv = meta_mem[jn];
            do_reset(3);
            wait_init_done(2048 + 400);
            ddr_defaults;
            mon_expect_fault = 1'b1;
            sel_idx[0] = jn; drv_n = 1; drv_i = 0;
            start_auto(0, 1, 0);
            w = 0;
            while (done_cnt < 1 && !mon_fault && w < 30000) begin @(posedge clk); w = w + 1; end
            repeat (40) @(posedge clk);
            drv_run = 1'b0;
            if (kind == 0) begin
                `CHKN(mon_fault === 1'b1, "must-fault job: no fault raised", jn, w, 0)
                `CHKN(fault_code_seen == 8'h02, "must-fault job: fault_code != 0x02", jn, fault_code_seen, 0)
                `CHKN(done_cnt == 0, "must-fault job reported done", jn, 0, 0)
                if (mon_fault) `CHKN((fault_cyc - a_tacc[0]) <= 400, "geometry fault later than 400 cycles after the accept", fault_cyc - a_tacc[0], jn, 0)
            end else begin
                if (mon_fault) begin
                    `CHKN(fault_code_seen == 8'h02, "safe-fail job: a fault must be 0x02 (geometry)", jn, fault_code_seen, 0)
                    `CHKN(done_cnt == 0, "safe-fail job faulted but also reported done", jn, 0, 0)
                    $display("SL-INFO safe job %0d: fault 0x%02h after %0d cycles", jn, fault_code_seen, fault_cyc - a_tacc[0]);
                end else begin
                    `CHKN(done_cnt == 1 && com_cnt == 1, "safe-fail job neither faulted nor completed", jn, done_cnt, 0)
                    if (mv[137]) $display("SL-INFO safe job %0d: completed with the exact image", jn);
                    else $display("SL-INFO safe job %0d: completed although the contract defines no image for it", jn);
                end
            end
            mon_expect_fault = 1'b0;
        end
    endtask

    task phase_faultsuite(input [8*16-1:0] name, input integer kind);
        integer j;
        begin
            $display("SL-PHASE %0s: one job per reset (%0s)", name, kind == 0 ? "must fault 0x02" : "exact image or fault 0x02");
            pool_chk_en = (pa_chk != 0);
            do_reset(5);
            wait_init_done(2048 + 400);
            load_suite(name);
            stats_clear;
            for (j = 0; j < suite_njobs; j = j + 1) begin
                if (kind == 1 || meta_mem[j][135:128] != 8'h00) run_single(j, kind);
                else run_single(j, 1);          // an 'ok' job inside the must-fault suite is run as a normal job
            end
            phases_run = phases_run + 1;
        end
    endtask

    // T6 and protocol corner cases with manual control of the job channel and the free pulses
    task phase_t6;
        integer i, w, acc0;
        begin
            $display("SL-PHASE t6: busy pool waits for its free pulse, in-order completion, depth 2, same-pool misuse");
            manual_begin("t6");
            man_pulse(2'b11);
            // (A) job 0 on pool 0 completes; job 1 on pool 0 is presented without a free pulse: it must wait
            man_present(0);
            wait_done_cnt(1, 5000);
            man_present(1);
            repeat (400) @(posedge clk);
            `CHKN(acc_cnt == 2 && com_cnt == 1 && done_cnt == 1, "busy pool: job 1 accepted but must not complete without the free pulse", acc_cnt, com_cnt, done_cnt)
            `CHKN(ps[0] == PS_LOADED, "busy pool: flags of pool 0 must stay frozen", ps[0], 0, 0)
            man_pulse(2'b01);
            wait_done_cnt(2, 5000);
            `CHKN(com_cnt == 2, "busy pool: job 1 did not commit after the free pulse", com_cnt, 0, 0)
            `CHKN(act_lat_n >= 1 && act_lat_max <= 2, "activation later than 2 cycles after the free pulse (T6)", act_lat_max, act_lat_n, 0)
            // (B) two jobs in flight (pool 0 big, pool 1 small), dones not popped: in-order completion, held until popped
            @(posedge clk); sl_done_ready <= 1'b0;
            man_pulse(2'b11);
            man_present(3);
            man_present(6);
            wait_com_cnt(4, 20000);
            repeat (60) @(posedge clk);
            `CHKN(sl_done_valid === 1'b1 && sl_busy === 1'b1, "two committed jobs: sl_done_valid and sl_busy must be held until popped", 0, 0, 0)
            @(posedge clk); sl_done_ready <= 1'b1;
            wait_done_cnt(4, 2000);
            repeat (20) @(posedge clk);
            `CHKN(sl_busy === 1'b0, "sl_busy must drop once both dones are popped", 0, 0, 0)
            // (E) head-of-line: a parked job (pool 0 not freed) followed by a job for the free pool 1: in-order commit.
            //     The DUT may refuse the second job until the first one has started (generator busy): both are legal,
            //     what matters is that nothing commits out of order and that both complete after the free pulse.
            man_pulse(2'b10);                              // free pool 1 only (pool 0 holds job 3, never freed)
            sel_idx[0] = 7; sel_idx[1] = 5; drv_n = 2; drv_i = 0;
            gen_mode = 1; drv_maxfl = 2; gap_cnt = 0; auto_free = 1'b0; auto_done = 1'b0;
            drv_run = 1'b1;
            repeat (300) @(posedge clk);
            `CHKN(com_cnt == 4, "HOL: nothing may commit while the parked job waits for its pool", com_cnt, 0, 0)
            man_pulse(2'b01);
            wait_done_cnt(6, 20000);
            `CHKN(com_cnt == 6, "HOL: both jobs must commit after the free pulse", com_cnt, 0, 0)
            drv_run = 1'b0;
            repeat (4) @(posedge clk);
            // (G) two jobs in flight with both dones pending
            man_pulse(2'b11);
            @(posedge clk); sl_done_ready <= 1'b0;
            man_present(2);                                // pool 1
            man_present(1);                                // pool 0
            wait_com_cnt(8, 20000);
            @(posedge clk); sl_done_ready <= 1'b1;
            wait_done_cnt(8, 2000);
            // (C) the SAME pool requested twice while the first job is in flight (long DDR latency keeps it in flight)
            man_pulse(2'b11);
            c_lat = 300;
            acc0 = acc_cnt;
            mon_expect_fault = 1'b1;
            man_present(8);
            man_present(9);                                // pool 0 again, job 8 still waiting for its data
            w = 0;
            while (!mon_fault && done_cnt < 10 && w < 4000) begin @(posedge clk); w = w + 1; end
            if (acc_cnt == acc0 + 2 && com_cnt < acc0 + 1) begin
                `CHKN(mon_fault === 1'b1 && fault_code_seen == 8'h0B, "same pool requested twice while its first job is in flight: fault 0x0B expected", fault_code_seen, 0, 0)
            end else begin
                $display("SL-INFO same-pool test: the second job was not accepted before the first completed (acc=%0d com=%0d)", acc_cnt, com_cnt);
            end
            mon_expect_fault = 1'b0;
            print_stats("t6");
            phases_run = phases_run + 1;
        end
    endtask

    // fault injection: DDR error, DDR no-return (timeout), hub load_ready low, first cause wins, recovery by reset
    task fault_expect(input [8*60-1:0] what, input [7:0] code, input integer ref_cyc, input integer lo, input integer hi);
        begin
            `CHKN(mon_fault === 1'b1, "fault injection: no fault raised", 0, 0, 0)
            if (mon_fault) begin
                `CHKN(fault_code_seen == code, "fault injection: fault_code differs from the expected cause", fault_code_seen, code, 0)
                `CHKN((fault_cyc - ref_cyc) >= lo && (fault_cyc - ref_cyc) <= hi, "fault injection: fault raised outside the expected window (cycles after the reference event)", fault_cyc - ref_cyc, lo, hi)
                $display("SL-INFO fault injection %0s: code 0x%02h, %0d cycles after the reference event", what, fault_code_seen, fault_cyc - ref_cyc);
            end
        end
    endtask

    task fault_job(input integer jn, input integer maxc);
        integer w;
        begin
            mon_expect_fault = 1'b1;
            man_present(jn);
            man_pulse(2'b11);
            w = 0;
            while (!mon_fault && done_cnt < 1 && w < maxc) begin @(posedge clk); w = w + 1; end
            repeat (120) @(posedge clk);
        end
    endtask

    task recover_check;
        begin
            // a reset must clear the fault completely: a normal job afterwards loads the exact image
            do_reset(3);
            wait_init_done(2048 + 400);
            ddr_defaults;
            sel_idx[0] = 0; sel_idx[1] = 2; drv_n = 2; drv_i = 0;
            run_selected(1, 1, 0, 60000);
            `CHKN(fault === 1'b0 && fault_code === 8'h00, "after the reset the fault flag/code must be 0", 0, 0, 0)
        end
    endtask

    task phase_fault;
        integer i, ek, w, t_ref;
        begin
            $display("SL-PHASE fault: DDR error, no-return timeout (DMA_TIMEOUT=%0d), hub load_ready low, first cause wins, recovery", DMA_TIMEOUT);
            manual_begin("t6");
            // F1: rd_error on request k of the big job (1,024 requests) and of the 8-request job
            for (i = 0; i < 6; i = i + 1) begin
                do_reset(3); wait_init_done(2448); ddr_defaults;
                case (i)
                    0: begin ek = 0;    c_err = 0;    end
                    1: begin ek = 7;    c_err = 7;    end
                    2: begin ek = 500;  c_err = 500;  end
                    3: begin ek = 1023; c_err = 1023; end
                    4: begin ek = 3;    c_err = 3;    end
                    default: begin ek = 100; c_err = 100; end
                endcase
                @(posedge clk); sl_done_ready <= 1'b1;
                fault_job((i == 4) ? 8 : 3, 6000);
                `CHKN(err_beat_cyc >= 0, "error injection: the DDR model never returned the error beat", i, 0, 0)
                fault_expect("rd_error", 8'h07, err_beat_cyc, 0, 16);
                `CHKN(done_cnt == 0, "a job with a DDR error was reported done", done_cnt, 0, 0)
            end
            // F2: a request that is never answered: 0x07 after DMA_TIMEOUT cycles without a returned beat
            for (i = 0; i < 3; i = i + 1) begin
                do_reset(3); wait_init_done(2448); ddr_defaults;
                c_hole = (i == 0) ? 0 : ((i == 1) ? 5 : 300);
                @(posedge clk); sl_done_ready <= 1'b1;
                fault_job((i == 0) ? 8 : 3, DMA_TIMEOUT * 3 + 4000);
                t_ref = (hole_cyc > last_rd_cyc) ? hole_cyc : last_rd_cyc;
                `CHKN(hole_cyc >= 0, "timeout injection: the hole request was never issued", i, 0, 0)
                fault_expect("no-return timeout", 8'h07, t_ref, DMA_TIMEOUT - 4, DMA_TIMEOUT + 80);
            end
            // F3: hub load_ready low during a beat: 0x09
            do_reset(3); wait_init_done(2448); ddr_defaults;
            @(posedge clk); sl_done_ready <= 1'b1;
            mon_expect_fault = 1'b1;
            man_present(3);
            man_pulse(2'b11);
            w = 0;
            while (n_job_beats < 40 && w < 8000) begin @(posedge clk); w = w + 1; end
            `CHKN(n_job_beats >= 40, "load_ready injection: the job never reached beat 40", n_job_beats, 0, 0)
            t_ref = cyc;
            @(posedge clk); force_lr0 <= 1'b1;
            repeat (3) @(posedge clk);
            force_lr0 <= 1'b0;
            repeat (60) @(posedge clk);
            fault_expect("load_ready low", 8'h09, t_ref, 0, 12);
            // F4: first cause wins: 0x09 first, a DDR error (request 600) arrives later
            do_reset(3); wait_init_done(2448); ddr_defaults;
            c_err = 600;
            @(posedge clk); sl_done_ready <= 1'b1;
            mon_expect_fault = 1'b1;
            man_present(3);
            man_pulse(2'b11);
            w = 0;
            while (n_job_beats < 40 && w < 8000) begin @(posedge clk); w = w + 1; end
            t_ref = cyc;
            @(posedge clk); force_lr0 <= 1'b1;
            repeat (3) @(posedge clk);
            force_lr0 <= 1'b0;
            repeat (3000) @(posedge clk);
            fault_expect("first cause wins (0x09 then DDR error)", 8'h09, t_ref, 0, 12);
            `CHKN(fault_code === 8'h09, "fault_code must stay 0x09 after a later DDR error", fault_code, 0, 0)
            recover_check;
            print_stats("fault");
            phases_run = phases_run + 1;
        end
    endtask

    // reset at random points of the lifetime of a job, then a clean start
    task phase_reset;
        integer k, d, jn;
        begin
            $display("SL-PHASE reset: %0d resets at random points while jobs are in flight", pa_nreset);
            manual_begin("t6");
            for (k = 0; k < pa_nreset; k = k + 1) begin
                case (k % 6) 0: jn = 3; 1: jn = 1; 2: jn = 4; 3: jn = 5; 4: jn = 11; default: jn = 10; endcase
                do_reset(2); wait_init_done(2448);
                ddr_defaults;
                sel_idx[0] = jn; sel_idx[1] = (jn == 3) ? 2 : 0; sel_idx[2] = 6; drv_n = 3; drv_i = 0;
                start_auto(1, 1, 0);
                d = 1 + (rnd32(0) % ((jn == 3) ? 1500 : 500));
                repeat (d) @(posedge clk);
                // reset (1..3 cycles) in the middle of whatever the loader is doing
                do_reset(1 + (k % 3));
                wait_init_done(2448);
                // after the reset: nothing from the aborted run may show up; a clean run loads the exact images
                ddr_defaults;
                sel_idx[0] = 0; sel_idx[1] = 2; drv_n = 2; drv_i = 0;
                run_selected(1, 1, 0, 60000);
            end
            print_stats("reset");
            phases_run = phases_run + 1;
        end
    endtask

    initial begin : seq
        get_plusargs;
        mut_cnt_beat = 0; mut_cnt_rq = 0; mut_cnt_rd = 0;
        rnd_s = 32'h1F2E3D4C ^ pa_seed;
        drv_run = 1'b0; auto_free = 1'b0; auto_done = 1'b0; pool_chk_en = 1'b0; mon_expect_fault = 1'b0;
        drv_n = 0; drv_i = 0; gen_mode = 0; gap_cnt = 0; comp_dly = 0; drv_maxfl = 2;
        force_lr0 = 1'b0;
        sl_req_valid = 1'b0; sl_layout = 3'd0; sl_pool = 1'b0; sl_gen = 64'h1; sl_src_base = 32'h10000000;
        sl_in_h = 10'd1; sl_in_w = 10'd1; sl_cbase = 8'd0; sl_nchan = 8'd1; sl_hp = 6'd1; sl_wp = 6'd1; sl_oy = 16'd0; sl_ox = 16'd0;
        sl_done_ready = 1'b1; sl_pool_free_pulse = 2'b00;
        c_seed = 32'h0; c_dmode = 4'd0; c_lat = 12; c_jit = 0; c_cap = 24; c_rqs = 0; c_gap = 0; c_err = 32'hFFFFFFFF; c_hole = 32'hFFFFFFFF; c_rnd = 1;
        stats_clear;
        mon_clear;
        if (vecdir_s == "") begin
            $display("TB: ERROR: +VECDIR=<dir with the vectors of p10_sl_ref.py> is required");
            $display("TB_P10_SOURCE_LOADER: FAIL checks=0 errors=1 (no +VECDIR)");
            $fatal(1, "TB_P10_SOURCE_LOADER: verdict FAIL");
        end
        repeat (6) @(posedge clk);
        if (phase_s == "sweep") phase_sweep;
        else if (phase_s == "real") phase_suite("real", pa_pipe, 0);
        else if (phase_s == "dir") begin
            phase_suite("dirA", pa_pipe, 1);
            phase_suite("dirB", pa_pipe, 1);
            phase_suite("dirC", pa_pipe, 1);
            phase_suite("dirD", pa_pipe, 1);
        end
        else if (phase_s == "dirA") phase_suite("dirA", pa_pipe, 1);
        else if (phase_s == "dirB") phase_suite("dirB", pa_pipe, 1);
        else if (phase_s == "dirC") phase_suite("dirC", pa_pipe, 1);
        else if (phase_s == "dirD") phase_suite("dirD", pa_pipe, 1);
        else if (phase_s == "rand") phase_suite("rand", pa_pipe, 1);
        else if (phase_s == "safe") phase_faultsuite("safe", 1);
        else if (phase_s == "safe17") phase_faultsuite("safe17", 1);
        else if (phase_s == "flt") phase_faultsuite("flt", 0);
        else if (phase_s == "t6") phase_t6;
        else if (phase_s == "fault") phase_fault;
        else if (phase_s == "reset") phase_reset;
        else begin
            $display("TB: ERROR: unknown +PHASE=%0s", phase_s);
            errors = errors + 1;
        end
        repeat (20) @(posedge clk);
        if (mut_id != 0) $display("SL-MUT mutation %0d applied at item %0d", mut_id, mut_k);
        if (errors == 0 && checks > 0 && phases_run > 0) begin
            $display("TB_P10_SOURCE_LOADER: PASS checks=%0d errors=0", checks);
            $finish;
        end else begin
            $display("TB_P10_SOURCE_LOADER: FAIL checks=%0d errors=%0d", checks, errors);
            $fatal(1, "TB_P10_SOURCE_LOADER: verdict FAIL");
        end
    end

    // global watchdog (simulation time)
    initial begin
        #4000000000;
        $display("TB: ERROR: global simulation watchdog");
        $display("TB_P10_SOURCE_LOADER: FAIL checks=%0d errors=%0d (watchdog)", checks, errors + 1);
        $fatal(1, "TB_P10_SOURCE_LOADER: verdict FAIL");
    end
endmodule
