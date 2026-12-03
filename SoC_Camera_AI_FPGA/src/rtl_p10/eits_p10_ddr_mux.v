// eits_p10_ddr_mux - engine-side DDR sub-bus multiplexer (Phase 12 contract S2, work package WP4).
//
// Sits between the five engine read requesters / four write sources and the single engine DDR master pair
// (mem_rd_* / mem_wr_*, S2.1) that the SoC glue (T-05) connects to eits_p10_ddr_arb clients 2 and 3.
// Single clock clk, synchronous active-low reset rst_n (the GLOBAL reset: this block is NOT in the datapath reset,
// S1.3).  Control state is reset, data registers are not.
//
// READ SIDE (S2.2 / S2.3)
//   Requesters R0 record_loader, R1 weight_loader, R2 source_loader, R3 nonconv, R4 lif.
//   rq_valid_r / rq_ready_r / rq_addr_r[31:0] / rq_beats_r[7:0]: valid is held with stable payload until ready; valid must
//   not depend combinationally on any rq_ready_*.  Address bits [4:0] are ignored (forced 0 on the master port).  beats
//   must be 1..MAX_BEATS (16), for R0 additionally <= R0_FIFO_DEPTH; any other value is a requester bug: the request is
//   consumed (the handshake completes) but NOT forwarded and the fault is raised (code 0x0B).
//   One request is granted per cycle (round robin among the valid requesters whose outstanding-request cap is not reached
//   while the tag FIFO has room).  The granted request goes through a 2-entry register slice (registered
//   ready: rq_ready depends on registers and rq_valid only) to mem_rd_req_*, and {requester id, beats} is pushed
//   into the TAG_DEPTH-entry tag FIFO.  Outstanding caps (requests): CAP0 1, CAP1 8, CAP2 24, CAP3 16, CAP4 8, total
//   TAG_DEPTH 32.  A request counts as outstanding from its grant until its last beat is taken from the master port.
//   Return path: beats arrive in request order from mem_rd_data_*; the tag FIFO head names the owner; a beat enters one
//   register slice (the shared bus rd_data/rd_last/rd_error plus one registered rd_valid_r per requester R1..R4,
//   mandatory slice (a)); the requester takes it with rd_ready_r, which must be a register output of the requester
//   (mandatory slice (b)); mem_rd_data_ready is then a short function of registers: it is high whenever the slice is
//   empty or is being emptied.  A slow consumer on R1..R4 blocks the in-order return path (accepted head-of-line blocking,
//   bounded by the requesters).  A beat delivered by the master while the tag FIFO is empty is dropped and raises the
//   fault.  With CHECK_PROTO the position of mem_rd_data_last is checked against the requested beat count (beats of a
//   failing request, mem_rd_data_error = 1, are exempt).
//   R0 absorb FIFO (finding A1/B4): the return path of R0 does not use the shared slice register of the other requesters:
//   its beats are written (one per cycle) from the slice into a R0_FIFO_DEPTH x 258 bit (data, last, error) FIFO and leave
//   through the dedicated port group rd_valid_0 / rd_ready_0 / rd0_data / rd0_last / rd0_error (first-word-fall-through).
//   Storage style follows contract rule MR-3 (S3.1): a BSRAM with a synchronous read and a one-word bypass register when
//   258 x R0_FIFO_DEPTH >= 380 x ceil(258/36), explicit flip-flops otherwise; both styles have identical cycle behaviour.
//   A new R0 request is only granted after the previous R0
//   request was taken completely (all its beats consumed from the FIFO), so with beats <= R0_FIFO_DEPTH the FIFO can
//   never overflow and a byte-serial consumer (33 cycles per beat) never blocks the return path of R1..R4.
//   R0_FIFO_DEPTH = 0 selects the bypass: R0 shares the slice and rd_data, rd_valid_0/rd_ready_0 are the slice handshake
//   of R0 and rd0_data/last/error equal rd_data/last/error (the R0 consumer must then accept 1 beat/cycle).
//   mem_rd_data_error is delivered with the beats of the failing request (per beat, qualified by rd_valid).
//
// WRITE SIDE (S2.2)
//   Sources W0 tensor_writer, W1 head_writer, W2 nonconv, W3 lif: wq_valid_w / wq_ready_w / wq_addr_w / wq_data_w /
//   wq_mask_w (byte enable, 1 = byte written) / wq_last_w (last beat of a request: 1..16 beats at consecutive 32 B
//   addresses).  wr_sel[1:0] statically selects the active source (set by node_exec per node); only the selected source
//   sees wq_ready.  A request is atomic: once its first beat was taken the same source stays selected until its last
//   beat (wr_sel may change at any time).  The selected source is multiplexed into one output register (slice (e)) that
//   drives mem_wr_*; the mask is passed UNCHANGED (byte enable, the arbiter inverts once); address bits [4:0] are forced 0.
//   Write completions: the mem_wr_rsp_done pulses (one per request, in request order) are routed to the source that
//   owns the oldest request through a WR_CAP-entry write tag FIFO and delivered as the 1-cycle pulse wr_done_w;
//   mem_wr_rsp_error (normally asserted together with the done pulse of the failing request; any assertion while a
//   request is outstanding is accepted) is forwarded to the same owner as wr_err_w.  At most WR_CAP requests are
//   outstanding (a new request is only started below that limit).
//
// ABORT (S1.3)
//   abort_req (level or pulse, = soft_reset_pulse | node_fault): the block clears the R0 FIFO and the return slice in the
//   cycle abort_req is seen and from the next cycle on grants no read request and takes no write beat; every outstanding
//   read becomes an orphan (its beats are consumed and dropped), every outstanding write completion is consumed (never
//   delivered); a write request cut in the middle is terminated by ONE extra beat with mask 0 and last = 1 at the next
//   consecutive address (no byte is written) so that the downstream request framing stays intact.  The block leaves the
//   abort state when abort_req is low, rd_outstanding == 0 and wr_outstanding == 0; that moment also clears the sticky
//   fault.  idle is low during the whole abort sequence.
//
// STATUS / FAULT
//   rd_outstanding[5:0]  read requests granted whose last beat was not yet taken from the master (orphans included)
//   wr_outstanding[5:0]  write requests started (first beat taken) whose completion did not return yet
//   idle                 R1..R4 and all write sources quiescent: no outstanding request, no beat in the return slice,
//                        not aborting.  R0 (the background record prefetch) is NOT part of idle: r0_idle = no R0 request
//                        outstanding, no R0 beat in the slice or in the FIFO
//   fault / fault_code   sticky until the end of an abort sequence (or rst_n); fault_code = 0x0B while fault = 1.
//                        Causes: request with an illegal beat count, read beat without outstanding request, wrong
//                        mem_rd_data_last position, write completion without outstanding request, R0 FIFO overflow
//                        attempt, write request longer than 16 beats or with non consecutive addresses
//   progress             1-cycle pulse (registered) for every DDR request/beat/completion seen at the master port
//
// Parameters: CAP0..CAP4 caps (<= 63), TAG_DEPTH total outstanding reads (<= 63), R0_FIFO_DEPTH (0 or a power of two
// >= 2), MAX_BEATS (1..255; also the write request limit), WR_CAP outstanding writes (<= 63), CHECK_PROTO (1 = glue and
// writer protocol checks on).  CAP0 above 1 only has an effect with R0_FIFO_DEPTH = 0 (with the FIFO the R0 requests are
// serialised, see above).
//
// PORTS (r = requester 0..4, w = write source 0..3; all synchronous to clk)
//   clk, rst_n, abort_req
//   requesters       rq_valid_r, rq_ready_r (out), rq_addr_r[31:0], rq_beats_r[7:0]
//   read return R0   rd_valid_0 (out), rd_ready_0, rd0_data[255:0] (out), rd0_last (out), rd0_error (out)
//   read return R1-4 rd_data[255:0], rd_last, rd_error (out, shared bus), rd_valid_r (out), rd_ready_r (in) for r = 1..4
//   write sources    wr_sel[1:0], wq_valid_w, wq_ready_w (out), wq_addr_w[31:0], wq_data_w[255:0], wq_mask_w[31:0],
//                    wq_last_w, wr_done_w (out), wr_err_w (out)
//   master read      mem_rd_req_valid/ready/addr[31:0]/beats[15:0], mem_rd_data_valid/ready/data[255:0]/last/error
//   master write     mem_wr_valid/ready/addr[31:0]/data[255:0]/mask[31:0]/last, mem_wr_rsp_done, mem_wr_rsp_error
//   status           rd_outstanding[5:0], wr_outstanding[5:0], idle, r0_idle, fault, fault_code[7:0], progress
//
// COMBINATIONAL PATHS (checked structurally by tools/ddr_mux_cones.py): rq_ready_r <- rq_valid_*; mem_rd_data_ready <-
// rd_ready_1..4; wq_ready_w <- mem_wr_ready; wr_done_w/wr_err_w <- mem_wr_rsp_done/error; every other output is a register.
// wr_sel is sampled into a register while no write request is open, so a source sees wq_ready one cycle after wr_sel
// selected it.
//
// Area: see tools/ddr_mux_area.py (Yosys synth_gowin analogue of the contract; MR-3 storage style).

