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

`default_nettype none

module eits_weight_bank (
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
    eits_weight_bank_core u_core (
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
module eits_weight_bank_core (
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
    eits_weight_bank_core_guarded #(.GLOBAL_GUARD(1'b0)) u_guarded (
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
