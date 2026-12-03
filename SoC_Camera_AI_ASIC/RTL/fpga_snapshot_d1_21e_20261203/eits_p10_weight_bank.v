// P10 variant of canonical eits_weight_bank / eits_weight_bank_core / eits_weight_bank_core_guarded
// Removes syn_keep/syn_preserve replication barriers and adds ENABLE_OBS.
`default_nettype none

// C3 M1B18 finite single weight bank: 12 PE x 4 SP banks x 512 x 32.
// 48 native BSRAM instances are requested; placement/resource/timing unproved.
// No second bank, no inferred RAM, no read/write overlap, no memory-array reset.
//
// Primitive authority, installed Gowin 1.9.12.03:
// IDE/bin/prim_syn.v lines 756, 825: SP DO/DI32, AD14, BLKSEL3,
// CLK/CE/OCE/RESET/WRE and READ_MODE/WRITE_MODE/BIT_WIDTH/BLK_SEL/RESET_MODE.
// SHA256 3d8613444b426340066170fb6aa3496a17936be67bea731d7c6d9a3ae3b23a22.
// UG300-1.3.6E pp4,18-21: SP512x32, AD[13:5] address;
// AD[3:0] active-high byte enables, AD[4] unused; all four bytes enabled.
// https://cdn.gowinsemi.com.cn/UG300E.pdf
// READ_MODE=0 bypasses the extra output pipeline, WRITE_MODE=00 normal.
// The installed device-specific gw5a primitive source is protected; native
// target selection must still prove these instances map on GW5AST-138B.
//
// LOAD layout is REGULAR PADDED ROWS, not a raw OIHW byte stream:
//   row -> PE0..11 -> bank0..3 -> bytes0..3 (least-significant byte first).
// One row holds 16 signed INT8 weights per PE (192 bytes across all PE).
// Dense exporter row = output_channel_group * ceil(flat_K/16) + K_vector.
// Exporter MUST supply zeros for every padded K/output-channel lane.
// Caller/package validation owns that semantic padding, bias/M/shift/CRC/hash.
// Descriptor rows1..512, words EXACTLY 48*rows; every prefix word is written
// exactly once in order before layer_valid. A partial/failed load is unusable.
// Largest R6P2 OCR context needs 11 output groups x40 K vectors=440 rows,
// 84480 padded bytes, below98304 available bytes; no allocation proof beyond
// this bank and no claim that the whole chip fits.
//
// Command protocol (all same clk domain, synchronous active-low control reset):
//   LOAD(0): FREE only; immutable owner/layer/rows/word length/mode. Response
//            must be consumed before stream words can be accepted.
//   COMPUTE(1): LOADED only, matching owner/layer; load completion and command
//               response must be acknowledged before reads are accepted.
//   RELEASE(2): matching owner/layer, LOAD completion and read response drained;
//               accepted only LOADED/COMPUTE/FAULT. Command response ack frees
//               ownership. Upstream issues RELEASE after its job/tile completion
//               acknowledgement; this block cannot observe the MAC/result sink.
//   ABORT(3): matching owner/layer in LOAD/LOADED/COMPUTE; after read-response
//             drain, invalidate layer and retain FAULT ownership until RELEASE.
// Invalid commands respond with error and do not alter the owned bank.
// Invalid accepted LOAD beats cause terminal load error, invalidate the entire
// layer, and perform NO write for that beat. Prior partial writes remain stale.
// Read bounds/owner errors return zero data+error without asserting native CE.
//
// One accepted read clocks all48 SPs at a common row. Their READ_MODE0 data and
// registered response metadata are visible after that edge (native timing must
// be proved). There is one elastic response slot; while stalled, no native
// read/write can replace its data. Consuming it can accept a next read same edge.
// Data is meaningful only when rd_rsp_valid && rd_rsp_error==0. Reset invalidates
// control/ownership, not memory/output bytes. No throughput or functional signoff.
//
// Legacy wrapper preserves its original port order/widths and selects mode00.
// Core mode00 accepts the original32-bit stream; mode01 accepts256-bit beats.
// Bulk beats are eight consecutive legacy words, LSByte first, with fullkeep.
// Row48words divides into six chunks, each writing two complete PE banks.
// Accepted malformed beats write NO word of that beat; prior writes are stale.
// Stream ready is exclusive to the immutable selected mode. An inactive
// stream has no ACK/write/state effect, even if its valid is asserted.
// CRC/hash/semantic tail zeros remain caller/package checks BEFORE COMPUTE;
// layer_valid is physical load completion, not checksum or padding proof.
// Caller drains/cancel-ACKs external DDR/CDC before releasing/reusing owner
// generation. This block cannot observe external pending DMA or grant overlap.



module eits_p10_weight_bank #(
    parameter ENABLE_OBS = 1'b1
) (
    input  wire          clk,
    input  wire          rst_n,

    input  wire          cmd_valid,
    output wire          cmd_ready,
    input  wire [1:0]    cmd_op,
    input  wire [31:0]   cmd_owner_tag,
    input  wire [31:0]   cmd_layer_tag,
    input  wire [9:0]    cmd_rows,
    input  wire [15:0]   cmd_words,
    output wire          cmd_rsp_valid,
    input  wire          cmd_rsp_ready,
    output wire [1:0]    cmd_rsp_op,
    output wire [31:0]   cmd_rsp_owner_tag,
    output wire [31:0]   cmd_rsp_layer_tag,
    output wire [3:0]    cmd_rsp_error,

    input  wire          load_valid,
    output wire          load_ready,
    input  wire [31:0]   load_owner_tag,
    input  wire [31:0]   load_layer_tag,
    input  wire [15:0]   load_word_index,
    input  wire [31:0]   load_data,
    input  wire          load_last,
    output wire          load_done_valid,
    input  wire          load_done_ready,
    output wire [31:0]   load_done_owner_tag,
    output wire [31:0]   load_done_layer_tag,
    output wire [3:0]    load_done_error,

    input  wire          rd_valid,
    output wire          rd_ready,
    input  wire [31:0]   rd_owner_tag,
    input  wire [31:0]   rd_layer_tag,
    input  wire [9:0]    rd_row,
    input  wire [31:0]   rd_tag,
    output wire          rd_rsp_valid,
    input  wire          rd_rsp_ready,
    output wire [31:0]   rd_rsp_owner_tag,
    output wire [31:0]   rd_rsp_layer_tag,
    output wire [9:0]    rd_rsp_row,
    output wire [31:0]   rd_rsp_tag,
    output wire [3:0]    rd_rsp_error,
    output wire [1535:0] rd_rsp_weights,

    output wire [2:0]    bank_state,
    output wire          owned,
    output wire [31:0]   owner_tag,
    output wire [31:0]   layer_tag,
    output wire          layer_valid,
    output wire [9:0]    allocated_rows,
    output wire [15:0]   expected_words,
    output wire [15:0]   loaded_words,
    output wire [3:0]    fault_code
);
    wire unused_bulk_ready;
    eits_p10_weight_bank_core #(.ENABLE_OBS(ENABLE_OBS)) u_core (
        .clk(clk), .rst_n(rst_n),
        .cmd_valid(cmd_valid), .cmd_ready(cmd_ready), .cmd_op(cmd_op),
        .cmd_owner_tag(cmd_owner_tag), .cmd_layer_tag(cmd_layer_tag),
        .cmd_rows(cmd_rows), .cmd_words(cmd_words), .cmd_load_mode(2'b00),
        .cmd_rsp_valid(cmd_rsp_valid), .cmd_rsp_ready(cmd_rsp_ready),
        .cmd_rsp_op(cmd_rsp_op), .cmd_rsp_owner_tag(cmd_rsp_owner_tag),
        .cmd_rsp_layer_tag(cmd_rsp_layer_tag), .cmd_rsp_error(cmd_rsp_error),
        .load_valid(load_valid), .load_ready(load_ready),
        .load_owner_tag(load_owner_tag), .load_layer_tag(load_layer_tag),
        .load_word_index(load_word_index), .load_data(load_data), .load_last(load_last),
        .bulk_valid(1'b0), .bulk_ready(unused_bulk_ready),
        .bulk_owner_tag(32'b0), .bulk_layer_tag(32'b0), .bulk_word_index(16'b0),
        .bulk_data(256'b0), .bulk_keep(32'b0), .bulk_last(1'b0),
        .load_done_valid(load_done_valid), .load_done_ready(load_done_ready),
        .load_done_owner_tag(load_done_owner_tag), .load_done_layer_tag(load_done_layer_tag),
        .load_done_error(load_done_error),
        .rd_valid(rd_valid), .rd_ready(rd_ready), .rd_owner_tag(rd_owner_tag),
        .rd_layer_tag(rd_layer_tag), .rd_row(rd_row), .rd_tag(rd_tag),
        .rd_rsp_valid(rd_rsp_valid), .rd_rsp_ready(rd_rsp_ready),
        .rd_rsp_owner_tag(rd_rsp_owner_tag), .rd_rsp_layer_tag(rd_rsp_layer_tag),
        .rd_rsp_row(rd_rsp_row), .rd_rsp_tag(rd_rsp_tag), .rd_rsp_error(rd_rsp_error),
        .rd_rsp_weights(rd_rsp_weights), .bank_state(bank_state), .owned(owned),
        .owner_tag(owner_tag), .layer_tag(layer_tag), .layer_valid(layer_valid),
        .allocated_rows(allocated_rows), .expected_words(expected_words),
        .loaded_words(loaded_words), .fault_code(fault_code)
    );
endmodule

// One physical48-SP bank shared by both loader modes, never duplicated.
/* verilator lint_off DECLFILENAME */
module eits_p10_weight_bank_core #(
    parameter ENABLE_OBS = 1'b1
) (
    input  wire          clk,
    input  wire          rst_n,

    input  wire          cmd_valid,
    output wire          cmd_ready,
    input  wire [1:0]    cmd_op,
    input  wire [31:0]   cmd_owner_tag,
    input  wire [31:0]   cmd_layer_tag,
    input  wire [9:0]    cmd_rows,
    input  wire [15:0]   cmd_words,
    input  wire [1:0]    cmd_load_mode,
    output wire          cmd_rsp_valid,
    input  wire          cmd_rsp_ready,
    output wire [1:0]    cmd_rsp_op,
    output wire [31:0]   cmd_rsp_owner_tag,
    output wire [31:0]   cmd_rsp_layer_tag,
    output wire [3:0]    cmd_rsp_error,

    input  wire          load_valid,
    output wire          load_ready,
    input  wire [31:0]   load_owner_tag,
    input  wire [31:0]   load_layer_tag,
    input  wire [15:0]   load_word_index,
    input  wire [31:0]   load_data,
    input  wire          load_last,

    input  wire          bulk_valid,
    output wire          bulk_ready,
    input  wire [31:0]   bulk_owner_tag,
    input  wire [31:0]   bulk_layer_tag,
    input  wire [15:0]   bulk_word_index,
    input  wire [255:0]  bulk_data,
    input  wire [31:0]   bulk_keep,
    input  wire          bulk_last,

    output wire          load_done_valid,
    input  wire          load_done_ready,
    output wire [31:0]   load_done_owner_tag,
    output wire [31:0]   load_done_layer_tag,
    output wire [3:0]    load_done_error,

    input  wire          rd_valid,
    output wire          rd_ready,
    input  wire [31:0]   rd_owner_tag,
    input  wire [31:0]   rd_layer_tag,
    input  wire [9:0]    rd_row,
    input  wire [31:0]   rd_tag,
    output wire          rd_rsp_valid,
    input  wire          rd_rsp_ready,
    output wire [31:0]   rd_rsp_owner_tag,
    output wire [31:0]   rd_rsp_layer_tag,
    output wire [9:0]    rd_rsp_row,
    output wire [31:0]   rd_rsp_tag,
    output wire [3:0]    rd_rsp_error,
    output wire [1535:0] rd_rsp_weights,

    output wire [2:0]    bank_state,
    output wire          owned,
    output wire [31:0]   owner_tag,
    output wire [31:0]   layer_tag,
    output wire          layer_valid,
    output wire [9:0]    allocated_rows,
    output wire [15:0]   expected_words,
    output wire [15:0]   loaded_words,
    output wire [3:0]    fault_code
);
/* verilator lint_on DECLFILENAME */

    // ABI-only legacy core; guarded implementation owns the single48-SP bank.
    wire unused_obs_W;
    wire unused_obs_O;
    wire unused_obs_local_sticky;
    wire [7:0] unused_obs_current_code;
    wire [1:0] unused_obs_record_origin;
    wire [4:0] unused_obs_record_available;
    wire [31:0] unused_obs_transaction_tag;
    wire [31:0] unused_obs_context_tag;
    wire [31:0] unused_obs_source_tag;
    wire [31:0] unused_obs_destination_tag;
    wire [11:0] unused_obs_lane_error;
    wire unused_candidate_cmd_ready;
    wire unused_candidate_load_ready;
    wire unused_candidate_bulk_ready;
    wire unused_candidate_rd_ready;
    wire unused_candidate_cmd_fire;
    wire unused_candidate_load_fire;
    wire unused_candidate_bulk_fire;
    wire unused_candidate_rd_fire;
    wire unused_candidate_cmd_rsp_valid;
    wire unused_candidate_load_done_valid;
    wire unused_candidate_rd_rsp_valid;
    wire unused_candidate_cmd_rsp_pop;
    wire unused_candidate_load_done_pop;
    wire unused_candidate_rd_rsp_pop;
    wire unused_candidate_rd_rsp_space;
    wire [3:0] unused_observed_command_error;
    wire [3:0] unused_observed_load_error;
    wire [3:0] unused_observed_read_error;
    wire [47:0] unused_candidate_native_ce;
    wire [47:0] unused_candidate_native_wre;
    wire [13:0] unused_candidate_native_address;
    wire [1535:0] unused_candidate_native_write_data;
    wire [1:0] unused_owner_load_mode;
    wire [8:0] unused_owner_load_row;
    wire [3:0] unused_owner_load_pe;
    wire [1:0] unused_owner_load_bank;
    wire [2:0] unused_owner_load_chunk;
    wire [15:0] unused_observed_load_word_index;
    wire unused_observed_load_word_index_valid;
    eits_p10_weight_bank_core_guarded #(.GLOBAL_GUARD(1'b0), .ENABLE_OBS(ENABLE_OBS)) u_guarded (
        .clk(clk),
        .rst_n(rst_n),
        .cmd_valid(cmd_valid),
        .cmd_ready(cmd_ready),
        .cmd_op(cmd_op),
        .cmd_owner_tag(cmd_owner_tag),
        .cmd_layer_tag(cmd_layer_tag),
        .cmd_rows(cmd_rows),
        .cmd_words(cmd_words),
        .cmd_load_mode(cmd_load_mode),
        .cmd_rsp_valid(cmd_rsp_valid),
        .cmd_rsp_ready(cmd_rsp_ready),
        .cmd_rsp_op(cmd_rsp_op),
        .cmd_rsp_owner_tag(cmd_rsp_owner_tag),
        .cmd_rsp_layer_tag(cmd_rsp_layer_tag),
        .cmd_rsp_error(cmd_rsp_error),
        .load_valid(load_valid),
        .load_ready(load_ready),
        .load_owner_tag(load_owner_tag),
        .load_layer_tag(load_layer_tag),
        .load_word_index(load_word_index),
        .load_data(load_data),
        .load_last(load_last),
        .bulk_valid(bulk_valid),
        .bulk_ready(bulk_ready),
        .bulk_owner_tag(bulk_owner_tag),
        .bulk_layer_tag(bulk_layer_tag),
        .bulk_word_index(bulk_word_index),
        .bulk_data(bulk_data),
        .bulk_keep(bulk_keep),
        .bulk_last(bulk_last),
        .load_done_valid(load_done_valid),
        .load_done_ready(load_done_ready),
        .load_done_owner_tag(load_done_owner_tag),
        .load_done_layer_tag(load_done_layer_tag),
        .load_done_error(load_done_error),
        .rd_valid(rd_valid),
        .rd_ready(rd_ready),
        .rd_owner_tag(rd_owner_tag),
        .rd_layer_tag(rd_layer_tag),
        .rd_row(rd_row),
        .rd_tag(rd_tag),
        .rd_rsp_valid(rd_rsp_valid),
        .rd_rsp_ready(rd_rsp_ready),
        .rd_rsp_owner_tag(rd_rsp_owner_tag),
        .rd_rsp_layer_tag(rd_rsp_layer_tag),
        .rd_rsp_row(rd_rsp_row),
        .rd_rsp_tag(rd_rsp_tag),
        .rd_rsp_error(rd_rsp_error),
        .rd_rsp_weights(rd_rsp_weights),
        .bank_state(bank_state),
        .owned(owned),
        .owner_tag(owner_tag),
        .layer_tag(layer_tag),
        .layer_valid(layer_valid),
        .allocated_rows(allocated_rows),
        .expected_words(expected_words),
        .loaded_words(loaded_words),
        .fault_code(fault_code),
        .guard_failed(1'b0),
        .guard_kill(1'b0),
        .obs_W(unused_obs_W),
        .obs_O(unused_obs_O),
        .obs_local_sticky(unused_obs_local_sticky),
        .obs_current_code(unused_obs_current_code),
        .obs_record_origin(unused_obs_record_origin),
        .obs_record_available(unused_obs_record_available),
        .obs_transaction_tag(unused_obs_transaction_tag),
        .obs_context_tag(unused_obs_context_tag),
        .obs_source_tag(unused_obs_source_tag),
        .obs_destination_tag(unused_obs_destination_tag),
        .obs_lane_error(unused_obs_lane_error),
        .candidate_cmd_ready(unused_candidate_cmd_ready),
        .candidate_load_ready(unused_candidate_load_ready),
        .candidate_bulk_ready(unused_candidate_bulk_ready),
        .candidate_rd_ready(unused_candidate_rd_ready),
        .candidate_cmd_fire(unused_candidate_cmd_fire),
        .candidate_load_fire(unused_candidate_load_fire),
        .candidate_bulk_fire(unused_candidate_bulk_fire),
        .candidate_rd_fire(unused_candidate_rd_fire),
        .candidate_cmd_rsp_valid(unused_candidate_cmd_rsp_valid),
        .candidate_load_done_valid(unused_candidate_load_done_valid),
        .candidate_rd_rsp_valid(unused_candidate_rd_rsp_valid),
        .candidate_cmd_rsp_pop(unused_candidate_cmd_rsp_pop),
        .candidate_load_done_pop(unused_candidate_load_done_pop),
        .candidate_rd_rsp_pop(unused_candidate_rd_rsp_pop),
        .candidate_rd_rsp_space(unused_candidate_rd_rsp_space),
        .observed_command_error(unused_observed_command_error),
        .observed_load_error(unused_observed_load_error),
        .observed_read_error(unused_observed_read_error),
        .candidate_native_ce(unused_candidate_native_ce),
        .candidate_native_wre(unused_candidate_native_wre),
        .candidate_native_address(unused_candidate_native_address),
        .candidate_native_write_data(unused_candidate_native_write_data),
        .owner_load_mode(unused_owner_load_mode),
        .owner_load_row(unused_owner_load_row),
        .owner_load_pe(unused_owner_load_pe),
        .owner_load_bank(unused_owner_load_bank),
        .owner_load_chunk(unused_owner_load_chunk),
        .observed_load_word_index(unused_observed_load_word_index),
        .observed_load_word_index_valid(unused_observed_load_word_index_valid)
    );
endmodule

`default_nettype wire