`default_nettype none

module eits_p10_ddr_mux #(
    parameter integer CAP0          = 1,    // R0 record loader outstanding requests
    parameter integer CAP1          = 8,    // R1 weight loader
    parameter integer CAP2          = 24,   // R2 source loader
    parameter integer CAP3          = 16,   // R3 non-conv executor
    parameter integer CAP4          = 8,    // R4 LIF
    parameter integer TAG_DEPTH     = 32,   // total outstanding read requests (tag FIFO)
    parameter integer R0_FIFO_DEPTH = 16,   // R0 absorb FIFO (beats), 0 = bypass
    parameter integer MAX_BEATS     = 16,   // longest request (beats)
    parameter integer WR_CAP        = 32,   // outstanding write requests
    parameter integer CHECK_PROTO   = 1,    // glue / writer protocol checks
    parameter integer R0_CHECKS_ONE_BEAT = 0, // record client owns single-beat LAST validation
    parameter integer NO_R4_BYPASS  = 0,    // 1: isolate R4 (LIF) rd_ready_4 from combinational mem_rd_data_ready
    parameter integer WR_SKID       = 1     // 1: 2-entry write skid (wo+ws); 0: single output reg wo (saves 317 FF + ~315 LUT)
) (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         abort_req,

    // ------------------------------------------------------------------ read requesters (S2.2)
    input  wire         rq_valid_0,
    output wire         rq_ready_0,
    input  wire [31:0]  rq_addr_0,
    input  wire [7:0]   rq_beats_0,
    input  wire         rq_valid_1,
    output wire         rq_ready_1,
    input  wire [31:0]  rq_addr_1,
    input  wire [7:0]   rq_beats_1,
    input  wire         rq_valid_2,
    output wire         rq_ready_2,
    input  wire [31:0]  rq_addr_2,
    input  wire [7:0]   rq_beats_2,
    input  wire         rq_valid_3,
    output wire         rq_ready_3,
    input  wire [31:0]  rq_addr_3,
    input  wire [7:0]   rq_beats_3,
    input  wire         rq_valid_4,
    output wire         rq_ready_4,
    input  wire [31:0]  rq_addr_4,
    input  wire [7:0]   rq_beats_4,

    // ------------------------------------------------------------------ read return: R0 (absorb FIFO port group)
    output wire         rd_valid_0,
    input  wire         rd_ready_0,
    output wire [255:0] rd0_data,
    output wire         rd0_last,
    output wire         rd0_error,

    // ------------------------------------------------------------------ read return: shared bus of R1..R4
    output wire [255:0] rd_data,
    output wire         rd_last,
    output wire         rd_error,
    output wire         rd_valid_1,
    input  wire         rd_ready_1,
    output wire         rd_valid_2,
    input  wire         rd_ready_2,
    output wire         rd_valid_3,
    input  wire         rd_ready_3,
    output wire         rd_valid_4,
    input  wire         rd_ready_4,

    // ------------------------------------------------------------------ write sources (S2.2)
    input  wire [1:0]   wr_sel,
    input  wire         wq_valid_0,
    output wire         wq_ready_0,
    input  wire [31:0]  wq_addr_0,
    input  wire [255:0] wq_data_0,
    input  wire [31:0]  wq_mask_0,
    input  wire         wq_last_0,
    output wire         wr_done_0,
    output wire         wr_err_0,
    input  wire         wq_valid_1,
    output wire         wq_ready_1,
    input  wire [31:0]  wq_addr_1,
    input  wire [255:0] wq_data_1,
    input  wire [31:0]  wq_mask_1,
    input  wire         wq_last_1,
    output wire         wr_done_1,
    output wire         wr_err_1,
    input  wire         wq_valid_2,
    output wire         wq_ready_2,
    input  wire [31:0]  wq_addr_2,
    input  wire [255:0] wq_data_2,
    input  wire [31:0]  wq_mask_2,
    input  wire         wq_last_2,
    output wire         wr_done_2,
    output wire         wr_err_2,
    input  wire         wq_valid_3,
    output wire         wq_ready_3,
    input  wire [31:0]  wq_addr_3,
    input  wire [255:0] wq_data_3,
    input  wire [31:0]  wq_mask_3,
    input  wire         wq_last_3,
    output wire         wr_done_3,
    output wire         wr_err_3,

    // ------------------------------------------------------------------ engine master, read (S2.1)
    output wire         mem_rd_req_valid,
    input  wire         mem_rd_req_ready,
    output wire [31:0]  mem_rd_req_addr,
    output wire [15:0]  mem_rd_req_beats,
    output wire         mem_rd_data_ready,
    input  wire         mem_rd_data_valid,
    input  wire [255:0] mem_rd_data,
    input  wire         mem_rd_data_last,
    input  wire         mem_rd_data_error,

    // ------------------------------------------------------------------ engine master, write (S2.1)
    output wire         mem_wr_valid,
    input  wire         mem_wr_ready,
    output wire [31:0]  mem_wr_addr,
    output wire [255:0] mem_wr_data,
    output wire [31:0]  mem_wr_mask,
    output wire         mem_wr_last,
    input  wire         mem_wr_rsp_done,
    input  wire         mem_wr_rsp_error,

    // ------------------------------------------------------------------ status
    output wire [5:0]   rd_outstanding,
    output wire [5:0]   wr_outstanding,
    output wire         idle,
    output wire         r0_idle,
    output wire         fault,
    output wire [7:0]   fault_code,
    output wire         progress
);

    // ====================================================================== constants
    function integer clog2;
        input integer v;
        integer i;
        begin
            clog2 = 0;
            for (i = v - 1; i > 0; i = i >> 1) clog2 = clog2 + 1;
        end
    endfunction

    localparam integer TAG_AW  = (TAG_DEPTH > 1) ? clog2(TAG_DEPTH) : 1;      // tag FIFO address width
    localparam integer BEATW   = clog2(MAX_BEATS + 1);                // width of a beat count 1..MAX_BEATS
    localparam integer TAGW    = 3 + BEATW;                           // {beats, requester id}
    localparam integer R0_AW   = (R0_FIFO_DEPTH > 1) ? clog2(R0_FIFO_DEPTH) : 1;
    localparam integer WR_AW   = (WR_CAP > 1) ? clog2(WR_CAP) : 1;
    localparam integer R0_LIM  = ((R0_FIFO_DEPTH == 0) || (R0_FIFO_DEPTH > MAX_BEATS)) ? MAX_BEATS : R0_FIFO_DEPTH;

    // sized copies of the integer parameters (part selects of 32 bit constants keep Verilator -Wall quiet)
    localparam [31:0]       TAGD_32  = TAG_DEPTH;
    localparam [31:0]       WRCAP_32 = WR_CAP;
    localparam [31:0]       LASTB_32 = MAX_BEATS - 1;                 // beats already taken when the last allowed beat arrives
    localparam [31:0]       R0D_32   = R0_FIFO_DEPTH;
    localparam [5:0]        TAGD_C   = TAGD_32[5:0];
    localparam [5:0]        WRCAP_C  = WRCAP_32[5:0];
    localparam [BEATW-1:0]  WR_LASTB = LASTB_32[BEATW-1:0];
    localparam [R0_AW:0]    R0_DEPTH_C = R0D_32[R0_AW:0];
    localparam [BEATW-1:0]  BEAT_ONE = 1;
    localparam [TAG_AW-1:0] TAG_ONE  = 1;
    localparam [R0_AW-1:0]  R0_ONE   = 1;
    localparam [WR_AW-1:0]  WR_ONE   = 1;

    function integer cap_of;
        input integer r;
        begin
            case (r)
                0: cap_of = CAP0;
                1: cap_of = CAP1;
                2: cap_of = CAP2;
                3: cap_of = CAP3;
                default: cap_of = CAP4;
            endcase
        end
    endfunction

    genvar gi;

    // ====================================================================== global state
    reg         abort_active_q;                     // abort sequence in progress (registered)
    wire        flush = abort_req | abort_active_q;     // clear the return slice and the R0 FIFO

    // ====================================================================== read requests: arbitration
    wire [4:0]   rq_valid_v = {rq_valid_4, rq_valid_3, rq_valid_2, rq_valid_1, rq_valid_0};
    wire [134:0] rq_a_f     = {rq_addr_4[31:5], rq_addr_3[31:5], rq_addr_2[31:5], rq_addr_1[31:5], rq_addr_0[31:5]};
    wire [39:0]  rq_b_f     = {rq_beats_4, rq_beats_3, rq_beats_2, rq_beats_1, rq_beats_0};
    wire         unused_ok  = &{1'b0, rq_addr_0[4:0], rq_addr_1[4:0], rq_addr_2[4:0], rq_addr_3[4:0], rq_addr_4[4:0],
                                wq_addr_0[4:0], wq_addr_1[4:0], wq_addr_2[4:0], wq_addr_3[4:0]};

    reg  [5:0]   tag_cnt_q;                         // outstanding read requests, all requesters (= tag FIFO level)
    reg          tag_ok_q;                          // registered (tag_cnt_q < TAGD_C)
    reg          tag_ne_q;                          // tag FIFO not empty
    (* syn_preserve = 1 *) reg tag_ne_hi_q;
    reg  [4:0]   sl_vld_q;                          // return slice: beat valid for requester r (one-hot or zero)
    reg          r0_ne_q;                           // R0 FIFO not empty
    reg          s_v_q;                             // request slice skid entry valid
    reg  [4:0]   rr_mask_q;                         // round robin: bits set above the last granted index

    wire [4:0]   cap_lt;                            // outstanding(r) < cap(r)
    wire [4:0]   cnt_zero;                          // outstanding(r) == 0
    // g_pending owns an accepted, tagged offer until the output slice has room.
    // Ready sees only registered occupancy, even when the native master stalls.
    reg g_pending;
    wire slot_ok = !g_pending || !s_v_q;
    wire         r0_free = (R0_FIFO_DEPTH == 0) ? 1'b1 : (cnt_zero[0] & ~sl_vld_q[0] & ~r0_ne_q);
    wire [4:0]   cap_ok  = {cap_lt[4:1], (cap_lt[0] & r0_free)};
    // Flat parallel 2-LUT round-robin arbiter; keep grant_ext isolated for external rq_ready_0..4
    // while allowing GowinSynthesis to compact internal elig_k -> grant_int -> push.
    wire [4:0]   elig_k  = rq_valid_v & cap_ok & {5{slot_ok & tag_ok_q & ~abort_active_q}};
    wire [4:0]   elig_m  = elig_k & rr_mask_q;
    wire         has_m   = |elig_m;
    wire [4:0]   gm_w    = {
        elig_m[4] & ~(|elig_m[3:0]),
        elig_m[3] & ~(|elig_m[2:0]),
        elig_m[2] & ~(|elig_m[1:0]),
        elig_m[1] & ~elig_m[0],
        elig_m[0]
    };
    wire [4:0]   ge_w    = {
        elig_k[4] & ~(|elig_k[3:0]),
        elig_k[3] & ~(|elig_k[2:0]),
        elig_k[2] & ~(|elig_k[1:0]),
        elig_k[1] & ~elig_k[0],
        elig_k[0]
    };
    wire [4:0]   grant_int = has_m ? gm_w : ge_w;
    (* syn_keep = 1 *) wire [4:0] grant_ext = has_m ? gm_w : ge_w;
    wire [4:0]   grant     = grant_int;
    wire         any_grant = |elig_k;

    // legal beat count (1..MAX_BEATS, R0: <= R0_LIM)
    wire [4:0]   bad_v;
    generate
        for (gi = 0; gi < 5; gi = gi + 1) begin : g_bad
            localparam [31:0] LIM_32 = (gi == 0) ? R0_LIM : MAX_BEATS;
            wire [7:0] b   = rq_b_f[gi*8 +: 8];
            if (LIM_32 >= 32'd255) begin : g_nolim            // every non zero 8 bit count is legal
                assign bad_v[gi] = (b == 8'd0);
            end else begin : g_lim
                wire [7:0] lim = LIM_32[7:0];
                assign bad_v[gi] = (b == 8'd0) | (b > lim);
            end
        end
    endgenerate
    wire         bad_grant = |(grant & bad_v);
    wire         push      = any_grant & ~bad_grant;   // a legal request enters the request slice and the tag FIFO

    // request payload select (AND-OR on the one-hot grant)
    reg [4:0] winner_q;
    reg [134:0] offered_addr_q;
    reg [5*BEATW-1:0] offered_beats_q;
    wire stage_issue = g_pending && !s_v_q;
    always @(posedge clk) begin
        if (!rst_n) g_pending <= 1'b0;
        else if (slot_ok) g_pending <= push;
        if (slot_ok) winner_q <= grant;
    end
    reg [26:0] sel_addr;
    reg [BEATW-1:0] stage_beats;
    reg [BEATW-1:0] sel_beats;
    integer ri;
    always @* begin
        sel_addr = 0;
        stage_beats = 0;
        sel_beats = 0;
        for (ri=0;ri<5;ri=ri+1) begin
            sel_addr = sel_addr | ({27{winner_q[ri]}} & offered_addr_q[ri*27+:27]);
            stage_beats = stage_beats | ({BEATW{winner_q[ri]}} & offered_beats_q[ri*BEATW+:BEATW]);
            sel_beats = sel_beats | ({BEATW{grant[ri]}} & rq_b_f[ri*8+:BEATW]);
        end
    end
    generate for (gi=0;gi<5;gi=gi+1) begin : g_offer
        // Capture payload independently at each requester. Taking the grant
        // and writing its tag are still the same architectural event.
        always @(posedge clk) if (slot_ok) begin
            offered_addr_q[gi*27+:27] <= rq_a_f[gi*27+:27];
            offered_beats_q[gi*BEATW+:BEATW] <= rq_b_f[gi*8+:BEATW];
        end
    end endgenerate
    wire [2:0]   sel_id = {grant[4], (grant[2] | grant[3]), (grant[1] | grant[3])};

    assign rq_ready_0 = grant_ext[0];
    assign rq_ready_1 = grant_ext[1];
    assign rq_ready_2 = grant_ext[2];
    assign rq_ready_3 = grant_ext[3];
    assign rq_ready_4 = grant_ext[4];

    always @(posedge clk) begin
        if (!rst_n)         rr_mask_q <= 5'b11111;
        else if (any_grant) rr_mask_q <= {|grant[3:0], |grant[2:0], |grant[1:0], grant[0], 1'b0};
    end

    // ====================================================================== read request slice (2 entries, registered ready)
    reg               o_v_q;
    reg  [26:0]       o_a_q, s_a_q;
    reg  [BEATW-1:0]  o_b_q, s_b_q;
    wire              o_pop = o_v_q & mem_rd_req_ready;
    always @(posedge clk) begin
        if (!rst_n) begin
            o_v_q <= 1'b0;
            s_v_q <= 1'b0;
        end else begin
            if (stage_issue) begin
                if (!o_v_q || o_pop) o_v_q <= 1'b1;            // straight into the output stage
                else                 s_v_q <= 1'b1;            // output stage busy: skid entry (slot_ok: it is free)
            end else if (o_pop) begin
                if (s_v_q) s_v_q <= 1'b0;                      // skid entry moves to the output stage
                else       o_v_q <= 1'b0;
            end
        end
    end
    always @(posedge clk) begin
        if (stage_issue && (!o_v_q || o_pop)) begin
            o_a_q <= sel_addr;
            o_b_q <= stage_beats;
        end else if (o_pop && s_v_q) begin
            o_a_q <= s_a_q;
            o_b_q <= s_b_q;
        end
        if (stage_issue && o_v_q && !o_pop) begin
            s_a_q <= sel_addr;
            s_b_q <= stage_beats;
        end
    end
    assign mem_rd_req_valid = o_v_q;
    assign mem_rd_req_addr  = {o_a_q, 5'd0};
    assign mem_rd_req_beats = {{(16-BEATW){1'b0}}, o_b_q};

    // ====================================================================== tag FIFO
    // MR-3: TAGW x TAG_DEPTH = 8 x 32 = 256 bits < 380 x ceil(8/36), so explicit flip-flops.
    // Pre-register tag_head_q to remove the 32:1 MUX2_LUT8 from head_oh -> sl_vld_q / dec_v.
    (* syn_ramstyle = "registers" *)
    reg  [TAGW-1:0]   tag_mem [0:(1<<TAG_AW)-1] /* synthesis syn_ramstyle="registers" */;
    reg  [TAG_AW-1:0] tag_wp_q, tag_rp_q;
    reg  [TAGW-1:0]   tag_head_q;
    wire [TAGW-1:0]   tag_head   = tag_head_q;
    wire [2:0]        head_id    = tag_head[2:0];
    wire [BEATW-1:0]  head_beats = tag_head[3 +: BEATW];
    wire [4:0]        head_oh    = {5{tag_ne_q}} & {(head_id == 3'd4), (head_id == 3'd3), (head_id == 3'd2),
                                                    (head_id == 3'd1), (head_id == 3'd0)};
    always @(posedge clk) begin
        if (push) tag_mem[tag_wp_q] <= {sel_beats, sel_id};
    end

    // ====================================================================== read return path
    wire              drop      = abort_active_q | ~tag_ne_q;       // consume the beat without delivering it
    wire              sl_any    = |sl_vld_q;
    wire              r0_full;                                       // R0 FIFO full (FIFO mode)
    wire              r0_take   = sl_vld_q[0] & ((R0_FIFO_DEPTH == 0) ? rd_ready_0 : ~r0_full);
    (* syn_keep = 1 *) wire sl_take_2 = sl_vld_q[2] & rd_ready_2;
    (* syn_keep = 1 *) wire sl_take_3 = sl_vld_q[3] & rd_ready_3;
    (* syn_keep = 1 *) wire sl_take_4 = sl_vld_q[4] & rd_ready_4;
    wire              sl_pop_fast = sl_take_3 | sl_take_2 | (sl_vld_q[1] & rd_ready_1) | r0_take;
    wire              sl_pop    = sl_take_4 | sl_pop_fast;
    wire              sl_free   = ~sl_any | ((NO_R4_BYPASS != 0) ? sl_pop_fast : sl_pop);
    assign            mem_rd_data_ready = drop | sl_free;
    wire              m_take      = mem_rd_data_valid & mem_rd_data_ready;
    wire              m_deliver   = m_take & ~drop;                    // beat enters the return slice
    (* syn_keep = 1 *) wire m_deliver_lo = m_take & ~abort_active_q & tag_ne_q;
    (* syn_keep = 1 *) wire m_deliver_hi = m_take & ~abort_active_q & tag_ne_hi_q;
    // A one-beat record request has no following payload to drain. Release its
    // tag on that one transfer even if LAST is corrupt. The loader sees the
    // unmodified LAST and reports its protocol error through FAULT_INFO.
    wire r0_one = (R0_CHECKS_ONE_BEAT != 0) && head_oh[0] && head_beats == BEAT_ONE;
    wire end_of_return = mem_rd_data_last || r0_one;
    wire m_last_ev = m_take && end_of_return && tag_ne_q;

    // beat counter of the head request (beats taken from the master, 1-based)
    reg  [BEATW-1:0]  bc_q;
    always @(posedge clk) begin
        if (!rst_n)                 bc_q <= BEAT_ONE;
        else if (m_take & tag_ne_q) bc_q <= end_of_return ? BEAT_ONE : (bc_q + BEAT_ONE);
    end
    wire              last_exp  = (bc_q == head_beats);

    always @(posedge clk) begin
        if (!rst_n)          sl_vld_q <= 5'b0;
        else if (flush)      sl_vld_q <= 5'b0;
        else if (m_deliver)  sl_vld_q <= head_oh;
        else if (sl_pop)     sl_vld_q <= 5'b0;
    end
    reg  [255:0] sl_data_q;
    reg          sl_last_q, sl_err_q;
    always @(posedge clk) begin
        if (m_deliver_lo) sl_data_q[127:0]   <= mem_rd_data[127:0];
        if (m_deliver_hi) begin
            sl_data_q[255:128] <= mem_rd_data[255:128];
            sl_last_q          <= mem_rd_data_last;
            sl_err_q           <= mem_rd_data_error;
        end
    end
    assign rd_data    = sl_data_q;
    assign rd_last    = sl_last_q;
    assign rd_error   = sl_err_q;
    assign rd_valid_1 = sl_vld_q[1];
    assign rd_valid_2 = sl_vld_q[2];
    assign rd_valid_3 = sl_vld_q[3];
    assign rd_valid_4 = sl_vld_q[4];

    // ---------------------------------------------------------------------- R0 absorb FIFO
    generate
        if (R0_FIFO_DEPTH != 0) begin : g_r0
            // MR-3 (contract S3.1): BSRAM iff 258 x R0_FIFO_DEPTH >= 380 x ceil(258/36) = 3040 bits,
            // explicit flip-flops otherwise.  The BSRAM branch keeps the asynchronous-read (FWFT) port
            // behaviour: it reads the head address of the NEXT cycle into a RAM output register and a
            // one-word bypass register replaces the word written to that very address in the previous
            // cycle (a BSRAM cell returns the old contents there).  Both branches are cycle-identical.
            localparam integer R0_BITS      = 258 * R0_FIFO_DEPTH;
            localparam integer R0_BSRAM_MIN = 380 * ((258 + 35) / 36);
            localparam integer R0_BSRAM     = (R0_BITS >= R0_BSRAM_MIN) ? 1 : 0;

            reg  [R0_AW-1:0] wp_q, rp_q;
            reg  [R0_AW:0]   cnt_r0_q;
            wire             push_r0 = sl_vld_q[0] & ~r0_full;
            wire             pop_r0  = r0_ne_q & rd_ready_0;
            wire [R0_AW:0]   cnt_dl  = {(R0_AW+1){pop_r0 & ~push_r0}} | {{R0_AW{1'b0}}, (push_r0 & ~pop_r0)};
            wire [R0_AW:0]   cnt_nx  = cnt_r0_q + cnt_dl;
            assign r0_full = (cnt_r0_q == R0_DEPTH_C);

            always @(posedge clk) begin
                if (!rst_n || flush) begin
                    wp_q     <= {R0_AW{1'b0}};
                    rp_q     <= {R0_AW{1'b0}};
                    cnt_r0_q <= {(R0_AW+1){1'b0}};
                    r0_ne_q  <= 1'b0;
                end else begin
                    if (push_r0) wp_q <= wp_q + R0_ONE;
                    if (pop_r0)  rp_q <= rp_q + R0_ONE;
                    cnt_r0_q <= cnt_nx;
                    r0_ne_q  <= (cnt_nx != {(R0_AW+1){1'b0}});
                end
            end

            wire [257:0] head_r0;
            if (R0_BSRAM != 0) begin : g_ram
                (* syn_ramstyle = "block_ram" *)
                reg  [257:0] mem [0:R0_FIFO_DEPTH-1] /* synthesis syn_ramstyle="block_ram" */;
                reg  [257:0] ram_q;             // RAM output register: array at ra, sampled before this cycle's write
                reg  [257:0] byp_d;             // word written in the previous cycle
                reg          byp_v;             // that word is the head of this cycle
                // head address of the next cycle (one LUT level from two register values; rd_ready_0 is a
                // register output of the R0 requester, contract S2.2)
                wire [R0_AW-1:0] rp_nx   = rp_q + R0_ONE;
                wire [R0_AW-1:0] ra      = pop_r0 ? rp_nx : rp_q;
                wire             hit_cur = (wp_q == rp_q);
                wire             hit_nxt = (wp_q == rp_nx);
                reg push_r0_d1_q;
                always @(posedge clk) begin
                    if (!rst_n) push_r0_d1_q <= 1'b0;
                    else        push_r0_d1_q <= push_r0;
                end
                always @(posedge clk) begin
                    if (rst_n && push_r0) mem[wp_q] <= {sl_err_q, sl_last_q, sl_data_q};
                    if (pop_r0 || push_r0_d1_q) ram_q <= mem[ra];
                    byp_d <= {sl_err_q, sl_last_q, sl_data_q};
                end
                always @(posedge clk) begin
                    if (!rst_n) byp_v <= 1'b0;
                    else        byp_v <= push_r0 && (pop_r0 ? hit_nxt : hit_cur);
                end
                assign head_r0 = byp_v ? byp_d : ram_q;
            end else begin : g_ff
                (* syn_ramstyle = "registers" *)
                reg  [257:0] mem [0:R0_FIFO_DEPTH-1] /* synthesis syn_ramstyle="registers" */;
                always @(posedge clk) begin
                    if (rst_n && push_r0) mem[wp_q] <= {sl_err_q, sl_last_q, sl_data_q};
                end
                assign head_r0 = mem[rp_q];
            end

            assign rd_valid_0 = r0_ne_q;
            assign rd0_data   = head_r0[255:0];
            assign rd0_last   = head_r0[256];
            assign rd0_error  = head_r0[257];
        end else begin : g_r0b
            assign r0_full    = 1'b0;
            assign rd_valid_0 = sl_vld_q[0];
            assign rd0_data   = sl_data_q;
            assign rd0_last   = sl_last_q;
            assign rd0_error  = sl_err_q;
            always @(posedge clk) r0_ne_q <= 1'b0;
        end
    endgenerate

    // ====================================================================== outstanding counters
    wire [4:0] inc_v = {5{push}} & grant;
    wire [4:0] dec_v = {5{m_last_ev}} & head_oh;
    generate
        for (gi = 0; gi < 5; gi = gi + 1) begin : g_cnt
            localparam integer RW       = clog2(cap_of(gi) + 1);        // bits needed to count up to the cap
            localparam [31:0]  CAP_32   = cap_of(gi);
            localparam [31:0]  CAPM1_32 = (cap_of(gi) > 0) ? (cap_of(gi) - 1) : 0;
            wire [RW-1:0] cap_m1 = CAPM1_32[RW-1:0];
            wire [RW-1:0] one_c  = {{(RW-1){1'b0}}, 1'b1};
            reg  [RW-1:0] c_q;                                          // outstanding requests of requester gi (grant -> last beat taken)
            reg           cap_lt_q;                                     // pre-registered (c_q < cap(gi))
            reg           cnt_zero_q;                                   // pre-registered (c_q == 0)
            wire          cap_inc_lt;
            if (CAP_32 <= 32'd1) begin : g_cap1
                assign cap_inc_lt = 1'b0;
                /* verilator lint_off UNUSEDSIGNAL */
                wire [RW-1:0] unused_cap_m1 = cap_m1;
                /* verilator lint_on UNUSEDSIGNAL */
            end else begin : g_capn
                assign cap_inc_lt = (c_q < cap_m1);
            end
            always @(posedge clk) begin
                if (!rst_n) begin
                    c_q        <= {RW{1'b0}};
                    cap_lt_q   <= (CAP_32 > 32'd0);
                    cnt_zero_q <= 1'b1;
                end else begin
                    case ({inc_v[gi], dec_v[gi]})
                        2'b10: begin
                            c_q        <= c_q + one_c;
                            cap_lt_q   <= cap_inc_lt;
                            cnt_zero_q <= 1'b0;
                        end
                        2'b01: begin
                            c_q        <= c_q - one_c;
                            cap_lt_q   <= 1'b1;
                            cnt_zero_q <= (c_q == one_c);
                        end
                        default: ;
                    endcase
                end
            end
            assign cap_lt[gi]   = cap_lt_q;
            assign cnt_zero[gi] = cnt_zero_q;
        end
    endgenerate

    wire tag_inc_ok = (tag_cnt_q < (TAGD_C - 6'd1));
    wire tag_dec_ne = (tag_cnt_q != 6'd1);
    always @(posedge clk) begin
        if (!rst_n) begin
            tag_cnt_q   <= 6'd0;
            tag_ok_q    <= (6'd0 < TAGD_C);
            tag_ne_q    <= 1'b0;
            tag_ne_hi_q <= 1'b0;
            tag_head_q  <= {TAGW{1'b0}};
            tag_wp_q    <= {TAG_AW{1'b0}};
            tag_rp_q    <= {TAG_AW{1'b0}};
        end else begin
            case ({push, m_last_ev})
                2'b10: begin
                    tag_cnt_q   <= tag_cnt_q + 6'd1;
                    tag_ok_q    <= tag_inc_ok;
                    tag_ne_q    <= 1'b1;
                    tag_ne_hi_q <= 1'b1;
                end
                2'b01: begin
                    tag_cnt_q   <= tag_cnt_q - 6'd1;
                    tag_ok_q    <= 1'b1;
                    tag_ne_q    <= tag_dec_ne;
                    tag_ne_hi_q <= tag_dec_ne;
                end
                default: ;
            endcase
            if (m_last_ev) begin
                if (tag_cnt_q == 6'd1) begin
                    if (push) tag_head_q <= {sel_beats, sel_id};
                end else begin
                    tag_head_q <= tag_mem[tag_rp_q + TAG_ONE];
                end
            end else if (push && !tag_ne_q) begin
                tag_head_q <= {sel_beats, sel_id};
            end
            if (push)      tag_wp_q <= tag_wp_q + TAG_ONE;
            if (m_last_ev) tag_rp_q <= tag_rp_q + TAG_ONE;
        end
    end

    // ====================================================================== write path
    // WR_SKID=1: 2-entry registered output slice (wo_*_q + ws_*_q skid).
    // WR_SKID=0: 1-entry output slice (wo_*_q only; wq_ready_w <- mem_wr_ready per S2 contract).
    reg               wo_v_q;                       // output register valid
    reg  [26:0]       wo_a_q, wlast_a_q;
    reg  [255:0]      wo_d_q;
    reg  [31:0]       wo_m_q;
    reg               wo_l_q;
    wire              ws_v_w;
    wire [26:0]       ws_a_w;
    wire [255:0]      ws_d_w;
    wire [31:0]       ws_m_w;
    wire              ws_l_w;
    reg               wr_open_q;                    // a request was started and its last beat was not taken yet
    reg  [1:0]        eff_q;                        // effective source select (register): wr_sel while no request is open
    (* syn_preserve = 1 *) reg [1:0] eff_d0_q, eff_d1_q, eff_d2_q, eff_d3_q;
    reg  [BEATW-1:0]  wbc_q;                        // beats taken in the open request
    reg  [WR_AW-1:0]  wtag_wp_q, wtag_rp_q;
    reg  [5:0]        wtag_cnt_q;                   // requests with their last beat taken and no completion yet
    reg               wtag_ne_q;
    reg  [1:0]        wtag_head_q;                  // pre-registered head of wtag_mem (avoids 32:1 MUX2_LUT8 on wr_done/wr_err)
    // MR-3: 2 x WR_CAP = 2 x 32 = 64 bits < 380 x ceil(2/36), so explicit flip-flops.
    (* syn_ramstyle = "registers" *)
    reg  [1:0]        wtag_mem [0:(1<<WR_AW)-1] /* synthesis syn_ramstyle="registers" */;

    wire        wo_pop   = wo_v_q & mem_wr_ready;
    wire        out_free = (WR_SKID != 0) ? ~ws_v_w : (~wo_v_q | mem_wr_ready);
    wire        wtag_ok  = (wtag_cnt_q < WRCAP_C);
    wire        wr_can   = out_free & (wr_open_q | wtag_ok) & ~abort_active_q;
    assign wq_ready_0 = wr_can & (eff_q == 2'd0);
    assign wq_ready_1 = wr_can & (eff_q == 2'd1);
    assign wq_ready_2 = wr_can & (eff_q == 2'd2);
    assign wq_ready_3 = wr_can & (eff_q == 2'd3);

    reg          m_valid, m_last;
    reg          m_valid_d0, m_valid_d1, m_valid_d2, m_valid_d3;
    reg  [26:0]  m_addr;
    reg  [255:0] m_data;
    reg  [31:0]  m_mask;
    always @* begin
        case (eff_q)
            2'd0:    begin m_valid = wq_valid_0; m_addr = wq_addr_0[31:5]; m_mask = wq_mask_0; m_last = wq_last_0; end
            2'd1:    begin m_valid = wq_valid_1; m_addr = wq_addr_1[31:5]; m_mask = wq_mask_1; m_last = wq_last_1; end
            2'd2:    begin m_valid = wq_valid_2; m_addr = wq_addr_2[31:5]; m_mask = wq_mask_2; m_last = wq_last_2; end
            default: begin m_valid = wq_valid_3; m_addr = wq_addr_3[31:5]; m_mask = wq_mask_3; m_last = wq_last_3; end
        endcase
        case (eff_d0_q)
            2'd0:    begin m_valid_d0 = wq_valid_0; m_data[63:0] = wq_data_0[63:0]; end
            2'd1:    begin m_valid_d0 = wq_valid_1; m_data[63:0] = wq_data_1[63:0]; end
            2'd2:    begin m_valid_d0 = wq_valid_2; m_data[63:0] = wq_data_2[63:0]; end
            default: begin m_valid_d0 = wq_valid_3; m_data[63:0] = wq_data_3[63:0]; end
        endcase
        case (eff_d1_q)
            2'd0:    begin m_valid_d1 = wq_valid_0; m_data[127:64] = wq_data_0[127:64]; end
            2'd1:    begin m_valid_d1 = wq_valid_1; m_data[127:64] = wq_data_1[127:64]; end
            2'd2:    begin m_valid_d1 = wq_valid_2; m_data[127:64] = wq_data_2[127:64]; end
            default: begin m_valid_d1 = wq_valid_3; m_data[127:64] = wq_data_3[127:64]; end
        endcase
        case (eff_d2_q)
            2'd0:    begin m_valid_d2 = wq_valid_0; m_data[191:128] = wq_data_0[191:128]; end
            2'd1:    begin m_valid_d2 = wq_valid_1; m_data[191:128] = wq_data_1[191:128]; end
            2'd2:    begin m_valid_d2 = wq_valid_2; m_data[191:128] = wq_data_2[191:128]; end
            default: begin m_valid_d2 = wq_valid_3; m_data[191:128] = wq_data_3[191:128]; end
        endcase
        case (eff_d3_q)
            2'd0:    begin m_valid_d3 = wq_valid_0; m_data[255:192] = wq_data_0[255:192]; end
            2'd1:    begin m_valid_d3 = wq_valid_1; m_data[255:192] = wq_data_1[255:192]; end
            2'd2:    begin m_valid_d3 = wq_valid_2; m_data[255:192] = wq_data_2[255:192]; end
            default: begin m_valid_d3 = wq_valid_3; m_data[255:192] = wq_data_3[255:192]; end
        endcase
    end
    wire wq_acc  = m_valid & wr_can;                          // beat of the selected source taken
    wire wq_acc_d0 = m_valid_d0 & wr_can;
    wire wq_acc_d1 = m_valid_d1 & wr_can;
    wire wq_acc_d2 = m_valid_d2 & wr_can;
    wire wq_acc_d3 = m_valid_d3 & wr_can;
    wire term_go = abort_active_q & wr_open_q & out_free;     // terminate a cut request
    wire wpush   = (wq_acc & m_last) | term_go;
    wire wpop    = mem_wr_rsp_done & wtag_ne_q;
    wire [5:0] wtag_delta  = {6{wpop & ~wpush}} | {5'd0, (wpush & ~wpop)};
    wire [5:0] wtag_cnt_nx = wtag_cnt_q + wtag_delta;

    // the select register follows wr_sel while no request is open and holds during an open request, so a request is atomic
    wire wr_open_nx = wq_acc ? ~m_last : (term_go ? 1'b0 : wr_open_q);
    always @(posedge clk) begin
        if (!rst_n) begin
            eff_q    <= 2'd0;
            eff_d0_q <= 2'd0;
            eff_d1_q <= 2'd0;
            eff_d2_q <= 2'd0;
            eff_d3_q <= 2'd0;
        end else if (!wr_open_nx) begin
            eff_q    <= wr_sel;
            eff_d0_q <= wr_sel;
            eff_d1_q <= wr_sel;
            eff_d2_q <= wr_sel;
            eff_d3_q <= wr_sel;
        end
    end

    wire        w_in_v = wq_acc | term_go;
    wire [26:0] w_in_a = wq_acc ? m_addr : (wlast_a_q + 27'd1);
    wire [31:0] w_in_m = wq_acc ? m_mask : 32'd0;
    wire        w_in_l = wq_acc ? m_last : 1'b1;
    wire        w_to_o = (WR_SKID != 0) ? (!wo_v_q || wo_pop) : 1'b1;

    generate
        if (WR_SKID != 0) begin : g_wr_skid
            reg         ws_v_q;
            reg  [26:0] ws_a_q;
            reg [255:0] ws_d_q;
            reg  [31:0] ws_m_q;
            reg         ws_l_q;
            always @(posedge clk) begin
                if (!rst_n) begin
                    ws_v_q <= 1'b0;
                end else if (w_in_v && !w_to_o) begin
                    ws_v_q <= 1'b1;
                end else if (!w_in_v && wo_pop && ws_v_q) begin
                    ws_v_q <= 1'b0;
                end
            end
            always @(posedge clk) begin
                if (w_in_v && !w_to_o) begin
                    ws_a_q <= w_in_a;
                    ws_m_q <= w_in_m;
                    ws_l_q <= w_in_l;
                end
                if (wq_acc_d0 && !w_to_o) ws_d_q[63:0]    <= m_data[63:0];
                if (wq_acc_d1 && !w_to_o) ws_d_q[127:64]  <= m_data[127:64];
                if (wq_acc_d2 && !w_to_o) ws_d_q[191:128] <= m_data[191:128];
                if (wq_acc_d3 && !w_to_o) ws_d_q[255:192] <= m_data[255:192];
            end
            assign ws_v_w = ws_v_q;
            assign ws_a_w = ws_a_q;
            assign ws_d_w = ws_d_q;
            assign ws_m_w = ws_m_q;
            assign ws_l_w = ws_l_q;
        end else begin : g_wr_noskid
            assign ws_v_w = 1'b0;
            assign ws_a_w = 27'd0;
            assign ws_d_w = 256'd0;
            assign ws_m_w = 32'd0;
            assign ws_l_w = 1'b0;
        end
    endgenerate

    always @(posedge clk) begin
        if (!rst_n) begin
            wo_v_q     <= 1'b0;
            wr_open_q  <= 1'b0;
            wbc_q      <= {BEATW{1'b0}};
            wtag_cnt_q  <= 6'd0;
            wtag_ne_q   <= 1'b0;
            wtag_head_q <= 2'd0;
            wtag_wp_q   <= {WR_AW{1'b0}};
            wtag_rp_q   <= {WR_AW{1'b0}};
        end else begin
            if (wq_acc) begin
                wr_open_q <= ~m_last;
                wbc_q     <= m_last ? {BEATW{1'b0}} : (wbc_q + BEAT_ONE);
            end else if (term_go) begin
                wr_open_q <= 1'b0;
                wbc_q     <= {BEATW{1'b0}};
            end
            if (w_in_v) begin
                if (w_to_o) wo_v_q <= 1'b1;
            end else if (wo_pop) begin
                if (!ws_v_w) wo_v_q <= 1'b0;
            end
            wtag_cnt_q <= wtag_cnt_nx;
            wtag_ne_q  <= (wtag_cnt_nx != 6'd0);
            if (wpop) begin
                if (wtag_cnt_q == 6'd1) begin
                    if (wpush) wtag_head_q <= eff_q;
                end else begin
                    wtag_head_q <= wtag_mem[wtag_rp_q + WR_ONE];
                end
            end else if (wpush && !wtag_ne_q) begin
                wtag_head_q <= eff_q;
            end
            if (wpush) wtag_wp_q <= wtag_wp_q + WR_ONE;
            if (wpop)  wtag_rp_q <= wtag_rp_q + WR_ONE;
        end
    end
    always @(posedge clk) begin
        if (wq_acc) wlast_a_q <= m_addr;
        if (w_in_v && w_to_o) begin
            wo_a_q <= w_in_a;
            wo_m_q <= w_in_m;
            wo_l_q <= w_in_l;
        end else if (wo_pop && ws_v_w) begin
            wo_a_q <= ws_a_w;
            wo_m_q <= ws_m_w;
            wo_l_q <= ws_l_w;
        end
        if (wq_acc_d0 && w_to_o)      wo_d_q[63:0]    <= m_data[63:0];
        else if (wo_pop && ws_v_w)    wo_d_q[63:0]    <= ws_d_w[63:0];
        if (wq_acc_d1 && w_to_o)      wo_d_q[127:64]  <= m_data[127:64];
        else if (wo_pop && ws_v_w)    wo_d_q[127:64]  <= ws_d_w[127:64];
        if (wq_acc_d2 && w_to_o)      wo_d_q[191:128] <= m_data[191:128];
        else if (wo_pop && ws_v_w)    wo_d_q[191:128] <= ws_d_w[191:128];
        if (wq_acc_d3 && w_to_o)      wo_d_q[255:192] <= m_data[255:192];
        else if (wo_pop && ws_v_w)    wo_d_q[255:192] <= ws_d_w[255:192];
        if (wpush) wtag_mem[wtag_wp_q] <= eff_q;
    end
    assign mem_wr_valid = wo_v_q;
    assign mem_wr_addr  = {wo_a_q, 5'd0};
    assign mem_wr_data  = wo_d_q;
    assign mem_wr_mask  = wo_m_q;
    assign mem_wr_last  = wo_l_q;

    // completions: routed to the owner of the oldest request; consumed silently while aborting
    wire [1:0] wtag_head = wtag_head_q;
    wire       wr_rt     = wtag_ne_q & ~abort_active_q;
    assign wr_done_0 = mem_wr_rsp_done  & wr_rt & (wtag_head == 2'd0);
    assign wr_done_1 = mem_wr_rsp_done  & wr_rt & (wtag_head == 2'd1);
    assign wr_done_2 = mem_wr_rsp_done  & wr_rt & (wtag_head == 2'd2);
    assign wr_done_3 = mem_wr_rsp_done  & wr_rt & (wtag_head == 2'd3);
    assign wr_err_0  = mem_wr_rsp_error & wr_rt & (wtag_head == 2'd0);
    assign wr_err_1  = mem_wr_rsp_error & wr_rt & (wtag_head == 2'd1);
    assign wr_err_2  = mem_wr_rsp_error & wr_rt & (wtag_head == 2'd2);
    assign wr_err_3  = mem_wr_rsp_error & wr_rt & (wtag_head == 2'd3);

    // ====================================================================== abort sequence, status
    wire wr_busy    = (wtag_cnt_q != 6'd0) | wr_open_q;
    wire drain_done = ~abort_req & (tag_cnt_q == 6'd0) & ~wr_busy;
    always @(posedge clk) begin
        if (!rst_n) abort_active_q <= 1'b0;
        else        abort_active_q <= abort_req | (abort_active_q & ~drain_done);
    end

    assign rd_outstanding = tag_cnt_q;
    assign wr_outstanding = wtag_cnt_q + {5'd0, wr_open_q};
    assign idle    = ~(abort_active_q | wr_busy | (~cnt_zero[1]) | (~cnt_zero[2]) | (~cnt_zero[3]) | (~cnt_zero[4])
                       | (|sl_vld_q[4:1]));
    assign r0_idle = cnt_zero[0] & ~sl_vld_q[0] & ~r0_ne_q;

    // ====================================================================== fault
    wire ev_bad_req    = bad_grant;
    wire ev_stray_beat = mem_rd_data_valid & mem_rd_data_ready & ~tag_ne_q & ~abort_active_q & ~abort_req;
    wire ev_bad_last   = (CHECK_PROTO != 0) & m_deliver & ~r0_one & ~mem_rd_data_error & (mem_rd_data_last != last_exp);
    wire ev_stray_done = mem_wr_rsp_done & ~wtag_ne_q & ~abort_active_q & ~abort_req;
    wire ev_r0_ovf     = (R0_FIFO_DEPTH != 0) & sl_vld_q[0] & r0_full;
    wire ev_wr_long    = (CHECK_PROTO != 0) & wq_acc & ~m_last & (wbc_q == WR_LASTB);
    wire ev_wr_seq     = (CHECK_PROTO != 0) & wq_acc & wr_open_q & (m_addr != (wlast_a_q + 27'd1));
    wire [6:0] why_ev  = {ev_wr_seq, ev_wr_long, ev_r0_ovf, ev_stray_done, ev_bad_last, ev_stray_beat, ev_bad_req};
    reg        fault_q;
    reg  [6:0] why_q;                               // cause bits of the sticky fault (observable by testbenches)
    always @(posedge clk) begin
        if (!rst_n) begin
            fault_q <= 1'b0;
            why_q   <= 7'd0;
        end else if (|why_ev) begin
            fault_q <= 1'b1;
            why_q   <= (abort_active_q & drain_done) ? why_ev : (why_q | why_ev);
        end else if (abort_active_q & drain_done) begin
            fault_q <= 1'b0;
            why_q   <= 7'd0;
        end
    end
    assign fault      = fault_q;
    assign fault_code = fault_q ? 8'h0B : 8'h00;

    reg progress_q;
    always @(posedge clk) begin
        if (!rst_n) progress_q <= 1'b0;
        else        progress_q <= (mem_rd_req_valid & mem_rd_req_ready) | m_take | (mem_wr_valid & mem_wr_ready) | mem_wr_rsp_done;
    end
    assign progress = progress_q;

endmodule

`default_nettype wire
