// tb_p10_node_exec - INDEPENDENT self-checking testbench of eits_p10_node_exec (block NX, RTL Plan P12-05, Verification Plan
// VM-16, contract S3.3 / S4 / S5 / S8, work package WP5).
//
// Written from the Phase-12 contract and the Spec only (contract S7.1: a second team writes the block TB without seeing the RTL).
// Nothing here was derived from the DUT source, the author testbench or the author tools: every expected value is a vector file
// produced by Verification/oracle/p10_nx_ref.py (+VECDIR) from the two shipped bundles, cross-checked there against the package
// generators, the layer programs, program.map.json, params_g12.bin and the golden tensor sizes.
//
// Environment (behavioural stubs in Verification/engine/p10_nx_stub_*.v, all written from the contract ports and protocols):
//   record loader (S3.3 prefetch, depth-4 request FIFO, bundle held until bundle_ready), weight loader + weight-bank state (S3.1),
//   source loader + pool flags (S3.2), tensor writer / head writer job port (S3.4), output-store control + region phases (W12 /
//   W16), reduced parent + tile controller (W14), non-conv executor (S1.7) and a sequencer / CSR model that reproduces the real
//   dispatch handshake with the layer_mismatch gating and the registered wload echo (S1.4).
//
// What is checked (see the coverage notes printed at the end of a run; check counters per class):
//   * all 3,939 commands of the real program: par_setup_command == the reference patch (S5.6 + W15), source_generation checked
//     against the source-loader job of the unit, per-node T*G counts, tile-major / group-minor order
//   * every source-loader job (layout / pool / source base / geometry / generation sequence), writer job, weight-loader request,
//     store control op (op, region, claim tag, descriptor, certificate, bank identity), non-conv hand-off, LIF frame configuration
//   * ordering rules of W14 / W16 / S4.1 (store phases, pool flags, bank COMPUTE, regions alternate, one store op in flight,
//     node_done only after every acknowledge, output_retired, SEAL / RELEASE / RETIRE preconditions) through the stub models
//   * dispatch handshake level semantics, record prefetch / fallback, wload echo, engine_progress rule (real work only),
//     perf counter, nx_idle / nx_guard_any, exec_sel / wr_sel, X-freedom of the control outputs, valid / payload stability
//   * timing requirements of S3.3, per-source fault injection (cause code, job stops within 8 cycles), dispatch / capture checks,
//     datapath reset in every state with functional recovery.
// Verdict line: TB_P10_NODE_EXEC: PASS checks=N errors=0  /  FAIL ...  ($fatal on failure).
//
// COVERAGE NOTES (contract requirement -> check; scenario names are the +SCEN_<name> plusargs of run_node_exec_tb.sh)
//   S8  3,939/3,939 commands == reference patch      M1 on every command of the four real jobs (scenario full: 3,939 + 36 of frame 1;
//                                                    all other scenarios re-compare their commands); the generation field (masked in
//                                                    the vector compare) is checked against the generation of the load job of the unit
//   S8  per-node T*G, order tile-major / group-minor M1 (command index == vector index) + node_done count checks (M7)
//   S8  ordering assertions                          W14: stub parent (setup only while idle, one-cycle pulses, release only after
//                                                    release_ready); S4.3/W4/W5/W3: bindings at every setup (pool loaded + generation,
//                                                    region FILL + claim tag + descriptor, bank COMPUTE + tags, nx_weight_lease, bank
//                                                    identity), pool flags / lease unchanged while a command runs, regions alternate,
//                                                    one store op in flight, W16 sequence (M4) and per-op preconditions (store stub)
//   S8  dispatch handshake, layer_mismatch gating    scenario handshake + all others (real sequencer gating logic, registered wload echo,
//                                                    extended disp_valid with decoy descriptor, garbage on disp_* while valid is low,
//                                                    zero gap, repeated node without wload_req); level / <= 3 cycle rule (M7)
//   S8  record prefetch cases                        scenario prefetch (slow 1,350-cycle loader, lost job_start, wrong start node, random
//                                                    latency, non-conv chain incl. LIF frame), record (wrong META node / layer / C / H / W
//                                                    -> 0x09, loader error kinds), M13 (first request at job_start, next-node request
//                                                    before node_done, <= 1 outstanding in the stub, bundle accepted only while a node is
//                                                    dispatched), edge8 (template with ocr_edge8 = 1 / tile_w = 8 is overridden)
//   S8  every fault source -> cause, stop <= 8 cyc   scenario faults (112 injections: record loader kinds, weight / source / writer /
//                                                    non-conv, parent, canonical summary x 12 phases of the node + simultaneous and
//                                                    consecutive faults: priority and hold), dispatch (0x02, 15 mutated descriptors),
//                                                    record; M8: node_fault level / code / <= 8 cycles, requests stop, nx_guard_any
//   S8  dp reset in every state                      scenario resets (33 event-aligned + 14 cycle- / model-aligned resets, reset lengths 1..8,
//                                                    functional recovery job after each, idle state check)
//   S8  node_done only after all acks, output_retired  M7 (all counters, all replies popped, after disp_valid fell, retired level)
//   S3.3 timing requirements                          M1 / M4 / M3 / M7: dispatch->ready <= 3, done->release_valid <= 2, parent idle->setup
//                                                    <= 3, SEAL <= 3 after done, writer job <= 3 after the SEAL reply, node_done <= 40
//                                                    after the last ack (scenario timing: long commands so that every requirement is at
//                                                    its floor; the other scenarios use the same checks where the retire engine is idle)
//   S1.4 engine_progress rule                         M9 (pulse within 3 cycles of every unit of real work, none without an event) and
//                                                    scenario progress (six hung children: silent engine)
//   S1.7 non-conv hand-off                            M6 (all 25 fields, LIF frame configuration, warm / cold flag), exec_sel / wr_sel
//   S3.2 pool free / generation protocol              M2 (node-start 2'b11, one pulse per unit after its last command, generation
//                                                    {31'd0, seq, 1'b1} +1 per load), scenario slowinit (2,048-cycle init sweep)
//   Testbench self-test                               p10_nx_mutants.sh: 190+ port-level mutants of the DUT wrapper must all be killed
// NOT covered (and why): the real canonical children (tile controller, hub, bank, store, numeric domain), the real weight / source /
//   record loaders, the tensor writer and the ddr_mux (module TB of each block + engine integration WP8, contract S3.3 test (e));
//   the reduced parent is modelled by its W14 contract, not instantiated; rows > 512 is unreachable with legal derived K / G (the
//   check is exercised through K / G mismatches); DDR addresses of the loaders (checked by the loader TBs; here only the
//   job parameters the engine hands to them); golden data (engine-level run WP9; the reference only anchors node sizes);
//   area / synthesis; fault injection while the datapath is idle is only observed (scenario errprobe, not counted).
`timescale 1ns/1ps

`ifndef NX_DUT
`define NX_DUT eits_p10_node_exec
`endif
`define TBERR(msg) begin errors = errors + 1; $write("TB: ERROR t=%0t cyc=%0d node=%0d cmd=%0d: ", $time, cyc, cur_node, cmd_cnt); $display msg; end

module tb_p10_node_exec;
`include "nx_layout.vh"
    localparam [31:0] HEAP_BASE   = 32'h1000_0000;
    localparam [31:0] WSTAGE_BASE = 32'h1020_0000;
    localparam integer MAXU = 512;

    // ------------------------------------------------------------------------------------------------------------
    // clock, reset, global counters
    // ------------------------------------------------------------------------------------------------------------
    reg  clk;
    reg  rst_n;
    integer cyc;
    integer errors;
    integer checks;
    integer verbose;
    reg [7:0] cur_node;
    integer cmd_cnt;
    reg probe_derr;       // done-with-error is expected (observation probes only)
    initial begin
        probe_derr = 1'b0;
        clk = 1'b0; cyc = 0; errors = 0; checks = 0; verbose = 0; cur_node = 8'hFF; cmd_cnt = 0;
    end
    always #5 clk = ~clk;
    always @(posedge clk) cyc <= cyc + 1;

    // ------------------------------------------------------------------------------------------------------------
    // vectors (written by p10_nx_ref.py; layouts from nx_layout.vh)
    // ------------------------------------------------------------------------------------------------------------
    reg [NODE_W-1:0]   v_node  [0:83];
    reg [NODEX_W-1:0]  v_nodex [0:83];
    reg [3311:0]       v_cmds  [0:NX_NCMD-1];
    reg [CMDX_W-1:0]   v_cmdx  [0:NX_NCMD-1];
    reg [UNIT_W-1:0]   v_unit  [0:NX_NUNIT-1];
    reg [MODEL_W-1:0]  v_model [0:3];
    reg [839:0]        v_frame [0:83];
    reg [3311:0]       gen_mask;

    // ------------------------------------------------------------------------------------------------------------
    // DUT ports
    // ------------------------------------------------------------------------------------------------------------
    // A: sequencer
    wire         disp_valid;
    wire         disp_ready;
    wire [7:0]   disp_node, disp_layer;
    wire [3:0]   disp_op, disp_profile;
    wire [7:0]   disp_flags, disp_c;
    wire [9:0]   disp_h, disp_w;
    wire [6:0]   disp_k;
    wire [4:0]   disp_g;
    wire [9:0]   disp_tile_count;
    wire [31:0]  disp_param_w0, disp_param_w1, disp_param_w2, disp_param_w3;
    wire [7:0]   disp_dep_a, disp_dep_b, disp_next;
    reg  [1:0]   job_model;
    reg  [15:0]  job_frame_id;
    reg  [7:0]   job_start_node;
    reg  [11:0]  job_wrow_base;
    reg  [19:0]  job_wparam_base;
    reg          job_start;
    wire         wload_req;
    wire         wload_done, node_done, output_retired, node_fault, engine_progress, perf_valid, nx_idle, nx_guard_any;
    wire [7:0]   node_fault_code, perf_node;
    wire [31:0]  perf_cycles;
    // B: record loader
    wire         rl_req_valid, rl_req_ready, rl_bundle_valid, rl_bundle_ready;
    wire [7:0]   rl_req_node, rl_req_layer;
    wire [3311:0] rl_cmd;
    wire [334:0] rl_desc;
    wire [7:0]   rl_node, rl_meta_layer, rl_op;
    wire [839:0] rl_frame;
    wire         rl_fault;
    wire [3:0]   rl_error_kind;
    // C: parent
    wire         par_setup_valid, par_proof_valid, par_setup_ready, par_release_valid, par_release_ready, par_fault;
    wire [3311:0] par_setup_command;
    wire [11:0]  par_plane_words;
    // D: weight loader
    wire         wl_req_valid, wl_req_ready, wl_done_valid, wl_done_ready, wl_done_error, wl_fault, wl_progress;
    wire [1:0]   wl_req_op;
    wire [11:0]  wl_req_row0;
    wire [9:0]   wl_req_rows;
    wire [31:0]  wl_req_owner, wl_req_layer, wl_req_paddr;
    wire [743:0] wl_pf_data;
    wire [7:0]   wl_fault_code;
    // E: source loader
    wire         sl_req_valid, sl_req_ready, sl_pool, sl_done_valid, sl_done_ready, sl_init_done, sl_fault, sl_progress;
    wire [2:0]   sl_layout;
    wire [63:0]  sl_gen;
    wire [31:0]  sl_src_base;
    wire [9:0]   sl_in_h, sl_in_w;
    wire [7:0]   sl_cbase, sl_nchan, sl_fault_code;
    wire [5:0]   sl_hp, sl_wp;
    wire [15:0]  sl_oy, sl_ox;
    wire [1:0]   sl_pool_free_pulse;
    // F: output store control
    wire         os_ctl_valid, os_ctl_ready, os_ctl_backend_done, os_ctl_rsp_valid, os_ctl_rsp_ready;
    wire [2:0]   os_ctl_op, os_ctl_rsp_op;
    wire [1:0]   os_ctl_target, os_owner_bank_phase, os_write_target;
    wire [334:0] os_ctl_descriptor;
    wire [31:0]  os_ctl_descriptor_tag, os_ctl_backend_useful_bytes, os_id_corr;
    wire [15:0]  os_owner_region_phases;
    wire [63:0]  os_id_lease, os_id_job;
    // G: tensor writer
    wire         tw_req_valid, tw_req_ready, tw_fmt, tw_region, tw_done_valid, tw_done_ready, tw_done_error, tw_fault, tw_progress;
    wire [8:0]   tw_pixels;
    wire [3:0]   tw_th, tw_group;
    wire [4:0]   tw_tw;
    wire [15:0]  tw_ty, tw_tx, tw_H, tw_W, tw_frame_id;
    wire [7:0]   tw_C, tw_node, tw_hflags, tw_fault_code;
    wire [11:0]  tw_lane_mask;
    wire [31:0]  tw_dst_base, tw_claim_tag, tw_drain_tag_base, tw_id_corr, tw_done_useful_bytes;
    wire [63:0]  tw_id_lease, tw_id_job;
    wire [1:0]   tw_model;
    // H: non-conv
    wire [1:0]   exec_sel, wr_sel, nc_model;
    wire         nc_start, nc_busy, nc_done_valid, nc_done_ready, nc_fault, nc_progress, nc_state_valid;
    wire [7:0]   nc_node, nc_flags, nc_c, nc_cin, nc_fault_code;
    wire [3:0]   nc_op, nc_profile;
    wire [9:0]   nc_h, nc_w, nc_in_h, nc_in_w;
    wire [31:0]  nc_src_a_base, nc_src_b_base, nc_dst_base, nc_param_w0, nc_param_w1, nc_param_w2, nc_param_w3;
    wire [15:0]  nc_frame_id;
    wire [839:0] nc_frame_cfg;
    // I: top
    wire [63:0]  nx_weight_lease;
    wire         nx_ref_valid;
    wire [6:0]   nx_ref_avail;
    wire [511:0] nx_ref_bundle;
    wire         canon_fault;
    wire [7:0]   canon_fault_code;

    // ------------------------------------------------------------------------------------------------------------
    // knobs of the environment (set by the profile tasks / scenarios)
    // ------------------------------------------------------------------------------------------------------------
    reg [15:0] k_rl_min, k_rl_max, k_rl_first;
    reg        k_rl_rnd, k_rl_hang, k_silent;
    reg [7:0]  k_rl_corrupt, k_rl_cnode;
    reg [15:0] k_wl_base;
    reg [7:0]  k_wl_row, k_wl_rnd;
    reg        k_wl_rnd_ready, k_wl_hang;
    reg [15:0] k_sl_min, k_sl_max;
    reg [7:0]  k_sl_div;
    reg [15:0] k_sl_init;
    reg        k_sl_rnd_ready, k_sl_hang;
    reg [15:0] k_tw_min, k_tw_max;
    reg        k_tw_rnd_ready, k_tw_hang;
    reg [7:0]  k_os_min, k_os_max;
    reg        k_os_rnd_ready;
    reg [15:0] k_par_min, k_par_max;
    reg [7:0]  k_par_gmin, k_par_gmax;
    reg [3:0]  k_par_lead;
    reg [15:0] k_nc_min, k_nc_max;
    reg        k_nc_hang;
    // fault injection pulses / levels (one-cycle pulses, stubs latch them sticky)
    reg        inj_rl, inj_wl, inj_sl, inj_tw, inj_nc, inj_par, inj_wl_derr, inj_tw_err;
    reg [3:0]  inj_rl_kind;
    reg [7:0]  inj_wl_code, inj_sl_code, inj_tw_code, inj_nc_code;
    reg        inj_canon_lvl;
    reg [7:0]  inj_canon_code;
    reg        os_fault_to_canon;

    // ------------------------------------------------------------------------------------------------------------
    // stubs
    // ------------------------------------------------------------------------------------------------------------
    wire        rl_beat_pulse, rl_idle, rl_accept_pulse, rl_pop_pulse, rl_corrupt_applied;
    wire [2:0]  rl_outstanding;
    wire [31:0] rl_errs, rl_checks, rl_n_req, rl_n_bundle;
    wire [7:0]  rl_last_req_node, rl_cur_node;
    p10_nx_stub_rl #(.SEED(32'h2468ACE1)) u_rl (
        .clk(clk), .rst_n(rst_n),
        .req_valid(rl_req_valid), .req_ready(rl_req_ready), .req_node(rl_req_node), .req_layer(rl_req_layer),
        .bundle_valid(rl_bundle_valid), .bundle_ready(rl_bundle_ready), .bundle_cmd(rl_cmd), .bundle_desc(rl_desc),
        .bundle_node(rl_node), .bundle_meta_layer(rl_meta_layer), .bundle_op(rl_op), .bundle_frame(rl_frame),
        .fault(rl_fault), .error_kind(rl_error_kind), .beat_pulse(rl_beat_pulse),
        .lat_min(k_rl_min), .lat_max(k_rl_max), .lat_first(k_rl_first), .inj_fault(inj_rl), .inj_kind(inj_rl_kind),
        .corrupt(k_rl_corrupt), .corrupt_node(k_rl_cnode), .rnd_ready(k_rl_rnd), .hang(k_rl_hang), .silent(k_silent),
        .idle(rl_idle), .outstanding(rl_outstanding), .errs(rl_errs), .checks(rl_checks), .n_req(rl_n_req), .n_bundle(rl_n_bundle),
        .last_req_node(rl_last_req_node), .cur_node(rl_cur_node), .accept_pulse(rl_accept_pulse), .pop_pulse(rl_pop_pulse),
        .corrupt_applied(rl_corrupt_applied));

    wire [2:0]  wl_bank_state;
    wire [31:0] wl_bank_owner, wl_bank_layer, wl_errs, wl_checks, wl_n_load, wl_n_param, wl_n_rel;
    wire [11:0] wl_bank_row0;
    wire [9:0]  wl_bank_rows;
    wire        wl_idle, wl_pop_pulse;
    p10_nx_stub_wl #(.WSTAGE_BASE(WSTAGE_BASE), .SEED(32'h1357_9BDF)) u_wl (
        .clk(clk), .rst_n(rst_n),
        .wl_req_valid(wl_req_valid), .wl_req_ready(wl_req_ready), .wl_req_op(wl_req_op), .wl_req_row0(wl_req_row0),
        .wl_req_rows(wl_req_rows), .wl_req_owner(wl_req_owner), .wl_req_layer(wl_req_layer), .wl_req_paddr(wl_req_paddr),
        .wl_done_valid(wl_done_valid), .wl_done_ready(wl_done_ready), .wl_done_error(wl_done_error), .wl_pf_data(wl_pf_data),
        .wl_fault(wl_fault), .wl_fault_code(wl_fault_code), .wl_progress(wl_progress),
        .k_base(k_wl_base), .k_row(k_wl_row), .k_rnd(k_wl_rnd), .rnd_ready(k_wl_rnd_ready), .hang(k_wl_hang),
        .inj_fault(inj_wl), .inj_code(inj_wl_code), .inj_done_err(inj_wl_derr), .silent(k_silent),
        .bank_state(wl_bank_state), .bank_owner(wl_bank_owner), .bank_layer(wl_bank_layer), .bank_row0(wl_bank_row0),
        .bank_rows(wl_bank_rows), .idle(wl_idle), .errs(wl_errs), .checks(wl_checks), .n_load(wl_n_load), .n_param(wl_n_param),
        .n_rel(wl_n_rel), .pop_pulse(wl_pop_pulse));

    wire [1:0]  sl_pool_loaded, sl_pool_free;
    wire [63:0] sl_pool_gen0, sl_pool_gen1;
    wire        sl_idle, sl_pop_pulse, sl_accept_pulse, sl_free_seen;
    wire [31:0] sl_errs, sl_checks, sl_n_job, sl_n_free;
    wire        tc_active, tc_running, tc_pool, tc_region_w, tc_fill_done, tc_fill_region;
    wire [1:0]  tc_writing;
    p10_nx_stub_sl #(.SEED(32'h2468_1357), .INIT_CYCLES(64)) u_sl (
        .clk(clk), .rst_n(rst_n),
        .sl_req_valid(sl_req_valid), .sl_req_ready(sl_req_ready), .sl_layout(sl_layout), .sl_pool(sl_pool), .sl_gen(sl_gen),
        .sl_src_base(sl_src_base), .sl_in_h(sl_in_h), .sl_in_w(sl_in_w), .sl_cbase(sl_cbase), .sl_nchan(sl_nchan), .sl_hp(sl_hp),
        .sl_wp(sl_wp), .sl_oy(sl_oy), .sl_ox(sl_ox), .sl_done_valid(sl_done_valid), .sl_done_ready(sl_done_ready),
        .sl_pool_free_pulse(sl_pool_free_pulse), .sl_init_done(sl_init_done), .sl_fault(sl_fault), .sl_fault_code(sl_fault_code),
        .sl_progress(sl_progress), .tc_active(tc_running), .tc_pool(tc_pool),
        .lat_min(k_sl_min), .lat_max(k_sl_max), .lat_div(k_sl_div), .rnd_ready(k_sl_rnd_ready), .hang(k_sl_hang),
        .inj_fault(inj_sl), .inj_code(inj_sl_code), .silent(k_silent), .init_len(k_sl_init),
        .pool_loaded(sl_pool_loaded), .pool_gen0(sl_pool_gen0), .pool_gen1(sl_pool_gen1), .pool_free(sl_pool_free),
        .idle(sl_idle), .errs(sl_errs), .checks(sl_checks), .n_job(sl_n_job), .n_free(sl_n_free), .pop_pulse(sl_pop_pulse),
        .accept_pulse(sl_accept_pulse), .free_pulse_seen(sl_free_seen));

    wire        os_fault, os_idle, os_fire_pulse, os_pop_pulse;
    wire [31:0] os_errs, os_checks, os_n_ops, os_rtag0, os_rtag1;
    wire [2:0]  os_fire_op;
    wire [1:0]  os_fire_target;
    wire [63:0] os_bank_lease, os_bank_job;
    wire [31:0] os_bank_corr;
    wire [334:0] os_rdesc0, os_rdesc1;
    wire        tw_drain_done, tw_drain_region;
    wire [1:0]  tw_presenting;
    p10_nx_stub_os #(.SEED(32'h0BADF00D)) u_os (
        .clk(clk), .rst_n(rst_n),
        .os_ctl_valid(os_ctl_valid), .os_ctl_ready(os_ctl_ready), .os_ctl_op(os_ctl_op), .os_ctl_target(os_ctl_target),
        .os_ctl_descriptor(os_ctl_descriptor), .os_ctl_descriptor_tag(os_ctl_descriptor_tag),
        .os_ctl_backend_done(os_ctl_backend_done), .os_ctl_backend_useful_bytes(os_ctl_backend_useful_bytes),
        .os_ctl_rsp_valid(os_ctl_rsp_valid), .os_ctl_rsp_ready(os_ctl_rsp_ready), .os_ctl_rsp_op(os_ctl_rsp_op),
        .os_owner_region_phases(os_owner_region_phases), .os_owner_bank_phase(os_owner_bank_phase),
        .os_id_lease(os_id_lease), .os_id_job(os_id_job), .os_id_corr(os_id_corr),
        .tc_fill_done(tc_fill_done), .tc_fill_region(tc_fill_region), .tw_drain_done(tw_drain_done),
        .tw_drain_region(tw_drain_region), .tw_presenting(tw_presenting), .tc_writing(tc_writing),
        .lat_min(k_os_min), .lat_max(k_os_max), .rnd_ready(k_os_rnd_ready),
        .fault(os_fault), .errs(os_errs), .checks(os_checks), .idle(os_idle), .n_ops(os_n_ops), .fire_op(os_fire_op),
        .fire_pulse(os_fire_pulse), .pop_pulse(os_pop_pulse), .fire_target(os_fire_target),
        .bank_lease(os_bank_lease), .bank_job(os_bank_job), .bank_corr(os_bank_corr),
        .rtag0(os_rtag0), .rtag1(os_rtag1), .rdesc0(os_rdesc0), .rdesc1(os_rdesc1));

    wire        tw_idle, tw_accept_pulse, tw_pop_pulse;
    wire [31:0] tw_errs, tw_checks, tw_n_job;
    p10_nx_stub_tw #(.SEED(32'h0F1E2D3C)) u_tw (
        .clk(clk), .rst_n(rst_n),
        .tw_req_valid(tw_req_valid), .tw_req_ready(tw_req_ready), .tw_fmt(tw_fmt), .tw_region(tw_region), .tw_pixels(tw_pixels),
        .tw_th(tw_th), .tw_tw(tw_tw), .tw_lane_mask(tw_lane_mask), .tw_done_valid(tw_done_valid), .tw_done_ready(tw_done_ready),
        .tw_done_useful_bytes(tw_done_useful_bytes), .tw_done_error(tw_done_error), .tw_fault(tw_fault),
        .tw_fault_code(tw_fault_code), .tw_progress(tw_progress),
        .os_phase0(os_owner_region_phases[3:0]), .os_phase1(os_owner_region_phases[7:4]),
        .tw_drain_done(tw_drain_done), .tw_drain_region(tw_drain_region), .tw_presenting(tw_presenting),
        .lat_min(k_tw_min), .lat_max(k_tw_max), .rnd_ready(k_tw_rnd_ready), .hang(k_tw_hang), .inj_fault(inj_tw),
        .inj_code(inj_tw_code), .inj_err(inj_tw_err), .silent(k_silent),
        .idle(tw_idle), .errs(tw_errs), .checks(tw_checks), .n_job(tw_n_job), .accept_pulse(tw_accept_pulse),
        .pop_pulse(tw_pop_pulse));

    wire        par_done_rise, par_rel_pulse, par_acc_pulse;
    wire [31:0] par_errs, par_checks, par_n_cmd;
    p10_nx_stub_par #(.SEED(32'h13572468)) u_par (
        .clk(clk), .rst_n(rst_n),
        .par_setup_valid(par_setup_valid), .par_proof_valid(par_proof_valid), .par_setup_command(par_setup_command),
        .par_setup_ready(par_setup_ready), .par_release_ready(par_release_ready), .par_release_valid(par_release_valid),
        .par_fault(par_fault), .os_write_target(os_write_target),
        .run_min(k_par_min), .run_max(k_par_max), .gap_min(k_par_gmin), .gap_max(k_par_gmax), .full_lead_max(k_par_lead),
        .inj_fault(inj_par),
        .tc_fill_done(tc_fill_done), .tc_fill_region(tc_fill_region), .tc_writing(tc_writing), .tc_active(tc_active), .tc_running(tc_running),
        .tc_region(tc_region_w), .tc_pool(tc_pool), .done_rise(par_done_rise), .rel_pulse(par_rel_pulse),
        .acc_pulse(par_acc_pulse), .errs(par_errs), .checks(par_checks), .n_cmd(par_n_cmd));

    wire        nc_idle, nc_pop_pulse;
    wire [31:0] nc_errs, nc_checks, nc_n_start;
    p10_nx_stub_nc #(.SEED(32'hC0DEC0DE)) u_nc (
        .clk(clk), .rst_n(rst_n),
        .nc_start(nc_start), .nc_busy(nc_busy), .nc_done_valid(nc_done_valid), .nc_done_ready(nc_done_ready),
        .nc_fault(nc_fault), .nc_fault_code(nc_fault_code), .nc_progress(nc_progress),
        .lat_min(k_nc_min), .lat_max(k_nc_max), .hang(k_nc_hang), .inj_fault(inj_nc), .inj_code(inj_nc_code), .silent(k_silent),
        .idle(nc_idle), .errs(nc_errs), .checks(nc_checks), .n_start(nc_n_start), .pop_pulse(nc_pop_pulse));

    assign canon_fault = inj_canon_lvl | (os_fault_to_canon & os_fault);
    assign canon_fault_code = inj_canon_lvl ? inj_canon_code : 8'h09;

    // ------------------------------------------------------------------------------------------------------------
    // DUT
    // ------------------------------------------------------------------------------------------------------------
    `NX_DUT #(.HEAP_BASE(HEAP_BASE), .WSTAGE_BASE(WSTAGE_BASE)) dut (
        .clk(clk), .rst_n(rst_n),
        .disp_valid(disp_valid), .disp_ready(disp_ready), .disp_node(disp_node), .disp_layer(disp_layer), .disp_op(disp_op),
        .disp_profile(disp_profile), .disp_flags(disp_flags), .disp_c(disp_c), .disp_h(disp_h), .disp_w(disp_w),
        .disp_k(disp_k), .disp_g(disp_g), .disp_tile_count(disp_tile_count),
        .disp_param_w0(disp_param_w0), .disp_param_w1(disp_param_w1), .disp_param_w2(disp_param_w2), .disp_param_w3(disp_param_w3),
        .disp_dep_a(disp_dep_a), .disp_dep_b(disp_dep_b), .disp_next(disp_next),
        .job_model(job_model), .job_frame_id(job_frame_id), .job_start_node(job_start_node), .job_wrow_base(job_wrow_base),
        .job_wparam_base(job_wparam_base), .job_start(job_start), .wload_req(wload_req), .wload_done(wload_done),
        .node_done(node_done), .output_retired(output_retired), .node_fault(node_fault), .node_fault_code(node_fault_code),
        .engine_progress(engine_progress), .perf_valid(perf_valid), .perf_node(perf_node), .perf_cycles(perf_cycles),
        .nx_idle(nx_idle), .nx_guard_any(nx_guard_any),
        .rl_req_valid(rl_req_valid), .rl_req_ready(rl_req_ready), .rl_req_node(rl_req_node), .rl_req_layer(rl_req_layer),
        .rl_bundle_valid(rl_bundle_valid), .rl_bundle_ready(rl_bundle_ready), .rl_cmd(rl_cmd), .rl_desc(rl_desc),
        .rl_node(rl_node), .rl_meta_layer(rl_meta_layer), .rl_op(rl_op), .rl_frame(rl_frame), .rl_fault(rl_fault),
        .rl_error_kind(rl_error_kind),
        .par_setup_valid(par_setup_valid), .par_setup_command(par_setup_command), .par_proof_valid(par_proof_valid),
        .par_plane_words(par_plane_words), .par_setup_ready(par_setup_ready), .par_release_valid(par_release_valid),
        .par_release_ready(par_release_ready), .par_fault(par_fault),
        .wl_req_valid(wl_req_valid), .wl_req_ready(wl_req_ready), .wl_req_op(wl_req_op), .wl_req_row0(wl_req_row0),
        .wl_req_rows(wl_req_rows), .wl_req_owner(wl_req_owner), .wl_req_layer(wl_req_layer), .wl_req_paddr(wl_req_paddr),
        .wl_done_valid(wl_done_valid), .wl_done_ready(wl_done_ready), .wl_done_error(wl_done_error), .wl_pf_data(wl_pf_data),
        .wl_fault(wl_fault), .wl_fault_code(wl_fault_code), .wl_progress(wl_progress),
        .sl_req_valid(sl_req_valid), .sl_req_ready(sl_req_ready), .sl_layout(sl_layout), .sl_pool(sl_pool), .sl_gen(sl_gen),
        .sl_src_base(sl_src_base), .sl_in_h(sl_in_h), .sl_in_w(sl_in_w), .sl_cbase(sl_cbase), .sl_nchan(sl_nchan),
        .sl_hp(sl_hp), .sl_wp(sl_wp), .sl_oy(sl_oy), .sl_ox(sl_ox), .sl_done_valid(sl_done_valid), .sl_done_ready(sl_done_ready),
        .sl_pool_free_pulse(sl_pool_free_pulse), .sl_init_done(sl_init_done), .sl_fault(sl_fault), .sl_fault_code(sl_fault_code),
        .sl_progress(sl_progress),
        .os_ctl_valid(os_ctl_valid), .os_ctl_ready(os_ctl_ready), .os_ctl_op(os_ctl_op), .os_ctl_target(os_ctl_target),
        .os_ctl_descriptor(os_ctl_descriptor), .os_ctl_descriptor_tag(os_ctl_descriptor_tag),
        .os_ctl_backend_done(os_ctl_backend_done), .os_ctl_backend_useful_bytes(os_ctl_backend_useful_bytes),
        .os_ctl_rsp_valid(os_ctl_rsp_valid), .os_ctl_rsp_ready(os_ctl_rsp_ready), .os_ctl_rsp_op(os_ctl_rsp_op),
        .os_owner_region_phases(os_owner_region_phases), .os_owner_bank_phase(os_owner_bank_phase),
        .os_id_lease(os_id_lease), .os_id_job(os_id_job), .os_id_corr(os_id_corr), .os_write_target(os_write_target),
        .tw_req_valid(tw_req_valid), .tw_req_ready(tw_req_ready), .tw_fmt(tw_fmt), .tw_region(tw_region), .tw_pixels(tw_pixels),
        .tw_th(tw_th), .tw_tw(tw_tw), .tw_ty(tw_ty), .tw_tx(tw_tx), .tw_H(tw_H), .tw_W(tw_W), .tw_C(tw_C), .tw_group(tw_group),
        .tw_lane_mask(tw_lane_mask), .tw_dst_base(tw_dst_base), .tw_claim_tag(tw_claim_tag),
        .tw_drain_tag_base(tw_drain_tag_base), .tw_id_lease(tw_id_lease), .tw_id_job(tw_id_job), .tw_id_corr(tw_id_corr),
        .tw_model(tw_model), .tw_frame_id(tw_frame_id), .tw_node(tw_node), .tw_hflags(tw_hflags),
        .tw_done_valid(tw_done_valid), .tw_done_ready(tw_done_ready), .tw_done_useful_bytes(tw_done_useful_bytes),
        .tw_done_error(tw_done_error), .tw_fault(tw_fault), .tw_fault_code(tw_fault_code), .tw_progress(tw_progress),
        .exec_sel(exec_sel), .wr_sel(wr_sel), .nc_start(nc_start), .nc_node(nc_node), .nc_op(nc_op), .nc_profile(nc_profile),
        .nc_flags(nc_flags), .nc_c(nc_c), .nc_h(nc_h), .nc_w(nc_w), .nc_cin(nc_cin), .nc_in_h(nc_in_h), .nc_in_w(nc_in_w),
        .nc_src_a_base(nc_src_a_base), .nc_src_b_base(nc_src_b_base), .nc_dst_base(nc_dst_base),
        .nc_param_w0(nc_param_w0), .nc_param_w1(nc_param_w1), .nc_param_w2(nc_param_w2), .nc_param_w3(nc_param_w3),
        .nc_model(nc_model), .nc_frame_id(nc_frame_id), .nc_frame_cfg(nc_frame_cfg), .nc_state_valid(nc_state_valid),
        .nc_busy(nc_busy), .nc_done_valid(nc_done_valid), .nc_done_ready(nc_done_ready), .nc_fault(nc_fault),
        .nc_fault_code(nc_fault_code), .nc_progress(nc_progress),
        .nx_weight_lease(nx_weight_lease), .nx_ref_valid(nx_ref_valid), .nx_ref_avail(nx_ref_avail),
        .nx_ref_bundle(nx_ref_bundle), .canon_fault(canon_fault), .canon_fault_code(canon_fault_code));

    // ------------------------------------------------------------------------------------------------------------
    // sequencer / CSR model (contract S1.4): descriptor presentation, dispatch handshake, layer_mismatch gating, wload echo
    // ------------------------------------------------------------------------------------------------------------
    reg                s_valid;
    reg                s_valid_q;
    reg [NODE_W-1:0]   s_row;
    reg [31:0]         g0, g1, g2, g3, g4, g5, g6, g7;
    wire [255:0]       s_garb = {g7, g6, g5, g4, g3, g2, g1, g0};
    reg                garbage_en;
    wire [NODE_W-1:0]  dsp_bus = (s_valid || !garbage_en) ? s_row : s_garb[NODE_W-1:0];
    assign disp_valid      = s_valid;
    assign disp_node       = dsp_bus[NODE_NODE_LO +: NODE_NODE_W];
    assign disp_layer      = dsp_bus[NODE_LAYER_LO +: NODE_LAYER_W];
    assign disp_op         = dsp_bus[NODE_OP_LO +: NODE_OP_W];
    assign disp_profile    = dsp_bus[NODE_PROFILE_LO +: NODE_PROFILE_W];
    assign disp_flags      = dsp_bus[NODE_FLAGS_LO +: NODE_FLAGS_W];
    assign disp_c          = dsp_bus[NODE_C_LO +: NODE_C_W];
    assign disp_h          = dsp_bus[NODE_H_LO +: NODE_H_W];
    assign disp_w          = dsp_bus[NODE_W_LO +: NODE_W_W];
    assign disp_k          = dsp_bus[NODE_K_LO +: NODE_K_W];
    assign disp_g          = dsp_bus[NODE_G_LO +: NODE_G_W];
    assign disp_tile_count = dsp_bus[NODE_TILES_LO +: NODE_TILES_W];
    assign disp_param_w0   = dsp_bus[NODE_PW0_LO +: NODE_PW0_W];
    assign disp_param_w1   = dsp_bus[NODE_PW1_LO +: NODE_PW1_W];
    assign disp_param_w2   = dsp_bus[NODE_PW2_LO +: NODE_PW2_W];
    assign disp_param_w3   = dsp_bus[NODE_PW3_LO +: NODE_PW3_W];
    assign disp_dep_a      = dsp_bus[NODE_DEP_A_LO +: NODE_DEP_A_W];
    assign disp_dep_b      = dsp_bus[NODE_DEP_B_LO +: NODE_DEP_B_W];
    assign disp_next       = dsp_bus[NODE_NEXT_LO +: NODE_NEXT_W];

    // weight-reload gating exactly as eits_p10_sequencer: key = {WROW_BASE, layer_id}
    reg                gate_mode;       // 1 = real sequencer gating, 0 = no gating / no wload_req
    reg [19:0]         loaded_key;
    reg                weight_ok;
    reg                wload_pending;
    wire [19:0]        disp_key = {job_wrow_base, disp_layer};
    wire               layer_mismatch = gate_mode && ((disp_key != loaded_key) || !weight_ok);
    wire               need_reload = gate_mode && s_valid && layer_mismatch && !wload_pending;
    assign wload_req = need_reload;
    integer            wload_extra;     // extra cycles the sequencer model keeps layer_mismatch high after the echo
    integer            wl_wait;
    reg                echo_seen;
    always @(posedge clk) begin
        if (!rst_n) begin
            loaded_key <= 20'hFFFFF; weight_ok <= 1'b0; wload_pending <= 1'b0; wl_wait <= 0; echo_seen <= 1'b0;
        end else begin
            if (need_reload) begin wload_pending <= 1'b1; weight_ok <= 1'b0; wl_wait <= 0; echo_seen <= 1'b0; end
            if (wload_pending) wl_wait <= wl_wait + 1;
            if (wload_pending && wload_done) echo_seen <= 1'b1;
            if (wload_pending && (wload_done || echo_seen) && (wl_wait >= wload_extra)) begin
                loaded_key <= disp_key; weight_ok <= 1'b1; wload_pending <= 1'b0;
            end
        end
    end

    // random garbage on the descriptor ports while disp_valid is low (the contract: latch on the first cycle of disp_valid)
    function [31:0] xs;
        input [31:0] s;
        reg [31:0] t;
        begin
            t = s;
            t = t ^ (t << 13);
            t = t ^ (t >> 17);
            t = t ^ (t << 5);
            xs = t;
        end
    endfunction
    always @(posedge clk) begin
        g0 <= xs(g0); g1 <= xs(g1 ^ 32'h1111_1111); g2 <= xs(g2 ^ 32'h2222_2222); g3 <= xs(g3 ^ 32'h3333_3333);
        g4 <= xs(g4 ^ 32'h4444_4444); g5 <= xs(g5 ^ 32'h5555_5555); g6 <= xs(g6 ^ 32'h6666_6666); g7 <= xs(g7 ^ 32'h7777_7777);
    end

    // presentation request (toggle handshake from the main thread), dispatch handshake, optional extended disp_valid
    reg                pres_tog, pres_seen;
    integer            pres_idx;
    reg                hs_done;
    integer            hold_cnt;
    integer            k_extra_hold;
    reg                k_decoy;
    integer            hs_cyc, pres_cyc;
    wire               pres_first = s_valid && !s_valid_q;
    initial begin
        s_valid = 1'b0; s_valid_q = 1'b0; s_row = {NODE_W{1'b0}}; pres_tog = 1'b0; pres_seen = 1'b0; pres_idx = 0;
        hs_done = 1'b0; hold_cnt = 0; k_extra_hold = 0; k_decoy = 1'b0; garbage_en = 1'b1; gate_mode = 1'b1;
        wload_extra = 0; hs_cyc = 0; pres_cyc = 0;
        g0 = 32'h1234_5678; g1 = 32'h2345_6789; g2 = 32'h3456_789A; g3 = 32'h456_789AB; g4 = 32'h56789ABC; g5 = 32'h6789ABCD;
        g6 = 32'h789ABCDE; g7 = 32'h89ABCDEF;
    end
    always @(posedge clk) begin
        s_valid_q <= s_valid;
        if (!rst_n) begin
            s_valid <= 1'b0; hs_done <= 1'b0; hold_cnt <= 0; pres_seen <= pres_tog;
        end else begin
            if (pres_tog != pres_seen) begin
                pres_seen <= pres_tog;
                s_row <= v_node[pres_idx];
                s_valid <= 1'b1;
                hs_done <= 1'b0;
                cur_node <= pres_idx[7:0];
                pres_cyc <= cyc + 1;
            end else if (s_valid && !hs_done) begin
                if (disp_ready && !layer_mismatch) begin
                    hs_done <= 1'b1;
                    hs_cyc <= cyc;
                    if (k_extra_hold == 0) s_valid <= 1'b0;
                    else begin
                        hold_cnt <= k_extra_hold;
                        if (k_decoy) s_row <= v_node[(cur_node + 1) % 84];
                    end
                end
            end else if (s_valid && hs_done) begin
                if (hold_cnt <= 1) s_valid <= 1'b0;
                else hold_cnt <= hold_cnt - 1;
            end
        end
    end

    // datapath reset generator: do_reset (main thread) and the trigger FSM request a reset of n cycles by toggling
    reg        rst_tog_main, rst_tog_trig, rst_seen_main, rst_seen_trig;
    integer    rst_len_main, rst_len_trig, rst_cnt;
    reg        abort_run;
    reg        was_rst;
    initial begin
        rst_n = 1'b0; rst_tog_main = 1'b0; rst_tog_trig = 1'b0; rst_seen_main = 1'b0; rst_seen_trig = 1'b0;
        rst_len_main = 0; rst_len_trig = 0; rst_cnt = 6; abort_run = 1'b0; was_rst = 1'b0;
    end
    always @(posedge clk) begin
        if (rst_tog_main != rst_seen_main) begin rst_seen_main <= rst_tog_main; rst_cnt <= rst_len_main; rst_n <= 1'b0; end
        else if (rst_tog_trig != rst_seen_trig) begin rst_seen_trig <= rst_tog_trig; rst_cnt <= rst_len_trig; rst_n <= 1'b0; end
        else if (rst_cnt > 0) begin rst_cnt <= rst_cnt - 1; rst_n <= 1'b0; end
        else rst_n <= 1'b1;
        if (!rst_n) abort_run <= 1'b1;
    end

    // main-thread helpers --------------------------------------------------------------------------------------
    wire quiescent_w = nx_idle && wl_idle && sl_idle && tw_idle && os_idle && nc_idle && !tc_active && par_setup_ready && !par_release_ready;
    integer nd_cnt, k_js_override;
    reg     fault_seen;
    reg     tb_hang;
    integer k_gap_min, k_gap_max, k_first_gap, node_timeout;
    reg     k_pulse_start;
    integer nodes_run_total;
    initial begin k_js_override = -1; nd_cnt = 0; fault_seen = 1'b0; tb_hang = 1'b0; k_gap_min = 2; k_gap_max = 6; k_first_gap = 40; node_timeout = 600000;
               k_pulse_start = 1'b1; nodes_run_total = 0; end

    task wait_clk;
        input integer n;
        begin repeat (n) @(posedge clk); end
    endtask

    // do_reset: datapath reset of n cycles (the whole environment is under dp reset), clears the abort flag afterwards
    task do_reset;
        input integer n;
        begin
            @(posedge clk);
            rst_len_main <= n;
            rst_tog_main <= ~rst_tog_main;
            repeat (3) @(posedge clk);
            while (!rst_n) @(posedge clk);
            repeat (2) @(posedge clk);
            abort_run <= 1'b0;
            @(posedge clk);
        end
    endtask

    task set_job;
        input integer model;
        input [15:0] frame;
        input integer start;
        begin
            job_model <= model[1:0];
            job_frame_id <= frame;
            job_start_node <= (k_js_override >= 0) ? k_js_override[7:0] : start[7:0];
            job_wrow_base <= v_model[model][MODEL_WROW_LO +: MODEL_WROW_W];
            job_wparam_base <= v_model[model][MODEL_WPARAM_LO +: MODEL_WPARAM_W];
        end
    endtask

    // run_node: st 0 ok, 1 fault, 2 timeout / protocol hang, 3 aborted by a reset
    task run_node;
        input integer n;
        input integer gap_override;     // -1 = random gap from k_gap_*
        output integer st;
        integer w, nd_before, gap;
        begin
            st = 0;
            gap = (gap_override >= 0) ? gap_override : (k_gap_min + ($urandom % (k_gap_max - k_gap_min + 1)));
            repeat (gap) @(posedge clk);
            w = 0;
            while (!quiescent_w && !abort_run && !fault_seen && w < 20000) begin @(posedge clk); w = w + 1; end
            if (abort_run) st = 3;
            else if (fault_seen) st = 1;
            else if (w >= 20000) begin `TBERR(("engine not quiescent (nx_idle %b wl %b sl %b tw %b os %b nc %b tc %b par_ready %b rel_ready %b) before dispatch of node %0d", nx_idle, wl_idle, sl_idle, tw_idle, os_idle, nc_idle, tc_active, par_setup_ready, par_release_ready, n)); st = 2; end
            if (st == 0) begin
                nd_before = nd_cnt;
                pres_idx = n;
                pres_tog <= ~pres_tog;
                @(posedge clk);
                @(posedge clk);
                w = 0;
                while (!hs_done && !abort_run && !fault_seen && w < 5000) begin @(posedge clk); w = w + 1; end
                if (abort_run) st = 3;
                else if (fault_seen) st = 1;
                else if (!hs_done) begin `TBERR(("dispatch handshake of node %0d never completed (disp_ready stayed low, layer_mismatch %b)", n, layer_mismatch)); st = 2; end
            end
            if (st == 0) begin
                w = 0;
                while (nd_cnt == nd_before && !abort_run && !fault_seen && !tb_hang && w < node_timeout) begin @(posedge clk); w = w + 1; end
                if (abort_run) st = 3;
                else if (fault_seen) st = 1;
                else if (tb_hang || w >= node_timeout) begin `TBERR(("node %0d did not complete (hang)", n)); st = 2; end
            end
            if (st == 0) begin
                w = 0;
                while (!output_retired && w < 100 && !abort_run && !fault_seen) begin @(posedge clk); w = w + 1; end
                if (abort_run) st = 3;
                else if (fault_seen) st = 1;
                else if (!output_retired) begin `TBERR(("node %0d: output_retired never rose after node_done", n)); st = 2; end
                else begin @(posedge clk); nodes_run_total = nodes_run_total + 1; end
            end
        end
    endtask

    // run_job: runs the next_node chain of a model from `start`; stop_after = node after which the job is abandoned (-1 none)
    task run_job;
        input integer model;
        input [15:0] frame;
        input integer start;
        input integer stop_after;
        output integer st;
        integer n, s2, first;
        begin
            set_job(model, frame, start);
            repeat (3) @(posedge clk);
            if (k_pulse_start) begin job_start <= 1'b1; @(posedge clk); job_start <= 1'b0; end
            st = 0; n = start; first = 1;
            while (n != 255 && st == 0) begin
                run_node(n, first ? k_first_gap : -1, s2);
                first = 0;
                if (s2 != 0) st = s2;
                else if (n == stop_after) n = 255;
                else n = v_node[n][NODE_NEXT_LO +: NODE_NEXT_W];
            end
        end
    endtask

    // ------------------------------------------------------------------------------------------------------------
    // M0: node context, set in the first cycle of disp_valid (the DUT latches the descriptor in that cycle)
    // ------------------------------------------------------------------------------------------------------------
    reg [NODEX_W-1:0] nxc;
    reg [NODE_W-1:0]  ndc;
    reg               node_active;
    integer           cmd_base_cur, ncmd_cur, unit_base_cur, nunit_cur, g_cur;
    reg [1:0]         cls_cur, kind_cur;
    reg [63:0]        lease_exp;
    reg [31:0]        corr_a_exp, corr_b_exp;
    always @(posedge clk) begin
        if (!rst_n) node_active <= 1'b0;
        else begin
            if (pres_first) begin
                node_active <= 1'b1;
                nxc <= v_nodex[cur_node];
                ndc <= v_node[cur_node];
                cmd_base_cur <= v_nodex[cur_node][NODEX_CMD_BASE_LO +: NODEX_CMD_BASE_W];
                ncmd_cur <= v_nodex[cur_node][NODEX_NCMD_LO +: NODEX_NCMD_W];
                unit_base_cur <= v_nodex[cur_node][NODEX_UNIT_BASE_LO +: NODEX_UNIT_BASE_W];
                nunit_cur <= v_nodex[cur_node][NODEX_NUNIT_LO +: NODEX_NUNIT_W];
                g_cur <= v_nodex[cur_node][NODEX_G_LO +: NODEX_G_W];
                cls_cur <= v_nodex[cur_node][NODEX_CLS_LO +: NODEX_CLS_W];
                kind_cur <= v_nodex[cur_node][NODEX_KIND_LO +: NODEX_KIND_W];
                lease_exp <= {32'h574C4541, 24'd0, cur_node};
                corr_a_exp <= {16'h5741, 8'h00, cur_node};
                corr_b_exp <= {16'h5742, 8'h00, cur_node};
            end
            if (node_done) node_active <= 1'b0;
        end
    end
    wire convlike_cur = (cls_cur == 2'd0) || (cls_cur == 2'd1);

    // field-name table of the 3,312-bit command (Addendum section 2 / 3), used to report a mismatch
    function integer cf_hi;
        input integer i;
        begin
            case (i)
                0: cf_hi = 3311; 1: cf_hi = 3299; 2: cf_hi = 3227; 3: cf_hi = 2939; 4: cf_hi = 2555; 5: cf_hi = 2523; 6: cf_hi = 2491;
                7: cf_hi = 2459; 8: cf_hi = 2447; 9: cf_hi = 2445; 10: cf_hi = 2436; 11: cf_hi = 2420; 12: cf_hi = 2404; 13: cf_hi = 2388;
                14: cf_hi = 2372; 15: cf_hi = 2356; 16: cf_hi = 2340; 17: cf_hi = 2324; 18: cf_hi = 2308; 19: cf_hi = 2220; 20: cf_hi = 2188;
                21: cf_hi = 2156; 22: cf_hi = 2092; 23: cf_hi = 2090; 24: cf_hi = 2058; 25: cf_hi = 2026; 26: cf_hi = 1994; 27: cf_hi = 1962;
                28: cf_hi = 1930; 29: cf_hi = 1898; 30: cf_hi = 1897; 31: cf_hi = 1896; 32: cf_hi = 1895; 33: cf_hi = 1894; 34: cf_hi = 1893;
                35: cf_hi = 1861; 36: cf_hi = 1859; 37: cf_hi = 1827; 38: cf_hi = 1763; 39: cf_hi = 1762; 40: cf_hi = 1746; 41: cf_hi = 1739;
                42: cf_hi = 1723; 43: cf_hi = 1713; 44: cf_hi = 1703; 45: cf_hi = 1671; 46: cf_hi = 1639; 47: cf_hi = 1575; 48: cf_hi = 1511;
                49: cf_hi = 1479; 50: cf_hi = 1447; 51: cf_hi = 1383; 52: cf_hi = 1127; 53: cf_hi = 871; 54: cf_hi = 615; 55: cf_hi = 614;
                56: cf_hi = 607; 57: cf_hi = 95; default: cf_hi = 63;
            endcase
        end
    endfunction
    function integer cf_lo;
        input integer i;
        begin
            case (i)
                0: cf_lo = 3300; 1: cf_lo = 3228; 2: cf_lo = 2940; 3: cf_lo = 2556; 4: cf_lo = 2524; 5: cf_lo = 2492; 6: cf_lo = 2460;
                7: cf_lo = 2448; 8: cf_lo = 2446; 9: cf_lo = 2437; 10: cf_lo = 2421; 11: cf_lo = 2405; 12: cf_lo = 2389; 13: cf_lo = 2373;
                14: cf_lo = 2357; 15: cf_lo = 2341; 16: cf_lo = 2325; 17: cf_lo = 2309; 18: cf_lo = 2293; 19: cf_lo = 2189; 20: cf_lo = 2157;
                21: cf_lo = 2093; 22: cf_lo = 2091; 23: cf_lo = 2059; 24: cf_lo = 2027; 25: cf_lo = 1995; 26: cf_lo = 1963; 27: cf_lo = 1931;
                28: cf_lo = 1899; 29: cf_lo = 1898; 30: cf_lo = 1897; 31: cf_lo = 1896; 32: cf_lo = 1895; 33: cf_lo = 1894; 34: cf_lo = 1862;
                35: cf_lo = 1860; 36: cf_lo = 1828; 37: cf_lo = 1764; 38: cf_lo = 1763; 39: cf_lo = 1747; 40: cf_lo = 1740; 41: cf_lo = 1724;
                42: cf_lo = 1714; 43: cf_lo = 1704; 44: cf_lo = 1672; 45: cf_lo = 1640; 46: cf_lo = 1576; 47: cf_lo = 1512; 48: cf_lo = 1480;
                49: cf_lo = 1448; 50: cf_lo = 1384; 51: cf_lo = 1128; 52: cf_lo = 872; 53: cf_lo = 616; 54: cf_lo = 615; 55: cf_lo = 608;
                56: cf_lo = 96; 57: cf_lo = 64; default: cf_lo = 0;
            endcase
        end
    endfunction
    function [8*20-1:0] cf_name;
        input integer i;
        begin
            case (i)
                0: cf_name = "relu"; 1: cf_name = "shift"; 2: cf_name = "multiplier"; 3: cf_name = "bias";
                4: cf_name = "d.drain_tag_base"; 5: cf_name = "d.destination_tag"; 6: cf_name = "d.context_tag"; 7: cf_name = "d.lane_mask";
                8: cf_name = "d.format"; 9: cf_name = "d.pixels"; 10: cf_name = "d.plane_elements"; 11: cf_name = "d.tile_w";
                12: cf_name = "d.tile_h"; 13: cf_name = "d.tile_x"; 14: cf_name = "d.tile_y"; 15: cf_name = "d.W"; 16: cf_name = "d.H";
                17: cf_name = "d.channel_base"; 18: cf_name = "d.channels"; 19: cf_name = "output_corr"; 20: cf_name = "output_claim";
                21: cf_name = "output_lease"; 22: cf_name = "output_format"; 23: cf_name = "destination_tag"; 24: cf_name = "context_tag";
                25: cf_name = "dense_src_tag_base"; 26: cf_name = "weight_tag_base"; 27: cf_name = "rq_tag_base"; 28: cf_name = "mac_tag_base";
                29: cf_name = "dense_packed_s1"; 30: cf_name = "ocr_edge8"; 31: cf_name = "stem_gray"; 32: cf_name = "dw_sw2";
                33: cf_name = "dw_sh2"; 34: cf_name = "source_tag_base"; 35: cf_name = "conv_kind"; 36: cf_name = "source_corr";
                37: cf_name = "source_generation"; 38: cf_name = "source_pool"; 39: cf_name = "last_k_mask"; 40: cf_name = "k_blocks";
                41: cf_name = "cin"; 42: cf_name = "weight_row_base"; 43: cf_name = "weight_rows"; 44: cf_name = "weight_corr_b";
                45: cf_name = "weight_corr_a"; 46: cf_name = "weight_lease"; 47: cf_name = "source_lease"; 48: cf_name = "release_tag";
                49: cf_name = "numeric_tag"; 50: cf_name = "numeric_lease"; 51: cf_name = "package_digest_c"; 52: cf_name = "package_digest_b";
                53: cf_name = "package_digest_a"; 54: cf_name = "reference_valid"; 55: cf_name = "reference_available";
                56: cf_name = "reference_bundle"; 57: cf_name = "plan_base"; default: cf_name = "job";
            endcase
        end
    endfunction
    integer rf_i, rf_n, rf_w;
    reg [3311:0] rf_m;
    reg [63:0] rf_g, rf_e, rf_k;
    task report_cmd_diff;
        input [3311:0] got;
        input [3311:0] expv;
        input integer gidx;
        begin
            rf_n = 0;
            for (rf_i = 0; rf_i < 59; rf_i = rf_i + 1) begin
                rf_w = cf_hi(rf_i) - cf_lo(rf_i) + 1;
                rf_m = ((3312'd1 << rf_w) - 3312'd1) << cf_lo(rf_i);
                if (((got ^ expv) & rf_m) !== 3312'd0) begin
                    if (rf_n < 6) begin
                        if (rf_w <= 64) begin
                            rf_k = (rf_w == 64) ? 64'hFFFF_FFFF_FFFF_FFFF : ((64'd1 << rf_w) - 64'd1);
                            rf_g = (got >> cf_lo(rf_i)) & {3248'd0, rf_k};
                            rf_e = (expv >> cf_lo(rf_i)) & {3248'd0, rf_k};
                            $display("      field %0s [%0d:%0d]: got %h expected %h", cf_name(rf_i), cf_hi(rf_i), cf_lo(rf_i), rf_g, rf_e);
                        end else
                            $display("      field %0s [%0d:%0d] differs (%0d bits)", cf_name(rf_i), cf_hi(rf_i), cf_lo(rf_i), rf_w);
                    end
                    rf_n = rf_n + 1;
                end
            end
            $display("      %0d field(s) differ (global command index %0d)", rf_n, gidx);
        end
    endtask

    // ------------------------------------------------------------------------------------------------------------
    // M1: command stream (par_setup_command) + parent handshake bookkeeping + timing requirements 2 / 3
    // ------------------------------------------------------------------------------------------------------------
    integer     done_cnt, rel_cnt;
    reg         rr_q, idle_q;
    integer     t_rr, t_idle, t_setup;
    integer     t_rr_arr [0:MAXU*2-1];
    integer     t_full_arr [0:MAXU*2-1];
    reg [63:0]  unit_gen [0:MAXU-1];
    integer     t_slpop [0:MAXU-1];
    integer     t_claimrsp [0:MAXU*2-1];
    integer     t_param_g [0:15];
    integer     t_wldone;
    integer     unit_cnt, slpop_cnt, claim_rsp_cnt, fill_cnt;
    reg [63:0]  run_gen;
    reg         run_pool;
    reg [63:0]  run_lease;
    reg         run_active;
    integer     run_ci;
    integer     max_dt_setup, max_dt_rel, stat_setup_chk, stat_rel_chk;
    integer     gidx_m1;
    reg [3311:0] exp_c, dif_c;
    reg [CMDX_W-1:0] cx;
    reg         r_m1, p_m1;
    integer     tmax, other_max, nsetup_total, i_m1;
    initial begin max_dt_setup = 0; max_dt_rel = 0; stat_setup_chk = 0; stat_rel_chk = 0; nsetup_total = 0; end
    always @(posedge clk) begin
        rr_q <= par_release_ready;
        idle_q <= par_setup_ready && !par_release_ready;
        if (!rst_n) begin
            done_cnt <= 0; rel_cnt <= 0; cmd_cnt <= 0; run_active <= 1'b0; t_idle <= 0; t_rr <= 0; fill_cnt <= 0;
        end else begin
            if (pres_first) begin cmd_cnt <= 0; done_cnt <= 0; rel_cnt <= 0; fill_cnt <= 0; end
            if (par_setup_ready && !par_release_ready && !idle_q) t_idle <= cyc;
            if (tc_fill_done) begin
                // region full: visible in the store one cycle later
                t_full_arr[fill_cnt] <= cyc + 1;
                fill_cnt <= fill_cnt + 1;
            end
            // ---- command accepted by the parent
            if (par_setup_valid && par_setup_ready && !par_release_ready) begin
                gidx_m1 = cmd_base_cur + cmd_cnt;
                checks = checks + 1;
                nsetup_total = nsetup_total + 1;
                if (!convlike_cur || cmd_cnt >= ncmd_cur) begin
                    `TBERR(("unexpected par_setup_valid: node %0d (class %0d) already issued %0d of %0d commands", cur_node, cls_cur, cmd_cnt, ncmd_cur))
                end else begin
                    exp_c = v_cmds[gidx_m1];
                    cx = v_cmdx[gidx_m1];
                    dif_c = (par_setup_command ^ exp_c) & ~gen_mask;
                    if (dif_c !== 3312'd0) begin
                        `TBERR(("command %0d of node %0d (tile %0d group %0d) differs from the reference patch (S5.6 + W15)", cmd_cnt, cur_node,
                                cx[CMDX_TILE_LO +: CMDX_TILE_W], cx[CMDX_G_LO +: CMDX_G_W]))
                        report_cmd_diff(par_setup_command, exp_c, gidx_m1);
                    end
                    // order / identity of the command
                    if (cx[CMDX_NODE_LO +: CMDX_NODE_W] !== cur_node || cx[CMDX_CI_LO +: CMDX_CI_W] !== cmd_cnt)
                        `TBERR(("vector index mismatch node %0d ci %0d", cx[CMDX_NODE_LO +: CMDX_NODE_W], cx[CMDX_CI_LO +: CMDX_CI_W]))
                    r_m1 = cx[CMDX_REGION_LO +: CMDX_REGION_W];
                    p_m1 = cx[CMDX_POOL_LO +: CMDX_POOL_W];
                    // wiring rules / binding checks the real tile controller would make (W3 / W4 / W5, S4.1 EXEC)
                    if (os_write_target !== {1'b0, r_m1}) `TBERR(("os_write_target %b != region %0d of command %0d", os_write_target, r_m1, cmd_cnt))
                    if (os_owner_bank_phase !== 2'd2) `TBERR(("setup with output-store bank phase %0d (not ACTIVE)", os_owner_bank_phase))
                    if (os_owner_region_phases[4*r_m1 +: 4] !== 4'd2) `TBERR(("setup with region %0d in phase %0d (not FILL): claim missing", r_m1, os_owner_region_phases[4*r_m1 +: 4]))
                    if ((r_m1 ? os_rtag1 : os_rtag0) !== par_setup_command[2188:2157]) `TBERR(("claimed tag %h != command output_claim %h", (r_m1 ? os_rtag1 : os_rtag0), par_setup_command[2188:2157]))
                    if ((r_m1 ? os_rdesc1 : os_rdesc0) !== par_setup_command[2555:2221]) `TBERR(("claimed descriptor differs from the command descriptor (output_binding match)"))
                    if (par_setup_command[2156:2093] !== os_bank_lease || par_setup_command[63:0] !== os_bank_job || par_setup_command[2220:2189] !== os_bank_corr)
                        `TBERR(("output bank identity (BANK_BIND) != command output lease/job/corr"))
                    if (wl_bank_state !== 3'd3) `TBERR(("setup with the weight bank in state %0d (not COMPUTE)", wl_bank_state))
                    if (par_setup_command[1671:1640] !== wl_bank_owner || par_setup_command[1703:1672] !== wl_bank_layer)
                        `TBERR(("weight tags of the command %h/%h != bank owner/layer %h/%h", par_setup_command[1671:1640], par_setup_command[1703:1672], wl_bank_owner, wl_bank_layer))
                    if (nx_weight_lease !== par_setup_command[1639:1576]) `TBERR(("nx_weight_lease %h != command weight_lease %h", nx_weight_lease, par_setup_command[1639:1576]))
                    if (!sl_pool_loaded[p_m1]) `TBERR(("setup while pool %0d is not loaded (unit %0d)", p_m1, cx[CMDX_UNIT_LO +: CMDX_UNIT_W]))
                    if ((p_m1 ? sl_pool_gen1 : sl_pool_gen0) !== par_setup_command[1827:1764])
                        `TBERR(("pool %0d generation %h != command source_generation %h", p_m1, (p_m1 ? sl_pool_gen1 : sl_pool_gen0), par_setup_command[1827:1764]))
                    if (cx[CMDX_UNIT_LO +: CMDX_UNIT_W] >= unit_cnt) `TBERR(("command %0d needs unit %0d but only %0d loads were requested", cmd_cnt, cx[CMDX_UNIT_LO +: CMDX_UNIT_W], unit_cnt))
                    else if (unit_gen[cx[CMDX_UNIT_LO +: CMDX_UNIT_W]] !== par_setup_command[1827:1764])
                        `TBERR(("command source_generation %h != generation %h of the load job of unit %0d", par_setup_command[1827:1764], unit_gen[cx[CMDX_UNIT_LO +: CMDX_UNIT_W]], cx[CMDX_UNIT_LO +: CMDX_UNIT_W]))
                    if (nx_ref_valid !== par_setup_command[615] || nx_ref_avail !== par_setup_command[614:608] || nx_ref_bundle !== par_setup_command[607:96])
                        `TBERR(("nx_ref_* != resolved reference of the template (W11)"))
                    if (exec_sel !== 2'd0 || wr_sel !== {1'b0, cls_cur == 2'd1}) `TBERR(("exec_sel %0d wr_sel %0d wrong for a %0s node", exec_sel, wr_sel, (cls_cur == 2'd1) ? "HEAD" : "S8 conv"))
                    if (!par_proof_valid) `TBERR(("par_proof_valid = 0 at setup"))
                    if (cx[CMDX_PLANE_WORDS_LO +: CMDX_PLANE_WORDS_W] != 0 && par_plane_words !== cx[CMDX_PLANE_WORDS_LO +: CMDX_PLANE_WORDS_W])
                        `TBERR(("par_plane_words %0d != %0d (th * words_row of the DENSE tile)", par_plane_words, cx[CMDX_PLANE_WORDS_LO +: CMDX_PLANE_WORDS_W]))
                    // timing requirement 3 (S3.3): next setup_valid <= 3 cycles after the parent returns to idle when the other prerequisites hold
                    other_max = t_wldone;
                    if (t_slpop[cx[CMDX_UNIT_LO +: CMDX_UNIT_W]] > other_max) other_max = t_slpop[cx[CMDX_UNIT_LO +: CMDX_UNIT_W]];
                    if (t_claimrsp[cmd_cnt] > other_max) other_max = t_claimrsp[cmd_cnt];
                    if (t_param_g[cx[CMDX_G_LO +: CMDX_G_W]] > other_max) other_max = t_param_g[cx[CMDX_G_LO +: CMDX_G_W]];
                    // a prerequisite popped in this very cycle (the DUT may consume it and set up the command combinationally)
                    if ((wl_done_valid && wl_done_ready) || (sl_done_valid && sl_done_ready) || (os_ctl_rsp_valid && os_ctl_rsp_ready)) other_max = cyc;
                    // measured only when the parent was the last prerequisite by a clear margin (all other prerequisites popped >= 4 cycles earlier)
                    if (cmd_cnt > 0 && t_idle >= other_max + 4) begin
                        stat_setup_chk = stat_setup_chk + 1;
                        if (cyc - t_idle > max_dt_setup) max_dt_setup = cyc - t_idle;
                        if (cyc - t_idle > 3) `TBERR(("timing S3.3: setup_valid %0d cycles after the parent returned to idle with all prerequisites ready (limit 3)", cyc - t_idle))
                    end
                    run_active <= 1'b1;
                    run_gen <= par_setup_command[1827:1764];
                    run_pool <= p_m1;
                    run_lease <= par_setup_command[1639:1576];
                    run_ci <= cmd_cnt;
                end
                cmd_cnt <= cmd_cnt + 1;
            end
            // ---- invariants while a command runs: pool flags / generation unchanged, weight lease stable
            if (run_active && tc_running) begin
                if (!sl_pool_loaded[run_pool] || (run_pool ? sl_pool_gen1 : sl_pool_gen0) !== run_gen)
                    `TBERR(("pool %0d flags / generation changed while command %0d runs", run_pool, run_ci))
                if (nx_weight_lease !== run_lease) `TBERR(("nx_weight_lease changed while command %0d runs", run_ci))
            end
            // ---- command done: release_ready level seen
            if (par_release_ready && !rr_q) begin
                t_rr <= cyc;
                t_rr_arr[done_cnt] <= cyc;
                done_cnt <= done_cnt + 1;
                if (done_cnt >= ncmd_cur && convlike_cur) `TBERR(("more commands completed (%0d) than commands of the node (%0d)", done_cnt + 1, ncmd_cur))
            end
            if (par_release_valid) begin
                checks = checks + 1;
                rel_cnt <= rel_cnt + 1;
                run_active <= 1'b0;
                // timing requirement 2: release_valid <= 2 cycles after release_ready rose
                stat_rel_chk = stat_rel_chk + 1;
                if (cyc - t_rr > max_dt_rel) max_dt_rel = cyc - t_rr;
                if (cyc - t_rr > 2) `TBERR(("timing S3.3: release_valid %0d cycles after release_ready (limit 2)", cyc - t_rr))
            end
        end
    end

    // ------------------------------------------------------------------------------------------------------------
    // M2: source-loader jobs, generation sequence, pool-free pulses
    // ------------------------------------------------------------------------------------------------------------
    reg [UNIT_W-1:0] ux;
    integer  gidx_u;
    reg      seq_valid;
    reg [31:0] last_seq;
    integer  pf_cnt [0:1];
    integer  pf_units [0:1];
    reg      start_pulse_seen;
    integer  nunit_total, nfree_total;
    integer  uu, lastc;
    initial begin seq_valid = 1'b0; nunit_total = 0; nfree_total = 0; end
    always @(posedge clk) begin
        if (!rst_n) begin
            unit_cnt <= 0; slpop_cnt <= 0; seq_valid <= 1'b0; pf_cnt[0] <= 0; pf_cnt[1] <= 0; start_pulse_seen <= 1'b0;
        end else begin
            if (pres_first) begin
                unit_cnt <= 0; slpop_cnt <= 0; pf_cnt[0] <= 0; pf_cnt[1] <= 0; start_pulse_seen <= 1'b0;
                for (uu = 0; uu < MAXU; uu = uu + 1) t_slpop[uu] <= -1;
            end
            // node-start pulse 2'b11 and per-unit pulses
            if (|sl_pool_free_pulse) begin
                nfree_total = nfree_total + 1;
                if (sl_pool_free_pulse == 2'b11 && !start_pulse_seen && unit_cnt == 0) begin
                    start_pulse_seen <= 1'b1;
                end else begin
                    // a per-unit pulse: pool p, k-th pulse of that pool -> unit 2k+p, valid after its last command completed
                    if (sl_pool_free_pulse == 2'b11) `TBERR(("sl_pool_free_pulse = 2'b11 more than once / not at node start (unit_cnt %0d)", unit_cnt))
                    else begin
                        uu = 2 * pf_cnt[sl_pool_free_pulse[1]] + sl_pool_free_pulse[1];
                        lastc = (kind_cur == 2'd1) ? uu : (uu * g_cur + g_cur - 1);
                        if (uu >= nunit_cur) `TBERR(("pool-free pulse %b for unit %0d but the node has only %0d load units", sl_pool_free_pulse, uu, nunit_cur))
                        else if (done_cnt <= lastc) `TBERR(("pool-free pulse %b for unit %0d before its last command %0d completed (done %0d)", sl_pool_free_pulse, uu, lastc, done_cnt))
                        checks = checks + 1;
                        pf_cnt[sl_pool_free_pulse[1]] <= pf_cnt[sl_pool_free_pulse[1]] + 1;
                    end
                end
            end
            if (sl_req_valid && sl_req_ready) begin
                checks = checks + 1;
                nunit_total = nunit_total + 1;
                gidx_u = unit_base_cur + unit_cnt;
                if (!convlike_cur || unit_cnt >= nunit_cur) begin
                    `TBERR(("unexpected source-loader job: node %0d class %0d, %0d jobs so far of %0d", cur_node, cls_cur, unit_cnt, nunit_cur))
                end else begin
                    ux = v_unit[gidx_u];
                    if (ux[UNIT_NODE_LO +: UNIT_NODE_W] !== cur_node || ux[UNIT_U_LO +: UNIT_U_W] !== unit_cnt) `TBERR(("unit vector index mismatch"))
                    if (sl_layout !== ux[UNIT_LAYOUT_LO +: UNIT_LAYOUT_W]) `TBERR(("unit %0d: sl_layout %0d != %0d", unit_cnt, sl_layout, ux[UNIT_LAYOUT_LO +: UNIT_LAYOUT_W]))
                    if (sl_pool !== ux[UNIT_POOL_LO +: UNIT_POOL_W]) `TBERR(("unit %0d: sl_pool %0d != %0d", unit_cnt, sl_pool, ux[UNIT_POOL_LO +: UNIT_POOL_W]))
                    if (sl_src_base !== ux[UNIT_SRC_LO +: UNIT_SRC_W]) `TBERR(("unit %0d: sl_src_base %h != %h", unit_cnt, sl_src_base, ux[UNIT_SRC_LO +: UNIT_SRC_W]))
                    if (sl_in_h !== ux[UNIT_IN_H_LO +: UNIT_IN_H_W] || sl_in_w !== ux[UNIT_IN_W_LO +: UNIT_IN_W_W])
                        `TBERR(("unit %0d: in_h/in_w %0d/%0d != %0d/%0d", unit_cnt, sl_in_h, sl_in_w, ux[UNIT_IN_H_LO +: UNIT_IN_H_W], ux[UNIT_IN_W_LO +: UNIT_IN_W_W]))
                    if (sl_cbase !== ux[UNIT_CBASE_LO +: UNIT_CBASE_W] || sl_nchan !== ux[UNIT_NCHAN_LO +: UNIT_NCHAN_W])
                        `TBERR(("unit %0d: cbase/nchan %0d/%0d != %0d/%0d", unit_cnt, sl_cbase, sl_nchan, ux[UNIT_CBASE_LO +: UNIT_CBASE_W], ux[UNIT_NCHAN_LO +: UNIT_NCHAN_W]))
                    if (sl_hp !== ux[UNIT_HP_LO +: UNIT_HP_W] || sl_wp !== ux[UNIT_WP_LO +: UNIT_WP_W])
                        `TBERR(("unit %0d: hp/wp %0d/%0d != %0d/%0d", unit_cnt, sl_hp, sl_wp, ux[UNIT_HP_LO +: UNIT_HP_W], ux[UNIT_WP_LO +: UNIT_WP_W]))
                    if (sl_oy !== ux[UNIT_OY_LO +: UNIT_OY_W] || sl_ox !== ux[UNIT_OX_LO +: UNIT_OX_W])
                        `TBERR(("unit %0d: oy/ox %0d/%0d != %0d/%0d (signed 16 bit)", unit_cnt, $signed(sl_oy), $signed(sl_ox), $signed(ux[UNIT_OY_LO +: UNIT_OY_W]), $signed(ux[UNIT_OX_LO +: UNIT_OX_W])))
                    if (!start_pulse_seen && unit_cnt == 0 && sl_pool_free_pulse != 2'b11) `TBERR(("first load job of the node issued before the node-start sl_pool_free_pulse 2'b11"))
                end
                // generation rule W15: {31'd0, load_seq, 1'b1}, +1 per load since the datapath reset
                if (sl_gen[0] !== 1'b1 || sl_gen[63:33] !== 31'd0) `TBERR(("sl_gen %h is not {31'd0, load_seq, 1'b1}", sl_gen))
                else begin
                    if (seq_valid && sl_gen[32:1] !== last_seq + 32'd1) `TBERR(("load sequence %0d does not follow %0d (+1 per load since the datapath reset)", sl_gen[32:1], last_seq))
                    if (!seq_valid && sl_gen[32:1] > 32'd1) `TBERR(("first load sequence after the datapath reset is %0d (expected 0 or 1)", sl_gen[32:1]))
                    seq_valid <= 1'b1;
                    last_seq <= sl_gen[32:1];
                end
                if (unit_cnt < MAXU) unit_gen[unit_cnt] <= sl_gen;
                unit_cnt <= unit_cnt + 1;
            end
            if (sl_done_valid && sl_done_ready) begin
                if (slpop_cnt < MAXU) t_slpop[slpop_cnt] <= cyc;
                slpop_cnt <= slpop_cnt + 1;
                checks = checks + 1;
                if (slpop_cnt >= unit_cnt) `TBERR(("sl_done popped without an outstanding load job"))
            end
        end
    end

    // ------------------------------------------------------------------------------------------------------------
    // M3: tensor-writer / head-writer jobs (S3.4), ordering after SEAL, timing requirement 5
    // ------------------------------------------------------------------------------------------------------------
    integer tw_cnt, twd_cnt, t_twd_last, tw_t0, ntw_total, v0_t;
    reg     tw_valid_q, tw_hs_q;
    integer gidx_t;
    reg [CMDX_W-1:0] tcx;
    reg [3311:0] te;
    integer t_seal_rsp [0:MAXU*2-1];
    integer seal_rsp_cnt;
    integer max_dt_tw, stat_tw_chk;
    initial begin ntw_total = 0; max_dt_tw = 0; stat_tw_chk = 0; end
    always @(posedge clk) begin
        tw_valid_q <= tw_req_valid;
        tw_hs_q <= tw_req_valid && tw_req_ready;
        if (!rst_n) begin
            tw_cnt <= 0; twd_cnt <= 0; t_twd_last <= 0; tw_t0 <= 0;
        end else begin
            if (pres_first) begin tw_cnt <= 0; twd_cnt <= 0; end
            if (tw_req_valid && (!tw_valid_q || tw_hs_q)) tw_t0 <= cyc;
            if (tw_req_valid && tw_req_ready) begin
                checks = checks + 1;
                ntw_total = ntw_total + 1;
                gidx_t = cmd_base_cur + tw_cnt;
                if (!convlike_cur || tw_cnt >= ncmd_cur) begin
                    `TBERR(("unexpected tensor-writer job %0d in node %0d (%0d commands)", tw_cnt, cur_node, ncmd_cur))
                end else begin
                    tcx = v_cmdx[gidx_t];
                    te = v_cmds[gidx_t];
                    if (tw_fmt !== tcx[CMDX_FMT_LO +: CMDX_FMT_W]) `TBERR(("tw job %0d: tw_fmt %b != %b", tw_cnt, tw_fmt, tcx[CMDX_FMT_LO +: CMDX_FMT_W]))
                    if (tw_region !== tcx[CMDX_REGION_LO +: CMDX_REGION_W]) `TBERR(("tw job %0d: tw_region %b != %b", tw_cnt, tw_region, tcx[CMDX_REGION_LO +: CMDX_REGION_W]))
                    if (tw_pixels !== tcx[CMDX_PIXELS_LO +: CMDX_PIXELS_W] || tw_th !== tcx[CMDX_TH_LO +: CMDX_TH_W] || tw_tw !== tcx[CMDX_TW_LO +: CMDX_TW_W])
                        `TBERR(("tw job %0d: pixels/th/tw %0d/%0d/%0d != %0d/%0d/%0d", tw_cnt, tw_pixels, tw_th, tw_tw, tcx[CMDX_PIXELS_LO +: CMDX_PIXELS_W], tcx[CMDX_TH_LO +: CMDX_TH_W], tcx[CMDX_TW_LO +: CMDX_TW_W]))
                    if (tw_ty !== tcx[CMDX_TY_LO +: CMDX_TY_W] || tw_tx !== tcx[CMDX_TX_LO +: CMDX_TX_W])
                        `TBERR(("tw job %0d: ty/tx %0d/%0d != %0d/%0d", tw_cnt, tw_ty, tw_tx, tcx[CMDX_TY_LO +: CMDX_TY_W], tcx[CMDX_TX_LO +: CMDX_TX_W]))
                    if (tw_H !== tcx[CMDX_H_LO +: CMDX_H_W] || tw_W !== tcx[CMDX_W_LO +: CMDX_W_W] || tw_C !== tcx[CMDX_C_LO +: CMDX_C_W])
                        `TBERR(("tw job %0d: H/W/C %0d/%0d/%0d != %0d/%0d/%0d", tw_cnt, tw_H, tw_W, tw_C, tcx[CMDX_H_LO +: CMDX_H_W], tcx[CMDX_W_LO +: CMDX_W_W], tcx[CMDX_C_LO +: CMDX_C_W]))
                    if (tw_group !== tcx[CMDX_G_LO +: CMDX_G_W] || tw_lane_mask !== tcx[CMDX_LANE_MASK_LO +: CMDX_LANE_MASK_W])
                        `TBERR(("tw job %0d: group/lane_mask %0d/%h != %0d/%h", tw_cnt, tw_group, tw_lane_mask, tcx[CMDX_G_LO +: CMDX_G_W], tcx[CMDX_LANE_MASK_LO +: CMDX_LANE_MASK_W]))
                    if (!tcx[CMDX_FMT_LO +: CMDX_FMT_W] && tw_dst_base !== tcx[CMDX_DST_LO +: CMDX_DST_W])
                        `TBERR(("tw job %0d: tw_dst_base %h != %h (HEAP_BASE + dst_page*4096)", tw_cnt, tw_dst_base, tcx[CMDX_DST_LO +: CMDX_DST_W]))
                    if (tw_claim_tag !== te[2188:2157] || tw_drain_tag_base !== te[2555:2524])
                        `TBERR(("tw job %0d: claim/drain tag %h/%h != %h/%h", tw_cnt, tw_claim_tag, tw_drain_tag_base, te[2188:2157], te[2555:2524]))
                    if (tw_id_lease !== te[2156:2093] || tw_id_job !== te[63:0] || tw_id_corr !== te[2220:2189])
                        `TBERR(("tw job %0d: store identity lease/job/corr differs from the command", tw_cnt))
                    if (tw_model !== job_model || tw_frame_id !== job_frame_id || tw_node !== cur_node)
                        `TBERR(("tw job %0d: model/frame/node %0d/%0d/%0d != %0d/%0d/%0d", tw_cnt, tw_model, tw_frame_id, tw_node, job_model, job_frame_id, cur_node))
                    if (tcx[CMDX_FMT_LO +: CMDX_FMT_W] && tw_hflags[1:0] !== tcx[CMDX_HFLAGS_LO +: CMDX_HFLAGS_W])
                        `TBERR(("tw job %0d: head flags %b != %b (bit0 LAST, bit1 FIRST)", tw_cnt, tw_hflags[1:0], tcx[CMDX_HFLAGS_LO +: CMDX_HFLAGS_W]))
                    if (wr_sel !== {1'b0, tcx[CMDX_FMT_LO +: CMDX_FMT_W]}) `TBERR(("wr_sel %0d at a %0s writer job", wr_sel, tcx[CMDX_FMT_LO +: CMDX_FMT_W] ? "HEAD" : "S8"))
                    // ordering: the command must be done and its region sealed
                    if (done_cnt <= tw_cnt) `TBERR(("writer job %0d issued before its command completed", tw_cnt))
                    if (seal_rsp_cnt <= tw_cnt) `TBERR(("writer job %0d issued before the SEAL reply of its region", tw_cnt))
                    else begin
                        stat_tw_chk = stat_tw_chk + 1;
                        v0_t = (!tw_valid_q || tw_hs_q) ? cyc : tw_t0;            // first valid cycle of this job (this cycle when it is accepted at once)
                        if (v0_t - t_seal_rsp[tw_cnt] > max_dt_tw) max_dt_tw = v0_t - t_seal_rsp[tw_cnt];
                        if (v0_t - t_seal_rsp[tw_cnt] > 3) `TBERR(("timing S3.3: writer job valid %0d cycles after the SEAL reply (limit 3)", v0_t - t_seal_rsp[tw_cnt]))
                    end
                end
                tw_cnt <= tw_cnt + 1;
            end
            if (tw_done_valid && tw_done_ready) begin
                checks = checks + 1;
                twd_cnt <= twd_cnt + 1;
                t_twd_last <= cyc;
                if (twd_cnt >= tw_cnt) `TBERR(("tw_done popped without an outstanding writer job"))
                if (tw_done_error && !probe_derr) `TBERR(("tw_done_error popped without an injected error"))
            end
        end
    end

    // ------------------------------------------------------------------------------------------------------------
    // M4: output-store control sequence (W12 / W16 / S4.1): BANK_BIND, CLAIM 0/1, then per command SEAL -> RETIRE -> RELEASE
    //     -> CLAIM(c+2), BANK_RELEASE; exact region / tag / descriptor / certificate; timing requirement 4
    // ------------------------------------------------------------------------------------------------------------
    reg        o_bound, o_final, o_bankrel_fired, o_bankrel_pop, o_bind_pop;
    integer    o_cinit, o_c, o_ph, ret_rsp_cnt, rel_rsp_cnt, claim_pop_n, nmin2, cidx_e, os_n_node;
    reg [1:0]  o_cmask;
    reg [2:0]  lf_op;
    integer    lf_idx;
    integer    t_os_pop_last, t_os_v0, t_wlrel_pop, t_ncd_pop, o_i;
    reg        os_valid_q, os_hs_q;
    reg [3311:0] oe;
    reg [CMDX_W-1:0] ocx;
    integer    max_dt_seal, stat_seal_chk, tmax_s, nos_total;
    integer    expu, stat_early_start, v0_s;
    localparam [2:0] OP_BIND = 3'd0, OP_CLAIM = 3'd1, OP_SEAL = 3'd2, OP_RETIRE = 3'd3, OP_RELEASE = 3'd4, OP_BANKREL = 3'd7;
    initial begin max_dt_seal = 0; stat_seal_chk = 0; nos_total = 0; stat_early_start = 0; end
    always @(posedge clk) begin
        os_valid_q <= os_ctl_valid;
        os_hs_q <= os_ctl_valid && os_ctl_ready;
        if (!rst_n) begin
            o_bound <= 1'b0; o_final <= 1'b0; o_bankrel_fired <= 1'b0; o_bankrel_pop <= 1'b0; o_bind_pop <= 1'b0;
            o_cinit <= 0; o_c <= 0; o_ph <= 0; o_cmask <= 2'b00; seal_rsp_cnt <= 0; ret_rsp_cnt <= 0; rel_rsp_cnt <= 0;
            claim_pop_n <= 0; claim_rsp_cnt <= 0; t_os_pop_last <= 0; t_os_v0 <= 0; os_n_node <= 0;
        end else begin
            if (pres_first) begin
                o_bound <= 1'b0; o_final <= 1'b0; o_bankrel_fired <= 1'b0; o_bankrel_pop <= 1'b0; o_bind_pop <= 1'b0;
                o_cinit <= 0; o_c <= 0; o_ph <= 0; o_cmask <= 2'b00; seal_rsp_cnt <= 0; ret_rsp_cnt <= 0; rel_rsp_cnt <= 0;
                claim_pop_n <= 0; claim_rsp_cnt <= 0; os_n_node <= 0;
                for (o_i = 0; o_i < MAXU * 2; o_i = o_i + 1) begin t_claimrsp[o_i] <= -1; t_seal_rsp[o_i] <= -1; end
            end
            if (os_ctl_valid && (!os_valid_q || os_hs_q)) t_os_v0 <= cyc;
            // ---------------- fire
            if (os_ctl_valid && os_ctl_ready) begin
                checks = checks + 1;
                nos_total = nos_total + 1;
                os_n_node <= os_n_node + 1;
                lf_op <= os_ctl_op;
                nmin2 = (ncmd_cur < 2) ? ncmd_cur : 2;
                if (!convlike_cur) begin
                    `TBERR(("store control op %0d in a node of class %0d (no store use)", os_ctl_op, cls_cur))
                end else begin
                    oe = v_cmds[cmd_base_cur];
                    if (os_id_lease !== oe[2156:2093] || os_id_job !== oe[63:0] || os_id_corr !== oe[2220:2189])
                        `TBERR(("store op %0d: bank identity lease/job/corr differs from the node's output identity", os_ctl_op))
                    case (os_ctl_op)
                        OP_BIND: begin
                            if (o_bound) `TBERR(("second BANK_BIND in the node"))
                            o_bound <= 1'b1;
                            lf_idx <= 0;
                        end
                        OP_CLAIM: begin
                            cidx_e = -1;
                            if (!o_bound) begin
                                `TBERR(("TILE_CLAIM before BANK_BIND"))
                            end else if (o_cinit < nmin2) begin
                                cidx_e = os_ctl_target[0];
                                if (os_ctl_target[1] || o_cmask[os_ctl_target[0]] || cidx_e >= ncmd_cur)
                                    `TBERR(("initial TILE_CLAIM target %0d illegal (claimed mask %b, commands %0d)", os_ctl_target, o_cmask, ncmd_cur))
                                else begin
                                    o_cmask[os_ctl_target[0]] <= 1'b1;
                                    o_cinit <= o_cinit + 1;
                                end
                            end else if (o_ph == 3 && !o_final) begin
                                cidx_e = o_c + 2;
                                o_c <= o_c + 1;
                                o_ph <= 0;
                                if (o_c + 1 >= ncmd_cur) o_final <= 1'b1;
                            end else begin
                                `TBERR(("unexpected TILE_CLAIM (initial %0d/%0d, phase %0d, command %0d)", o_cinit, nmin2, o_ph, o_c))
                            end
                            if (cidx_e >= 0 && cidx_e < ncmd_cur) begin
                                oe = v_cmds[cmd_base_cur + cidx_e];
                                if (os_ctl_target !== {1'b0, cidx_e[0]}) `TBERR(("claim of command %0d: target %0d != region %0d", cidx_e, os_ctl_target, cidx_e % 2))
                                if (os_ctl_descriptor !== oe[2555:2221]) begin
                                    `TBERR(("claim of command %0d: descriptor differs from the patched command descriptor", cidx_e))
                                    report_cmd_diff({756'd0, os_ctl_descriptor, 2221'd0}, {756'd0, oe[2555:2221], 2221'd0}, cmd_base_cur + cidx_e);
                                end
                                if (os_ctl_descriptor_tag !== oe[2188:2157]) `TBERR(("claim of command %0d: descriptor tag %h != claim tag %h", cidx_e, os_ctl_descriptor_tag, oe[2188:2157]))
                            end
                            lf_idx <= cidx_e;
                        end
                        OP_SEAL: begin
                            if (!(o_bound && o_cinit == nmin2 && o_ph == 0 && !o_final)) begin
                                `TBERR(("unexpected SEAL (bound %b initial claims %0d/%0d phase %0d final %b)", o_bound, o_cinit, nmin2, o_ph, o_final))
                            end else begin
                                oe = v_cmds[cmd_base_cur + o_c];
                                if (os_ctl_target !== {1'b0, o_c[0]}) `TBERR(("SEAL of command %0d: target %0d != region %0d", o_c, os_ctl_target, o_c % 2))
                                if (os_ctl_descriptor_tag !== oe[2188:2157]) `TBERR(("SEAL of command %0d: tag %h != %h", o_c, os_ctl_descriptor_tag, oe[2188:2157]))
                                if (done_cnt <= o_c) `TBERR(("SEAL of command %0d before the tile controller finished it", o_c))
                                // timing requirement 4: SEAL <= 3 cycles after done.  Applied when the retire engine is caught up: the store
                                // channel was idle for >= 3 cycles before done / region full (otherwise the SEAL legitimately queues behind the
                                // retire sequence of the previous command and its turn-around is not covered by the contract)
                                tmax_s = t_rr_arr[o_c];
                                if (t_full_arr[o_c] > tmax_s) tmax_s = t_full_arr[o_c];
                                v0_s = (!os_valid_q || os_hs_q) ? cyc : t_os_v0;      // first valid cycle of this op (this cycle when it fires at once)
                                if (t_os_pop_last + 3 <= tmax_s) begin
                                    stat_seal_chk = stat_seal_chk + 1;
                                    if (v0_s - tmax_s > max_dt_seal) max_dt_seal = v0_s - tmax_s;
                                    if (v0_s - tmax_s > 3) begin
                                        `TBERR(("timing S3.3: SEAL valid %0d cycles after done / region full with an idle store (limit 3)", v0_s - tmax_s))
                                        $display("      SEAL(c=%0d): valid first at %0d, done(release_ready) %0d, last store reply pop %0d, region full visible %0d, fire at %0d",
                                                 o_c, v0_s, t_rr_arr[o_c], t_os_pop_last, t_full_arr[o_c], cyc);
                                    end
                                end
                                o_ph <= 1;
                            end
                            lf_idx <= o_c;
                        end
                        OP_RETIRE: begin
                            if (!(o_ph == 1 && !o_final)) begin
                                `TBERR(("unexpected RETIRE (phase %0d)", o_ph))
                            end else begin
                                oe = v_cmds[cmd_base_cur + o_c];
                                ocx = v_cmdx[cmd_base_cur + o_c];
                                if (os_ctl_target !== {1'b0, o_c[0]}) `TBERR(("RETIRE of command %0d: target %0d", o_c, os_ctl_target))
                                if (os_ctl_descriptor_tag !== oe[2188:2157]) `TBERR(("RETIRE of command %0d: tag %h != %h", o_c, os_ctl_descriptor_tag, oe[2188:2157]))
                                if (os_ctl_backend_done !== 1'b1) `TBERR(("RETIRE of command %0d: backend_done = %b", o_c, os_ctl_backend_done))
                                expu = 0;
                                for (o_i = 0; o_i < 12; o_i = o_i + 1) expu = expu + ocx[CMDX_LANE_MASK_LO + o_i];
                                expu = expu * ocx[CMDX_PIXELS_LO +: CMDX_PIXELS_W] * (ocx[CMDX_FMT_LO +: CMDX_FMT_W] ? 4 : 1);
                                if (os_ctl_backend_useful_bytes !== expu) `TBERR(("RETIRE of command %0d: useful_bytes %0d != %0d (popcount(mask)*pixels*(fmt?4:1))", o_c, os_ctl_backend_useful_bytes, expu))
                                if (twd_cnt <= o_c) `TBERR(("RETIRE of command %0d before the writer completed (all acks)", o_c))
                                o_ph <= 2;
                            end
                            lf_idx <= o_c;
                        end
                        OP_RELEASE: begin
                            if (!(o_ph == 2 && !o_final)) begin
                                `TBERR(("unexpected RELEASE (phase %0d)", o_ph))
                            end else begin
                                oe = v_cmds[cmd_base_cur + o_c];
                                if (os_ctl_target !== {1'b0, o_c[0]}) `TBERR(("RELEASE of command %0d: target %0d", o_c, os_ctl_target))
                                if (os_ctl_descriptor_tag !== oe[2188:2157]) `TBERR(("RELEASE of command %0d: tag %h != %h", o_c, os_ctl_descriptor_tag, oe[2188:2157]))
                                if (o_c + 2 < ncmd_cur) o_ph <= 3;
                                else begin
                                    o_c <= o_c + 1;
                                    o_ph <= 0;
                                    if (o_c + 1 >= ncmd_cur) o_final <= 1'b1;
                                end
                            end
                            lf_idx <= o_c;
                        end
                        OP_BANKREL: begin
                            if (!o_final || o_bankrel_fired) `TBERR(("unexpected BANK_RELEASE (final %b fired %b, command %0d of %0d)", o_final, o_bankrel_fired, o_c, ncmd_cur))
                            else if (twd_cnt != ncmd_cur) `TBERR(("BANK_RELEASE before all writer jobs completed (%0d of %0d)", twd_cnt, ncmd_cur))
                            o_bankrel_fired <= 1'b1;
                            lf_idx <= 0;
                        end
                        default: `TBERR(("unexpected store control op %0d", os_ctl_op))
                    endcase
                end
            end
            // ---------------- reply pop
            if (os_ctl_rsp_valid && os_ctl_rsp_ready) begin
                checks = checks + 1;
                t_os_pop_last <= cyc;
                if (os_ctl_rsp_op !== lf_op) `TBERR(("store reply op %0d != op in flight %0d", os_ctl_rsp_op, lf_op))
                case (lf_op)
                    OP_BIND: o_bind_pop <= 1'b1;
                    OP_CLAIM: begin
                        claim_pop_n <= claim_pop_n + 1;
                        claim_rsp_cnt <= claim_rsp_cnt + 1;
                        if (lf_idx >= 0 && lf_idx < MAXU * 2) t_claimrsp[lf_idx] <= cyc;
                    end
                    OP_SEAL: begin
                        seal_rsp_cnt <= seal_rsp_cnt + 1;
                        if (lf_idx >= 0 && lf_idx < MAXU * 2) t_seal_rsp[lf_idx] <= cyc;
                    end
                    OP_RETIRE: ret_rsp_cnt <= ret_rsp_cnt + 1;
                    OP_RELEASE: rel_rsp_cnt <= rel_rsp_cnt + 1;
                    OP_BANKREL: o_bankrel_pop <= 1'b1;
                    default: ;
                endcase
            end
            // ---------------- the first command needs BIND and the initial claims completed
            if (par_setup_valid && par_setup_ready && !par_release_ready && cmd_cnt == 0 && convlike_cur) begin
                nmin2 = (ncmd_cur < 2) ? ncmd_cur : 2;
                if (!o_bind_pop) `TBERR(("first setup before the BANK_BIND reply"))
                // contract: S4.1 EXEC needs only the claim of the command's own region (checked through the region phase at setup);
                // W16 words it as 'both claims before command 0': recorded as an observation, not an error (contract ambiguity)
                if (claim_pop_n < nmin2) stat_early_start = stat_early_start + 1;
            end
        end
    end

    // ------------------------------------------------------------------------------------------------------------
    // M5: weight-loader requests (S3.1 / S4.1 WGT): LOAD_ARM first, PARAM_FETCH of groups 1..G-1, RELEASE after the last command
    // ------------------------------------------------------------------------------------------------------------
    integer wl_load_cnt, wl_rel_cnt, wl_param_cnt, wl_lastop, wl_lastg, wl_loadpop, wl_relpop, wl_dd, wl_gg, nwl_total;
    reg [NODEX_W-1:0] wnx;
    integer t_load_req;
    initial begin nwl_total = 0; end
    always @(posedge clk) begin
        if (!rst_n) begin
            wl_load_cnt <= 0; wl_rel_cnt <= 0; wl_param_cnt <= 0; wl_lastop <= -1; wl_lastg <= 0; wl_loadpop <= 0; wl_relpop <= 0;
            t_wldone <= -1; t_wlrel_pop <= 0;
        end else begin
            if (pres_first) begin
                wl_load_cnt <= 0; wl_rel_cnt <= 0; wl_param_cnt <= 0; wl_lastop <= -1; wl_loadpop <= 0; wl_relpop <= 0; t_wldone <= -1;
                for (wl_gg = 0; wl_gg < 16; wl_gg = wl_gg + 1) t_param_g[wl_gg] <= -1;
            end
            if (wl_req_valid && wl_req_ready) begin
                checks = checks + 1;
                nwl_total = nwl_total + 1;
                wnx = v_nodex[cur_node];
                wl_lastop <= wl_req_op;
                case (wl_req_op)
                    2'd0: begin
                        t_load_req <= cyc;
                        wl_load_cnt <= wl_load_cnt + 1;
                        if (!convlike_cur) `TBERR(("LOAD_ARM for a node of class %0d (no weights)", cls_cur))
                        else begin
                            if (wl_load_cnt != 0) `TBERR(("second LOAD_ARM in the node"))
                            if (cmd_cnt != 0) `TBERR(("LOAD_ARM after the first command was issued"))
                            if (wl_req_row0 !== wnx[NODEX_ROW0_LO +: NODEX_ROW0_W]) `TBERR(("LOAD_ARM row0 %0d != WROW_BASE + weight_row_base = %0d", wl_req_row0, wnx[NODEX_ROW0_LO +: NODEX_ROW0_W]))
                            if (wl_req_rows !== wnx[NODEX_ROWS_LO +: NODEX_ROWS_W]) `TBERR(("LOAD_ARM rows %0d != G*K = %0d", wl_req_rows, wnx[NODEX_ROWS_LO +: NODEX_ROWS_W]))
                            if (wl_req_owner !== corr_a_exp || wl_req_layer !== corr_b_exp) `TBERR(("LOAD_ARM tags owner/layer %h/%h != corr_a/corr_b %h/%h (W15)", wl_req_owner, wl_req_layer, corr_a_exp, corr_b_exp))
                        end
                    end
                    2'd1: begin
                        wl_rel_cnt <= wl_rel_cnt + 1;
                        if (!convlike_cur) `TBERR(("weight RELEASE for a node of class %0d", cls_cur))
                        else begin
                            if (wl_rel_cnt != 0) `TBERR(("second weight RELEASE in the node"))
                            if (wl_loadpop == 0) `TBERR(("weight RELEASE before the LOAD_ARM completed"))
                            if (done_cnt != ncmd_cur) `TBERR(("weight RELEASE before the last command completed (%0d of %0d)", done_cnt, ncmd_cur))
                            if (wl_req_owner !== corr_a_exp || wl_req_layer !== corr_b_exp) `TBERR(("RELEASE tags owner/layer %h/%h != %h/%h", wl_req_owner, wl_req_layer, corr_a_exp, corr_b_exp))
                        end
                    end
                    2'd2: begin
                        wl_param_cnt <= wl_param_cnt + 1;
                        if (!convlike_cur) `TBERR(("PARAM_FETCH for a node of class %0d", cls_cur))
                        else begin
                            wl_dd = wl_req_paddr - wnx[NODEX_PARAM_ADDR_LO +: NODEX_PARAM_ADDR_W];
                            wl_gg = wl_dd / 144;
                            wl_lastg <= wl_gg;
                            if (wl_dd < 0 || (wl_dd % 144) != 0 || wl_gg >= g_cur)
                                `TBERR(("PARAM_FETCH address %h is not the record of any group of the node (group-0 record at %h, G=%0d)", wl_req_paddr, wnx[NODEX_PARAM_ADDR_LO +: NODEX_PARAM_ADDR_W], g_cur))
                            if (wl_load_cnt != 1 || wl_rel_cnt != 0) `TBERR(("PARAM_FETCH outside LOAD_ARM..RELEASE (load %0d release %0d)", wl_load_cnt, wl_rel_cnt))
                        end
                    end
                    default: `TBERR(("unknown weight-loader op %0d", wl_req_op))
                endcase
            end
            if (wl_done_valid && wl_done_ready) begin
                checks = checks + 1;
                if (wl_lastop == 0) begin wl_loadpop <= wl_loadpop + 1; t_wldone <= cyc; end
                else if (wl_lastop == 1) begin wl_relpop <= wl_relpop + 1; t_wlrel_pop <= cyc; end
                else if (wl_lastop == 2) begin if (wl_lastg >= 0 && wl_lastg < 16) t_param_g[wl_lastg] <= cyc; end
                if (wl_done_error && !probe_derr) `TBERR(("wl_done_error popped without an injected error"))
            end
        end
    end

    // ------------------------------------------------------------------------------------------------------------
    // M6: non-conv hand-off (S1.7): fields, LIF frame configuration, warm / cold state flag
    // ------------------------------------------------------------------------------------------------------------
    integer nc_cnt, ncd_cnt, nnc_total, n_lif_cold, n_lif_warm;
    reg     nc_start_q;
    reg [3:0] lif_warm;
    reg [NODEX_W-1:0] cnx;
    reg [NODE_W-1:0]  cnd;
    initial begin nnc_total = 0; n_lif_cold = 0; n_lif_warm = 0; end
    always @(posedge clk) begin
        nc_start_q <= nc_start;
        if (!rst_n) begin
            nc_cnt <= 0; ncd_cnt <= 0; lif_warm <= 4'd0; t_ncd_pop <= 0;
        end else begin
            if (pres_first) begin nc_cnt <= 0; ncd_cnt <= 0; end
            if (nc_start) begin
                checks = checks + 1;
                nnc_total = nnc_total + 1;
                nc_cnt <= nc_cnt + 1;
                cnx = nxc;
                cnd = ndc;
                if (convlike_cur) `TBERR(("nc_start in a conv-like node %0d", cur_node))
                if (nc_start_q) `TBERR(("nc_start held for more than one cycle"))
                if (nc_cnt != 0) `TBERR(("second nc_start in the node"))
                if (nc_node !== cur_node || nc_op !== cnd[NODE_OP_LO +: NODE_OP_W] || nc_profile !== cnd[NODE_PROFILE_LO +: NODE_PROFILE_W] || nc_flags !== cnd[NODE_FLAGS_LO +: NODE_FLAGS_W])
                    `TBERR(("nc_node/op/profile/flags %0d/%0d/%0d/%h != %0d/%0d/%0d/%h", nc_node, nc_op, nc_profile, nc_flags, cur_node, cnd[NODE_OP_LO +: NODE_OP_W], cnd[NODE_PROFILE_LO +: NODE_PROFILE_W], cnd[NODE_FLAGS_LO +: NODE_FLAGS_W]))
                if (nc_c !== cnd[NODE_C_LO +: NODE_C_W] || nc_h !== cnd[NODE_H_LO +: NODE_H_W] || nc_w !== cnd[NODE_W_LO +: NODE_W_W])
                    `TBERR(("nc_c/h/w %0d/%0d/%0d != %0d/%0d/%0d", nc_c, nc_h, nc_w, cnd[NODE_C_LO +: NODE_C_W], cnd[NODE_H_LO +: NODE_H_W], cnd[NODE_W_LO +: NODE_W_W]))
                if (cnx[NODEX_NC_GEOM_LO +: NODEX_NC_GEOM_W] && (nc_cin !== cnx[NODEX_NC_CIN_LO +: NODEX_NC_CIN_W] || nc_in_h !== cnx[NODEX_NC_IN_H_LO +: NODEX_NC_IN_H_W] || nc_in_w !== cnx[NODEX_NC_IN_W_LO +: NODEX_NC_IN_W_W]))
                    `TBERR(("nc_cin/in_h/in_w %0d/%0d/%0d != %0d/%0d/%0d", nc_cin, nc_in_h, nc_in_w, cnx[NODEX_NC_CIN_LO +: NODEX_NC_CIN_W], cnx[NODEX_NC_IN_H_LO +: NODEX_NC_IN_H_W], cnx[NODEX_NC_IN_W_LO +: NODEX_NC_IN_W_W]))
                if (nc_src_a_base !== cnx[NODEX_SRC_A_LO +: NODEX_SRC_A_W]) `TBERR(("nc_src_a_base %h != %h (page of dep_node_a)", nc_src_a_base, cnx[NODEX_SRC_A_LO +: NODEX_SRC_A_W]))
                if (cnd[NODE_DEP_B_LO +: NODE_DEP_B_W] != 8'hFF && nc_src_b_base !== cnx[NODEX_SRC_B_LO +: NODEX_SRC_B_W]) `TBERR(("nc_src_b_base %h != %h (page of dep_node_b)", nc_src_b_base, cnx[NODEX_SRC_B_LO +: NODEX_SRC_B_W]))
                if (nc_dst_base !== cnx[NODEX_DST_LO +: NODEX_DST_W]) `TBERR(("nc_dst_base %h != %h (HEAP_BASE + dst_page*4096)", nc_dst_base, cnx[NODEX_DST_LO +: NODEX_DST_W]))
                if (nc_param_w0 !== cnd[NODE_PW0_LO +: NODE_PW0_W] || nc_param_w1 !== cnd[NODE_PW1_LO +: NODE_PW1_W] || nc_param_w2 !== cnd[NODE_PW2_LO +: NODE_PW2_W] || nc_param_w3 !== cnd[NODE_PW3_LO +: NODE_PW3_W])
                    `TBERR(("nc_param_w0..3 differ from the parameter words (ADD: CR-P0-14 M/SH)"))
                if (nc_model !== job_model || nc_frame_id !== job_frame_id) `TBERR(("nc_model/frame_id %0d/%0d != %0d/%0d", nc_model, nc_frame_id, job_model, job_frame_id))
                if (exec_sel !== ((cls_cur == 2'd3) ? 2'd2 : 2'd1) || wr_sel !== ((cls_cur == 2'd3) ? 2'd3 : 2'd2))
                    `TBERR(("exec_sel/wr_sel %0d/%0d for a %0s node (expected %0d/%0d)", exec_sel, wr_sel, (cls_cur == 2'd3) ? "LIF" : "non-conv", (cls_cur == 2'd3) ? 2 : 1, (cls_cur == 2'd3) ? 3 : 2))
                if (cls_cur == 2'd3) begin
                    if (nc_frame_cfg !== v_frame[cur_node]) `TBERR(("nc_frame_cfg differs from the frame section of the record of node %0d", cur_node))
                    if (lif_warm[job_model]) n_lif_warm = n_lif_warm + 1; else n_lif_cold = n_lif_cold + 1;
                    if (nc_state_valid !== lif_warm[job_model]) `TBERR(("nc_state_valid %b != %b (LIF state of model %0d is %0s)", nc_state_valid, lif_warm[job_model], job_model, lif_warm[job_model] ? "warm" : "cold"))
                end
            end
            if (nc_done_valid && nc_done_ready) begin
                checks = checks + 1;
                ncd_cnt <= ncd_cnt + 1;
                t_ncd_pop <= cyc;
                if (cls_cur == 2'd3) lif_warm[job_model] <= 1'b1;
                if (ncd_cnt >= nc_cnt) `TBERR(("nc_done popped without an outstanding non-conv job"))
            end
        end
    end

    // ------------------------------------------------------------------------------------------------------------
    // M7: node_done / output_retired / perf counter / dispatch handshake / wload echo / nx_idle
    // ------------------------------------------------------------------------------------------------------------
    reg      nd_seen_node, wl_req_q, disp_ready_q, dr_seen, perf_due, nd_hold;
    integer  nd_cyc, dr_t0, or_t0, perf_dl, meas_l, meas_h, tlast_m7, perf_n_node, max_dt_nd, stat_nd_chk, nnode_done_total;
    reg      idle_after_nd;
    initial begin max_dt_nd = 0; stat_nd_chk = 0; nnode_done_total = 0; end
    always @(posedge clk) begin
        wl_req_q <= wload_req;
        disp_ready_q <= disp_ready;
        if (!rst_n) begin
            nd_seen_node <= 1'b1; dr_seen <= 1'b1; perf_due <= 1'b0; perf_n_node <= 0; nd_cyc <= 0; dr_t0 <= 0; or_t0 <= 0; idle_after_nd <= 1'b0; nd_hold <= 1'b0;
        end else begin
            // ---- wload echo (S1.4): registered echo, one cycle after wload_req
            if (wload_done !== wl_req_q) `TBERR(("wload_done %b is not the registered echo of wload_req (%b one cycle earlier)", wload_done, wl_req_q))
            // ---- dispatch: ready is a level once raised; high within 3 cycles of the first disp_valid cycle
            if (s_valid_q && s_valid && disp_ready_q && !disp_ready) `TBERR(("disp_ready dropped while disp_valid is still high (contract: held as a level until disp_valid falls)"))
            if (pres_first) begin dr_seen <= 1'b0; dr_t0 <= cyc; nd_seen_node <= 1'b0; nd_hold <= 1'b0; or_t0 <= cyc; perf_n_node <= 0; idle_after_nd <= 1'b0; end
            if (s_valid && disp_ready) dr_seen <= 1'b1;
            if (s_valid && !dr_seen && !disp_ready && cyc == dr_t0 + 3 && !pres_first) begin
                `TBERR(("timing S3.3: disp_ready still low 3 cycles after the first disp_valid cycle"))
            end
            // ---- nx_idle: low while a node is active
            if (node_active && !nd_seen_node && nx_idle && cyc > dr_t0 + 1 && !fault_seen) `TBERR(("nx_idle = 1 while node %0d is being executed", cur_node))
            // ---- nx_idle returns to 1 after node_done (engine_quiescent term: S_OWNER of the next node waits for it)
            if (nd_hold && cyc == nd_cyc + 40 && !nx_idle && !fault_seen) `TBERR(("nx_idle still 0 forty cycles after node_done"))
            // ---- output_retired: low from the dispatch latch until node_done, high with node_done until the next dispatch
            if (node_active && !nd_seen_node && cyc > or_t0 + 2 && output_retired && !node_done) `TBERR(("output_retired = 1 before node_done of node %0d", cur_node))
            if (nd_hold && cyc >= nd_cyc + 2 && !output_retired && !fault_seen && rst_n) `TBERR(("output_retired did not rise / stay high after node_done"))
            // ---- node_done
            if (node_done) begin
                checks = checks + 1;
                nnode_done_total = nnode_done_total + 1;
                nd_cnt <= nd_cnt + 1;
                nd_seen_node <= 1'b1;
                nd_hold <= 1'b1;
                nd_cyc <= cyc;
                perf_due <= 1'b1;
                perf_dl <= cyc + 3;
                if (!node_active) `TBERR(("node_done without an active node"))
                if (nd_seen_node) `TBERR(("second node_done for node %0d", cur_node))
                if (s_valid) `TBERR(("node_done raised while disp_valid is still high (contract: only after disp_valid fell)"))
                if (fault_seen) `TBERR(("node_done after node_fault"))
                if (convlike_cur) begin
                    if (cmd_cnt != ncmd_cur) `TBERR(("node_done after %0d of %0d commands", cmd_cnt, ncmd_cur))
                    if (done_cnt != ncmd_cur || rel_cnt != ncmd_cur) `TBERR(("node_done: commands done %0d released %0d of %0d", done_cnt, rel_cnt, ncmd_cur))
                    if (unit_cnt != nunit_cur) `TBERR(("node_done after %0d of %0d source loads", unit_cnt, nunit_cur))
                    if (slpop_cnt != nunit_cur) `TBERR(("node_done with %0d of %0d source-load completions popped", slpop_cnt, nunit_cur))
                    if (tw_cnt != ncmd_cur || twd_cnt != ncmd_cur) `TBERR(("node_done: writer jobs %0d done %0d of %0d (all acks must precede node_done)", tw_cnt, twd_cnt, ncmd_cur))
                    if (!o_bankrel_pop) `TBERR(("node_done before the BANK_RELEASE reply"))
                    if (ret_rsp_cnt != ncmd_cur || rel_rsp_cnt != ncmd_cur || seal_rsp_cnt != ncmd_cur) `TBERR(("node_done: SEAL/RETIRE/RELEASE replies %0d/%0d/%0d of %0d", seal_rsp_cnt, ret_rsp_cnt, rel_rsp_cnt, ncmd_cur))
                    if (wl_load_cnt != 1 || wl_rel_cnt != 1 || wl_relpop != 1) `TBERR(("node_done: weight LOAD_ARM %0d RELEASE %0d (popped %0d)", wl_load_cnt, wl_rel_cnt, wl_relpop))
                    if (pf_cnt[0] + pf_cnt[1] != nunit_cur) `TBERR(("node_done: %0d per-unit sl_pool_free_pulse for %0d units", pf_cnt[0] + pf_cnt[1], nunit_cur))
                    tlast_m7 = t_twd_last;
                    if (t_os_pop_last > tlast_m7) tlast_m7 = t_os_pop_last;
                    if (t_wlrel_pop > tlast_m7) tlast_m7 = t_wlrel_pop;
                    stat_nd_chk = stat_nd_chk + 1;
                    if (cyc - tlast_m7 > max_dt_nd) max_dt_nd = cyc - tlast_m7;
                    if (cyc - tlast_m7 > 40) `TBERR(("timing S3.3: node_done %0d cycles after the last write ack / RELEASE (limit 40)", cyc - tlast_m7))
                end else begin
                    if (nc_cnt != 1 || ncd_cnt != 1) `TBERR(("node_done: non-conv started %0d done %0d (expected 1/1)", nc_cnt, ncd_cnt))
                    if (cyc - t_ncd_pop > 40) `TBERR(("timing S3.3: node_done %0d cycles after the executor done (limit 40)", cyc - t_ncd_pop))
                    if (cmd_cnt != 0 || unit_cnt != 0 || tw_cnt != 0 || wl_load_cnt != 0) `TBERR(("non-conv node %0d used the conv path (cmd %0d unit %0d tw %0d wl %0d)", cur_node, cmd_cnt, unit_cnt, tw_cnt, wl_load_cnt))
                end
            end
            // ---- perf counter (R-EX-10): one pulse per node with node id and dispatch-to-node_done cycles
            if (perf_valid) begin
                checks = checks + 1;
                perf_n_node <= perf_n_node + 1;
                if (!perf_due && !node_done) `TBERR(("perf_valid without a preceding node_done"))
                if (perf_node !== cur_node) `TBERR(("perf_node %0d != %0d", perf_node, cur_node))
                meas_l = cyc - pres_cyc;
                meas_h = cyc - hs_cyc;
                if (!((perf_cycles >= meas_l - 4 && perf_cycles <= meas_l + 4) || (perf_cycles >= meas_h - 4 && perf_cycles <= meas_h + 4)))
                    `TBERR(("perf_cycles %0d is neither the dispatch-latch (%0d) nor the dispatch-handshake (%0d) to node_done time (+-4)", perf_cycles, meas_l, meas_h))
                perf_due <= 1'b0;
                if (perf_n_node != 0) `TBERR(("second perf_valid for node %0d", cur_node))
            end
            if (perf_due && cyc > perf_dl && !perf_valid) begin
                `TBERR(("perf_valid never pulsed after node_done of node %0d", cur_node))
                perf_due <= 1'b0;
            end
        end
    end

    // ------------------------------------------------------------------------------------------------------------
    // M8: fault handling: cause code, the job stops within 8 cycles, requests stop, sticky level, guard flag
    // ------------------------------------------------------------------------------------------------------------
    reg        exp_fault_en;
    reg [7:0]  exp_fault_code, exp_fault_alt;
    wire       fin = canon_fault | rl_fault | par_fault | wl_fault | sl_fault | tw_fault | nc_fault;
    reg        fin_seen, nf_q;
    reg [7:0]  fcode_q;
    integer    fin_cyc, fault_cyc, stat_fault_chk, max_dt_fault, nfault_total;
    reg        quiet_reported, guard_seen, guard_reported;
    integer    guard_cyc;
    wire       any_req_valid = rl_req_valid | par_setup_valid | par_release_valid | wl_req_valid | sl_req_valid | os_ctl_valid | tw_req_valid | nc_start;
    initial begin exp_fault_en = 1'b0; exp_fault_code = 8'h00; exp_fault_alt = 8'hFF; stat_fault_chk = 0; max_dt_fault = 0; nfault_total = 0; end
    always @(posedge clk) begin
        nf_q <= node_fault;
        if (!rst_n) begin
            fault_seen <= 1'b0; fin_seen <= 1'b0; quiet_reported <= 1'b0; fin_cyc <= 0; fault_cyc <= 0; guard_seen <= 1'b0; guard_reported <= 1'b0; guard_cyc <= 0;
        end else begin
            if (fin && !fin_seen) begin fin_seen <= 1'b1; fin_cyc <= cyc; end
            if (node_fault && !nf_q) begin
                fault_seen <= 1'b1;
                fault_cyc <= cyc;
                fcode_q <= node_fault_code;
                nfault_total = nfault_total + 1;
                if (!exp_fault_en) begin
                    `TBERR(("unexpected node_fault (code %h) in node %0d", node_fault_code, cur_node))
                end else begin
                    checks = checks + 1;
                    stat_fault_chk = stat_fault_chk + 1;
                    if (node_fault_code !== exp_fault_code && node_fault_code !== exp_fault_alt)
                        `TBERR(("node_fault_code %h != expected %h", node_fault_code, exp_fault_code))
                    if (fin_seen) begin
                        if (cyc - fin_cyc > max_dt_fault) max_dt_fault = cyc - fin_cyc;
                        if (cyc - fin_cyc > 8) `TBERR(("job stopped %0d cycles after the child fault (limit 8)", cyc - fin_cyc))
                    end
                end
            end
            if (nf_q && !node_fault) `TBERR(("node_fault dropped without a datapath reset"))
            if (fault_seen && node_fault && node_fault_code !== fcode_q) `TBERR(("node_fault_code changed after the first fault (%h -> %h)", fcode_q, node_fault_code))
            if (fin_seen && !fault_seen && cyc > fin_cyc + 8 && exp_fault_en && !quiet_reported) begin
                `TBERR(("node_fault did not rise within 8 cycles of the child fault"))
                quiet_reported <= 1'b1;
            end
            if (((fin_seen && cyc > fin_cyc + 8) || (fault_seen && cyc > fault_cyc + 8)) && any_req_valid && !quiet_reported) begin
                `TBERR(("a request valid is still asserted %0d cycles after the fault (job must stop)", cyc - (fin_seen ? fin_cyc : fault_cyc)))
                quiet_reported <= 1'b1;
            end
            if (nx_guard_any && !guard_seen) begin guard_seen <= 1'b1; guard_cyc <= cyc; end
            if (guard_seen && !fin_seen && !fault_seen && !node_fault && cyc > guard_cyc + 3 && !guard_reported) begin
                `TBERR(("nx_guard_any = 1 without any fault (no child fault, no node_fault within 3 cycles)"))
                guard_reported <= 1'b1;
            end
            if (fin_seen && cyc > fin_cyc + 4 && !nx_guard_any && !quiet_reported) begin
                `TBERR(("nx_guard_any did not rise within 4 cycles of the child fault"))
                quiet_reported <= 1'b1;
            end
        end
    end

    // ------------------------------------------------------------------------------------------------------------
    // M9: engine_progress rule (S1.4): a pulse for every unit of real work, no synthetic pulses
    // ------------------------------------------------------------------------------------------------------------
    wire child_prog = wl_progress | sl_progress | tw_progress | nc_progress;
    wire own_ev = (par_setup_valid && par_setup_ready) | par_release_valid | (os_ctl_valid && os_ctl_ready);
    wire other_ev = (rl_req_valid && rl_req_ready) | (rl_bundle_valid && rl_bundle_ready) | (wl_req_valid && wl_req_ready) | (wl_done_valid && wl_done_ready) |
                    (sl_req_valid && sl_req_ready) | (sl_done_valid && sl_done_ready) | (|sl_pool_free_pulse) | (os_ctl_rsp_valid && os_ctl_rsp_ready) |
                    (tw_req_valid && tw_req_ready) | (tw_done_valid && tw_done_ready) | nc_start | (nc_done_valid && nc_done_ready) | node_done | job_start |
                    wload_req | wload_done | (s_valid && disp_ready) | par_done_rise | tc_fill_done | rl_beat_pulse | perf_valid | fin | pres_first;
    reg        prog_pend;
    integer    prog_dl, last_ev, nprog_total, nprog_fwd;
    reg        prog_reported;
    initial begin nprog_total = 0; nprog_fwd = 0; end
    always @(posedge clk) begin
        if (!rst_n) begin prog_pend <= 1'b0; last_ev <= cyc; prog_reported <= 1'b0; end
        else begin
            if (child_prog || own_ev || other_ev) last_ev <= cyc;
            if (child_prog || own_ev) begin prog_pend <= 1'b1; prog_dl <= cyc + 3; nprog_fwd = nprog_fwd + 1; end
            else if (engine_progress) prog_pend <= 1'b0;
            if (engine_progress) begin nprog_total = nprog_total + 1; if (child_prog || own_ev) prog_pend <= 1'b0; end
            if (prog_pend && cyc > prog_dl && !fault_seen && !prog_reported) begin
                `TBERR(("engine_progress: no pulse within 3 cycles of a unit of real work (child progress / command accept / done / store op)"))
                prog_reported <= 1'b1;
            end
            if (engine_progress && (cyc - last_ev > 6) && !prog_reported) begin
                `TBERR(("engine_progress pulse %0d cycles after the last real work: synthetic pulse (contract S1.4: real work only)", cyc - last_ev))
                prog_reported <= 1'b1;
            end
            checks = checks + (engine_progress ? 1 : 0);
        end
    end

    // ------------------------------------------------------------------------------------------------------------
    // M11: X freedom of the control outputs (after the first reset)
    // ------------------------------------------------------------------------------------------------------------
    wire [47:0] ctl_bus = {disp_ready, wload_done, node_done, output_retired, node_fault, engine_progress, perf_valid, nx_idle, nx_guard_any,
                           rl_req_valid, rl_bundle_ready, par_setup_valid, par_proof_valid, par_release_valid, wl_req_valid, wl_done_ready,
                           sl_req_valid, sl_done_ready, sl_pool_free_pulse, os_ctl_valid, os_ctl_rsp_ready, tw_req_valid, tw_done_ready,
                           nc_start, nc_done_ready, 2'b00, 2'b00, 2'b00, 2'b00, 5'b00000};
    integer  rst_ok_cnt, x_reported;
    initial begin rst_ok_cnt = 0; x_reported = 0; end
    always @(posedge clk) begin
        if (!rst_n) rst_ok_cnt <= 0; else if (rst_ok_cnt < 100000) rst_ok_cnt <= rst_ok_cnt + 1;
        if (rst_ok_cnt > 4 && x_reported < 5 && (^ctl_bus) === 1'bx) begin
            x_reported = x_reported + 1;
            `TBERR(("X/Z on a control output of the DUT: %b", ctl_bus))
        end
        if (rst_ok_cnt > 4 && x_reported < 5) begin
            if (par_setup_valid && (^par_setup_command) === 1'bx) begin x_reported = x_reported + 1; `TBERR(("X in par_setup_command while par_setup_valid")) end
            if (os_ctl_valid && (^{os_ctl_op, os_ctl_target, os_ctl_descriptor_tag, os_id_lease, os_id_job, os_id_corr}) === 1'bx) begin x_reported = x_reported + 1; `TBERR(("X in the store control fields while os_ctl_valid")) end
            if (sl_req_valid && (^{sl_layout, sl_pool, sl_gen, sl_src_base, sl_in_h, sl_in_w, sl_cbase, sl_nchan, sl_hp, sl_wp, sl_oy, sl_ox}) === 1'bx) begin x_reported = x_reported + 1; `TBERR(("X in the source-loader job while sl_req_valid")) end
            if (tw_req_valid && (^{tw_fmt, tw_region, tw_pixels, tw_th, tw_tw, tw_ty, tw_tx, tw_H, tw_W, tw_C, tw_group, tw_lane_mask, tw_claim_tag, tw_drain_tag_base, tw_id_lease, tw_id_job, tw_id_corr, tw_model, tw_frame_id, tw_node}) === 1'bx) begin x_reported = x_reported + 1; `TBERR(("X in the writer job while tw_req_valid")) end
            if (wl_req_valid && ((^wl_req_op) === 1'bx ||
                (wl_req_op == 2'd0 && (^{wl_req_row0, wl_req_rows, wl_req_owner, wl_req_layer}) === 1'bx) ||
                (wl_req_op == 2'd1 && (^{wl_req_owner, wl_req_layer}) === 1'bx) ||
                (wl_req_op == 2'd2 && (^wl_req_paddr) === 1'bx))) begin x_reported = x_reported + 1; `TBERR(("X in the weight-loader job fields used by op %0d while wl_req_valid", wl_req_op)) end
            if (nc_start && (^{nc_node, nc_op, nc_profile, nc_flags, nc_c, nc_h, nc_w, nc_src_a_base, nc_dst_base, nc_param_w0, nc_param_w1, nc_model, nc_frame_id}) === 1'bx) begin x_reported = x_reported + 1; `TBERR(("X in the non-conv hand-off at nc_start")) end
        end
    end

    // ------------------------------------------------------------------------------------------------------------
    // M12: valid / payload stability of the job channels (valid held with stable payload until ready)
    // ------------------------------------------------------------------------------------------------------------
    wire [15:0]  pl_rl = {rl_req_node, rl_req_layer};
    wire [101:0] pl_wl = {wl_req_op, wl_req_row0, wl_req_rows, wl_req_owner, wl_req_layer, wl_req_paddr};
    wire [215:0] pl_sl = {sl_layout, sl_pool, sl_gen, sl_src_base, sl_in_h, sl_in_w, sl_cbase, sl_nchan, sl_hp, sl_wp, sl_oy, sl_ox};
    wire [415:0] pl_os = {os_ctl_op, os_ctl_target, os_ctl_descriptor, os_ctl_descriptor_tag, os_ctl_backend_done, os_ctl_backend_useful_bytes};
    wire [335:0] pl_tw = {tw_fmt, tw_region, tw_pixels, tw_th, tw_tw, tw_ty, tw_tx, tw_H, tw_W, tw_C, tw_group, tw_lane_mask, tw_dst_base, tw_claim_tag,
                          tw_drain_tag_base, tw_id_lease, tw_id_job, tw_id_corr, tw_model, tw_frame_id, tw_node, tw_hflags};
    reg v_rl, r_rl, v_wl, r_wl, v_sl, r_sl, v_os, r_os, v_tw, r_tw, rst_q;
    reg [15:0]  q_rl;
    reg [101:0] q_wl;
    reg [215:0] q_sl;
    reg [415:0] q_os;
    reg [335:0] q_tw;
    integer     stab_rep;
    initial stab_rep = 0;
    always @(posedge clk) begin
        rst_q <= rst_n;
        v_rl <= rl_req_valid; r_rl <= rl_req_ready; q_rl <= pl_rl;
        v_wl <= wl_req_valid; r_wl <= wl_req_ready; q_wl <= pl_wl;
        v_sl <= sl_req_valid; r_sl <= sl_req_ready; q_sl <= pl_sl;
        v_os <= os_ctl_valid; r_os <= os_ctl_ready; q_os <= pl_os;
        v_tw <= tw_req_valid; r_tw <= tw_req_ready; q_tw <= pl_tw;
        if (rst_n && rst_q && !fault_seen && !fin && stab_rep < 8) begin
            if (v_rl && !r_rl && (!rl_req_valid || pl_rl !== q_rl)) begin stab_rep = stab_rep + 1; `TBERR(("rl_req: valid dropped or payload changed before ready")) end
            if (v_wl && !r_wl && (!wl_req_valid || (pl_wl !== q_wl))) begin stab_rep = stab_rep + 1; `TBERR(("wl_req: valid dropped or payload changed before ready")) end
            if (v_sl && !r_sl && (!sl_req_valid || pl_sl !== q_sl)) begin stab_rep = stab_rep + 1; `TBERR(("sl_req: valid dropped or payload changed before ready")) end
            if (v_os && !r_os && (!os_ctl_valid || pl_os !== q_os)) begin stab_rep = stab_rep + 1; `TBERR(("os_ctl: valid dropped or payload changed before ready")) end
            if (v_tw && !r_tw && (!tw_req_valid || pl_tw !== q_tw)) begin stab_rep = stab_rep + 1; `TBERR(("tw_req: valid dropped or payload changed before ready")) end
        end
    end

    // ------------------------------------------------------------------------------------------------------------
    // M16: no node activity while no node is dispatched (only the record prefetch may run in the background)
    // ------------------------------------------------------------------------------------------------------------
    integer idle_act_rep;
    initial idle_act_rep = 0;
    always @(posedge clk) begin
        if (rst_n && rst_ok_cnt > 4 && !node_active && !s_valid && !fault_seen && !fin && idle_act_rep < 5 &&
            (par_setup_valid | par_release_valid | wl_req_valid | sl_req_valid | os_ctl_valid | tw_req_valid | nc_start)) begin
            idle_act_rep = idle_act_rep + 1;
            `TBERR(("request valid while no node is dispatched: setup %b release %b wl %b sl %b os %b tw %b nc %b", par_setup_valid, par_release_valid, wl_req_valid, sl_req_valid, os_ctl_valid, tw_req_valid, nc_start))
        end
    end

    // ------------------------------------------------------------------------------------------------------------
    // M13: record request / prefetch (W17, S3.3): first request at job_start, next node requested during the node,
    //      bundle accepted only for a dispatched node, request ids
    // ------------------------------------------------------------------------------------------------------------
    reg        js_wait, any_disp, next_req_seen, bundle_cur_seen, rlv_q, rlhs_q, js_lat_chk;
    reg [7:0]  js_node, last_next, last_disp;
    integer    t_js, t_rlv0, nprefetch_total, nfallback_total, max_dt_js, nrl_chk, v0_r;
    reg [NODE_W-1:0] rnd_row;
    initial begin nprefetch_total = 0; nfallback_total = 0; max_dt_js = 0; nrl_chk = 0; end
    always @(posedge clk) begin
        rlv_q <= rl_req_valid;
        rlhs_q <= rl_req_valid && rl_req_ready;
        if (!rst_n) begin
            js_wait <= 1'b0; any_disp <= 1'b0; next_req_seen <= 1'b0; bundle_cur_seen <= 1'b0;
        end else begin
            if (job_start) begin js_wait <= 1'b1; js_node <= job_start_node; t_js <= cyc; any_disp <= 1'b0; js_lat_chk <= (rl_outstanding == 3'd0); end
            if (pres_first) begin
                any_disp <= 1'b1;
                last_disp <= cur_node;
                last_next <= v_node[cur_node][NODE_NEXT_LO +: NODE_NEXT_W];
                next_req_seen <= 1'b0;
                bundle_cur_seen <= 1'b0;
            end
            if (rl_req_valid && (!rlv_q || rlhs_q)) t_rlv0 <= cyc;
            if (rl_req_valid && rl_req_ready) begin
                checks = checks + 1;
                nrl_chk = nrl_chk + 1;
                if (js_wait) begin
                    js_wait <= 1'b0;
                    // a stale request left outstanding by an abandoned job (no reset) delays the request of the new start node until
                    // the stale bundle is dropped: the id / latency rules apply only when the loader was empty at job_start
                    if (js_lat_chk && rl_req_node !== js_node) `TBERR(("first record request %0d != job_start_node %0d (request at job_start)", rl_req_node, js_node))
                    v0_r = (!rlv_q || rlhs_q) ? cyc : t_rlv0;
                    if (js_lat_chk && v0_r - t_js > max_dt_js) max_dt_js = v0_r - t_js;
                    if (js_lat_chk && v0_r - t_js > 20) `TBERR(("first record request %0d cycles after job_start (prefetch must start at job_start)", v0_r - t_js))
                end else if (any_disp) begin
                    if (rl_req_node !== last_next && rl_req_node !== last_disp)
                        `TBERR(("record request for node %0d: neither next(%0d) = %0d (prefetch) nor the dispatched node (fallback)", rl_req_node, last_disp, last_next))
                    if (rl_req_node === last_next && last_next !== 8'hFF) begin next_req_seen <= 1'b1; nprefetch_total = nprefetch_total + 1; end
                    else nfallback_total = nfallback_total + 1;
                end else begin
                    `TBERR(("record request for node %0d with no job_start and no dispatched node", rl_req_node))
                end
            end
            if (rl_bundle_valid && rl_bundle_ready) begin
                checks = checks + 1;
                if (!node_active) `TBERR(("rl_bundle_ready asserted with no node being dispatched (contract: only for the node being dispatched)"))
                if (rl_node === cur_node) bundle_cur_seen <= 1'b1;
            end
            if (node_done && bundle_cur_seen && last_next !== 8'hFF && !next_req_seen && !fault_seen)
                `TBERR(("node %0d finished without requesting the record of node %0d (next-node prefetch)", cur_node, last_next))
        end
    end

    // ------------------------------------------------------------------------------------------------------------
    // M14: hang detector (no response of the DUT / environment for a long time while a node is active)
    // ------------------------------------------------------------------------------------------------------------
    integer idle_run, hang_limit;
    reg     hang_expected;
    initial begin idle_run = 0; hang_limit = 30000; hang_expected = 1'b0; end
    always @(posedge clk) begin
        if (!rst_n || child_prog || own_ev || other_ev || !node_active || fault_seen || hang_expected) idle_run <= 0;
        else idle_run <= idle_run + 1;
        if (idle_run == hang_limit && !tb_hang) begin
            tb_hang <= 1'b1;
            $display("TB: HANG t=%0t cyc=%0d node=%0d cmd=%0d/%0d done=%0d units=%0d/%0d tw=%0d/%0d os_ph=%0d/%0d rl_out=%0d nx_idle=%b", $time, cyc, cur_node, cmd_cnt, ncmd_cur, done_cnt,
                     unit_cnt, nunit_cur, tw_cnt, twd_cnt, o_ph, o_c, rl_outstanding, nx_idle);
            $display("TB: HANG state: disp_ready=%b par_setup_ready=%b par_release_ready=%b wl_idle=%b sl_idle=%b tw_idle=%b os_idle=%b nc_idle=%b region_ph=%h bank_ph=%0d wl_bank=%0d",
                     disp_ready, par_setup_ready, par_release_ready, wl_idle, sl_idle, tw_idle, os_idle, nc_idle, os_owner_region_phases, os_owner_bank_phase, wl_bank_state);
        end
    end

    // ------------------------------------------------------------------------------------------------------------
    // M15: trigger FSM: after the (skip+1)-th occurrence of an event, wait `dly` cycles, then reset the datapath or inject faults
    // ------------------------------------------------------------------------------------------------------------
    localparam [5:0] EV_JOB_START = 0, EV_DISPATCH = 1, EV_HS = 2, EV_RL_REQ = 3, EV_RL_BUNDLE = 4, EV_WL_LOAD = 5, EV_WL_LOADDONE = 6,
                     EV_SL_REQ = 7, EV_SL_DONE = 8, EV_OS_BIND = 9, EV_OS_CLAIM = 10, EV_SETUP = 11, EV_DONE_RISE = 12, EV_REL_VALID = 13,
                     EV_OS_SEAL = 14, EV_TW_REQ = 15, EV_TW_DONE = 16, EV_OS_RETIRE = 17, EV_OS_RELEASE = 18, EV_OS_BANKREL = 19,
                     EV_WL_REL = 20, EV_NODE_DONE = 21, EV_PARAM = 22, EV_NC_START = 23, EV_NC_DONE = 24, EV_POOLFREE = 25, EV_PERF = 26,
                     EV_CYCLE = 27, EV_TC_FULL = 28, EV_OS_RSP = 29, EV_ANY_BUSY = 30;
    wire [31:0] ev_vec = {1'b0, (par_setup_valid || par_release_valid || (os_ctl_valid && os_ctl_ready) || (tw_req_valid && tw_req_ready)), (os_ctl_rsp_valid && os_ctl_rsp_ready),
                          tc_fill_done, 1'b1, perf_valid, (|sl_pool_free_pulse), (nc_done_valid && nc_done_ready), nc_start,
                          (wl_req_valid && wl_req_ready && wl_req_op == 2'd2), node_done, (wl_req_valid && wl_req_ready && wl_req_op == 2'd1),
                          (os_ctl_valid && os_ctl_ready && os_ctl_op == 3'd7), (os_ctl_valid && os_ctl_ready && os_ctl_op == 3'd4),
                          (os_ctl_valid && os_ctl_ready && os_ctl_op == 3'd3), (tw_done_valid && tw_done_ready), (tw_req_valid && tw_req_ready),
                          (os_ctl_valid && os_ctl_ready && os_ctl_op == 3'd2), par_release_valid, par_done_rise,
                          (par_setup_valid && par_setup_ready), (os_ctl_valid && os_ctl_ready && os_ctl_op == 3'd1),
                          (os_ctl_valid && os_ctl_ready && os_ctl_op == 3'd0), (sl_done_valid && sl_done_ready), (sl_req_valid && sl_req_ready),
                          (wl_done_valid && wl_done_ready && wl_lastop == 0), (wl_req_valid && wl_req_ready && wl_req_op == 2'd0),
                          (rl_bundle_valid && rl_bundle_ready), (rl_req_valid && rl_req_ready), (s_valid && !hs_done && disp_ready && !layer_mismatch),
                          pres_first, job_start};
    reg        arm_tog, arm_seen, trig_armed, trig_pend, trig_fired;
    reg [5:0]  arm_ev, trig_ev;
    reg [1:0]  arm_act, trig_act;
    reg [7:0]  arm_mask, trig_mask;
    integer    arm_skip, arm_dly, arm_rlen, trig_cnt, trig_dly, trig_rlen;
    initial begin arm_tog = 1'b0; arm_seen = 1'b0; trig_armed = 1'b0; trig_pend = 1'b0; trig_fired = 1'b0; arm_ev = 0; arm_act = 0; arm_mask = 0;
               arm_skip = 0; arm_dly = 0; arm_rlen = 0; end
    always @(posedge clk) begin
        inj_rl <= 1'b0; inj_wl <= 1'b0; inj_sl <= 1'b0; inj_tw <= 1'b0; inj_nc <= 1'b0; inj_par <= 1'b0; inj_wl_derr <= 1'b0; inj_tw_err <= 1'b0;
        if (!rst_n) begin
            inj_canon_lvl <= 1'b0; trig_armed <= 1'b0; trig_pend <= 1'b0;
        end
        if (arm_tog != arm_seen) begin
            arm_seen <= arm_tog;
            trig_armed <= 1'b1; trig_pend <= 1'b0; trig_fired <= 1'b0;
            trig_ev <= arm_ev; trig_cnt <= arm_skip; trig_dly <= arm_dly; trig_act <= arm_act; trig_mask <= arm_mask; trig_rlen <= arm_rlen;
        end else if (trig_armed && rst_n && ev_vec[trig_ev]) begin
            if (trig_cnt == 0) begin trig_armed <= 1'b0; trig_pend <= 1'b1; end
            else trig_cnt <= trig_cnt - 1;
        end
        if (trig_pend) begin
            if (trig_dly <= 0) begin
                trig_pend <= 1'b0;
                trig_fired <= 1'b1;
                if (trig_act == 2'd1) begin rst_len_trig <= trig_rlen; rst_tog_trig <= ~rst_tog_trig; end
                else if (trig_act == 2'd2) begin
                    if (trig_mask[0]) inj_rl <= 1'b1;
                    if (trig_mask[1]) inj_wl <= 1'b1;
                    if (trig_mask[2]) inj_sl <= 1'b1;
                    if (trig_mask[3]) inj_tw <= 1'b1;
                    if (trig_mask[4]) inj_nc <= 1'b1;
                    if (trig_mask[5]) inj_par <= 1'b1;
                    if (trig_mask[6]) inj_canon_lvl <= 1'b1;
                    if (trig_mask[7]) begin inj_wl_derr <= 1'b1; inj_tw_err <= 1'b1; end
                end
            end else trig_dly <= trig_dly - 1;
        end
    end

    task arm;
        input [5:0] ev;
        input integer skip;
        input integer dly;
        input [1:0] act;       // 1 reset, 2 inject (mask)
        input [7:0] mask;
        input integer rlen;
        begin
            arm_ev <= ev; arm_skip <= skip; arm_dly <= dly; arm_act <= act; arm_mask <= mask; arm_rlen <= rlen;
            @(posedge clk);
            arm_tog <= ~arm_tog;
            @(posedge clk);
            @(posedge clk);
        end
    endtask

    // ------------------------------------------------------------------------------------------------------------
    // vector loading, profiles, scenarios, main
    // ------------------------------------------------------------------------------------------------------------
    wire [31:0] stub_errs = rl_errs + wl_errs + sl_errs + tw_errs + os_errs + par_errs + nc_errs;
    wire [31:0] stub_checks = rl_checks + wl_checks + sl_checks + tw_checks + os_checks + par_checks + nc_checks;
    integer scen_e0, scen_c0, scen_cmd0, nscen_run, nscen_fail, quick, tot_cycles_start;
    reg     vec_ok;
    reg [1023:0] vecdir_s;
    initial begin nscen_run = 0; nscen_fail = 0; quick = 0; vec_ok = 1'b1; end

    task load_file_ok;
        input [1023:0] fn;
        output ok;
        integer fd;
        begin
            fd = $fopen(fn, "r");
            if (fd == 0) begin
                ok = 1'b0;
                errors = errors + 1;
                $display("TB: ERROR cannot open vector file %0s (a missing file is a FAIL)", fn);
            end else begin
                ok = 1'b1;
                $fclose(fd);
            end
        end
    endtask

    task load_vectors;
        reg [1023:0] fn;
        reg ok;
        begin
            if (!$value$plusargs("VECDIR=%s", vecdir_s)) begin
                errors = errors + 1; vec_ok = 1'b0;
                $display("TB: ERROR +VECDIR=<dir of p10_nx_ref.py vectors> missing (FAIL)");
            end else begin
                $sformat(fn, "%0s/nodes.hex", vecdir_s);  load_file_ok(fn, ok); if (ok) $readmemh(fn, v_node);  else vec_ok = 1'b0;
                $sformat(fn, "%0s/nodex.hex", vecdir_s);  load_file_ok(fn, ok); if (ok) $readmemh(fn, v_nodex); else vec_ok = 1'b0;
                $sformat(fn, "%0s/cmds.hex", vecdir_s);   load_file_ok(fn, ok); if (ok) $readmemh(fn, v_cmds);  else vec_ok = 1'b0;
                $sformat(fn, "%0s/cmdx.hex", vecdir_s);   load_file_ok(fn, ok); if (ok) $readmemh(fn, v_cmdx);  else vec_ok = 1'b0;
                $sformat(fn, "%0s/units.hex", vecdir_s);  load_file_ok(fn, ok); if (ok) $readmemh(fn, v_unit);  else vec_ok = 1'b0;
                $sformat(fn, "%0s/models.hex", vecdir_s); load_file_ok(fn, ok); if (ok) $readmemh(fn, v_model); else vec_ok = 1'b0;
                $sformat(fn, "%0s/rec_frame.hex", vecdir_s); load_file_ok(fn, ok); if (ok) $readmemh(fn, v_frame); else vec_ok = 1'b0;
            end
            gen_mask = ((3312'd1 << 64) - 3312'd1) << 1764;
        end
    endtask

    // ---- profiles (changed in the middle of a cycle, never at a clock edge)
    task prof_fast;
        begin
            @(negedge clk);
            k_rl_min = 6; k_rl_max = 6; k_rl_first = 10; k_rl_rnd = 0; k_rl_hang = 0; k_silent = 0; k_rl_corrupt = 0; k_rl_cnode = 8'hFF;
            k_wl_base = 6; k_wl_row = 4; k_wl_rnd = 0; k_wl_rnd_ready = 0; k_wl_hang = 0;
            k_sl_min = 6; k_sl_max = 6; k_sl_div = 0; k_sl_rnd_ready = 0; k_sl_hang = 0;
            k_tw_min = 4; k_tw_max = 4; k_tw_rnd_ready = 0; k_tw_hang = 0;
            k_os_min = 0; k_os_max = 0; k_os_rnd_ready = 0;
            k_par_min = 14; k_par_max = 14; k_par_gmin = 3; k_par_gmax = 3; k_par_lead = 4;
            k_nc_min = 8; k_nc_max = 8; k_nc_hang = 0; k_sl_init = 16'd64;
            k_gap_min = 2; k_gap_max = 6; k_first_gap = 40; k_pulse_start = 1'b1;
            garbage_en = 1'b1; gate_mode = 1'b1; wload_extra = 0; k_extra_hold = 0; k_decoy = 1'b0;
            inj_wl_code = 8'h09; inj_sl_code = 8'h09; inj_tw_code = 8'h08; inj_nc_code = 8'h09; inj_rl_kind = 4'd1; inj_canon_code = 8'h09;
        end
    endtask
    task prof_rand;
        begin
            prof_fast;
            @(negedge clk);
            k_rl_min = 10; k_rl_max = 120; k_rl_first = 30; k_rl_rnd = 1;
            k_wl_base = 4; k_wl_row = 4; k_wl_rnd = 12; k_wl_rnd_ready = 1;
            k_sl_min = 4; k_sl_max = 40; k_sl_rnd_ready = 1;
            k_tw_min = 0; k_tw_max = 20; k_tw_rnd_ready = 1;
            k_os_min = 0; k_os_max = 3; k_os_rnd_ready = 1;
            k_par_min = 10; k_par_max = 48; k_par_gmin = 3; k_par_gmax = 5; k_par_lead = 6;
            k_nc_min = 4; k_nc_max = 40;
            k_gap_min = 0; k_gap_max = 12; k_first_gap = 20;
        end
    endtask
    task prof_slowrec;
        begin
            prof_fast;
            @(negedge clk);
            k_rl_min = 1350; k_rl_max = 1350; k_rl_first = 540;
        end
    endtask
    task prof_real;         // commands much longer than the retire / load work: every timing requirement of S3.3 is measured at its floor
        begin
            prof_fast;
            @(negedge clk);
            k_par_min = 250; k_par_max = 250; k_par_gmin = 4; k_par_gmax = 4; k_par_lead = 8;
            k_tw_min = 10; k_tw_max = 10; k_sl_min = 20; k_sl_max = 20; k_wl_base = 20;
            k_gap_min = 3; k_gap_max = 3;
        end
    endtask
    task prof_slowwr;       // slow writer + store: the retire path is the bottleneck (region ping-pong stalls)
        begin
            prof_fast;
            @(negedge clk);
            k_tw_min = 60; k_tw_max = 90; k_os_min = 2; k_os_max = 6; k_par_min = 8; k_par_max = 10;
        end
    endtask

    task scen_begin;
        input [8*20-1:0] nm;
        begin
            $display("TB: --- scenario %0s (cyc %0d) ---", nm, cyc);
            scen_e0 = errors + stub_errs;
            scen_c0 = checks + stub_checks;
            scen_cmd0 = par_n_cmd;
            exp_fault_en = 1'b0; exp_fault_code = 8'h00; exp_fault_alt = 8'hFF; hang_expected = 1'b0; tb_hang = 1'b0;
            os_fault_to_canon = 1'b1;
            do_reset(8);
            prof_fast;
        end
    endtask
    task scen_end;
        input [8*20-1:0] nm;
        begin
            repeat (20) @(posedge clk);
            nscen_run = nscen_run + 1;
            if (errors + stub_errs != scen_e0) nscen_fail = nscen_fail + 1;
            $display("TB: scenario %0s: %0d commands, %0d checks, %0d errors (cyc %0d)", nm, par_n_cmd - scen_cmd0, (checks + stub_checks) - scen_c0,
                     (errors + stub_errs) - scen_e0, cyc);
        end
    endtask

    // ---- page table warm-up: the DUT's page table is written at dispatch and never reset (contract S3.3), so a job that starts
    //      in the middle of the coarse chain needs its predecessors dispatched once before (the real CSR requires them done)
    reg pages_warm;
    initial pages_warm = 1'b0;
    task warm_pages;
        integer st;
        begin
            if (!pages_warm) begin
                $display("TB: warming the page table (coarse nodes 0..13)");
                do_reset(8);
                prof_fast;
                run_job(0, 16'h00F0, 0, 13, st);
                if (st != 0) `TBERR(("page table warm-up job status %0d", st))
                pages_warm = 1'b1;
            end
        end
    endtask

    // ---- scenario: smoke (helmet model, fast deterministic environment)
    task scen_smoke;
        integer st;
        begin
            scen_begin("smoke");
            run_job(1, 16'h0001, 47, -1, st);
            if (st != 0) `TBERR(("smoke: helmet job ended with status %0d", st))
            scen_end("smoke");
        end
    endtask

    // ---- scenario: timing requirements of S3.3 measured with long commands (retire engine idle at every done)
    task scen_timing;
        integer st;
        begin
            scen_begin("timing");
            prof_real;
            run_job(1, 16'h0005, 47, -1, st);
            if (st != 0) `TBERR(("timing: helmet job status %0d", st))
            run_job(3, 16'h0006, 72, 76, st);
            if (st != 0) `TBERR(("timing: OCR job status %0d", st))
            scen_end("timing");
        end
    endtask

    // ---- scenario: all four models (random environment), second coarse frame for the LIF warm state
    task scen_full;
        integer st, c0;
        begin
            scen_begin("full");
            prof_rand;
            c0 = par_n_cmd;
            run_job(0, 16'h0100, 0, -1, st);
            if (st != 0) `TBERR(("full: coarse job status %0d", st))
            run_job(1, 16'h0101, 47, -1, st);
            if (st != 0) `TBERR(("full: helmet job status %0d", st))
            run_job(2, 16'h0102, 60, -1, st);
            if (st != 0) `TBERR(("full: plate job status %0d", st))
            run_job(3, 16'h0103, 72, -1, st);
            if (st != 0) `TBERR(("full: OCR job status %0d", st))
            if (par_n_cmd - c0 != 3939) `TBERR(("full: %0d commands issued by the four model jobs, expected 3939", par_n_cmd - c0))
            // second coarse frame from the LIF node: the LIF state is warm now
            run_job(0, 16'h0104, 9, 11, st);
            if (st != 0) `TBERR(("full: second coarse frame status %0d", st))
            scen_end("full");
        end
    endtask

    // ---- scenario: dispatch handshake variants
    task scen_handshake;
        integer st;
        begin
            scen_begin("handshake");
            gate_mode = 1'b0;                                   // no layer_mismatch gating, no wload_req at all
            run_job(1, 16'h0010, 47, 50, st);
            if (st != 0) `TBERR(("handshake/no-gating: status %0d", st))
            gate_mode = 1'b1;
            wload_extra = 7;                                    // sequencer keeps layer_mismatch high 7 cycles after the echo
            run_job(1, 16'h0011, 47, 50, st);
            if (st != 0) `TBERR(("handshake/extra gating: status %0d", st))
            wload_extra = 0;
            k_extra_hold = 5; k_decoy = 1'b1;                   // disp_valid stays high 5 cycles after the handshake showing another node
            run_job(1, 16'h0012, 47, 50, st);
            if (st != 0) `TBERR(("handshake/extended disp_valid: status %0d", st))
            k_extra_hold = 0; k_decoy = 1'b0;
            k_nc_min = 2; k_nc_max = 2; k_extra_hold = 14; k_decoy = 1'b1;  // a quick non-conv node (MEAN36) finishes inside the extended hold
            run_job(1, 16'h0017, 47, 59, st);
            if (st != 0) `TBERR(("handshake/extended disp_valid over MEAN36: status %0d", st))
            k_extra_hold = 0; k_decoy = 1'b0; k_nc_min = 8; k_nc_max = 8;
            k_gap_min = 0; k_gap_max = 0; k_first_gap = 3;      // dispatch as early as the engine allows
            run_job(1, 16'h0013, 47, 52, st);
            if (st != 0) `TBERR(("handshake/zero gap: status %0d", st))
            k_gap_min = 2; k_gap_max = 6; k_first_gap = 40;
            run_job(1, 16'h0014, 47, 47, st);                   // same node twice: the sequencer key is unchanged -> no wload_req the second time
            run_job(1, 16'h0015, 47, 47, st);
            if (st != 0) `TBERR(("handshake/repeat node: status %0d", st))
            garbage_en = 1'b0;                                  // descriptor ports keep their values after the handshake
            run_job(1, 16'h0016, 47, 49, st);
            garbage_en = 1'b1;
            if (st != 0) `TBERR(("handshake/held descriptor: status %0d", st))
            scen_end("handshake");
        end
    endtask

    // ---- scenario: record prefetch / fallback / null nodes / slow loader
    task scen_prefetch;
        integer st;
        begin
            scen_begin("prefetch");
            // slow loader (as built: byte-serial, 1,350 cycles per node): short nodes wait for their record
            prof_slowrec;
            run_job(1, 16'h0020, 47, -1, st);
            if (st != 0) `TBERR(("prefetch/slow loader: helmet status %0d", st))
            // lost job_start: the first record is requested at dispatch (fallback)
            prof_fast;
            k_pulse_start = 1'b0;
            run_job(1, 16'h0021, 47, 50, st);
            if (st != 0) `TBERR(("prefetch/no job_start: status %0d", st))
            k_pulse_start = 1'b1;
            // unexpected start node: the prefetched record is stale, dropped, the dispatched node is requested (empty loader at job_start)
            do_reset(8);
            prof_fast;
            k_js_override = 52;
            run_job(1, 16'h0022, 47, 50, st);
            k_js_override = -1;
            if (st != 0) `TBERR(("prefetch/wrong start node: status %0d", st))
            // null / non-conv nodes: LIF keeps the frame section, ADD discards the record (coarse nodes 0..13, dependencies run first)
            run_job(0, 16'h0023, 0, 13, st);
            if (st != 0) `TBERR(("prefetch/non-conv chain: status %0d", st))
            // record loader much faster than the nodes and much slower than the nodes in one job
            prof_fast;
            k_rl_min = 3; k_rl_max = 400; k_rl_rnd = 1;
            run_job(1, 16'h0024, 47, -1, st);
            if (st != 0) `TBERR(("prefetch/random loader latency: status %0d", st))
            run_job(3, 16'h0025, 72, -1, st);
            if (st != 0) `TBERR(("prefetch/OCR: status %0d", st))
            scen_end("prefetch");
        end
    endtask

    // ---- scenario: dispatch checks (cause 0x02) and record-capture checks (cause 0x09)
    reg [NODE_W-1:0] mut_save;
    integer mut_node;
    task mutate;
        input integer node;
        input integer which;
        reg [NODE_W-1:0] r;
        begin
            mut_node = node;
            mut_save = v_node[node];
            r = v_node[node];
            case (which)
                0: r[NODE_K_LO +: NODE_K_W] = r[NODE_K_LO +: NODE_K_W] + 7'd1;
                1: r[NODE_K_LO +: NODE_K_W] = 7'd0;
                2: r[NODE_G_LO +: NODE_G_W] = r[NODE_G_LO +: NODE_G_W] + 5'd1;
                3: r[NODE_G_LO +: NODE_G_W] = r[NODE_G_LO +: NODE_G_W] - 5'd1;
                4: r[NODE_TILES_LO +: NODE_TILES_W] = r[NODE_TILES_LO +: NODE_TILES_W] + 10'd1;
                5: r[NODE_PW2_LO + 10 +: 10] = r[NODE_PW2_LO + 10 +: 10] + 10'd1;
                6: r[NODE_H_LO +: NODE_H_W] = r[NODE_H_LO +: NODE_H_W] - 10'd2;
                7: r[NODE_W_LO +: NODE_W_W] = r[NODE_W_LO +: NODE_W_W] + 10'd1;
                8: begin r[NODE_K_LO +: NODE_K_W] = 7'd1; r[NODE_G_LO +: NODE_G_W] = 5'd1; r[NODE_TILES_LO +: NODE_TILES_W] = 10'd1; end
                default: ;
            endcase
            v_node[node] = r;
        end
    endtask
    task dispatch_fault_run;
        input integer node;
        input integer which;
        integer st, model;
        begin
            model = (node >= 72) ? 3 : (node >= 60) ? 2 : (node >= 47) ? 1 : 0;
            do_reset(8);
            prof_fast;
            mutate(node, which);
            exp_fault_en = 1'b1; exp_fault_code = 8'h02; exp_fault_alt = 8'hFF;
            run_job(model, 16'h0040, node, node, st);
            if (st != 1) `TBERR(("dispatch check: node %0d mutation %0d did not raise a fault (status %0d)", node, which, st))
            else if (fault_cyc - pres_cyc > 64) `TBERR(("dispatch check: fault %0d cycles after the dispatch (node %0d mutation %0d)", fault_cyc - pres_cyc, node, which))
            wait_clk(20);
            exp_fault_en = 1'b0;
            v_node[node] = mut_save;
        end
    endtask
    task scen_dispatch;
        begin
            scen_begin("dispatch");
            dispatch_fault_run(2, 0);    // DENSE K + 1
            dispatch_fault_run(2, 1);    // DENSE K = 0
            dispatch_fault_run(4, 2);    // G + 1
            dispatch_fault_run(4, 3);    // G - 1
            dispatch_fault_run(4, 4);    // tile_count + 1
            dispatch_fault_run(4, 5);    // param rows != G*K
            dispatch_fault_run(0, 6);    // STEM H not a multiple of 8
            dispatch_fault_run(82, 7);   // OCR tile width 9 (neither 8 nor 16)
            dispatch_fault_run(1, 0);    // DW K + 1
            dispatch_fault_run(10, 8);   // the as-built descriptor of node 10 (K/G/T = 1/1/1)
            dispatch_fault_run(59, 0);   // HEAD K + 1
            dispatch_fault_run(83, 2);   // HEAD G + 1
            dispatch_fault_run(72, 6);   // gray STEM H not multiple of 8
            dispatch_fault_run(0, 7);    // STEM W not a multiple of 16
            dispatch_fault_run(72, 7);   // gray STEM W not a multiple of 16
            scen_end("dispatch");
        end
    endtask

    task record_fault_run;
        input integer corrupt_bits;
        input integer cnode;
        input integer start;
        input integer exp_code;
        integer st;
        begin
            do_reset(8);
            prof_fast;
            k_rl_corrupt = corrupt_bits[7:0];
            k_rl_cnode = cnode[7:0];
            exp_fault_en = 1'b1; exp_fault_code = exp_code[7:0]; exp_fault_alt = 8'hFF;
            run_job(1, 16'h0041, start, 52, st);
            if (st != 1) `TBERR(("record check: corrupt mask %0h node %0d: no fault (status %0d)", corrupt_bits, cnode, st))
            wait_clk(20);
            exp_fault_en = 1'b0;
            k_rl_corrupt = 0; k_rl_cnode = 8'hFF;
        end
    endtask
    task rlkind_run;
        input integer kind;
        input integer exp_code;
        input integer exp_alt;
        integer st;
        begin
            do_reset(8);
            prof_fast;
            inj_rl_kind = kind[3:0];
            exp_fault_en = 1'b1; exp_fault_code = exp_code[7:0]; exp_fault_alt = exp_alt[7:0];
            arm(EV_SETUP, 1, 0, 2'd2, 8'h01, 0);
            run_job(1, 16'h0042, 47, 52, st);
            if (!trig_fired) `TBERR(("rl_fault injection never fired"))
            else if (st != 1) `TBERR(("rl_fault kind %0d: job did not stop (status %0d)", kind, st))
            wait_clk(20);
            exp_fault_en = 1'b0;
        end
    endtask
    task scen_record;
        begin
            scen_begin("record");
            record_fault_run(8'h01, 8'hFF, 47, 8'h09);    // META node id of the first record wrong
            record_fault_run(8'h02, 8'hFF, 47, 8'h09);    // META layer wrong
            record_fault_run(8'h04, 8'hFF, 47, 8'h09);    // template channel count != descriptor C
            record_fault_run(8'h08, 8'hFF, 47, 8'h09);    // template H != descriptor H
            record_fault_run(8'h10, 8'hFF, 47, 8'h09);    // template W != descriptor W
            record_fault_run(8'h01, 49, 47, 8'h09);       // a prefetched record of a later node
            record_fault_run(8'h02, 50, 47, 8'h09);
            rlkind_run(1, 8'h09, 8'hFF);                  // header
            rlkind_run(4, 8'h09, 8'hFF);                  // META / record CRC
            rlkind_run(5, 8'h09, 8'hFF);                  // node >= 84
            rlkind_run(2, 8'h07, 8'hFF);                  // DMA error
            rlkind_run(6, 8'h07, 8'hFF);                  // DMA timeout
            rlkind_run(7, 8'h07, 8'h09);                  // DMA last framing: 0x07 or 0x09 (contract: decided in the top)
            scen_end("record");
        end
    endtask

    // ---- scenario: per-source fault injection (cause code, stop within 8 cycles, requests stop, guard flag)
    task fault_run;
        input integer src;            // 0 RL, 1 WL, 2 SL, 3 TW, 4 NC, 5 PAR, 6 CANON
        input integer code;
        input integer ev;
        input integer skip;
        input integer dly;
        input integer model;
        input integer start;
        input integer stop;
        integer st, expc;
        begin
            do_reset(8);
            prof_fast;
            expc = code;
            case (src)
                0: begin inj_rl_kind = code[3:0]; expc = (code == 2 || code == 6) ? 8'h07 : 8'h09; end
                1: inj_wl_code = code[7:0];
                2: inj_sl_code = code[7:0];
                3: inj_tw_code = code[7:0];
                4: inj_nc_code = code[7:0];
                5: expc = 8'h09;
                6: begin inj_canon_code = code[7:0]; end
                default: ;
            endcase
            exp_fault_en = 1'b1; exp_fault_code = expc[7:0]; exp_fault_alt = 8'hFF;
            arm(ev[5:0], skip, dly, 2'd2, (8'd1 << src), 0);
            run_job(model, 16'h0050, start, stop, st);
            if (!trig_fired) `TBERR(("fault injection (src %0d ev %0d skip %0d) never fired (status %0d)", src, ev, skip, st))
            else if (st != 1) `TBERR(("fault injection (src %0d code %0h ev %0d skip %0d dly %0d): job did not stop (status %0d)", src, code, ev, skip, dly, st))
            wait_clk(24);
            exp_fault_en = 1'b0;
        end
    endtask
    task fault_phases;
        input integer src;
        input integer code;
        input integer nph;            // number of phases (1..12)
        integer ph;
        begin
            for (ph = 0; ph < nph; ph = ph + 1) begin
                case (ph)
                    0:  fault_run(src, code, EV_HS,         0, 0, 1, 47, 52);
                    1:  fault_run(src, code, EV_WL_LOAD,    0, 1, 1, 47, 52);
                    2:  fault_run(src, code, EV_SL_REQ,     1, 0, 1, 47, 52);
                    3:  fault_run(src, code, EV_SETUP,      0, 2, 1, 47, 52);
                    4:  fault_run(src, code, EV_SETUP,      5, 0, 1, 47, 52);
                    5:  fault_run(src, code, EV_DONE_RISE,  1, 1, 1, 47, 52);
                    6:  fault_run(src, code, EV_OS_SEAL,    0, 0, 1, 47, 52);
                    7:  fault_run(src, code, EV_TW_REQ,     2, 3, 1, 47, 52);
                    8:  fault_run(src, code, EV_OS_RETIRE,  1, 0, 1, 47, 52);
                    9:  fault_run(src, code, EV_OS_RELEASE, 0, 2, 1, 47, 52);
                    10: fault_run(src, code, EV_OS_BANKREL, 0, 0, 1, 47, 52);
                    default: fault_run(src, code, EV_WL_REL, 0, 1, 1, 47, 52);
                endcase
            end
        end
    endtask
    task scen_faults;
        integer np, k;
        begin
            scen_begin("faults");
            warm_pages;
            np = quick ? 6 : 12;
            // record loader (kinds 1 2 4 5 6 7), weight loader, source loader, writer, parent, canonical summary
            fault_phases(0, 1, np);  fault_phases(0, 2, 3); fault_phases(0, 4, 3); fault_phases(0, 5, 2); fault_phases(0, 6, 3);
            fault_phases(1, 8'h09, np); fault_phases(1, 8'h07, 3); fault_phases(1, 8'h0B, 3);
            fault_phases(2, 8'h09, np); fault_phases(2, 8'h02, 3); fault_phases(2, 8'h07, 3); fault_phases(2, 8'h0B, 3);
            fault_phases(3, 8'h08, np); fault_phases(3, 8'h07, 3); fault_phases(3, 8'h0B, 3);
            fault_phases(5, 8'h09, np);
            fault_phases(6, 8'h09, np);
            // non-conv executors (coarse nodes 9..13: LIF, SPIKE, ADD, UP, ...)
            fault_run(4, 8'h09, EV_NC_START, 0, 2, 0, 9, 13);
            fault_run(4, 8'h07, EV_NC_START, 0, 0, 0, 9, 13);
            fault_run(4, 8'h0B, EV_NC_DONE,  0, 0, 0, 9, 13);
            fault_run(4, 8'h09, EV_NC_START, 1, 5, 0, 9, 13);
            // simultaneous faults: the canonical / record / parent tier has priority over the child tier
            do_reset(8); prof_fast;
            inj_rl_kind = 4'd1; inj_wl_code = 8'h07;
            exp_fault_en = 1'b1; exp_fault_code = 8'h09; exp_fault_alt = 8'hFF;
            arm(EV_SETUP, 2, 0, 2'd2, 8'h03, 0);
            run_job(1, 16'h0051, 47, 52, k);
            if (k != 1) `TBERR(("simultaneous rl + wl fault: job did not stop"))
            wait_clk(24);
            do_reset(8); prof_fast;
            inj_wl_code = 8'h07; inj_sl_code = 8'h09; inj_tw_code = 8'h08;
            exp_fault_en = 1'b1; exp_fault_code = 8'h07; exp_fault_alt = 8'h09;
            arm(EV_SETUP, 2, 0, 2'd2, 8'h0E, 0);
            run_job(1, 16'h0052, 47, 52, k);
            if (k != 1) `TBERR(("simultaneous wl + sl + tw fault: job did not stop"))
            if (node_fault_code !== 8'h07 && node_fault_code !== 8'h09 && node_fault_code !== 8'h08) `TBERR(("simultaneous child faults: code %h is none of the injected codes", node_fault_code))
            exp_fault_alt = 8'h08;
            wait_clk(24);
            do_reset(8); prof_fast;
            inj_rl_kind = 4'd2;
            exp_fault_en = 1'b1; exp_fault_code = 8'h09; exp_fault_alt = 8'h07;
            arm(EV_SETUP, 1, 0, 2'd2, 8'h61, 0);
            run_job(1, 16'h0053, 47, 52, k);
            if (k != 1) `TBERR(("simultaneous rl + par + canon fault: job did not stop"))
            wait_clk(24);
            // two faults one after the other: the first one wins and is held
            do_reset(8); prof_fast;
            inj_wl_code = 8'h07; inj_tw_code = 8'h08;
            exp_fault_en = 1'b1; exp_fault_code = 8'h07; exp_fault_alt = 8'hFF;
            arm(EV_SETUP, 1, 0, 2'd2, 8'h02, 0);
            run_job(1, 16'h0054, 47, 52, k);
            repeat (3) @(posedge clk);
            arm(EV_CYCLE, 2, 0, 2'd2, 8'h08, 0);                // a second child fault (tw) one cycle after the first one
            wait_clk(24);
            if (node_fault_code !== 8'h07) `TBERR(("first fault must win and be held: code %h after a second fault", node_fault_code))
            exp_fault_en = 1'b0;
            scen_end("faults");
        end
    endtask

    task scen_faultmini;      // short fault campaign used by the mutation test of the testbench (not part of `all`)
        integer k;
        begin
            scen_begin("faultmini");
            fault_run(0, 1, EV_SETUP, 1, 0, 1, 47, 52);
            fault_run(1, 8'h07, EV_OS_SEAL, 0, 0, 1, 47, 52);
            fault_run(2, 8'h09, EV_HS, 0, 0, 1, 47, 52);
            fault_run(3, 8'h0B, EV_TW_REQ, 1, 2, 1, 47, 52);
            fault_run(5, 8'h09, EV_DONE_RISE, 0, 1, 1, 47, 52);
            fault_run(6, 8'h09, EV_SETUP, 3, 0, 1, 47, 52);
            scen_end("faultmini");
        end
    endtask

    // ---- scenario: datapath reset in every state with functional recovery
    task idle_check;
        begin
            repeat (6) @(posedge clk);
            if (any_req_valid) `TBERR(("after the datapath reset: a request valid is asserted"))
            if (!nx_idle) `TBERR(("after the datapath reset: nx_idle = 0"))
            if (node_fault) `TBERR(("after the datapath reset: node_fault = 1"))
            if (node_done) `TBERR(("after the datapath reset: node_done asserted"))
            if (nx_guard_any) `TBERR(("after the datapath reset: nx_guard_any = 1"))
            checks = checks + 5;
        end
    endtask
    task reset_run;
        input integer ev;
        input integer skip;
        input integer dly;
        input integer rlen;
        input integer model;
        input integer start;
        input integer stop;
        input integer profile;        // 0 fast, 1 random
        integer st;
        begin
            do_reset(8);
            if (profile == 1) prof_rand; else prof_fast;
            arm(ev[5:0], skip, dly, 2'd1, 8'd0, rlen);
            run_job(model, 16'h0060, start, stop, st);
            if (!trig_fired) `TBERR(("reset trigger (event %0d skip %0d) never fired, job status %0d", ev, skip, st))
            else begin
                if (st != 3) `TBERR(("job was not aborted by the datapath reset (event %0d skip %0d): status %0d", ev, skip, st))
                while (!rst_n) @(posedge clk);
                idle_check;
                repeat (2) @(posedge clk);
                abort_run <= 1'b0;
                @(posedge clk);
                // functional recovery: a fresh job after the reset, everything compared again
                prof_fast;
                run_job(1, 16'h0061, 47, 49, st);
                if (st != 0) `TBERR(("recovery job after the reset (event %0d skip %0d): status %0d", ev, skip, st))
                wait_clk(10);
            end
        end
    endtask
    task scen_resets;
        integer k, np;
        begin
            scen_begin("resets");
            warm_pages;
            np = quick ? 2 : 1;
            // event-aligned resets during a helmet job (8-cycle reset stretch)
            reset_run(EV_JOB_START, 0, 0, 8, 1, 47, 52, 0);
            reset_run(EV_JOB_START, 0, 2, 8, 1, 47, 52, 0);
            reset_run(EV_JOB_START, 0, 9, 8, 1, 47, 52, 0);
            reset_run(EV_DISPATCH, 0, 1, 8, 1, 47, 52, 0);
            reset_run(EV_HS, 0, 0, 8, 1, 47, 52, 0);
            reset_run(EV_RL_REQ, 0, 0, 8, 1, 47, 52, 0);
            reset_run(EV_RL_BUNDLE, 0, 0, 8, 1, 47, 52, 0);
            reset_run(EV_WL_LOAD, 0, 0, 8, 1, 47, 52, 0);
            reset_run(EV_WL_LOADDONE, 0, 0, 8, 1, 47, 52, 0);
            reset_run(EV_SL_REQ, 0, 0, 8, 1, 47, 52, 0);
            reset_run(EV_SL_REQ, 1, 2, 8, 1, 47, 52, 0);
            reset_run(EV_SL_DONE, 0, 1, 8, 1, 47, 52, 0);
            reset_run(EV_OS_BIND, 0, 0, 8, 1, 47, 52, 0);
            reset_run(EV_OS_CLAIM, 0, 0, 8, 1, 47, 52, 0);
            reset_run(EV_OS_CLAIM, 1, 1, 8, 1, 47, 52, 0);
            reset_run(EV_SETUP, 0, 0, 8, 1, 47, 52, 0);
            reset_run(EV_SETUP, 1, 3, 8, 1, 47, 52, 0);
            reset_run(EV_DONE_RISE, 0, 0, 8, 1, 47, 52, 0);
            reset_run(EV_REL_VALID, 0, 0, 8, 1, 47, 52, 0);
            reset_run(EV_OS_SEAL, 0, 0, 8, 1, 47, 52, 0);
            reset_run(EV_TW_REQ, 0, 0, 8, 1, 47, 52, 0);
            reset_run(EV_TW_DONE, 0, 1, 8, 1, 47, 52, 0);
            reset_run(EV_OS_RETIRE, 0, 0, 8, 1, 47, 52, 0);
            reset_run(EV_OS_RELEASE, 0, 0, 8, 1, 47, 52, 0);
            reset_run(EV_OS_CLAIM, 2, 0, 8, 1, 47, 52, 0);
            reset_run(EV_PARAM, 0, 1, 8, 1, 47, 52, 0);
            reset_run(EV_WL_REL, 0, 0, 8, 1, 47, 52, 0);
            reset_run(EV_OS_BANKREL, 0, 0, 8, 1, 47, 52, 0);
            reset_run(EV_NODE_DONE, 0, 0, 8, 1, 47, 52, 0);
            reset_run(EV_NODE_DONE, 1, 4, 8, 1, 47, 52, 0);
            // non-conv / LIF
            reset_run(EV_NC_START, 0, 2, 8, 0, 9, 13, 0);
            reset_run(EV_NC_DONE, 0, 0, 8, 0, 9, 13, 0);
            reset_run(EV_NC_START, 1, 1, 8, 0, 9, 13, 0);
            // cycle-aligned resets and reset lengths (1, 2, 3 cycles: control state must still recover)
            for (k = 1; k <= 8; k = k + 1) reset_run(EV_CYCLE, 40 * k * k, 0, (k % 3) + 1, 1, 47, 52, 0);
            reset_run(EV_CYCLE, 5, 0, 8, 1, 47, 52, 1);
            reset_run(EV_CYCLE, 700, 0, 8, 1, 47, 52, 1);
            reset_run(EV_CYCLE, 2300, 0, 1, 1, 47, 52, 1);
            if (!quick) begin
                reset_run(EV_SETUP, 20, 0, 8, 2, 60, 64, 1);
                reset_run(EV_SETUP, 7, 1, 8, 3, 72, 82, 1);
                reset_run(EV_SETUP, 3, 0, 8, 0, 0, 3, 1);
            end
            scen_end("resets");
        end
    endtask

    // ---- scenario errprobe (explicit +SCEN_errprobe only, observations, no error counting beyond the generic monitors):
    //      what the DUT does with a done-with-error and with a fault latched while idle (behaviour not fixed by the contract)
    task probe_run;
        input integer kind;           // 0 wl_done_error at the LOAD done, 1 tw_done_error, 2 child fault latched while idle, then dispatch
        integer st, w;
        begin
            do_reset(8);
            prof_fast;
            exp_fault_en = 1'b1; exp_fault_code = 8'h09; exp_fault_alt = 8'h0B;
            probe_derr = 1'b1;
            case (kind)
                0: begin arm(EV_HS, 0, 0, 2'd2, 8'h80, 0); end
                1: begin arm(EV_OS_SEAL, 0, 0, 2'd2, 8'h80, 0); end
                default: begin end
            endcase
            if (kind == 2) begin
                // fault latched while the engine idles (after reset, before the job): sticky wl_fault code 09
                @(negedge clk); inj_wl_code = 8'h09;
                arm(EV_CYCLE, 2, 0, 2'd2, 8'h02, 0);
                repeat (20) @(posedge clk);
                $display("TB: OBSERVATION idle fault: node_fault %b code %h while no node is dispatched", node_fault, node_fault_code);
            end
            run_job(1, 16'h00B0, 47, 49, st);
            w = 0;
            while (w < 40 && !fault_seen) begin @(posedge clk); w = w + 1; end
            $display("TB: OBSERVATION errprobe kind %0d: job status %0d, node_fault %b code %h, nd_cnt %0d", kind, st, node_fault, node_fault_code, nd_cnt);
            exp_fault_en = 1'b0;
            probe_derr = 1'b0;
        end
    endtask
    task scen_errprobe;
        begin
            scen_begin("errprobe");
            probe_run(0); probe_run(1); probe_run(2);
            scen_end("errprobe");
        end
    endtask

    // ---- scenario slowinit: the real source-loader init sweep (2,048 cycles) is still running when the first node is dispatched
    task scen_slowinit;
        integer st;
        begin
            scen_begin("slowinit");
            @(negedge clk);
            k_sl_init = 16'd2100;
            do_reset(8);
            k_first_gap = 3;
            run_job(1, 16'h00A0, 47, 49, st);
            if (st != 0) `TBERR(("slowinit: job started during the init sweep: status %0d", st))
            @(negedge clk);
            k_sl_init = 16'd64;
            k_first_gap = 40;
            scen_end("slowinit");
        end
    endtask

    // ---- scenario: engine_progress / hangs (no synthetic pulses: a hung child keeps the engine silent)
    task hang_run;
        input integer which;          // 0 weight load, 1 source load, 2 tile controller (parent never done), 3 writer, 4 non-conv, 5 record loader
        integer st, w, nd0, np0, np1, c0;
        begin
            do_reset(8);
            prof_fast;
            @(negedge clk);
            k_silent = 1'b1;
            hang_expected = 1'b1;
            exp_fault_en = 1'b1; exp_fault_code = 8'h0B; exp_fault_alt = 8'h04;
            case (which)
                0: k_wl_hang = 1'b1;
                1: k_sl_hang = 1'b1;
                2: begin k_par_min = 16'd30000; k_par_max = 16'd30000; end
                3: k_tw_hang = 1'b1;
                4: k_nc_hang = 1'b1;
                default: k_rl_hang = 1'b1;
            endcase
            nd0 = nd_cnt;
            c0 = par_n_cmd;
            set_job((which == 4) ? 0 : 1, 16'h0070, (which == 4) ? 9 : 47);
            repeat (3) @(posedge clk);
            job_start <= 1'b1; @(posedge clk); job_start <= 1'b0;
            repeat (k_first_gap) @(posedge clk);
            pres_idx = (which == 4) ? 9 : 47;
            pres_tog <= ~pres_tog;
            // the child is hung: after a settling time the engine must be completely silent (no synthetic engine_progress)
            w = 0;
            while (w < 1000 && !fault_seen) begin @(posedge clk); w = w + 1; end
            np0 = nprog_total;
            while (w < 3500 && !fault_seen) begin @(posedge clk); w = w + 1; end
            np1 = nprog_total;
            checks = checks + 4;
            if (!fault_seen) begin
                if (np1 != np0) `TBERR(("hang %0d: %0d engine_progress pulses in 2,500 silent cycles (a genuine hang must stay visible to the watchdog)", which, np1 - np0))
                if (nd_cnt != nd0) `TBERR(("hang %0d: node_done in spite of the hung child", which))
                case (which)
                    0, 1, 5: if (par_n_cmd != c0) `TBERR(("hang %0d: a command was issued although the load / record never completed", which))
                    2:       if (par_n_cmd - c0 != 1 || done_cnt != 0) `TBERR(("hang 2: commands %0d done %0d (expected exactly 1 issued, none done)", par_n_cmd - c0, done_cnt))
                    3:       if (tw_cnt != 1 || twd_cnt != 0) `TBERR(("hang 3: writer jobs %0d done %0d (expected 1 / 0)", tw_cnt, twd_cnt))
                    4:       if (nc_cnt != 1 || ncd_cnt != 0) `TBERR(("hang 4: non-conv started %0d done %0d (expected 1 / 0)", nc_cnt, ncd_cnt))
                    default: ;
                endcase
            end else begin
                $display("TB: OBSERVATION hang %0d: node_fault raised by the DUT itself (code %h) after %0d cycles", which, node_fault_code, w);
            end
            hang_expected = 1'b0;
            exp_fault_en = 1'b0;
            @(negedge clk);
            k_silent = 1'b0;
        end
    endtask
    task scen_progress;
        integer w;
        begin
            scen_begin("progress");
            warm_pages;
            for (w = 0; w < 6; w = w + 1) hang_run(w);
            scen_end("progress");
        end
    endtask

    // ---- scenario: stress (random backpressure everywhere, slow writer, minimal command time)
    task scen_stress;
        integer st;
        begin
            scen_begin("stress");
            prof_rand;
            run_job(2, 16'h0080, 60, -1, st);
            if (st != 0) `TBERR(("stress/random plate: status %0d", st))
            run_job(3, 16'h0081, 72, -1, st);
            if (st != 0) `TBERR(("stress/random OCR: status %0d", st))
            prof_slowwr;
            run_job(1, 16'h0082, 47, -1, st);
            if (st != 0) `TBERR(("stress/slow writer helmet: status %0d", st))
            run_job(2, 16'h0083, 60, 66, st);
            if (st != 0) `TBERR(("stress/slow writer plate: status %0d", st))
            k_os_min = 40; k_os_max = 100;                      // very slow store control replies (no timing assumption of the engine)
            run_job(1, 16'h0086, 47, 52, st);
            if (st != 0) `TBERR(("stress/slow store replies helmet: status %0d", st))
            prof_fast;
            k_par_min = 8; k_par_max = 8; k_par_gmin = 3; k_par_gmax = 3; k_par_lead = 2; k_tw_min = 0; k_tw_max = 0; k_sl_min = 2; k_sl_max = 2;
            run_job(2, 16'h0084, 60, -1, st);
            if (st != 0) `TBERR(("stress/minimal command time plate: status %0d", st))
            k_par_gmin = 0; k_par_gmax = 0;                     // parent idle again in the cycle after release_valid (reduced parent)
            run_job(1, 16'h0085, 47, -1, st);
            if (st != 0) `TBERR(("stress/zero parent gap helmet: status %0d", st))
            scen_end("stress");
        end
    endtask

    // ---- evidence scenario (explicit +SCEN_obscmd only): C/H/W damaged in the command-embedded descriptor only
    task scen_obscmd;
        integer st, b;
        begin
            scen_begin("obscmd");
            for (b = 5; b <= 7; b = b + 1) begin
                do_reset(8);
                prof_fast;
                k_rl_corrupt = (8'd1 << b); k_rl_cnode = 8'hFF;
                exp_fault_en = 1'b1; exp_fault_code = 8'h09; exp_fault_alt = 8'hFF;
                run_job(1, 16'h0043, 47, 47, st);
                $display("TB: OBSERVATION obscmd bit %0d: job status %0d, store ops before the fault %0d, commands issued %0d", b, st, os_n_ops, par_n_cmd);
                wait_clk(20);
                exp_fault_en = 1'b0;
                k_rl_corrupt = 0;
            end
            scen_end("obscmd");
        end
    endtask

    // ---- scenario coarse13 (explicit only): the coarse chain 0..13 with the fast environment (LIF, SPIKE, ADD, UP2X-free prefix)
    task scen_coarse13;
        integer st;
        begin
            scen_begin("coarse13");
            run_job(0, 16'h00C0, 0, 13, st);
            if (st != 0) `TBERR(("coarse13: status %0d", st))
            scen_end("coarse13");
        end
    endtask

    // ---- scenario: OCR template with ocr_edge8 = 1 / tile_w = 8 (generator of the draft): the engine overrides per command
    task scen_edge8;
        integer st;
        reg sv_e8;
        reg [15:0] sv_tw;
        begin
            scen_begin("edge8");
            sv_e8 = u_rl.t_cmd[82][1897];
            sv_tw = u_rl.t_cmd[82][2420:2405];
            u_rl.t_cmd[82][1897] = 1'b1;
            u_rl.t_cmd[82][2420:2405] = 16'd8;
            run_job(3, 16'h0090, 72, -1, st);
            if (st != 0) `TBERR(("edge8: OCR job status %0d", st))
            u_rl.t_cmd[82][1897] = sv_e8;
            u_rl.t_cmd[82][2420:2405] = sv_tw;
            scen_end("edge8");
        end
    endtask

    // ---- main -------------------------------------------------------------------------------------------------
    reg all_s;
    integer seedv, dummy_r;
    initial begin
        job_model = 2'd0; job_frame_id = 16'd0; job_start_node = 8'd0; job_wrow_base = 12'd0; job_wparam_base = 20'd0; job_start = 1'b0;
        inj_rl = 0; inj_wl = 0; inj_sl = 0; inj_tw = 0; inj_nc = 0; inj_par = 0; inj_wl_derr = 0; inj_tw_err = 0; inj_canon_lvl = 0;
        inj_rl_kind = 0; inj_wl_code = 0; inj_sl_code = 0; inj_tw_code = 0; inj_nc_code = 0; inj_canon_code = 8'h09; os_fault_to_canon = 1'b1;
        k_rl_min = 6; k_rl_max = 6; k_rl_first = 10; k_rl_rnd = 0; k_rl_hang = 0; k_silent = 0; k_rl_corrupt = 0; k_rl_cnode = 8'hFF;
        k_wl_base = 6; k_wl_row = 4; k_wl_rnd = 0; k_wl_rnd_ready = 0; k_wl_hang = 0;
        k_sl_min = 6; k_sl_max = 6; k_sl_div = 0; k_sl_rnd_ready = 0; k_sl_hang = 0;
        k_tw_min = 4; k_tw_max = 4; k_tw_rnd_ready = 0; k_tw_hang = 0;
        k_os_min = 0; k_os_max = 0; k_os_rnd_ready = 0;
        k_par_min = 14; k_par_max = 14; k_par_gmin = 3; k_par_gmax = 3; k_par_lead = 4;
        k_nc_min = 8; k_nc_max = 8; k_nc_hang = 0; k_sl_init = 16'd64;
        if ($test$plusargs("VERBOSE")) verbose = 1;
        if ($test$plusargs("QUICK")) quick = 1;
        if (!$value$plusargs("SEED=%d", seedv)) seedv = 1;
        dummy_r = $urandom(seedv);
        load_vectors;
        all_s = $test$plusargs("SCEN_all") || !( $test$plusargs("SCEN_smoke") || $test$plusargs("SCEN_full") || $test$plusargs("SCEN_timing") || $test$plusargs("SCEN_handshake") ||
                $test$plusargs("SCEN_prefetch") || $test$plusargs("SCEN_dispatch") || $test$plusargs("SCEN_record") || $test$plusargs("SCEN_faults") ||
                $test$plusargs("SCEN_resets") || $test$plusargs("SCEN_progress") || $test$plusargs("SCEN_stress") || $test$plusargs("SCEN_edge8") || $test$plusargs("SCEN_obscmd") || $test$plusargs("SCEN_faultmini") || $test$plusargs("SCEN_coarse13") || $test$plusargs("SCEN_slowinit") || $test$plusargs("SCEN_errprobe"));
        wait (rst_n === 1'b1);
        repeat (10) @(posedge clk);
        abort_run = 1'b0;
        if (vec_ok) begin
            if (all_s || $test$plusargs("SCEN_smoke"))     scen_smoke;
            if (all_s || $test$plusargs("SCEN_timing"))    scen_timing;
            if (all_s || $test$plusargs("SCEN_handshake")) scen_handshake;
            if (all_s || $test$plusargs("SCEN_prefetch"))  scen_prefetch;
            if (all_s || $test$plusargs("SCEN_dispatch"))  scen_dispatch;
            if (all_s || $test$plusargs("SCEN_record"))    scen_record;
            if (all_s || $test$plusargs("SCEN_edge8"))     scen_edge8;
            if (all_s || $test$plusargs("SCEN_progress"))  scen_progress;
            if (all_s || $test$plusargs("SCEN_faults"))    scen_faults;
            if (all_s || $test$plusargs("SCEN_resets"))    scen_resets;
            if (all_s || $test$plusargs("SCEN_stress"))    scen_stress;
            if ($test$plusargs("SCEN_obscmd"))             scen_obscmd;
            if ($test$plusargs("SCEN_faultmini"))          scen_faultmini;
            if ($test$plusargs("SCEN_coarse13"))           scen_coarse13;
            if ($test$plusargs("SCEN_errprobe"))           scen_errprobe;
            if (all_s || $test$plusargs("SCEN_slowinit"))  scen_slowinit;
            if (all_s || $test$plusargs("SCEN_full"))      scen_full;
        end
        repeat (50) @(posedge clk);
        final_report;
    end

    // global cycle cap: a livelock of the testbench itself must not hang the regression
    integer maxcyc;
    initial begin maxcyc = 90000000; if ($value$plusargs("MAXCYC=%d", maxcyc)) ; end
    always @(posedge clk) if (cyc > maxcyc) begin
        $display("TB_P10_NODE_EXEC: FAIL checks=%0d errors=%0d (cycle cap reached)", checks + stub_checks, errors + stub_errs + 1);
        $fatal(1, "TB_P10_NODE_EXEC: cycle cap");
    end

    task final_report;
        integer te;
        begin
            te = errors + stub_errs;
            $display("TB: COVERAGE commands compared %0d (reference 3939 per full program), load jobs %0d, writer jobs %0d, store ops %0d, weight requests %0d, non-conv jobs %0d",
                     nsetup_total, nunit_total, ntw_total, nos_total, nwl_total, nnc_total);
            $display("TB: COVERAGE nodes completed %0d, prefetch requests %0d, fallback requests %0d, faults injected/seen %0d, engine_progress pulses %0d (%0d work units), LIF nodes cold %0d warm %0d",
                     nnode_done_total, nprefetch_total, nfallback_total, nfault_total, nprog_total, nprog_fwd, n_lif_cold, n_lif_warm);
            $display("TB: TIMING (S3.3) max observed / limit: release_valid after release_ready %0d/2 (%0d samples), setup after parent idle %0d/3 (%0d), SEAL after done %0d/3 (%0d), writer job after SEAL reply %0d/3 (%0d), node_done after last ack %0d/40 (%0d), job_start -> first record request %0d/20, child fault -> node_fault %0d/8 (%0d)",
                     max_dt_rel, stat_rel_chk, max_dt_setup, stat_setup_chk, max_dt_seal, stat_seal_chk, max_dt_tw, stat_tw_chk, max_dt_nd, stat_nd_chk, max_dt_js, max_dt_fault, stat_fault_chk);
            $display("TB: OBSERVATION command 0 started before the second initial TILE_CLAIM reply in %0d store sequences (S4.1 EXEC vs W16 wording)", stat_early_start);
            $display("TB: per-block errors: tb %0d rl %0d wl %0d sl %0d tw %0d os %0d par %0d nc %0d; scenarios run %0d, with errors %0d",
                     errors, rl_errs, wl_errs, sl_errs, tw_errs, os_errs, par_errs, nc_errs, nscen_run, nscen_fail);
            if (!vec_ok) te = te + 1;
            if (nscen_run == 0) te = te + 1;
            if (te == 0) begin
                $display("TB_P10_NODE_EXEC: PASS checks=%0d errors=0", checks + stub_checks);
                $finish;
            end else begin
                $display("TB_P10_NODE_EXEC: FAIL checks=%0d errors=%0d", checks + stub_checks, te);
                $fatal(1, "TB_P10_NODE_EXEC: FAIL errors=%0d", te);
            end
        end
    endtask
endmodule
