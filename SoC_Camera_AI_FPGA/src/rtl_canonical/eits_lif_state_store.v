// Canonical hardware reference; frozen for the software model and demo.
// C3 M1B12 candidate: one transactional 64 x 960 x S16 LIF state map.
// This is storage/ownership only; it does not compute LIF, thresholds, scales,
// spikes, RNE, result completion, frame timing, or a physical/MMIO ABI.
//
// Commands: 0 BEGIN, 1 COMMIT, 2 ABORT, 3 INVALIDATE. cmd_tag is a per-command
// reply correlation token. COMMIT owner is the BEGIN epoch/frame pair, not
// cmd_tag. ABORT/INVALIDATE ignore epoch/frame and unconditionally cancel.
// force_cold affects BEGIN only. The one elastic command reply retains its
// op/tag/error/warm fields until ACK, including a diagnostic after a fault.
// Error codes: 0 success, 1 BEGIN while active, 2 nonincreasing same-epoch
// BEGIN frame, 3 COMMIT without owner, 4 COMMIT owner mismatch, 5 incomplete
// COMMIT. Invalid eligible data attempts set fault without a successful ACK.
//
// cmd_ready advertises reply capacity, not lifecycle legality. Thus an early
// COMMIT or a busy BEGIN is admitted for diagnostics and causes sticky fault.
// After fault, no new commands/data are admitted until common synchronous
// reset; an already retained command reply remains ACKable. Indices and
// update tags/errors are checked only when their respective data interface
// is eligible, so a sender may hold next-valid during backpressure.
//
// BEGIN identities are retained across cancellation: within the same epoch,
// frames must strictly increase. The caller's central camera epoch allocator
// supplies globally nonreused epochs; qualified reset/restart identity handling
// is external. This finite store does not remember every old epoch, and reset
// forgets the last-begun identity together with all semantic validity.
// Warm requires a prior committed valid map, the same epoch, exact next frame
// without 64-bit wrap, and force_cold=0. BEGIN invalidates the published map
// while retaining that warm snapshot for all old-state reads in the frame.
// In-place partial writes have no rollback: any abort/fault makes the next
// BEGIN cold. Reset invalidates state/ownership, never clears the RAM array.
//
// Strict vector order is group 0..5, each with pixels 0..959 (5760 writes).
// Lane l in group g is channel 12*g+l; group5 has only lanes0..3. Padding
// rows960..1023 and absent tail channels are never semantic reads/writes.
// Request edge0 issues a warm native A read; edge1 registers the old vector;
// earliest old-reply ACK is edge2. Only after that ACK can one update be
// accepted. Its ACK writes B and advances order; no read overlaps an update.
// Cold reads still use the same registered latency but issue no native CE.
// Accepted ABORT/INVALIDATE dominate every data CE/ACK on that same edge.
//
// Native declaration authority: installed Gowin1.9.12.03 IDE/bin/prim_syn.v
// DPB declaration3206..3289, SHA256
// 3d8613444b426340066170fb6aa3496a17936be67bea731d7c6d9a3ae3b23a22.
// Same primitive parameters as the C3 native source-pool boundary: 64 DPBs,
// each1024x16, AD[13:4] word row, AD[1:0] write-byte enables, READ_MODE0
// bypasses the extra output pipeline and WRITE_MODE00 is normal mode.
// Port A is read-only; port B writes both bytes. Structural serialization
// excludes every simultaneous read/write collision. No INIT_RAM is specified.
// Native DO is held through the pending read, then copied into one registered
// reply which remains stable during backpressure. Inputs must be known binary
// after initial common reset. No X/Z/upset, native timing, throughput, DV,
// cold-recovery, whole-chip fit, or external numeric/result proof is claimed.
module eits_lif_state_store (
    input wire clk,
    input wire rst_n,

    input wire cmd_valid,
    output wire cmd_ready,
    input wire [1:0] cmd_op,
    input wire [31:0] cmd_tag,
    input wire [31:0] cmd_epoch,
    input wire [63:0] cmd_frame,
    input wire cmd_force_cold,
    output wire cmd_reply_valid,
    input wire cmd_reply_ready,
    output wire [1:0] cmd_reply_op,
    output wire [31:0] cmd_reply_tag,
    output wire [2:0] cmd_reply_error,
    output wire cmd_reply_warm,

    input wire req_valid,
    output wire req_ready,
    input wire [2:0] req_group,
    input wire [9:0] req_pixel,
    input wire [31:0] req_tag,
    output wire old_valid,
    input wire old_ready,
    output wire [191:0] old_state,
    output wire [2:0] old_group,
    output wire [9:0] old_pixel,
    output wire [31:0] old_tag,
    output wire [11:0] old_tail_mask,
    output wire old_state_valid,

    input wire update_valid,
    output wire update_ready,
    input wire [191:0] update_state,
    input wire [31:0] update_tag,
    input wire [11:0] update_error,

    output wire global_state_valid,
    output wire transaction_active,
    output wire transaction_warm,
    output wire [12:0] completed_vectors,
    output wire fault
);
    // Optional guarded observations are intentionally unused by this legacy
    // wrapper. Both global guards are inactive; there is one physical map.
    wire unused_guard_obs_W;
    wire unused_guard_obs_O;
    wire unused_guard_obs_local_sticky;
    wire [7:0] unused_guard_obs_current_code;
    wire [1:0] unused_guard_obs_record_origin;
    wire [4:0] unused_guard_obs_record_available;
    wire [31:0] unused_guard_obs_transaction_tag;
    wire [31:0] unused_guard_obs_context_tag;
    wire [31:0] unused_guard_obs_source_tag;
    wire [31:0] unused_guard_obs_destination_tag;
    wire [11:0] unused_guard_obs_lane_error;
    wire unused_guard_candidate_cmd_capacity;
    wire unused_guard_candidate_cmd_ready;
    wire unused_guard_candidate_cmd_fire;
    wire unused_guard_candidate_cancel_fire;
    wire unused_guard_candidate_req_ready;
    wire unused_guard_candidate_old_valid;
    wire unused_guard_candidate_update_ready;
    wire unused_guard_observed_bad_command;
    wire unused_guard_observed_bad_read;
    wire unused_guard_observed_bad_update;
    wire [2:0] unused_guard_observed_command_error;
    wire unused_guard_owner_active;
    wire [31:0] unused_guard_owner_epoch;
    wire [63:0] unused_guard_owner_frame;
    wire [1:0] unused_guard_owner_phase;
    wire [12:0] unused_guard_owner_completed;
    wire [63:0] unused_guard_candidate_native_a_ce;
    wire [63:0] unused_guard_candidate_native_b_ce;
    wire [639:0] unused_guard_candidate_native_a_row;
    wire [639:0] unused_guard_candidate_native_b_row;
    wire [1023:0] unused_guard_candidate_native_b_write_data;
    eits_lif_state_store_guarded #(.GLOBAL_GUARD(1'b0)) u_guarded (
        .clk(clk),
        .rst_n(rst_n),
        .cmd_valid(cmd_valid),
        .cmd_ready(cmd_ready),
        .cmd_op(cmd_op),
        .cmd_tag(cmd_tag),
        .cmd_epoch(cmd_epoch),
        .cmd_frame(cmd_frame),
        .cmd_force_cold(cmd_force_cold),
        .cmd_reply_valid(cmd_reply_valid),
        .cmd_reply_ready(cmd_reply_ready),
        .cmd_reply_op(cmd_reply_op),
        .cmd_reply_tag(cmd_reply_tag),
        .cmd_reply_error(cmd_reply_error),
        .cmd_reply_warm(cmd_reply_warm),
        .req_valid(req_valid),
        .req_ready(req_ready),
        .req_group(req_group),
        .req_pixel(req_pixel),
        .req_tag(req_tag),
        .old_valid(old_valid),
        .old_ready(old_ready),
        .old_state(old_state),
        .old_group(old_group),
        .old_pixel(old_pixel),
        .old_tag(old_tag),
        .old_tail_mask(old_tail_mask),
        .old_state_valid(old_state_valid),
        .update_valid(update_valid),
        .update_ready(update_ready),
        .update_state(update_state),
        .update_tag(update_tag),
        .update_error(update_error),
        .global_state_valid(global_state_valid),
        .transaction_active(transaction_active),
        .transaction_warm(transaction_warm),
        .completed_vectors(completed_vectors),
        .fault(fault),
        .guard_failed(1'b0),
        .guard_kill(1'b0),
        .obs_W(unused_guard_obs_W),
        .obs_O(unused_guard_obs_O),
        .obs_local_sticky(unused_guard_obs_local_sticky),
        .obs_current_code(unused_guard_obs_current_code),
        .obs_record_origin(unused_guard_obs_record_origin),
        .obs_record_available(unused_guard_obs_record_available),
        .obs_transaction_tag(unused_guard_obs_transaction_tag),
        .obs_context_tag(unused_guard_obs_context_tag),
        .obs_source_tag(unused_guard_obs_source_tag),
        .obs_destination_tag(unused_guard_obs_destination_tag),
        .obs_lane_error(unused_guard_obs_lane_error),
        .candidate_cmd_capacity(unused_guard_candidate_cmd_capacity),
        .candidate_cmd_ready(unused_guard_candidate_cmd_ready),
        .candidate_cmd_fire(unused_guard_candidate_cmd_fire),
        .candidate_cancel_fire(unused_guard_candidate_cancel_fire),
        .candidate_req_ready(unused_guard_candidate_req_ready),
        .candidate_old_valid(unused_guard_candidate_old_valid),
        .candidate_update_ready(unused_guard_candidate_update_ready),
        .observed_bad_command(unused_guard_observed_bad_command),
        .observed_bad_read(unused_guard_observed_bad_read),
        .observed_bad_update(unused_guard_observed_bad_update),
        .observed_command_error(unused_guard_observed_command_error),
        .owner_active(unused_guard_owner_active),
        .owner_epoch(unused_guard_owner_epoch),
        .owner_frame(unused_guard_owner_frame),
        .owner_phase(unused_guard_owner_phase),
        .owner_completed(unused_guard_owner_completed),
        .candidate_native_a_ce(unused_guard_candidate_native_a_ce),
        .candidate_native_b_ce(unused_guard_candidate_native_b_ce),
        .candidate_native_a_row(unused_guard_candidate_native_a_row),
        .candidate_native_b_row(unused_guard_candidate_native_b_row),
        .candidate_native_b_write_data(unused_guard_candidate_native_b_write_data)
    );
endmodule

// C3 M1B63 guarded implementation. Legacy GLOBAL_GUARD0 ignores F/K and
// preserves malformed-command diagnostics, cancellation and fault clearing.
// Integrated mode1 requires raw registered-capacity ready inputs, independent
// of current K. F is registered parent failure; K is final kill only. Local
// validators/candidates never depend on K. First-K private progress elsewhere
// is quarantined: no retry/release/resume until mandatory common reset.
// The integrated map is invalid immediately and at the kill edge; retained
// owner/progress/reply/pending references are not released. No RAM rollback,
// DMA retraction or full-provenance validity follows from these aliases.
// This second module is required in the legacy wrapper's source file; only
// its filename convention is waived, not width/latch/numeric/timing checks.
/* verilator lint_off DECLFILENAME */
module eits_lif_state_store_guarded #(
    parameter GLOBAL_GUARD = 1'b0
) (
    input wire clk,
    input wire rst_n,

    input wire cmd_valid,
    output wire cmd_ready,
    input wire [1:0] cmd_op,
    input wire [31:0] cmd_tag,
    input wire [31:0] cmd_epoch,
    input wire [63:0] cmd_frame,
    input wire cmd_force_cold,
    output wire cmd_reply_valid,
    input wire cmd_reply_ready,
    output wire [1:0] cmd_reply_op,
    output wire [31:0] cmd_reply_tag,
    output wire [2:0] cmd_reply_error,
    output wire cmd_reply_warm,

    input wire req_valid,
    output wire req_ready,
    input wire [2:0] req_group,
    input wire [9:0] req_pixel,
    input wire [31:0] req_tag,
    output wire old_valid,
    input wire old_ready,
    output wire [191:0] old_state,
    output wire [2:0] old_group,
    output wire [9:0] old_pixel,
    output wire [31:0] old_tag,
    output wire [11:0] old_tail_mask,
    output wire old_state_valid,

    input wire update_valid,
    output wire update_ready,
    input wire [191:0] update_state,
    input wire [31:0] update_tag,
    input wire [11:0] update_error,

    output wire global_state_valid,
    output wire transaction_active,
    output wire transaction_warm,
    output wire [12:0] completed_vectors,
    output wire fault,

    input wire guard_failed,
    input wire guard_kill,
    output wire obs_W,
    output wire obs_O,
    output wire obs_local_sticky,
    output wire [7:0] obs_current_code,
    output wire [1:0] obs_record_origin,
    output wire [4:0] obs_record_available,
    output wire [31:0] obs_transaction_tag,
    output wire [31:0] obs_context_tag,
    output wire [31:0] obs_source_tag,
    output wire [31:0] obs_destination_tag,
    output wire [11:0] obs_lane_error,
    output wire candidate_cmd_capacity,
    output wire candidate_cmd_ready,
    output wire candidate_cmd_fire,
    output wire candidate_cancel_fire,
    output wire candidate_req_ready,
    output wire candidate_old_valid,
    output wire candidate_update_ready,
    output wire observed_bad_command,
    output wire observed_bad_read,
    output wire observed_bad_update,
    output wire [2:0] observed_command_error,
    output wire owner_active,
    output wire [31:0] owner_epoch,
    output wire [63:0] owner_frame,
    output wire [1:0] owner_phase,
    output wire [12:0] owner_completed,
    output wire [63:0] candidate_native_a_ce,
    output wire [63:0] candidate_native_b_ce,
    output wire [639:0] candidate_native_a_row,
    output wire [639:0] candidate_native_b_row,
    output wire [1023:0] candidate_native_b_write_data
);
/* verilator lint_on DECLFILENAME */
    localparam [1:0] OP_BEGIN = 2'd0;
    localparam [1:0] OP_COMMIT = 2'd1;
    localparam [1:0] OP_ABORT = 2'd2;
    localparam [1:0] OP_INVALIDATE = 2'd3;
    localparam [2:0] ERR_NONE = 3'd0;
    localparam [2:0] ERR_BEGIN_ACTIVE = 3'd1;
    localparam [2:0] ERR_BEGIN_IDENTITY = 3'd2;
    localparam [2:0] ERR_NO_OWNER = 3'd3;
    localparam [2:0] ERR_OWNER = 3'd4;
    localparam [2:0] ERR_INCOMPLETE = 3'd5;
    localparam [1:0] PH_READ = 2'd0;
    localparam [1:0] PH_PENDING = 2'd1;
    localparam [1:0] PH_REPLY = 2'd2;
    localparam [1:0] PH_UPDATE = 2'd3;

    reg sticky_fault;
    reg active;
    reg warm_snapshot;
    reg map_valid;
    reg [1:0] phase;
    reg [31:0] owner_epoch_q;
    reg [63:0] owner_frame_q;
    reg begun_valid;
    reg [31:0] begun_epoch;
    reg [63:0] begun_frame;
    reg [31:0] committed_epoch;
    // FMAX_20261017: F3 committed_frame replaced by its registered successor
    // and no-wrap flag; both are written with committed_epoch at COMMIT.
    reg [63:0] committed_frame_next;
    reg committed_frame_not_max;
    reg [2:0] sequence_group;
    reg [9:0] sequence_pixel;
    reg [12:0] written_vectors;
    reg all_written;

    reg control_valid;
    reg [1:0] control_op;
    reg [31:0] control_tag;
    reg [2:0] control_error;
    reg control_warm;
    reg [2:0] held_group;
    reg [9:0] held_pixel;
    reg [31:0] held_tag;
    reg [191:0] reply_state;

    // F is registered parent failure. Current K never enters capacity,
    // eligibility, candidate cancellation or any local validator.
    wire global_stop = GLOBAL_GUARD && (guard_failed || guard_kill);
    wire private_run = rst_n && !sticky_fault &&
        !(GLOBAL_GUARD && guard_failed);
    wire immediate_fault;
    wire control_capacity = !control_valid || cmd_reply_ready;
    assign candidate_cmd_capacity = control_capacity;
    assign candidate_cmd_ready = private_run && control_capacity;
    assign candidate_cmd_fire = cmd_valid && candidate_cmd_ready;
    wire cancel_fire = candidate_cmd_fire &&
        ((cmd_op == OP_ABORT) || (cmd_op == OP_INVALIDATE));
    assign candidate_cancel_fire = cancel_fire;
    wire begin_fire = candidate_cmd_fire && (cmd_op == OP_BEGIN);
    // Legacy malformed commands remain admitted for their diagnostic reply.
    // Integrated malformed commands are observed without operational ACK.
    assign cmd_ready = candidate_cmd_ready && !global_stop &&
        (!GLOBAL_GUARD || !immediate_fault);
    // FMAX_20261017 fmax3: F4 command_capture replaces fmax2 command_fire
    // (cmd_valid && cmd_ready). It is only used in mode0 (cmd_ready ==
    // candidate_cmd_ready there) and, in mode1, inside !effective_kill, which
    // contains global_stop and immediate_fault. In both places cmd_valid &&
    // cmd_ready == candidate_cmd_fire, so the late immediate_fault no longer
    // enters the command-capture enables.
    wire command_capture = candidate_cmd_fire;
    // FMAX_20261017: F3 same predicate in every state reachable from reset:
    // map_valid=1 implies a COMMIT since reset, which wrote committed_epoch,
    // committed_frame_next=owner+1 and committed_frame_not_max together.
    // FMAX_20261017 fmax3: F4 begin_warm is a kept root with four inputs: one
    // kept net with the early terms and the three equality results (epoch, and
    // the two 32 bit halves of the 64 bit frame compare, run in parallel).
    (* syn_keep = 1 *) wire begin_warm_early;
    assign begin_warm_early = map_valid && committed_frame_not_max &&
        !cmd_force_cold;
    wire warm_epoch_eq = (cmd_epoch == committed_epoch);
    wire warm_frame_hi_eq = (cmd_frame[63:32] == committed_frame_next[63:32]);
    wire warm_frame_lo_eq = (cmd_frame[31:0] == committed_frame_next[31:0]);
    (* syn_keep = 1 *) wire begin_warm;
    assign begin_warm = begin_warm_early && warm_epoch_eq &&
        warm_frame_hi_eq && warm_frame_lo_eq;

    // FMAX_20261017 fmax3: F4 COMMIT early terms (registers and inputs only,
    // kept). commit_probe = a COMMIT that reaches the owner test; the owner
    // mismatch is its only late term. Declared before the owner compare.
    wire commit_complete = all_written && (written_vectors == 13'd5760) &&
        (phase == PH_READ);
    (* syn_keep = 1 *) wire commit_probe;
    assign commit_probe = candidate_cmd_fire && (cmd_op == OP_COMMIT) &&
        active && commit_complete;
    (* syn_keep = 1 *) wire commit_ok_gate;
    assign commit_ok_gate = commit_probe && !global_stop;

    // M1B88T: exact full96 COMMIT owner equality, no stage or truncation.
    // Mode0 keeps its original expression. Net preservation is not a
    // guarantee of LUT-only mapping or component/whole-chip timing.
    // FMAX_20261017 fmax3: F4 commit_owner_mismatch is a kept root over the
    // compare results. Mode0: epoch != and the two 32 bit halves of the 64 bit
    // frame != (parallel carry chains instead of one 64 bit chain, same ALU
    // count). Mode1: unchanged group16 tree.
    (* syn_keep = 1 *) wire commit_owner_mismatch;
    genvar commit_bit, commit_group4, commit_group16;
    generate
        if (GLOBAL_GUARD) begin : g_commit_identity
            wire [95:0] submitted_owner = {cmd_epoch, cmd_frame};
            wire [95:0] retained_owner = {owner_epoch_q, owner_frame_q};
            (* syn_keep = 1 *) wire [47:0] leaf_equal;
            (* syn_keep = 1 *) wire [11:0] group4_equal;
            (* syn_keep = 1 *) wire [2:0] group16_equal;
            for (commit_bit=0; commit_bit<48; commit_bit=commit_bit+1) begin : g_leaf
                assign leaf_equal[commit_bit] =
                    ~(submitted_owner[commit_bit*2] ^ retained_owner[commit_bit*2]) &
                    ~(submitted_owner[commit_bit*2+1] ^ retained_owner[commit_bit*2+1]);
            end
            for (commit_group4=0; commit_group4<12; commit_group4=commit_group4+1) begin : g_group4
                assign group4_equal[commit_group4] = &leaf_equal[commit_group4*4 +: 4];
            end
            for (commit_group16=0; commit_group16<3; commit_group16=commit_group16+1) begin : g_group16
                assign group16_equal[commit_group16] = &group4_equal[commit_group16*4 +: 4];
            end
            assign commit_owner_mismatch = ~(&group16_equal);
        end else begin : g_commit_identity_legacy
            wire commit_epoch_ne = (cmd_epoch != owner_epoch_q);
            wire commit_frame_hi_ne = (cmd_frame[63:32] != owner_frame_q[63:32]);
            wire commit_frame_lo_ne = (cmd_frame[31:0] != owner_frame_q[31:0]);
            assign commit_owner_mismatch = commit_epoch_ne ||
                commit_frame_hi_ne || commit_frame_lo_ne;
        end
    endgenerate

    // FMAX_20261017 fmax3: F4 BEGIN identity (96 bit: epoch EQ, frame LE) as
    // one kept root over four 32 bit compares run in parallel; frame <= is
    // (hi < bhi) || ((hi <= bhi) && (lo <= blo)). Declared before
    // command_error so that it uses the same wire.
    wire begin_epoch_eq = (cmd_epoch == begun_epoch);
    wire begin_frame_lt_hi = (cmd_frame[63:32] < begun_frame[63:32]);
    wire begin_frame_le_hi = (cmd_frame[63:32] <= begun_frame[63:32]);
    wire begin_frame_le_lo = (cmd_frame[31:0] <= begun_frame[31:0]);
    (* syn_keep = 1 *) wire begin_hit_late;
    assign begin_hit_late = begin_epoch_eq && (begin_frame_lt_hi ||
        (begin_frame_le_hi && begin_frame_le_lo));
    wire begin_identity_hit = begun_valid && begin_hit_late;

    reg [2:0] command_error;
    always @* begin
        command_error = ERR_NONE;
        case (cmd_op)
            OP_BEGIN: begin
                if (active)
                    command_error = ERR_BEGIN_ACTIVE;
                else if (begin_identity_hit)
                    command_error = ERR_BEGIN_IDENTITY;
            end
            OP_COMMIT: begin
                if (!active)
                    command_error = ERR_NO_OWNER;
                else if (commit_owner_mismatch)
                    command_error = ERR_OWNER;
                else if (!all_written || (written_vectors != 13'd5760) ||
                    (phase != PH_READ))
                    command_error = ERR_INCOMPLETE;
            end
            OP_ABORT: command_error = ERR_NONE;
            OP_INVALIDATE: command_error = ERR_NONE;
            default: command_error = ERR_NONE;
        endcase
    end

    // Eligibility does not depend on the submitted indices/tag/error. Detect
    // a malformed eligible attempt before publishing ready or any native CE.
    // An accepted global cancellation suppresses data validation as well.
    wire base_allowed = private_run;
    wire read_eligible = base_allowed && active && !all_written &&
        (phase == PH_READ) && !cancel_fire;
    wire update_eligible = base_allowed && active &&
        (phase == PH_UPDATE) && !cancel_fire;
    wire [11:0] held_tail = (held_group == 3'd5)
        ? 12'b000000001111 : 12'b111111111111;
    // FMAX_20261017: F1 index/payload predicates split out of bad_read and
    // bad_update so the data handshakes below can use them without the
    // command-validation cone. bad_read/bad_update keep their exact values.
    // FMAX_20261017 fmax3: F4 the wide compare results are single nets
    // (read_idx_ne, update_tag_ne, begin_hit_late, commit_owner_mismatch,
    // begin_warm) and every consumer of a late result is a cone of at most
    // four inputs: kept early gates (registers and inputs only) plus that one
    // result. The mapper therefore cannot pull a late compare result into the
    // front of a cone or share it through an OR with another late result; each
    // consumer is one LUT after the compare. Only boolean identities: every
    // wire below has the same value as its fmax2 expression.
    wire read_idx_ne = ({req_group, req_pixel} !=
        {sequence_group, sequence_pixel});
    wire read_range_bad = (req_group > 3'd5) || (req_pixel > 10'd959);
    wire read_index_bad = read_range_bad || read_idx_ne;
    wire update_tag_ne = (update_tag != held_tag);
    (* syn_keep = 1 *) wire update_error_bad;
    assign update_error_bad = |(update_error & held_tail);
    wire update_payload_bad = update_tag_ne || update_error_bad;
    // bad_read = read_eligible && req_valid && (range_bad || idx_ne), split by
    // the early range term; likewise bad_update with the lane-error term.
    (* syn_keep = 1 *) wire read_fault_always;
    assign read_fault_always = read_eligible && req_valid && read_range_bad;
    (* syn_keep = 1 *) wire read_fault_gate;
    assign read_fault_gate = read_eligible && req_valid && !read_range_bad;
    (* syn_keep = 1 *) wire bad_read;
    assign bad_read = read_fault_always || (read_fault_gate && read_idx_ne);
    (* syn_keep = 1 *) wire update_fault_always;
    assign update_fault_always = update_eligible && update_valid &&
        update_error_bad;
    (* syn_keep = 1 *) wire update_fault_gate;
    assign update_fault_gate = update_eligible && update_valid &&
        !update_error_bad;
    (* syn_keep = 1 *) wire bad_update;
    assign bad_update = update_fault_always ||
        (update_fault_gate && update_tag_ne);
    // FMAX_20261017: F2 same function as bad_command||bad_read||bad_update,
    // written so the wide identity results (BEGIN epoch EQ/frame LE, COMMIT
    // owner mismatch) enter only the last AND/OR terms. For BEGIN,
    // command_error!=0 iff active||begin_identity_hit; for COMMIT, iff
    // !active||commit_owner_mismatch||!commit_complete.
    // FMAX_20261017 fmax3: F4 the command-side terms are two kept cone roots,
    // bad_cmd_a (shallow command faults | BEGIN identity hit) and bad_cmd_b
    // (COMMIT owner mismatch), one LUT after the compare roots. bad_command
    // is their OR (equal to candidate_cmd_fire && command_error!=0 by the
    // identities above); immediate_fault is the OR of the four roots.
    (* syn_keep = 1 *) wire cmd_shallow_fault;
    assign cmd_shallow_fault = candidate_cmd_fire &&
        (((cmd_op == OP_BEGIN) && active) ||
        ((cmd_op == OP_COMMIT) && (!active || !commit_complete)));
    wire begin_probe = candidate_cmd_fire && (cmd_op == OP_BEGIN) && !active;
    (* syn_keep = 1 *) wire begin_hit_gate;
    assign begin_hit_gate = begin_probe && begun_valid;
    (* syn_keep = 1 *) wire begin_ok_gate;
    assign begin_ok_gate = begin_probe && !global_stop;
    (* syn_keep = 1 *) wire bad_cmd_a;
    assign bad_cmd_a = cmd_shallow_fault || (begin_hit_gate && begin_hit_late);
    (* syn_keep = 1 *) wire bad_cmd_b;
    assign bad_cmd_b = commit_probe && commit_owner_mismatch;
    wire bad_command = bad_cmd_a || bad_cmd_b;
    assign immediate_fault = bad_read || bad_update || bad_cmd_a || bad_cmd_b;
    // FMAX_20261017: F2 direct accept enables, equal to the old nested
    // BEGIN/COMMIT branch conditions (rst_n, !effective_kill,
    // !immediate_fault, !sticky_fault, command_fire, op) in both modes: with
    // !active (BEGIN) or active&&commit_complete (COMMIT) no data interface
    // is eligible, so the identity result is the only possible local cause;
    // global_stop is 0 in mode0 and F||K in mode1.
    // FMAX_20261017 fmax3: F4 begin_ok_gate / commit_ok_gate = probe &&
    // !global_stop, so the compare roots are the only late inputs.
    wire begin_accept = begin_ok_gate && !(begun_valid && begin_hit_late);
    wire commit_accept = commit_ok_gate && !commit_owner_mismatch;
    wire run_allowed = base_allowed && !immediate_fault;
    // FMAX_20261017 fmax3: F4 effective_kill (mode1) = guard_failed ||
    // guard_kill || sticky_fault || immediate_fault with the three early terms
    // folded into the bad_update root, so it is the OR of four roots like
    // immediate_fault (one LUT after them, not one LUT after immediate_fault).
    // Mode0: constant 0 as before.
    wire effective_kill;
    generate
        if (GLOBAL_GUARD) begin : g_kill
            (* syn_keep = 1 *) wire kill_early;
            assign kill_early = guard_failed || guard_kill || sticky_fault;
            (* syn_keep = 1 *) wire bad_update_kill;
            assign bad_update_kill = update_fault_always ||
                (update_fault_gate && update_tag_ne) || kill_early;
            assign effective_kill = bad_read || bad_update_kill || bad_cmd_a ||
                bad_cmd_b;
        end else begin : g_nokill
            assign effective_kill = 1'b0;
        end
    endgenerate

    assign candidate_req_ready = read_eligible;
    assign candidate_update_ready = update_eligible;
    assign candidate_old_valid = base_allowed && active &&
        (phase == PH_REPLY) && !cancel_fire;
    wire candidate_read_fire = req_valid && candidate_req_ready;
    wire candidate_update_fire = update_valid && candidate_update_ready;
    // FMAX_20261017: F1 exact data-handshake factoring, both modes. While a
    // read, update or old reply is eligible the store is active (read: also
    // !all_written and PH_READ; else PH_UPDATE/PH_REPLY). Then a non-cancel
    // candidate command is always malformed (BEGIN: ERR_BEGIN_ACTIVE;
    // COMMIT: ERR_OWNER or ERR_INCOMPLETE) and the other interface's
    // validator is 0 by phase, so inside eligibility immediate_fault ==
    // candidate_cmd_fire || (valid && own index/payload bad). The 96/64-bit
    // identity comparators no longer decide a data ACK, native CE/address or
    // the held_* capture.
    wire read_base = base_allowed && active && !all_written &&
        (phase == PH_READ);
    wire update_base = base_allowed && active && (phase == PH_UPDATE);
    wire reply_base = base_allowed && active && (phase == PH_REPLY);
    wire data_cmd_clear = !candidate_cmd_fire && !global_stop;
    // FMAX_20261017 fmax3: F4 early window gates (kept, each computed from
    // registers and inputs only, two LUT levels). read_fire and update_fire
    // are the same functions as in fmax2 (req_valid && req_ready ==
    // read_win && !read_range_bad && !read_idx_ne, likewise for update) but
    // the single late compare result is ANDed in last. req_ready and
    // update_ready are unchanged.
    (* syn_keep = 1 *) wire read_win;
    assign read_win = req_valid && read_base && data_cmd_clear;
    (* syn_keep = 1 *) wire update_win;
    assign update_win = update_valid && update_base && data_cmd_clear;
    assign req_ready = read_base && data_cmd_clear &&
        !(req_valid && read_index_bad);
    assign update_ready = update_base && data_cmd_clear &&
        !(update_valid && update_payload_bad);
    wire read_fire = read_win && !read_range_bad && !read_idx_ne;
    wire update_fire = update_win && !update_error_bad && !update_tag_ne;
    assign old_valid = reply_base && data_cmd_clear;
    wire old_fire = old_valid && old_ready;

    // Mode0 preserves its diagnostic drain after local sticky fault. Mode1
    // has no operational error-reply drain; the parent owns diagnostics.
    assign cmd_reply_valid = rst_n && control_valid && !effective_kill;
    assign cmd_reply_op = control_op;
    assign cmd_reply_tag = control_tag;
    assign cmd_reply_error = control_error;
    assign cmd_reply_warm = control_warm;
    assign old_state = reply_state;
    assign old_group = held_group;
    assign old_pixel = held_pixel;
    assign old_tag = held_tag;
    assign old_tail_mask = held_tail;
    assign old_state_valid = warm_snapshot;
    assign global_state_valid = run_allowed && map_valid &&
        !begin_fire && !cancel_fire && !global_stop;
    assign transaction_active = run_allowed && active && !cancel_fire && !global_stop;
    assign transaction_warm = transaction_active && warm_snapshot;
    assign completed_vectors = written_vectors;
    // Parent composition uses obs_W/obs_O/obs_local_sticky, never this
    // public fault output: fault includes external guards in integrated mode.
    assign fault = rst_n && (sticky_fault || immediate_fault || global_stop);
    assign obs_W = immediate_fault;
    assign obs_O = 1'b0;
    assign obs_local_sticky = sticky_fault;
    assign obs_current_code = bad_command ? 8'd1 :
        (bad_read ? 8'd2 : (bad_update ? 8'd3 : 8'd0));
    assign obs_record_origin = immediate_fault ? 2'd1 : 2'd0;
    assign obs_record_available = immediate_fault ? {active, 3'b000, 1'b1} : 5'd0;
    assign obs_transaction_tag = bad_command ? cmd_tag :
        (bad_read ? req_tag : (bad_update ? update_tag : 32'd0));
    assign obs_context_tag = 32'd0;
    assign obs_source_tag = 32'd0;
    assign obs_destination_tag = 32'd0;
    assign obs_lane_error = (!bad_command && !bad_read && bad_update)
        ? (update_error & held_tail) : 12'd0;
    assign observed_bad_command = bad_command;
    assign observed_bad_read = bad_read;
    assign observed_bad_update = bad_update;
    assign observed_command_error = command_error;
    assign owner_active = active;
    assign owner_epoch = owner_epoch_q;
    assign owner_frame = owner_frame_q;
    assign owner_phase = phase;
    assign owner_completed = written_vectors;

    // FMAX_20261017 fmax3: F4 per-group native selects (kept, registers and
    // inputs only, two LUT levels). a_grp[g] = warm && (req_group == g) &&
    // pixel in range (req_group == g <= 5 already excludes group > 5);
    // b_grp[g] = (held_group == g) && lane errors ok. The per-channel CE
    // below ANDs in the window gate and the single late compare result, so
    // a_ce / b_ce are one LUT after it.
    (* syn_keep = 1 *) wire [5:0] a_grp;
    (* syn_keep = 1 *) wire [5:0] b_grp;
    genvar sel_group;
    generate
        for (sel_group=0; sel_group<6; sel_group=sel_group+1) begin : g_sel
            localparam [2:0] SEL = sel_group;
            assign a_grp[sel_group] = warm_snapshot && (req_group == SEL) &&
                !(req_pixel > 10'd959);
            assign b_grp[sel_group] = (held_group == SEL) && !update_error_bad;
        end
    endgenerate

    // All unit indices, group/lane divisions, and bit slices are elaboration
    // constants. No variable channel/address-bit multiplier is synthesized.
    wire [1023:0] native_old;
    wire native_reset = !rst_n;
    genvar channel;
    generate
        for (channel=0; channel<64; channel=channel+1) begin : g_channel
            localparam integer GROUP = channel / 12;
            localparam integer LANE = channel % 12;
            // Candidates show eligible attempts before local/current K.
            // Their CE0 rows/payloads are not semantic RAM transactions.
            wire candidate_a = candidate_read_fire && warm_snapshot &&
                (req_group == GROUP[2:0]);
            wire candidate_b = candidate_update_fire && (held_group == GROUP[2:0]);
            assign candidate_native_a_ce[channel] = candidate_a;
            assign candidate_native_b_ce[channel] = candidate_b;
            assign candidate_native_a_row[channel*10 +: 10] =
                candidate_a ? req_pixel : 10'd0;
            assign candidate_native_b_row[channel*10 +: 10] =
                candidate_b ? held_pixel : 10'd0;
            assign candidate_native_b_write_data[channel*16 +: 16] =
                update_state[LANE*16 +: 16];
            // FMAX_20261017: F1 equal to the original in both modes:
            // read_fire/update_fire already exclude rst_n=0, F, K, sticky and
            // every local cause that can coexist with an eligible data
            // interface, so the mode1 '&& !effective_kill' term is implied.
            // FMAX_20261017 fmax3: F4 same value as fmax2
            // read_fire && warm_snapshot && (req_group == GROUP) (resp.
            // update_fire && (held_group == GROUP)); the compare result last.
            wire a_ce = read_win && a_grp[GROUP] && !read_idx_ne;
            wire b_ce = update_win && b_grp[GROUP] && !update_tag_ne;
            wire [13:0] a_address = a_ce ? {req_pixel, 4'b0000} : 14'd0;
            wire [13:0] b_address = b_ce
                ? {held_pixel, 2'b00, 2'b11} : 14'd0;
            wire [15:0] unused_b_data;

            DPB #(
                .READ_MODE0(1'b0),
                .READ_MODE1(1'b0),
                .WRITE_MODE0(2'b00),
                .WRITE_MODE1(2'b00),
                .BIT_WIDTH_0(16),
                .BIT_WIDTH_1(16),
                .BLK_SEL_0(3'b000),
                .BLK_SEL_1(3'b000),
                .RESET_MODE("SYNC")
            ) u_state_dpb (
                .DOA(native_old[channel*16 +: 16]),
                .DOB(unused_b_data),
                .DIA(16'd0),
                .DIB(update_state[LANE*16 +: 16]),
                .BLKSELA(3'b000),
                .BLKSELB(3'b000),
                .ADA(a_address),
                .ADB(b_address),
                .WREA(1'b0),
                .WREB(b_ce),
                .CLKA(clk),
                .CLKB(clk),
                .CEA(a_ce),
                .CEB(b_ce),
                .OCEA(1'b1),
                .OCEB(1'b1),
                .RESETA(native_reset),
                .RESETB(native_reset)
            );
        end
    endgenerate

    wire [1151:0] packed_groups;
    genvar group;
    genvar lane;
    generate
        for (group=0; group<6; group=group+1) begin : g_pack_group
            for (lane=0; lane<12; lane=lane+1) begin : g_pack_lane
                localparam integer CHANNEL = group*12 + lane;
                if (CHANNEL < 64) begin : g_present
                    assign packed_groups[group*192 + lane*16 +: 16] =
                        native_old[CHANNEL*16 +: 16];
                end else begin : g_tail
                    assign packed_groups[group*192 + lane*16 +: 16] = 16'd0;
                end
            end
        end
    endgenerate
    reg [191:0] packed_old;
    always @* begin
        packed_old = 192'd0;
        if (warm_snapshot) begin
            case (held_group)
                3'd0: packed_old = packed_groups[0 +: 192];
                3'd1: packed_old = packed_groups[192 +: 192];
                3'd2: packed_old = packed_groups[384 +: 192];
                3'd3: packed_old = packed_groups[576 +: 192];
                3'd4: packed_old = packed_groups[768 +: 192];
                3'd5: packed_old = packed_groups[960 +: 192];
                default: packed_old = 192'd0;
            endcase
        end
    end

    // M1B79T: in PH_PENDING neither read nor update is eligible, and no
    // candidate command means bad_command=0. This enable is equivalent to
    // the original nested payload capture, while retaining every F/K freeze.
    wire reply_capture = private_run && active && (phase == PH_PENDING) &&
        !candidate_cmd_fire && !global_stop;
    always @(posedge clk) begin
        if (reply_capture)
            reply_state <= packed_old;
    end

    // FMAX_20261017: F1 held_* capture in its own block. read_fire implies
    // rst_n, no F/K/sticky/local cause, no command fire, active and PH_READ:
    // exactly the old nested PH_READ capture condition in both modes.
    always @(posedge clk) begin
        if (read_fire) begin
            held_group <= req_group;
            held_pixel <= req_pixel;
            held_tag <= req_tag;
        end
    end

    // FMAX_20261017: F2 identity registers written by the direct accept
    // enables (same enables and data as the old nested branches).
    always @(posedge clk) begin
        if (!rst_n)
            begun_valid <= 1'b0;
        else if (begin_accept)
            begun_valid <= 1'b1;
    end
    always @(posedge clk) begin
        if (begin_accept) begin
            owner_epoch_q <= cmd_epoch;
            owner_frame_q <= cmd_frame;
            begun_epoch <= cmd_epoch;
            begun_frame <= cmd_frame;
        end
        if (commit_accept) begin
            committed_epoch <= owner_epoch_q;
            // FMAX_20261017: F3 registered warm comparand (next frame and
            // no-wrap flag) instead of committed_frame.
            committed_frame_next <= owner_frame_q + 64'd1;
            committed_frame_not_max <=
                (owner_frame_q != 64'hffffffffffffffff);
        end
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            sticky_fault <= 1'b0;
            active <= 1'b0;
            warm_snapshot <= 1'b0;
            map_valid <= 1'b0;
            phase <= PH_READ;
            // FMAX_20261017: F2 begun_valid reset moved to its own block.
            sequence_group <= 3'd0;
            sequence_pixel <= 10'd0;
            written_vectors <= 13'd0;
            all_written <= 1'b0;
            control_valid <= 1'b0;
        end else begin
            // Mode0 diagnostic drain is unchanged. In mode1 every reply
            // owner/payload/valid record freezes on any effective kill.
            if (!effective_kill) begin
                if (control_valid && cmd_reply_ready)
                    control_valid <= 1'b0;
                if (command_capture) begin
                    control_valid <= 1'b1;
                    control_op <= cmd_op;
                    control_tag <= cmd_tag;
                    control_error <= command_error;
                    // FMAX_20261017: F2 for OP_BEGIN, command_error==ERR_NONE
                    // iff !active && !begin_identity_hit (same value).
                    if (cmd_op == OP_BEGIN)
                        control_warm <= !active && !begin_identity_hit &&
                            begin_warm;
                    else if (cmd_op == OP_COMMIT)
                        control_warm <= active && warm_snapshot;
                    else
                        control_warm <= 1'b0;
                end
            end

            if (effective_kill) begin
                // Invalidation wins over COMMIT. Every other owner/progress,
                // phase, pending and reply reference is retained until reset.
                // There is no rollback of already written state RAM/DMA.
                map_valid <= 1'b0;
                // Capture this module's first own cause even when current K
                // is asserted, but never a later F-induced secondary cause.
                if (!guard_failed && !sticky_fault && immediate_fault)
                    sticky_fault <= 1'b1;
            // FMAX_20261017 fmax3: F4 in mode1 effective_kill contains
            // immediate_fault and sticky_fault, so this branch is unreachable
            // and the sticky_fault test below is always true there; both are
            // folded at elaboration so no second late term enters the enables.
            end else if (!GLOBAL_GUARD && immediate_fault) begin
                sticky_fault <= 1'b1;
                map_valid <= 1'b0;
                active <= 1'b0;
                warm_snapshot <= 1'b0;
                phase <= PH_READ;
                sequence_group <= 3'd0;
                sequence_pixel <= 10'd0;
                written_vectors <= 13'd0;
                all_written <= 1'b0;
            end else if (GLOBAL_GUARD || !sticky_fault) begin
                if (command_capture) begin
                    case (cmd_op)
                        OP_BEGIN: begin
                            active <= 1'b1;
                            warm_snapshot <= begin_warm;
                            map_valid <= 1'b0;
                            // FMAX_20261017: F2 owner/begun writes moved to the
                            // begin_accept block.
                            phase <= PH_READ;
                            sequence_group <= 3'd0;
                            sequence_pixel <= 10'd0;
                            written_vectors <= 13'd0;
                            all_written <= 1'b0;
                        end
                        OP_COMMIT: begin
                            map_valid <= 1'b1;
                            // FMAX_20261017: F2 committed_* writes moved to the
                            // commit_accept block.
                            active <= 1'b0;
                            warm_snapshot <= 1'b0;
                            phase <= PH_READ;
                        end
                        OP_ABORT, OP_INVALIDATE: begin
                            map_valid <= 1'b0;
                            active <= 1'b0;
                            warm_snapshot <= 1'b0;
                            phase <= PH_READ;
                            sequence_group <= 3'd0;
                            sequence_pixel <= 10'd0;
                            written_vectors <= 13'd0;
                            all_written <= 1'b0;
                        end
                        default: begin end
                    endcase
                end else if (active) begin
                    case (phase)
                        PH_READ: begin
                            // FMAX_20261017: F1 held_* capture moved to its
                            // own read_fire block.
                            if (read_fire)
                                phase <= PH_PENDING;
                        end
                        PH_PENDING: begin
                            phase <= PH_REPLY;
                        end
                        PH_REPLY: begin
                            if (old_fire)
                                phase <= PH_UPDATE;
                        end
                        PH_UPDATE: begin
                            if (update_fire) begin
                                written_vectors <= written_vectors + 13'd1;
                                phase <= PH_READ;
                                if (sequence_pixel == 10'd959) begin
                                    if (sequence_group == 3'd5) begin
                                        all_written <= 1'b1;
                                    end else begin
                                        sequence_pixel <= 10'd0;
                                        sequence_group <= sequence_group + 3'd1;
                                    end
                                end else begin
                                    sequence_pixel <= sequence_pixel + 10'd1;
                                end
                            end
                        end
                        default: begin end
                    endcase
                end
            end
        end
    end
endmodule