// Canonical hardware reference; frozen for the software model and demo.
// C3 M1B122/M1B124: one native 48-SP weight bank, legacy plus final guard.
// First 59 ports preserve eits_weight_bank_core M18 order/direction/widths.
// Mode0 preserves recoverable replies, load FAULT and healthy ABORT/RELEASE.
// Mode1 makes only eligible bad packets terminal; no absent/unavailable fault.
// P/candidate pop/space/fire/validators/native plans never depend on current K.
// F stops private admission on a later edge. Final K suppresses physical CE/WRE
// and public ACK/valid, and freezes EVERY original semantic register/pop.
// Local sticky alone may capture own first cause under external K with F0.
// No added payload stage, RAM bank, FIFO, result copy, zeroization or rollback.
// Original ready inputs must be pre-kill registered consumer capacity.
// Parent owns full package/generation/reference resolution and first-record
// capture, plus actual DDR/CDC drain/cancel/quarantine before generation reuse.
// The separate loader ordinal is not an allocated transaction tag.
//
// Native authority and layout remain M18:
// SP512x32 READ_MODE0 WRITE_MODE00 BLK000/SYNC/OCE1/RESET0;
// row -> PE0..11 -> bank0..3 -> four LSByte-first signed INT8 weights;
// LOAD32 writes one unit; LOAD256 writes eight fixed units in six chunks/row.
// CRC/hash, padding zeros, bias and scale certificates are upstream obligations.
// layer_valid means retained physical completion only. Public payload/status
// remains raw and is nonsemantic without healthy public reply validity.
// Source engineering only: no functional, timing, fit or board qualification.



module eits_p10_weight_bank_core_guarded #(
    parameter GLOBAL_GUARD = 1'b0,
    parameter ENABLE_OBS = 1'b1
) (
    input  wire          clk,
    input  wire          rst_n,

    input  wire          cmd_valid,
    output wire          cmd_ready,
    input  wire [1:0]    cmd_op,
    input  wire [31:0]   cmd_owner_tag,
    input  wire [31:0]   cmd_layer_tag,
    input  wire [9:0]    cmd_rows,
    input  wire [15:0]   cmd_words,
    input  wire [1:0]    cmd_load_mode,
    output wire          cmd_rsp_valid,
    input  wire          cmd_rsp_ready,
    output reg  [1:0]    cmd_rsp_op,
    output reg  [31:0]   cmd_rsp_owner_tag,
    output reg  [31:0]   cmd_rsp_layer_tag,
    output reg  [3:0]    cmd_rsp_error,

    input  wire          load_valid,
    output wire          load_ready,
    input  wire [31:0]   load_owner_tag,
    input  wire [31:0]   load_layer_tag,
    input  wire [15:0]   load_word_index,
    input  wire [31:0]   load_data,
    input  wire          load_last,

    input  wire          bulk_valid,
    output wire          bulk_ready,
    input  wire [31:0]   bulk_owner_tag,
    input  wire [31:0]   bulk_layer_tag,
    input  wire [15:0]   bulk_word_index,
    input  wire [255:0]  bulk_data,
    input  wire [31:0]   bulk_keep,
    input  wire          bulk_last,

    output wire          load_done_valid,
    input  wire          load_done_ready,
    output wire [31:0]   load_done_owner_tag,
    output wire [31:0]   load_done_layer_tag,
    output reg  [3:0]    load_done_error,

    input  wire          rd_valid,
    output wire          rd_ready,
    input  wire [31:0]   rd_owner_tag,
    input  wire [31:0]   rd_layer_tag,
    input  wire [9:0]    rd_row,
    input  wire [31:0]   rd_tag,
    output wire          rd_rsp_valid,
    input  wire          rd_rsp_ready,
    output reg  [31:0]   rd_rsp_owner_tag,
    output reg  [31:0]   rd_rsp_layer_tag,
    output reg  [9:0]    rd_rsp_row,
    output reg  [31:0]   rd_rsp_tag,
    output reg  [3:0]    rd_rsp_error,
    output wire [1535:0] rd_rsp_weights,

    output wire [2:0]    bank_state,
    output wire          owned,
    output wire [31:0]   owner_tag,
    output wire [31:0]   layer_tag,
    output reg           layer_valid,
    output wire [9:0]    allocated_rows,
    output wire [15:0]   expected_words,
    output reg  [15:0]   loaded_words,
    output reg  [3:0]    fault_code,

    // C3 M122 appended ABI: two guards, then forty observations/candidates.
    input  wire          guard_failed,
    input  wire          guard_kill,
    output wire          obs_W,
    output wire          obs_O,
    output wire          obs_local_sticky,
    output reg  [7:0]    obs_current_code,
    output reg  [1:0]    obs_record_origin,
    output reg  [4:0]    obs_record_available,
    output reg  [31:0]   obs_transaction_tag,
    output reg  [31:0]   obs_context_tag,
    output reg  [31:0]   obs_source_tag,
    output wire [31:0]   obs_destination_tag,
    output wire [11:0]   obs_lane_error,
    output wire          candidate_cmd_ready,
    output wire          candidate_load_ready,
    output wire          candidate_bulk_ready,
    output wire          candidate_rd_ready,
    output wire          candidate_cmd_fire,
    output wire          candidate_load_fire,
    output wire          candidate_bulk_fire,
    output wire          candidate_rd_fire,
    output wire          candidate_cmd_rsp_valid,
    output wire          candidate_load_done_valid,
    output wire          candidate_rd_rsp_valid,
    output wire          candidate_cmd_rsp_pop,
    output wire          candidate_load_done_pop,
    output wire          candidate_rd_rsp_pop,
    output wire          candidate_rd_rsp_space,
    output wire [3:0]    observed_command_error,
    output wire [3:0]    observed_load_error,
    output wire [3:0]    observed_read_error,
    output wire [47:0]   candidate_native_ce,
    output wire [47:0]   candidate_native_wre,
    output wire [13:0]   candidate_native_address,
    output wire [1535:0] candidate_native_write_data,
    output wire [1:0]    owner_load_mode,
    output wire [8:0]    owner_load_row,
    output wire [3:0]    owner_load_pe,
    output wire [1:0]    owner_load_bank,
    output wire [2:0]    owner_load_chunk,
    output reg  [15:0]   observed_load_word_index,
    output reg           observed_load_word_index_valid
);

    // =========================================================================
    // FMAX_20261017 fmax3: Module name, parameter list and the 101 ports above are
    // FMAX_20261017 fmax3: byte-identical to the original (drop-in copy). Tuning knobs are localparams.
    //
    // FMAX_20261017 fmax3: Timing structure of every cone that reaches a native SP pin:
    // FMAX_20261017 fmax3:   compare (ALU)  ->  ONE kept LUT4 per SP group/stream (late stage A)  ->  ONE LUT per SP pin.
    // FMAX_20261017 fmax3: The early (register/valid-only) inputs of stage A are kept ANDs of kept level-1
    // FMAX_20261017 fmax3: literal groups. The 3-bit state is derived from a ONE-HOT register, so every state
    // FMAX_20261017 fmax3: decode is one flop literal. The LOAD descriptor check is carry-free (no ALU chain).
    //
    // FMAX_20261017 fmax3: Reachable-state invariants used (all inductive; proved by the yosys product-machine proof, see README):
    // FMAX_20261017 fmax3:   J1  load_mode_q[1] == 0                      J2  load_pe_q <= 11
    // FMAX_20261017 fmax3:   J3  load_chunk_q <= 5                        J4  rows_q <= 512
    // FMAX_20261017 fmax3:   J5  words_q == 48*rows_q (<= 24576)          J6  loaded_words <= words_q
    // FMAX_20261017 fmax3:   J7  S_LOAD: loaded_words < words_q, load_row_q < rows_q, cursor == loaded_words
    // FMAX_20261017 fmax3:   J10 S_LOAD    -> !load_done_valid_q          J11 S_COMPUTE -> layer_valid && !load_done_valid_q
    // FMAX_20261017 fmax3:   J12 bulk mode -> loaded_words[2:0] == 0     J14 rd_rsp_valid_q -> S_COMPUTE
    // FMAX_20261017 fmax4: Added by fmax4 (GLOBAL_GUARD=0 layer, also proved inductive; the state is exactly one-hot, jfin):
    // FMAX_20261017 fmax4:   JV  layer_valid == (state is LOADED or COMPUTE)
    // FMAX_20261017 fmax4:   JE  accept/beat events are mutually exclusive: cmd_valid selects the command events, the loader
    // FMAX_20261017 fmax4:      events need !cmd_valid, mode0 selects legacy/bulk, the state selects loader/reader/command
    // FMAX_20261017 fmax4:   JR  rd_row < rows_q implies rd_row < 512 (J4), so the address error of a read is !(rd_row < rows_q)
    // =========================================================================
    localparam integer WG = 6;  // 6 groups (PE pair / bulk chunk, 8 units each) cuts rce/ce_p fanout from 48 SPs to 8 SPs
    // FMAX_20261017 fmax4: WG may be 1, 3 or 6 (6 = PE pair / chunk, 8 units each). Fallback files change only this line to
    // FMAX_20261017 fmax4: 'GLOBAL_GUARD ? 3 : 1' / 'GLOBAL_GUARD ? 3 : 6' so that GLOBAL_GUARD=1 keeps its 3 groups.
    localparam integer CAP_REP = 1;  // FMAX_20261017 fmax3: GLOBAL_GUARD=1: copies of the read-capture enable
    localparam integer RSP_REP = 1;  // FMAX_20261017 fmax3: GLOBAL_GUARD=0: copies of the rd_rsp_weights mask flag
    localparam integer ACC_N = 1;  // FMAX_20261017 fmax3: copies of the LOAD-accept net (one per fan-out group)

    // Existing reply records, renamed only to separate raw from public valid.
    // Payload/status registers below are the original single retained records.
    reg cmd_rsp_valid_q, load_done_valid_q, rd_rsp_valid_q;
    reg local_sticky;

    localparam [1:0] C_LOAD = 2'd0, C_COMPUTE = 2'd1,
                     C_RELEASE = 2'd2, C_ABORT = 2'd3;
    localparam [1:0] M_LEGACY32 = 2'b00, M_BULK256 = 2'b01;
    localparam [3:0] E_NONE = 4'd0, E_STATE = 4'd1, E_OWNER = 4'd2,
                     E_LAYER = 4'd3, E_ROWS = 4'd4, E_LENGTH = 4'd5,
                     E_SEQUENCE = 4'd6, E_LAST = 4'd7, E_ADDRESS = 4'd8,
                     E_ABORT = 4'd9, E_MODE = 4'd10, E_KEEP = 4'd11;

    // FMAX_20261017 fmax3: bank state as a ONE-HOT register (FREE, LOAD, LOADED, COMPUTE, FAULT, RELEASING);
    // FMAX_20261017 fmax3: the original 3-bit encoding (ports, error values) is derived from it.
    reg [5:0] st_oh_q;
    wire st_free  = st_oh_q[0];
    wire st_load  = st_oh_q[1];
    wire st_loaded = st_oh_q[2];
    wire st_comp  = st_oh_q[3];
    wire st_fault = st_oh_q[4];
    wire st_rel   = st_oh_q[5];
    wire [2:0] state = {st_fault | st_rel, st_loaded | st_comp, st_load | st_comp | st_rel};
    reg [31:0] owner_q, layer_q;
    reg [9:0] rows_q;
    reg [15:0] words_q;
    reg [8:0] load_row_q;
    reg [3:0] load_pe_q;
    reg [1:0] load_bank_q;
    reg [1:0] load_mode_q;
    reg [2:0] load_chunk_q;
    reg [3:0] command_error, load_error, read_error;
    // FMAX_20261017 fmax3: F2-style control flag, exact in EVERY reachable state:
    // FMAX_20261017 fmax3:   final_q == ((loaded_words + (load_mode_q==01 ? 8 : 1)) == words_q)
    // FMAX_20261017 fmax3: (the original final_load_word; adder+compare removed from every acceptance cone).
    reg final_q;

    wire bulk_mode = load_mode_q == M_BULK256;
    wire [16:0] next_bulk_words = {1'b0, loaded_words} + 17'd8;
    wire [15:0] next_loaded_words = loaded_words + (bulk_mode ? 16'd8 : 16'd1);
    // FMAX_20261017 fmax3: final flag after a good beat: (loaded_words + 2*step == words_q)
    wire [15:0] next2_loaded_words = loaded_words + (bulk_mode ? 16'd16 : 16'd2);
    wire final_next = (next2_loaded_words == words_q);

    assign bank_state = state;
    assign owned = !st_free;
    assign owner_tag = owner_q;
    assign layer_tag = layer_q;
    assign allocated_rows = rows_q;
    assign expected_words = words_q;
    assign load_done_owner_tag = owner_q;
    assign load_done_layer_tag = layer_q;

    // -------------------------------------------------------------------------
    // FMAX_20261017 fmax3: LOAD descriptor: cmd_words == 48*cmd_rows, carry-free (A+B==C test, A=r, B=2r,
    // FMAX_20261017 fmax3: C=words[15:4], plus words[3:0]==0). s_i is the carry-in bit i must have; the
    // FMAX_20261017 fmax3: true carry-out of bit i is maj(a_i,b_i,s_i); equality <=> s_0==0 and
    // FMAX_20261017 fmax3: s_{i+1}==maj(a_i,b_i,s_i) for i=0..10. No ALU chain, 3 LUT levels.
    // -------------------------------------------------------------------------
    wire [11:0] lx_a = {2'b00, cmd_rows};
    wire [11:0] lx_b = {1'b0, cmd_rows, 1'b0};
    wire [11:0] lx_c = cmd_words[15:4];
    wire [11:1] lx_s = lx_a[11:1] ^ lx_b[11:1] ^ lx_c[11:1];
    wire [10:0] lx_k;
    generate
        if (GLOBAL_GUARD) begin : g_lxk1
            assign lx_k = (lx_a[10:0] & lx_b[10:0]) |
                          ((lx_a[10:0] ^ lx_b[10:0]) & (lx_a[10:0] ^ lx_b[10:0] ^ lx_c[10:0]));
        end else begin : g_lxk0
            // FMAX_20261017 fmax4: GLOBAL_GUARD=0: the same Boolean function, written without the xor3 sub-expression of lx_s
            // FMAX_20261017 fmax4: ((a^b) & (a^b^c) == (a^b) & ~c), so the mapper cannot build lx_k behind lx_s: lx_k is a LUT3 of
            // FMAX_20261017 fmax4: (a, b, c) (level 1) and the LOAD-accept net is one level less deep (4 instead of 5).
            assign lx_k = (lx_a[10:0] & lx_b[10:0]) | ((lx_a[10:0] ^ lx_b[10:0]) & ~lx_c[10:0]);
        end
    endgenerate
    wire [4:0]  lx_p;
    wire        lx_p10 = (lx_s[11] == lx_k[10]);
    wire        lx_z   = (cmd_words[3:0] == 4'd0);
    wire        lx_s0  = !(lx_a[0] ^ lx_c[0]);
    genvar li;
    generate
        for (li = 0; li < 5; li = li + 1) begin : g_lxp
            assign lx_p[li] = (lx_s[2*li + 1] == lx_k[2*li]) && (lx_s[2*li + 2] == lx_k[2*li + 1]);
        end
    endgenerate
    wire lx_ga = lx_p[0] && lx_p[1] && lx_p[2] && lx_p[3];
    wire lx_gb = lx_p[4] && lx_p10 && lx_z && lx_s0;
    wire len_ok  = lx_ga && lx_gb;
    // FMAX_20261017 fmax3: rows in 1..512  <=>  rows[9] == (rows[8:0] == 0)
    wire nz_a  = (cmd_rows[3:0] == 4'd0);
    wire nz_b  = (cmd_rows[7:4] == 4'd0);
    wire rows_ok_k = (cmd_rows[9] == (nz_a && nz_b && !cmd_rows[8]));

    // -------------------------------------------------------------------------
    // FMAX_20261017 fmax3: ONE comparator per operand pair, shared by the acceptance predicates and the
    // FMAX_20261017 fmax3: priority error codes (F1/F2 compared with == for the predicate and != for the
    // FMAX_20261017 fmax3: code; GowinSynthesis does not merge them: ALU 374 -> 731).
    // -------------------------------------------------------------------------
    wire eq_c_owner = (cmd_owner_tag  == owner_q);
    wire eq_c_layer = (cmd_layer_tag  == layer_q);
    wire eq_l_owner = (load_owner_tag == owner_q);
    wire eq_l_layer = (load_layer_tag == layer_q);
    wire eq_l_index = (load_word_index == loaded_words);
    wire eq_b_owner = (bulk_owner_tag == owner_q);
    wire eq_b_layer = (bulk_layer_tag == layer_q);
    wire eq_b_index = (bulk_word_index == loaded_words);
    wire eq_r_owner = (rd_owner_tag   == owner_q);
    wire eq_r_layer = (rd_layer_tag   == layer_q);
    wire lt_r_row   = (rd_row < rows_q);

    // FMAX_20261017 fmax3: Unreachable-state detectors (J4/J5/J6): independent of every cone they are added to, so
    // FMAX_20261017 fmax3: replicated/isolated LUTs differ as Boolean functions and cannot be merged or reused.
    /* verilator lint_off UNUSEDSIGNAL */
    wire [17:0] unr = {loaded_words[15] & loaded_words[11], loaded_words[15] & loaded_words[12],
                       loaded_words[15] & loaded_words[13], loaded_words[15] & loaded_words[14],
                       words_q[15] & words_q[12], words_q[15] & words_q[13], words_q[15] & words_q[14],
                       rows_q[9] & rows_q[0], rows_q[9] & rows_q[1], rows_q[9] & rows_q[2],
                       rows_q[9] & rows_q[3], rows_q[9] & rows_q[4], rows_q[9] & rows_q[5],
                       rows_q[9] & rows_q[6], rows_q[9] & rows_q[7], rows_q[9] & rows_q[8],
                       loaded_words[15], words_q[15]};
    /* verilator lint_on UNUSEDSIGNAL */

    // FMAX_20261017 fmax3: Value-path isolation: the priority error VALUES (ports observed_*, cmd/load/rd error
    // FMAX_20261017 fmax3: registers, fault_code) read their own kept copies of the compare outputs. The late
    // FMAX_20261017 fmax3: stage-A LUTs therefore share no sub-function with the value path (an area-recovering
    // FMAX_20261017 fmax3: mapper would otherwise reuse e.g. !(own&layer) and add a level behind the compare).
    wire v_c_owner = eq_c_owner && !unr[17];
    wire v_c_layer = eq_c_layer && !unr[17];
    wire v_l_owner = eq_l_owner && !unr[17];
    wire v_l_layer = eq_l_layer && !unr[17];
    wire v_l_index = eq_l_index && !unr[17];
    wire v_b_owner = eq_b_owner && !unr[17];
    wire v_b_layer = eq_b_layer && !unr[17];
    wire v_b_index = eq_b_index && !unr[17];
    wire v_r_owner = eq_r_owner && !unr[17];
    wire v_r_layer = eq_r_layer && !unr[17];
    wire v_r_row   = lt_r_row   && !unr[17];

    // -------------------------------------------------------------------------
    // FMAX_20261017 fmax3: Early literal groups (kept, 1 LUT level each, <= 4 literals).
    // -------------------------------------------------------------------------
    // PRE-kill capacities use only retained records, raw consumer capacity
    // and registered failure. Never derive them from public valid/ready or K.
    // FMAX_20261017 fmax3: gate_p == private_run ; gate_k == private_run && !kreg (K without its combinational part).
    wire gate_p = rst_n && (!GLOBAL_GUARD || (!local_sticky && !guard_failed));
    wire gate_k = rst_n && (!GLOBAL_GUARD || (!local_sticky && !guard_failed && !guard_kill));
    wire kreg   = GLOBAL_GUARD && (local_sticky || guard_failed || guard_kill);
    wire kreg_n = !kreg;

    assign candidate_cmd_rsp_valid = cmd_rsp_valid_q;
    assign candidate_load_done_valid = load_done_valid_q;
    assign candidate_rd_rsp_valid = rd_rsp_valid_q;
    assign candidate_cmd_rsp_pop = cmd_rsp_valid_q && cmd_rsp_ready;
    assign candidate_load_done_pop = load_done_valid_q && load_done_ready;
    assign candidate_rd_rsp_pop = rd_rsp_valid_q && rd_rsp_ready;
    assign candidate_rd_rsp_space = !rd_rsp_valid_q || candidate_rd_rsp_pop;

    // Command presentation has the original ingress priority. Command reply
    // capacity never reuses its old slot on the same edge; read capacity can.
    wire c_st   = !cmd_rsp_valid_q && !load_done_valid_q && !rd_rsp_valid_q;
    assign candidate_cmd_ready = gate_p && c_st && !st_rel;
    // FMAX_20261017 fmax3: Loader/reader ready terms (J1, J7, J10, J11 drop redundant register-only terms:
    // FMAX_20261017 fmax3: legacy_mode == !mode[0]; loaded_words<words_q; !load_done_valid_q; layer_valid).
    wire l_st  = st_load && !cmd_rsp_valid_q;
    wire r_st  = st_comp && !cmd_rsp_valid_q;
    wire l_in  = load_valid && !cmd_valid && !load_mode_q[0];
    wire b_in  = bulk_valid && !cmd_valid &&  load_mode_q[0];
    wire r_in  = rd_valid && !cmd_valid && candidate_rd_rsp_space;
    assign candidate_load_ready = gate_p && l_st && !cmd_valid && !load_mode_q[0];
    assign candidate_bulk_ready = gate_p && l_st && !cmd_valid &&  load_mode_q[0];
    assign candidate_rd_ready   = gate_p && r_st && !cmd_valid && candidate_rd_rsp_space;

    wire fire_c  = cmd_valid && gate_p && c_st && !st_rel;
    wire fire_l  = gate_p && l_st && l_in;
    wire fire_b  = gate_p && l_st && b_in;
    wire fire_r  = gate_p && r_st && r_in;
    assign candidate_cmd_fire = fire_c;
    assign candidate_load_fire = fire_l;
    assign candidate_bulk_fire = fire_b;
    assign candidate_rd_fire = fire_r;

    // FMAX_20261017 fmax3: last-flag compares (input vs F2 flag) and the bulk keep AND-tree.
    wire lok_l = (load_last == final_q);
    wire lok_b = (bulk_last == final_q);
    wire [7:0] keep_g4;
    wire [1:0] keep_g16;
    genvar gi;
    generate
        for (gi = 0; gi < 8; gi = gi + 1) begin : g_keepg4
            assign keep_g4[gi] = &bulk_keep[4*gi +: 4];
        end
    endgenerate
    assign keep_g16[0] = &keep_g4[3:0];
    assign keep_g16[1] = &keep_g4[7:4];

    // FMAX_20261017 fmax3: Critical-cone families (own level-1 input nets, one distinct unreachable literal each):
    // FMAX_20261017 fmax3:   W: SP WRE nets   C: SP CE nets   T: control (cursor/state) nets
    wire ln_w = st_load && !cmd_rsp_valid_q && !load_mode_q[0] && !unr[0];
    wire ln_c = st_load && !cmd_rsp_valid_q && !load_mode_q[0] && !unr[1];
    wire ln_t = st_load && !cmd_rsp_valid_q && !load_mode_q[0] && !unr[2];
    wire bn_w = st_load && !cmd_rsp_valid_q &&  load_mode_q[0] && !unr[0];
    wire bn_c = st_load && !cmd_rsp_valid_q &&  load_mode_q[0] && !unr[1];
    wire bn_t = st_load && !cmd_rsp_valid_q &&  load_mode_q[0] && !unr[2];
    // FMAX_20261017 fmax3: beat valid & last-flag match (input side), and the not-last / last split for control
    wire lin    = load_valid && !cmd_valid && (load_last == final_q);
    wire bin    = bulk_valid && !cmd_valid && (bulk_last == final_q);
    wire lin_nf = load_valid && !cmd_valid && !load_last && !final_q;
    wire lin_f  = load_valid && !cmd_valid &&  load_last &&  final_q;
    wire bin_nf = bulk_valid && !cmd_valid && !bulk_last && !final_q;
    wire bin_f  = bulk_valid && !cmd_valid &&  bulk_last &&  final_q;

    // FMAX_20261017 fmax3: Register-only decodes (early).
    wire [11:0] pe_dec;
    wire [3:0]  bank_dec;
    wire [5:0]  chunk_dec;
    generate
        for (gi = 0; gi < 12; gi = gi + 1) begin : g_pedec
            assign pe_dec[gi] = (load_pe_q == gi);
        end
        for (gi = 0; gi < 4; gi = gi + 1) begin : g_bankdec
            assign bank_dec[gi] = (load_bank_q == gi);
        end
        for (gi = 0; gi < 6; gi = gi + 1) begin : g_chunkdec
            assign chunk_dec[gi] = (load_chunk_q == gi);
        end
    endgenerate

    // FMAX_20261017 fmax3: Per-SP unit select, register-only (early). write enables already imply the matching
    // FMAX_20261017 fmax3: loader mode because stream ready is mode-exclusive.
    wire [47:0] unit_sel;
    genvar up, ub;
    generate
        for (up = 0; up < 12; up = up + 1) begin : g_usel_pe
            for (ub = 0; ub < 4; ub = ub + 1) begin : g_usel_bank
                assign unit_sel[up*4 + ub] = load_mode_q[0] ? chunk_dec[(up*4 + ub)/8]
                                                            : (pe_dec[up] & bank_dec[ub]);
            end
        end
    endgenerate

    // -------------------------------------------------------------------------
    // FMAX_20261017 fmax3: Late stage A: ONE LUT4 per stream/group = (3 late compare outputs) & (1 kept early term).
    // FMAX_20261017 fmax3: The pin LUT is then ONE more LUT: tag/index compare -> SP pin = ALU + 2 LUTs.
    // FMAX_20261017 fmax3: WRE and CE read DIFFERENT (functionally distinct) late nets: no sub-expression can be
    // FMAX_20261017 fmax3: shared between the two pins, and every late net drives only 16 pins of one type.
    // -------------------------------------------------------------------------
    wire [WG-1:0] grp_l;    // FMAX_20261017 fmax3: pe quad g
    wire [WG-1:0] grp_b;    // FMAX_20261017 fmax3: chunk pair g
    wire [WG-1:0] pre_wl;
    wire [WG-1:0] pre_cl;
    wire [WG-1:0] pre_wb;
    wire [WG-1:0] pre_cb;
    wire [WG-1:0] kp_w;
    wire [WG-1:0] kp_c;
    wire [WG-1:0] rn;
    wire [WG-1:0] pre_rc;
    wire [WG-1:0] ww_l;
    wire [WG-1:0] ww_b;
    wire [WG-1:0] wce_l;
    wire [WG-1:0] wce_b;
    wire [WG-1:0] rce;
    // FMAX_20261017 fmax4: rin is used by the GLOBAL_GUARD=1 read paths only (GLOBAL_GUARD=0 reads r_in directly).
    /* verilator lint_off UNUSEDSIGNAL */
    wire rin = rd_valid && !cmd_valid && candidate_rd_rsp_space && !unr[11];
    /* verilator lint_on UNUSEDSIGNAL */
    genvar gg;
    generate
        for (gg = 0; gg < WG; gg = gg + 1) begin : g_grp
            // FMAX_20261017 fmax4: WG = 1, 3 (default) or 6 groups; unit u belongs to group u / (48 / WG)
            // FMAX_20261017 fmax4: (legacy: PE quad for WG=3, PE pair for WG=6; bulk: chunk pair for WG=3, chunk for WG=6).
            /* verilator lint_off WIDTHEXPAND */
            assign grp_l[gg]  = (WG == 1) ? 1'b1 : (WG == 3) ? (load_pe_q[3:2] == gg) : (load_pe_q[3:1] == gg);
            assign grp_b[gg]  = (WG == 1) ? 1'b1 : (WG == 3) ? (load_chunk_q[2:1] == gg) : (load_chunk_q == gg);
            /* verilator lint_on WIDTHEXPAND */
            assign pre_wl[gg] = gate_k && ln_w && lin && grp_l[gg];
            assign pre_cl[gg] = gate_k && ln_c && lin && grp_l[gg];
            assign pre_wb[gg] = gate_k && bn_w && bin && grp_b[gg];
            assign pre_cb[gg] = gate_k && bn_c && bin && grp_b[gg];
            assign kp_w[gg]   = keep_g16[0] && keep_g16[1] && pre_wb[gg];
            assign kp_c[gg]   = keep_g16[0] && keep_g16[1] && pre_cb[gg];
            if (GLOBAL_GUARD) begin : g_rd1
                assign rn[gg]     = st_comp && !cmd_rsp_valid_q && !rd_row[9] && !unr[3 + gg];
                assign pre_rc[gg] = gate_k && rn[gg] && rin;
            end else begin : g_rd0
                // FMAX_20261017 fmax4: GLOBAL_GUARD=0 read-capture enable in 2 LUT levels from the pins (was r_in -> rin ->
                // FMAX_20261017 fmax4: pre_rc: 3 levels, the 5-LUT in_chain -> SP.CE path of the fmax3 bank_core run, -0.94 ns):
                // FMAX_20261017 fmax4: rn = gate & state & row[9] (1 LUT4), pre_rc = rn & r_in & literal (1 LUT4, r_in kept L1).
                assign rn[gg]     = gate_k && st_comp && !cmd_rsp_valid_q && !rd_row[9];
                assign pre_rc[gg] = rn[gg] && r_in && !unr[3 + gg];
            end
            assign ww_l[gg]   = eq_l_owner && eq_l_layer && eq_l_index && pre_wl[gg];
            assign wce_l[gg]  = eq_l_owner && eq_l_layer && eq_l_index && pre_cl[gg];
            assign ww_b[gg]   = eq_b_owner && eq_b_layer && eq_b_index && kp_w[gg];
            assign wce_b[gg]  = eq_b_owner && eq_b_layer && eq_b_index && kp_c[gg];
            assign rce[gg]    = eq_r_owner && eq_r_layer && lt_r_row   && pre_rc[gg];
        end
    endgenerate

    // FMAX_20261017 fmax3: Control (non-SP) good-beat events, split into "not last" and "last" so each consumer
    // FMAX_20261017 fmax3: OR is one LUT: kreg is folded into the early term.
    wire pre_l_nf = gate_k && ln_t && lin_nf;
    wire pre_l_f  = gate_k && ln_t && lin_f;
    wire pre_b_nf = gate_k && bn_t && bin_nf;
    wire pre_b_f  = gate_k && bn_t && bin_f;
    wire kp_nf    = keep_g16[0] && keep_g16[1] && pre_b_nf;
    wire kp_f     = keep_g16[0] && keep_g16[1] && pre_b_f;
    wire wl_nf = eq_l_owner && eq_l_layer && eq_l_index && pre_l_nf;
    wire wl_f  = eq_l_owner && eq_l_layer && eq_l_index && pre_l_f;
    wire wb_nf = eq_b_owner && eq_b_layer && eq_b_index && kp_nf;
    wire wb_f  = eq_b_owner && eq_b_layer && eq_b_index && kp_f;
    // FMAX_20261017 fmax3: Bad-event nets (fire & !ok): late part = one LUT4; the early part is a separate term.
    wire bad_l_t = fire_l && !(eq_l_owner && eq_l_layer && eq_l_index);
    wire bad_l_e = fire_l && !lok_l;
    wire bad_b_t = fire_b && !(eq_b_owner && eq_b_layer && eq_b_index);
    wire bad_b_e = fire_b && !(lok_b && keep_g16[0] && keep_g16[1]);
    wire bad_r_t = fire_r && !(eq_r_owner && eq_r_layer && lt_r_row);
    wire bad_r_e = fire_r && rd_row[9];

    // -------------------------------------------------------------------------
    // FMAX_20261017 fmax3: Command stream. A valid LOAD never depends on the tag compares (F1 insight).
    // -------------------------------------------------------------------------
    wire is_load_op = (cmd_op == C_LOAD);
    wire st_rel_ok;
    wire st_abort_ok;
    generate
        if (GLOBAL_GUARD) begin : g_ok1
            assign st_rel_ok   = st_loaded | st_comp | st_fault;
            assign st_abort_ok = st_load | st_loaded | st_comp;
        end else begin : g_ok0
            // FMAX_20261017 fmax4: GLOBAL_GUARD=0: the same two decodes as complements of the one-hot state (exactly one bit is set).
            // FMAX_20261017 fmax4: LOADED|COMPUTE (= layer_valid, an output port) then never appears as a reusable sub-node of
            // FMAX_20261017 fmax4: d_rel / d_abort, which would put one more LUT level in front of every command accept net.
            assign st_rel_ok   = ~(st_free | st_load | st_rel);
            assign st_abort_ok = ~(st_free | st_fault | st_rel);
        end
    endgenerate

    wire fire_ck = cmd_valid && gate_k && c_st && !st_rel;
    wire d_comp  = (cmd_op == C_COMPUTE) && st_loaded && layer_valid;
    wire d_rel   = (cmd_op == C_RELEASE) && st_rel_ok;
    wire d_abort = (cmd_op == C_ABORT) && st_abort_ok;
    wire d_tag   = d_comp || d_rel || d_abort;
    // FMAX_20261017 fmax4: pre_x are used by the GLOBAL_GUARD=1 accept nets only (see g_acc1 / g_acc0 below).
    /* verilator lint_off UNUSEDSIGNAL */
    wire pre_comp  = fire_ck && d_comp;
    wire pre_rel   = fire_ck && d_rel;
    wire pre_abort = fire_ck && d_abort;
    wire pre_tag   = fire_ck && d_tag;
    /* verilator lint_on UNUSEDSIGNAL */
    wire acc_comp;
    wire acc_rel;
    wire acc_abort;
    wire acc_tag;
    generate
        if (GLOBAL_GUARD) begin : g_acc1
            assign acc_comp  = pre_comp  && eq_c_owner && eq_c_layer;
            assign acc_rel   = pre_rel   && eq_c_owner && eq_c_layer;
            assign acc_abort = pre_abort && eq_c_owner && eq_c_layer;
            assign acc_tag   = pre_tag   && eq_c_owner && eq_c_layer;
        end else begin : g_acc0
            // FMAX_20261017 fmax4: GLOBAL_GUARD=0: the accept nets are ONE LUT4 (2 late compare outputs + 2 early nets) instead
            // FMAX_20261017 fmax4: of pre_x (LUT2) -> acc_x (LUT3): one early level less, the ALU is the last-arriving input.
            assign acc_comp  = fire_ck && d_comp  && eq_c_owner && eq_c_layer;
            assign acc_rel   = fire_ck && d_rel   && eq_c_owner && eq_c_layer;
            assign acc_abort = fire_ck && d_abort && eq_c_owner && eq_c_layer;
            assign acc_tag   = fire_ck && d_tag   && eq_c_owner && eq_c_layer;
        end
    endgenerate
    // FMAX_20261017 fmax3: LOAD accept: ACC_N distinct copies (one per fan-out group, distinct literal each).
    // FMAX_20261017 fmax3: acc = fire_ck & d_ld_k & lenA & lenB : the descriptor check is 3 LUT levels deep and
    // FMAX_20261017 fmax3: every other input is ready earlier, so the accept net is a single LUT4 at level 4.
    // FMAX_20261017 fmax4: ld_a is used by the GLOBAL_GUARD=1 copies only (GLOBAL_GUARD=0 uses ldf below).
    /* verilator lint_off UNUSEDSIGNAL */
    wire ld_a  = (cmd_op == C_LOAD) && !cmd_load_mode[1];
    /* verilator lint_on UNUSEDSIGNAL */
    wire [ACC_N-1:0] d_ld_k;
    wire [ACC_N-1:0] acc_load_k;
    genvar ak;
    generate
        for (ak = 0; ak < ACC_N; ak = ak + 1) begin : g_acc
            if (GLOBAL_GUARD) begin : g_dld1
                assign d_ld_k[ak]     = ld_a && st_free && rows_ok_k && !unr[6 + ak];
            end else begin : g_dld0
                // FMAX_20261017 fmax4: GLOBAL_GUARD=0: ldf = (op == LOAD) & mode ok & FREE is a level-1 LUT4 of the pins and one flop,
                // FMAX_20261017 fmax4: so d_ld_k is ONE LUT4 behind rows_ok_k (level 3, was 4) and the LOAD accept net is at level 4.
                wire ldf = (cmd_op == C_LOAD) && !cmd_load_mode[1] && st_free;
                assign d_ld_k[ak]     = ldf && rows_ok_k && !unr[6 + ak];
            end
            assign acc_load_k[ak] = fire_ck && d_ld_k[ak] && lx_ga && lx_gb;
        end
    endgenerate
    wire ok_load = st_free && rows_ok_k && len_ok && !cmd_load_mode[1];
    wire acc_cap_o = acc_load_k[0];
    wire acc_cap_w = acc_load_k[0];
    wire acc_cur   = acc_load_k[0];
    wire acc_cnt   = acc_load_k[0];
    wire acc_st    = acc_load_k[0];
    wire acc_rsp   = acc_load_k[0];

    // FMAX_20261017 fmax3: bad_command = candidate_cmd_fire && (command_error != E_NONE)
    wire fire_c_nl = fire_c && !is_load_op;
    wire bad_c_t = fire_c_nl && !(d_tag && eq_c_owner && eq_c_layer);
    wire bad_c_l = fire_c && is_load_op && !ok_load;

    wire bad_command = bad_c_t || bad_c_l;
    wire bad_loader  = bad_l_t || bad_l_e || bad_b_t || bad_b_e;
    wire bad_read    = bad_r_t || bad_r_e;
    wire int_W = rst_n && (bad_command || bad_loader || bad_read);
    wire own_now = int_W;
    wire effective_kill = GLOBAL_GUARD && (kreg || own_now);

    assign cmd_ready = candidate_cmd_ready && !effective_kill;
    assign load_ready = candidate_load_ready && !effective_kill;
    assign bulk_ready = candidate_bulk_ready && !effective_kill;
    assign rd_ready = candidate_rd_ready && !effective_kill;
    assign cmd_rsp_valid = cmd_rsp_valid_q &&
        (!GLOBAL_GUARD || (rst_n && !effective_kill));
    assign load_done_valid = load_done_valid_q &&
        (!GLOBAL_GUARD || (rst_n && !effective_kill));
    assign rd_rsp_valid = rd_rsp_valid_q &&
        (!GLOBAL_GUARD || (rst_n && !effective_kill));

    assign obs_W = ENABLE_OBS ? int_W : 1'b0;
    assign obs_O = 1'b0;
    assign obs_local_sticky = ENABLE_OBS ? local_sticky : 1'b0;
    assign obs_destination_tag = 32'd0;
    assign obs_lane_error = 12'd0;
    // Raw validator aliases can be nonzero for absent/unavailable packets.
    // Only the eligible bad_* predicates above are observation causes.
    assign observed_command_error = command_error;
    assign observed_load_error = load_error;
    assign observed_read_error = read_error;
    assign owner_load_mode = load_mode_q;
    assign owner_load_row = load_row_q;
    assign owner_load_pe = load_pe_q;
    assign owner_load_bank = load_bank_q;
    assign owner_load_chunk = load_chunk_q;

    // First-edge literal record; M67/parent captures it before reset-only
    // quarantine. No copied expected identity proves unknown membership.
    // Layer/owner references have the weight namespace, not numeric RQ tags.
    generate
        if (ENABLE_OBS) begin : g_obs_dec
            always @* begin
                obs_current_code = 8'd0;
                obs_record_origin = 2'd0;
                obs_record_available = 5'd0;
                obs_transaction_tag = 32'd0;
                obs_context_tag = 32'd0;
                obs_source_tag = 32'd0;
                observed_load_word_index = 16'd0;
                observed_load_word_index_valid = 1'b0;
                if (bad_command) begin
                    obs_current_code = 8'h40 | {4'd0, command_error};
                    obs_record_origin = 2'd1;
                    obs_record_available = 5'h06 | (owned ? 5'h10 : 5'h00);
                    obs_context_tag = cmd_layer_tag;
                    obs_source_tag = cmd_owner_tag;
                end else if (bad_loader) begin
                    obs_current_code = 8'h50 | {4'd0, load_error};
                    obs_record_origin = 2'd1;
                    obs_record_available = 5'h06 | (owned ? 5'h10 : 5'h00);
                    obs_context_tag = fire_b ? bulk_layer_tag : load_layer_tag;
                    obs_source_tag = fire_b ? bulk_owner_tag : load_owner_tag;
                    observed_load_word_index = fire_b ? bulk_word_index : load_word_index;
                    observed_load_word_index_valid = 1'b1;
                end else if (bad_read) begin
                    obs_current_code = 8'h60 | {4'd0, read_error};
                    obs_record_origin = 2'd1;
                    obs_record_available = 5'h07 | (owned ? 5'h10 : 5'h00);
                    obs_transaction_tag = rd_tag;
                    obs_context_tag = rd_layer_tag;
                    obs_source_tag = rd_owner_tag;
                end
            end
        end else begin : g_obs_stub
            always @* begin
                obs_current_code = 8'd0; obs_record_origin = 2'd0; obs_record_available = 5'd0;
                obs_transaction_tag = 32'd0; obs_context_tag = 32'd0; obs_source_tag = 32'd0;
                observed_load_word_index = 16'd0; observed_load_word_index_valid = 1'b0;
                if (!rst_n) begin end
            end
        end
    endgenerate

    // FMAX_20261017 fmax3: Priority error VALUES: the original expressions (every defensive term kept) so
    // FMAX_20261017 fmax3: that every observed_* / cmd_rsp_error / fault_code value is bit-identical.
    // FMAX_20261017 fmax3: Only the operand compares are the (isolated) shared ones above.
    always @* begin
        command_error = E_NONE;
        case (cmd_op)
            C_LOAD: begin
                if (!st_free)
                    command_error = E_STATE;
                else if ((cmd_rows == 10'd0) || (cmd_rows > 10'd512))
                    command_error = E_ROWS;
                else if (!len_ok)
                    command_error = E_LENGTH;
                else if ((cmd_load_mode != M_LEGACY32) && (cmd_load_mode != M_BULK256))
                    command_error = E_MODE;
            end
            C_COMPUTE: begin
                if (!st_loaded || !layer_valid)
                    command_error = E_STATE;
                else if (!v_c_owner)
                    command_error = E_OWNER;
                else if (!v_c_layer)
                    command_error = E_LAYER;
            end
            C_RELEASE: begin
                if (!st_rel_ok)
                    command_error = E_STATE;
                else if (!v_c_owner)
                    command_error = E_OWNER;
                else if (!v_c_layer)
                    command_error = E_LAYER;
            end
            C_ABORT: begin
                if (!st_abort_ok)
                    command_error = E_STATE;
                else if (!v_c_owner)
                    command_error = E_OWNER;
                else if (!v_c_layer)
                    command_error = E_LAYER;
            end
            default: command_error = E_STATE;
        endcase
    end

    always @* begin
        load_error = E_NONE;
        if (bulk_mode) begin
            // Full-beat preflight precedes every native write. Error priority
            // owner/layer/sequence+alignment+length/address/keep/last is C3.
            if (!v_b_owner)
                load_error = E_OWNER;
            else if (!v_b_layer)
                load_error = E_LAYER;
            else if (!v_b_index || (bulk_word_index[2:0] != 3'd0)
                     || (bulk_word_index >= words_q) || (next_bulk_words > {1'b0, words_q}))
                load_error = E_SEQUENCE;
            else if (({1'b0, load_row_q} >= rows_q) || (rows_q > 10'd512)
                     || (load_chunk_q > 3'd5))
                load_error = E_ADDRESS;
            else if (bulk_keep != 32'hffffffff)
                load_error = E_KEEP;
            else if (bulk_last != final_q)
                load_error = E_LAST;
        end else begin
            // Original legacy checks and priority remain unchanged.
            if (!v_l_owner)
                load_error = E_OWNER;
            else if (!v_l_layer)
                load_error = E_LAYER;
            else if (!v_l_index || (load_word_index >= words_q))
                load_error = E_SEQUENCE;
            else if (({1'b0, load_row_q} >= rows_q) || (load_pe_q >= 4'd12))
                load_error = E_ADDRESS;
            else if (load_last != final_q)
                load_error = E_LAST;
        end

        read_error = E_NONE;
        if (!v_r_owner)
            read_error = E_OWNER;
        else if (!v_r_layer)
            read_error = E_LAYER;
        else if (!v_r_row || (rd_row >= 10'd512))
            read_error = E_ADDRESS;
    end

    wire [8:0] native_row = st_load ? load_row_q : rd_row[8:0];
    wire [13:0] native_address = {native_row, 1'b0, 4'b1111};
    wire [1535:0] native_weights;
    assign candidate_native_address = native_address;

    // -------------------------------------------------------------------------
    // FMAX_20261017 fmax3: GLOBAL_GUARD=1 candidate plans (ports): ungated by K, so they need their own
    // FMAX_20261017 fmax3: late nets. Not instantiated for GLOBAL_GUARD=0 (candidate = physical there).
    // -------------------------------------------------------------------------
    /* verilator lint_off UNUSEDSIGNAL */
    wire [47:0] cand_ce, cand_wre;
    /* verilator lint_on UNUSEDSIGNAL */
    generate
        if (GLOBAL_GUARD) begin : g_cand
            wire fl_ok = fire_l && lok_l;
            wire fb_ok = fire_b && lok_b;
            wire fr_ok = fire_r && !rd_row[9];
            wire kp_cand = keep_g16[0] && keep_g16[1] && fb_ok;
            wire cand_wl = eq_l_owner && eq_l_layer && eq_l_index && fl_ok;
            wire cand_wb = eq_b_owner && eq_b_layer && eq_b_index && kp_cand;
            wire cand_r  = eq_r_owner && eq_r_layer && lt_r_row   && fr_ok;
            assign cand_wre = {48{cand_wl | cand_wb}} & unit_sel;
            assign cand_ce  = cand_wre | {48{cand_r}};
        end else begin : g_cand0
            assign cand_wre = 48'd0;
            assign cand_ce  = 48'd0;
        end
    endgenerate

    genvar pe, bank;
    generate
        for (pe = 0; pe < 12; pe = pe + 1) begin : g_pe
            for (bank = 0; bank < 4; bank = bank + 1) begin : g_bank
                localparam integer UNIT = pe*4 + bank;
                localparam integer WORD_IN_BEAT = UNIT%8;
                localparam integer GRP = (WG == 1) ? 0 : (UNIT / (48 / WG));
                // Elaboration constants select fixed32-bit slices. Bulk
                // chunk0..5 writes two complete PEs, one common native row.
                wire [31:0] write_data = bulk_mode
                    ? bulk_data[WORD_IN_BEAT*32 +: 32] : load_data;
                // FMAX_20261017 fmax3: ONE LUT per pin; kreg (and, for GG1, the already-excluded obs_W)
                // FMAX_20261017 fmax3: are inside the group nets. WRE and CE read different (kept) late nets.
                (* syn_keep = 1 *) wire sw_p = (ww_l[GRP] | ww_b[GRP]) & unit_sel[UNIT];
                (* syn_keep = 1 *) wire ce_p = ((wce_l[GRP] | wce_b[GRP]) & unit_sel[UNIT]) | rce[GRP];
                if (GLOBAL_GUARD) begin : g_c
                    assign candidate_native_ce[UNIT]  = cand_ce[UNIT];
                    assign candidate_native_wre[UNIT] = cand_wre[UNIT];
                end else begin : g_c0
                    assign candidate_native_ce[UNIT]  = ce_p;
                    assign candidate_native_wre[UNIT] = sw_p;
                end
                assign candidate_native_write_data[UNIT*32 +: 32] = write_data;
                SP #(
                    .READ_MODE(1'b0),
                    .WRITE_MODE(2'b00),
                    .BIT_WIDTH(32),
                    .BLK_SEL(3'b000),
                    .RESET_MODE("SYNC")
                ) u_weight_sp (
                    .DO(native_weights[pe*128 + bank*32 +: 32]),
                    .DI(write_data),
                    .AD(native_address),
                    .BLKSEL(3'b000),
                    .WRE(sw_p),
                    .CLK(clk),
                    .CE(ce_p),
                    .OCE(1'b1),
                    .RESET(1'b0)
                );
            end
        end
    endgenerate

    // FMAX_20261017 fmax3: rd_rsp_weights mask. GLOBAL_GUARD=1: rd_rsp_error is only ever written with E_NONE
    // FMAX_20261017 fmax3: (a bad read is frozen by K), so the mask is constant 1. GLOBAL_GUARD=0: registered copies
    // FMAX_20261017 fmax3: of (rd_rsp_error == E_NONE) replace the NOR4 -> fo768 LUT stage.
    generate
        if (GLOBAL_GUARD || !ENABLE_OBS) begin : g_mask1
            assign rd_rsp_weights = native_weights;
        end else begin : g_mask0
            reg [RSP_REP-1:0] rsp_ok_q ;
            genvar mk;
            for (mk = 0; mk < RSP_REP; mk = mk + 1) begin : g_m
                assign rd_rsp_weights[mk*(1536/RSP_REP) +: (1536/RSP_REP)] =
                    rsp_ok_q[mk] ? native_weights[mk*(1536/RSP_REP) +: (1536/RSP_REP)]
                                 : {(1536/RSP_REP){1'b0}};
            end
            always @(posedge clk) begin
                if (!rst_n)
                    rsp_ok_q <= {RSP_REP{1'b1}};
                else if (fire_r)
                    // FMAX_20261017 fmax4: (read_error == E_NONE) as ONE LUT3 of the value copies (J4: rd_row < rows_q <= 512 implies
                    // FMAX_20261017 fmax4: the rd_row < 512 test of the address error); fmax3: v_* LUT2 -> 2 priority LUTs -> D.
                    rsp_ok_q <= {RSP_REP{v_r_owner && v_r_layer && v_r_row}};
            end
        end
    endgenerate

    // -------------------------------------------------------------------------
    // FMAX_20261017 fmax3: Events (all already include !kreg; GLOBAL_GUARD=1 additionally requires "good").
    // -------------------------------------------------------------------------
    wire ev_cmd      = GLOBAL_GUARD ? (acc_rsp | acc_tag) : fire_c;
    wire ev_cmd_pop  = cmd_rsp_valid_q && cmd_rsp_ready && kreg_n;
    // FMAX_20261017 fmax4: ev_ld_pop / ev_lb_ok / st_any / lv_any / fc_set / ld_set belong to the GLOBAL_GUARD=1 blocks.
    /* verilator lint_off UNUSEDSIGNAL */
    wire ev_ld_pop   = load_done_valid_q && load_done_ready && kreg_n;
    wire rel_clr     = ev_cmd_pop && st_rel;
    wire ev_lb_ok    = wl_nf | wl_f | wb_nf | wb_f;
    /* verilator lint_on UNUSEDSIGNAL */
    wire ev_fin      = wl_f | wb_f;
    wire ev_lb_bad   = !GLOBAL_GUARD && (bad_l_t || bad_l_e || bad_b_t || bad_b_e);
    // FMAX_20261017 fmax3: The pop is held only by a bad read of the same edge (J14: rd_rsp_valid_q -> S_COMPUTE, so no
    // FMAX_20261017 fmax3: command or loader fire can coexist with a pending read reply); no obs_W OR tree needed.
    wire ev_rd_pop   = rd_rsp_valid_q && rd_rsp_ready && kreg_n && !(GLOBAL_GUARD && (bad_r_t || bad_r_e));

    // FMAX_20261017 fmax3: GLOBAL_GUARD=1 read capture: CAP_REP distinct copies of the good-read net.
    wire [CAP_REP-1:0] cap_en;
    genvar cj;
    generate
        for (cj = 0; cj < CAP_REP; cj = cj + 1) begin : g_cap
            if (GLOBAL_GUARD) begin : g_on
                wire rn_c  = st_comp && !cmd_rsp_valid_q && !rd_row[9] && !unr[12 + cj];
                wire pre_c = gate_k && rn_c && rin;
                wire r_c   = eq_r_owner && eq_r_layer && lt_r_row && pre_c;
                assign cap_en[cj] = r_c;
            end else begin : g_off
                assign cap_en[cj] = fire_r;
            end
        end
    endgenerate

    // New reset-only sticky is independent of S_FAULT/fault_code. A valid
    // ABORT remains healthy and can RELEASE. External K never suppresses own
    // first-cause capture while F and the old local sticky are both clear.
    always @(posedge clk) begin
        if (!rst_n)
            local_sticky <= 1'b0;
        else if (GLOBAL_GUARD && !local_sticky && !guard_failed && own_now)
            local_sticky <= 1'b1;
    end

    // FMAX_20261017 fmax3: owner/layer/rows/words: release clear joins the synchronous reset term, the LOAD
    // FMAX_20261017 fmax3: capture has ONE enable (acc_load copy) -> DFF RESET/CE pins, no D-mux behind a broadcast.
    always @(posedge clk) begin
        if (!rst_n || rel_clr) begin
            owner_q <= 32'd0;
            layer_q <= 32'd0;
        end else if (acc_cap_o) begin
            owner_q <= cmd_owner_tag;
            layer_q <= cmd_layer_tag;
        end
    end
    always @(posedge clk) begin
        if (!rst_n || rel_clr) begin
            rows_q <= 10'd0;
            words_q <= 16'd0;
        end else if (acc_cap_w) begin
            rows_q <= cmd_rows;
            words_q <= cmd_words;
        end
    end

    // FMAX_20261017 fmax4: -------------------------------------------------------------------------
    // FMAX_20261017 fmax4: GLOBAL_GUARD=0 value of the command-reply error register. The priority chain of command_error (v_c_* copy
    // FMAX_20261017 fmax4: then 4..5 LUTs, 7 levels in the fmax3 Gowin netlist) is re-expressed bit by bit: the two value copies
    // FMAX_20261017 fmax4: (v_c_owner, v_c_layer, one LUT behind the compare) enter the LAST LUT4 of bit 1 and bit 0 (ALU + 2, no
    // FMAX_20261017 fmax4: extra load on the compare outputs); bits 3 and 2 are early (LOAD descriptor errors only).
    // FMAX_20261017 fmax4: d_tag = the state allows the op (COMPUTE: LOADED; RELEASE: LOADED|COMPUTE|FAULT; ABORT: LOAD|LOADED|COMPUTE),
    // FMAX_20261017 fmax4: 0 for LOAD. Codes: STATE 0001  ROWS 0100  LENGTH 0101  MODE 1010  OWNER 0010  LAYER 0011.
    // FMAX_20261017 fmax4: observed_command_error still reads command_error (unchanged); equality of the two whenever cmd_rsp_error
    // FMAX_20261017 fmax4: is written (fire_c) is part of the formal proof (JV, one-hot state).
    // FMAX_20261017 fmax4: -------------------------------------------------------------------------
    wire [3:0] cmd_err0;
    generate
        if (GLOBAL_GUARD) begin : g_cerr1
            assign cmd_err0 = E_NONE;
        end else begin : g_cerr0
            wire ce_a1 = (cmd_op == C_LOAD) && st_free && cmd_load_mode[1];
            wire ce_a2 = (cmd_op == C_LOAD) && st_free;
            wire ce_a3 = (cmd_op == C_LOAD) ? !st_free : !d_tag;
            wire ce_a4 = ce_a2 && rows_ok_k && !(lx_ga && lx_gb);
            wire ce_q3 = ce_a1 && rows_ok_k && lx_ga && lx_gb;
            wire ce_q2 = ce_a2 && !(rows_ok_k && lx_ga && lx_gb);
            wire ce_z0 = ce_a3 || ce_a4;
            assign cmd_err0[3] = ce_q3;
            assign cmd_err0[2] = ce_q2;
            assign cmd_err0[1] = ce_q3 || (d_tag && !(v_c_owner && v_c_layer));
            assign cmd_err0[0] = ce_z0 || (d_tag && v_c_owner && !v_c_layer);
        end
    endgenerate

    // FMAX_20261017 fmax3: Command reply record.
    always @(posedge clk) begin
        if (!rst_n) begin
            cmd_rsp_valid_q <= 1'b0;
            cmd_rsp_op <= C_LOAD;
            cmd_rsp_owner_tag <= 32'd0;
            cmd_rsp_layer_tag <= 32'd0;
            cmd_rsp_error <= E_NONE;
        end else begin
            if (ev_cmd) begin
                cmd_rsp_valid_q <= 1'b1;
                cmd_rsp_op <= cmd_op;
                cmd_rsp_owner_tag <= cmd_owner_tag;
                cmd_rsp_layer_tag <= cmd_layer_tag;
                // FMAX_20261017 fmax3: GLOBAL_GUARD=1: only good commands are applied (K freezes the others).
                // FMAX_20261017 fmax4: GLOBAL_GUARD=0: cmd_err0 (flat, ALU + 2) instead of command_error.
                cmd_rsp_error <= GLOBAL_GUARD ? E_NONE : cmd_err0;
            end else if (ev_cmd_pop) begin
                cmd_rsp_valid_q <= 1'b0;
            end
        end
    end

    // -------------------------------------------------------------------------
    // FMAX_20261017 fmax3: Sequential logic. Every register is written as  reset / CE / D  with the LATE event
    // FMAX_20261017 fmax3: on the CE (or reset) pin only and an EARLY (register/input) D, so no late net passes
    // FMAX_20261017 fmax3: through a D-mux. Events are mutually exclusive.
    // -------------------------------------------------------------------------
    // FMAX_20261017 fmax3: Bank state (one-hot).
    /* verilator lint_off UNUSEDSIGNAL */
    wire st_any = rel_clr | acc_st | acc_tag | ev_fin | ev_lb_bad;
    wire lv_any = acc_st | acc_rel | acc_abort | ev_lb_bad | ev_fin;
    // FMAX_20261017 fmax3: fault_code: cleared by release/LOAD accept, E_ABORT by ABORT, load_error by a bad beat (GG0).
    wire fc_set = acc_abort | ev_lb_bad;
    /* verilator lint_on UNUSEDSIGNAL */
    generate
        if (GLOBAL_GUARD) begin : g_seq1
            // FMAX_20261017 fmax4: GLOBAL_GUARD=1: the fmax3 blocks, text unchanged (bank_guarded gain is kept).
            always @(posedge clk) begin
                if (!rst_n)
                    st_oh_q <= 6'b000001;
                else if (st_any)
                    st_oh_q <= {acc_rel, acc_abort | ev_lb_bad, acc_comp, ev_fin, acc_st, rel_clr};
            end

            always @(posedge clk) begin
                if (!rst_n)
                    layer_valid <= 1'b0;
                else if (lv_any)
                    layer_valid <= ev_fin;
            end

            always @(posedge clk) begin
                if (!rst_n || rel_clr || acc_cnt)
                    fault_code <= E_NONE;
                else if (fc_set)
                    fault_code <= ev_lb_bad ? load_error : E_ABORT;
            end
        end else begin : g_seq0
            // =====================================================================================================
            // FMAX_20261017 fmax4: GLOBAL_GUARD=0 event layer (stages bank_core and bank).
            // FMAX_20261017 fmax4: Rule: a late event (its cone holds an ALU compare) is the LAST LUT of a D pin, or a stage-B OR of at
            // FMAX_20261017 fmax4: most four kept nets in front of a CE pin: ALU + 2 LUTs at most. Every function below has at most four
            // FMAX_20261017 fmax4: leaves (kept nets / flops / pins), so a mapper has no reason to chain it behind a shared OR; where two
            // FMAX_20261017 fmax4: endpoints would share a sub-function, one of them carries an unreachable-state literal (unr[*], 0 in
            // FMAX_20261017 fmax4: every reachable state, J4..J6) that makes the two Boolean functions different.
            // FMAX_20261017 fmax4: Algebra (every event contains the gate rst_n; GLOBAL_GUARD=0 has no K; JE = events exclusive):
            // FMAX_20261017 fmax4:   a loader beat leaves LOAD or sets load_done  <=>  fire & (!ok3 | last | final)  [bulk: | !keep_all]
            // FMAX_20261017 fmax4:     = (bad_*_t, late) | (bad_*_e | pre_*_f, early)  because  pre_x_f => fire_x  (sbe below)
            // FMAX_20261017 fmax4:   bad beat = bad_l_t | bad_b_t | bad_l_e | bad_b_e ;  good final beat ev_fin = wl_f | wb_f.
            // =====================================================================================================
            // FMAX_20261017 fmax4: Early sums of existing early nets (no compare output inside).
            wire sbe  = bad_l_e | pre_l_f | bad_b_e | pre_b_f;
            // FMAX_20261017 fmax4: bade has the literal on purpose (see above): it cannot be a sub-node of sbe / lbbad / f4b_h.
            wire bade = bad_l_e | bad_b_e | unr[1];

            // FMAX_20261017 fmax4: State flops. FREE is the only bit with reset value 1. FAULT is two flops (set by ABORT / by a bad
            // FMAX_20261017 fmax4: loader beat) so that every next-state function has at most four leaves; state decodes use their OR.
            reg f0_q, f1_q, f2_q, f3_q, f4a_q, f4b_q, f5_q;
            wire f1_e  = acc_st | (f1_q & ~sbe);  // FMAX_20261017 fmax4: LOAD: accept, or hold unless an early-known exit
            wire f4b_h = bad_l_e | bad_b_e | f4b_q;
            wire f0_d  = rel_clr | (f0_q & ~acc_st);
            wire f1_d  = f1_e & ~bad_l_t & ~bad_b_t & ~acc_abort;
            wire f2_d  = wl_f | wb_f | (f2_q & ~acc_tag);
            wire f3_d  = acc_comp | (f3_q & ~acc_tag);
            wire f4a_d = acc_abort | (f4a_q & ~acc_rel);
            wire f4b_d = bad_l_t | bad_b_t | (f4b_h & ~acc_rel);
            wire f5_d  = acc_rel | (f5_q & ~rel_clr);
            always @(posedge clk) begin
                if (!rst_n) begin
                    f0_q <= 1'b1; f1_q <= 1'b0; f2_q <= 1'b0; f3_q <= 1'b0; f4a_q <= 1'b0; f4b_q <= 1'b0; f5_q <= 1'b0;
                end else begin
                    f0_q <= f0_d; f1_q <= f1_d; f2_q <= f2_d; f3_q <= f3_d; f4a_q <= f4a_d; f4b_q <= f4b_d; f5_q <= f5_d;
                end
            end
            always @* st_oh_q = {f5_q, f4a_q | f4b_q, f3_q, f2_q, f1_q, f0_q};
            // FMAX_20261017 fmax4: JV: retained physical completion == LOADED or COMPUTE.
            always @* layer_valid = f2_q | f3_q;

            // FMAX_20261017 fmax4: Loader error code of a firing beat (J2/J3/J4/J7/J12 remove the address / range terms; the full-range
            // FMAX_20261017 fmax4: load_error still drives observed_load_error). OWNER 0010 LAYER 0011 SEQ 0110 KEEP 1011 LAST 0111.
            // FMAX_20261017 fmax4: bit1 = "the beat is bad" (lbbad: no extra load on the compare outputs); bit3 (bulk) = keep error =
            // FMAX_20261017 fmax4: fire_b & keep-bad & !bad_b_t; bit0 and bit2 need the compare outputs (kept LUT4 each). They replace
            // FMAX_20261017 fmax4: the v_l_* / v_b_* copies, which only fed the full-range load_error (unused in the wrappers).
            wire lbbad = bad_l_t | bad_b_t | bad_l_e | bad_b_e;
            // FMAX_20261017 fmax4: kb_fa / kb_fb: two copies (the second with a literal) so that the load_done_error data LUT is not a
            // FMAX_20261017 fmax4: sub-function of the fault_code data LUT (a mapper would chain them: +1 level behind the compare).
            wire kb_fa = fire_b & ~(keep_g16[0] & keep_g16[1]);
            wire kb_fb = fire_b & ~(keep_g16[0] & keep_g16[1]) & ~unr[0];
            wire lg0   = (eq_l_owner & ~eq_l_layer) | (eq_l_owner & eq_l_layer & eq_l_index & ~lok_l);
            wire lg2   = eq_l_owner & eq_l_layer & (~eq_l_index | ~lok_l);
            // FMAX_20261017 fmax4: bk_e2 (keep error or last mismatch) has the literal: it must not be the sub-node of bad_b_e.
            wire bk_e2 = ~(keep_g16[0] & keep_g16[1]) | ~lok_b | unr[1];
            wire bk_t  = (keep_g16[0] & keep_g16[1]) & ~lok_b;  // FMAX_20261017 fmax4: last mismatch, keep ok
            wire bk0   = (eq_b_owner & ~eq_b_layer) | (eq_b_owner & eq_b_layer & eq_b_index & bk_e2);
            wire bk2   = eq_b_owner & eq_b_layer & (~eq_b_index | bk_t);
            // FMAX_20261017 fmax4: two early copies of the loader-mode bit with different literals: the fault_code and load_done_error
            // FMAX_20261017 fmax4: data LUTs then cannot share the mode multiplexer node. AND form: the constant 0 of the 'bank'
            // FMAX_20261017 fmax4: wrapper (cmd_load_mode tied to 0, load_mode_q removed by the tool) still folds.
            wire m0a = load_mode_q[0] & ~unr[0];
            wire m0b = load_mode_q[0] & ~unr[1];

            // FMAX_20261017 fmax4: fault_code: CE = ABORT accept or bad loader beat; D = E_ABORT or the beat error code.
            wire fc_ce = acc_abort | bad_l_t | bad_b_t | bade;
            wire [3:0] fc_d = {cmd_valid | (kb_fa & ~bad_b_t),
                               ~cmd_valid & (m0a ? bk2 : lg2),
                               lbbad,
                               cmd_valid | (m0a ? bk0 : lg0)};
            always @(posedge clk) begin
                if (!rst_n || rel_clr || acc_cnt)
                    fault_code <= E_NONE;
                else if (fc_ce)
                    fault_code <= fc_d;
            end

            // FMAX_20261017 fmax4: load-done record: written by every loader beat that is not "good and not final"; the code of a
            // FMAX_20261017 fmax4: good final beat is E_NONE.
            wire ld_ce  = sbe | bad_l_t | bad_b_t;
            wire ldv_he = (load_done_valid_q & ~load_done_ready) | sbe;
            always @(posedge clk) begin
                if (!rst_n)
                    load_done_valid_q <= 1'b0;
                else
                    load_done_valid_q <= bad_l_t | bad_b_t | ldv_he;
            end
            wire [3:0] lde_d = {kb_fb & ~bad_b_t, (m0b ? bk2 : lg2), lbbad, (m0b ? bk0 : lg0)};
            always @(posedge clk) begin
                if (!rst_n)
                    load_done_error <= E_NONE;
                else if (ld_ce)
                    load_done_error <= lde_d;
            end
        end
    endgenerate

    always @(posedge clk) begin
        if (!rst_n)
            load_mode_q <= M_LEGACY32;
        else if (acc_cap_w)
            load_mode_q <= cmd_load_mode;
    end

    // FMAX_20261017 fmax3: Loader cursor (late enables on CE, early D).
    wire ce_bank  = wl_nf;
    wire ce_pe    = wl_nf && (load_bank_q == 2'd3);
    wire ce_chunk = wb_nf;
    wire ce_row;
    generate
        if (GLOBAL_GUARD) begin : g_cer1
            assign ce_row = (wl_nf && (load_bank_q == 2'd3) && (load_pe_q == 4'd11)) ||
                            (wb_nf && (load_chunk_q == 3'd5));
        end else begin : g_cer0
            // FMAX_20261017 fmax4: GLOBAL_GUARD=0: row-advance enable = one LUT4 behind the two good-beat nets (ALU + 2);
            // FMAX_20261017 fmax4: fmax3 let the mapper chain wl_nf -> d_row_0 -> ce_row (ALU + 3).
            wire e_p11 = (load_pe_q == 4'd11);
            wire e_rl  = e_p11 && (load_bank_q == 2'd3);
            wire e_rb  = (load_chunk_q == 3'd5);
            assign ce_row = (wl_nf && e_rl) || (wb_nf && e_rb);
        end
    endgenerate
    wire [1:0] d_bank  = load_bank_q + 2'd1;
    wire [3:0] d_pe    = (load_pe_q == 4'd11) ? 4'd0 : (load_pe_q + 4'd1);
    wire [2:0] d_chunk = (load_chunk_q == 3'd5) ? 3'd0 : (load_chunk_q + 3'd1);
    wire [8:0] d_row   = load_row_q + 9'd1;
    always @(posedge clk) begin
        if (!rst_n || acc_cur) load_bank_q <= 2'd0;
        else if (ce_bank) load_bank_q <= d_bank;
    end
    always @(posedge clk) begin
        if (!rst_n || acc_cur) load_pe_q <= 4'd0;
        else if (ce_pe) load_pe_q <= d_pe;
    end
    always @(posedge clk) begin
        if (!rst_n || acc_cur) load_chunk_q <= 3'd0;
        else if (ce_chunk) load_chunk_q <= d_chunk;
    end
    always @(posedge clk) begin
        if (!rst_n || acc_cur) load_row_q <= 9'd0;
        else if (ce_row) load_row_q <= d_row;
    end

    // FMAX_20261017 fmax4: GLOBAL_GUARD=0: the good-beat enable is a kept LUT4 of the four good-beat nets (ALU + 2).
    wire ev_lb_ok_s;
    generate
        if (GLOBAL_GUARD) begin : g_lbok1
            assign ev_lb_ok_s = ev_lb_ok;
        end else begin : g_lbok0
            wire lbok = wl_nf | wl_f | wb_nf | wb_f;
            assign ev_lb_ok_s = lbok;
        end
    endgenerate
    always @(posedge clk) begin
        if (!rst_n || rel_clr || acc_cnt) begin
            loaded_words <= 16'd0;
            final_q <= 1'b0;
        end else if (ev_lb_ok_s) begin
            loaded_words <= next_loaded_words;
            final_q <= final_next;
        end
    end

    // FMAX_20261017 fmax3: Load-done record.
    /* verilator lint_off UNUSEDSIGNAL */
    wire ld_set = ev_lb_bad | ev_fin;
    /* verilator lint_on UNUSEDSIGNAL */
    generate
        if (GLOBAL_GUARD) begin : g_ld1
            always @(posedge clk) begin
                if (!rst_n) begin
                    load_done_valid_q <= 1'b0;
                end else if (ld_set | ev_ld_pop) begin
                    load_done_valid_q <= ld_set;
                end
            end
            always @(posedge clk) begin
                if (!rst_n)
                    load_done_error <= E_NONE;
                else if (ld_set)
                    load_done_error <= ev_lb_bad ? load_error : E_NONE;
            end
        end
        // FMAX_20261017 fmax4: GLOBAL_GUARD=0: the load-done record is written in block g_seq0 above.
    endgenerate

    // FMAX_20261017 fmax4: GLOBAL_GUARD=0 value of the read-reply error register, one LUT behind the v_r_* copies (ALU + 2):
    // FMAX_20261017 fmax4: OWNER 0010, LAYER 0011, ADDRESS 1000 (rd_row >= rows_q; the rd_row >= 512 term is implied, J4).
    wire [3:0] rd_err0;
    generate
        if (GLOBAL_GUARD) begin : g_rerr1
            assign rd_err0 = E_NONE;
        end else begin : g_rerr0
            assign rd_err0 = {v_r_owner && v_r_layer && !v_r_row, 1'b0, !v_r_owner || !v_r_layer, v_r_owner && !v_r_layer};
        end
    endgenerate

    // FMAX_20261017 fmax3: Read reply record (single elastic slot; a pop and a new read can share an edge).
    always @(posedge clk) begin
        if (!rst_n) rd_rsp_owner_tag <= 32'd0;
        else if (cap_en[0]) rd_rsp_owner_tag <= rd_owner_tag;
    end
    always @(posedge clk) begin
        if (!rst_n) rd_rsp_layer_tag <= 32'd0;
        else if (cap_en[0]) rd_rsp_layer_tag <= rd_layer_tag;
    end
    always @(posedge clk) begin
        if (!rst_n) begin
            rd_rsp_row <= 10'd0;
            rd_rsp_tag <= 32'd0;
        end else if (cap_en[0]) begin
            rd_rsp_row <= rd_row;
            rd_rsp_tag <= rd_tag;
        end
    end
    always @(posedge clk) begin
        if (!rst_n) begin
            rd_rsp_valid_q <= 1'b0;
            rd_rsp_error <= E_NONE;
        end else if (cap_en[0]) begin
            rd_rsp_valid_q <= 1'b1;
            rd_rsp_error <= GLOBAL_GUARD ? E_NONE : rd_err0;
        end else if (ev_rd_pop) begin
            rd_rsp_valid_q <= 1'b0;
        end
    end

endmodule

`default_nettype wire
