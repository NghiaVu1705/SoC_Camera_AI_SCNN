# eits_add_pair_controller

Source: `hardware/fpga/rtl/eits_add_pair_controller.v` (lines 11–959). Specification: `docs/Specification.md` §A5.11. Generated from the RTL declaration (ports/parameters verbatim); functional prose is the RTL header contract.

## 1. Module Overview

C3 M1B82: finite seven-pair ADD controller, always F/K guarded. One unchanged eits_add_vector is the only instantiated numeric block. Shared source/RQ/output services and their raw capacities are external. The parent publishes immutable layout/numeric/full-reference records and owns all LOAD, hub/context/claim commands, DDR retirement and quarantine. Numeric DONE is not a source/output/DDR lease release or a frame commit. First K may advance private numeric work; every semantic record freezes, alignment is then invalid and common reset is mandatory. No retry/abort. Reset clears validity/control only; raw/scaled/config payload is not erased. II2 and warm16/cold>=5 are conditional schedules, not timing/service proofs.

## 2. Parameters

None.

## 3. Ports

| Name | Direction | Width | Reset Value | Description |
|---|---|---|---|---|
| `clk` | input | `1` | — | System clock rising-edge reference. |
| `rst_n` | input | `1` | — | Synchronous active-low reset. |
| `guard_failed` | input | `1` | — | Registered global guard failure flag (F); stops private execution on subsequent cycles. |
| `guard_kill` | input | `1` | — | Combinational global guard kill signal (K); suppresses side effects on the current cycle. |
| `cmd_valid` | input | `1` | — | Command interface: handshake valid qualifier (input). |
| `cmd_config` | input | `[1961:0]` | — | Command interface: config (input (width `[1961:0]`)). |
| `trusted_tag_block_reserved` | input | `1` | — | Trusted, transaction correlation tag, block, reserved (input). |
| `cmd_ready` | output | `1` | 0 | Command interface: handshake ready backpressure indicator (output). |
| `candidate_cmd_ready` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — cmd, handshake ready backpressure indicator (output). |
| `done_ready` | input | `1` | — | Done, handshake ready backpressure indicator (input). |
| `done_valid` | output | `1` | 0 | Done, handshake valid qualifier (output). |
| `candidate_done_valid` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — done, handshake valid qualifier (output). |
| `done_header` | output | `[1241:0]` | — (not assigned in reset branch) | Done, header (output (width `[1241:0]`)). |
| `done_pairs` | output | `[7:0]` | — (not assigned in reset branch) | Done, pairs (output (width `[7:0]`)). |
| `done_useful_bytes` | output | `[31:0]` | — (not assigned in reset branch) | Done, useful, bytes (output (width `[31:0]`)). |
| `trusted_source_status` | input | `[247:0]` | — | Trusted, source, status (input (width `[247:0]`)). |
| `trusted_rq_status` | input | `[91:0]` | — | Trusted, rq, status (input (width `[91:0]`)). |
| `trusted_output_status` | input | `[529:0]` | — | Trusted, output, status (input (width `[529:0]`)). |
| `src_req_ready` | input | `1` | — | Source tensor reader/pool signal: request, handshake ready backpressure indicator (input). |
| `src_candidate_req_ready` | input | `1` | — | Source tensor reader/pool signal: candidate, request, handshake ready backpressure indicator (input). |
| `src_req_valid` | output | `1` | 0 | Source tensor reader/pool signal: request, handshake valid qualifier (output). |
| `src_req_pool` | output | `1` | — (not assigned in reset branch) | Source tensor reader/pool signal: request, selected source/weight pool partition index (output). |
| `src_req_lease` | output | `[63:0]` | — (not assigned in reset branch) | Source tensor reader/pool signal: request, job lease token used for ownership checking (output (width `[63:0]`)). |
| `src_req_job` | output | `[63:0]` | — (not assigned in reset branch) | Source tensor reader/pool signal: request, active job identifier (output (width `[63:0]`)). |
| `src_req_depth_a` | output | `[1:0]` | — (not assigned in reset branch) | Source tensor reader/pool signal: request, depth, operand/port A (output (width `[1:0]`)). |
| `src_req_depth_b` | output | `[1:0]` | — (not assigned in reset branch) | Source tensor reader/pool signal: request, depth, operand/port B (output (width `[1:0]`)). |
| `src_req_row_a` | output | `[9:0]` | 9'd0 | Source tensor reader/pool signal: request, BSRAM word address (row index), operand/port A (output (width `[9:0]`)). |
| `src_req_row_b` | output | `[9:0]` | 9'd0 | Source tensor reader/pool signal: request, BSRAM word address (row index), operand/port B (output (width `[9:0]`)). |
| `src_req_selector` | output | `[3:0]` | — (not assigned in reset branch) | Source tensor reader/pool signal: request, selector (output (width `[3:0]`)). |
| `src_req_packed_s1` | output | `1` | — (not assigned in reset branch) | Source tensor reader/pool signal: request, packed, s1 (output). |
| `src_req_tail` | output | `[15:0]` | 9'd0 | Source tensor reader/pool signal: request, partial-tail lane indicator for incomplete last group (output (width `[15:0]`)). |
| `src_req_tag` | output | `[31:0]` | 9'd0 | Source tensor reader/pool signal: request, transaction correlation tag (output (width `[31:0]`)). |
| `src_rsp_valid` | input | `1` | — | Source tensor reader/pool signal: response, handshake valid qualifier (input). |
| `src_candidate_rsp_valid` | input | `1` | — | Source tensor reader/pool signal: candidate, response, handshake valid qualifier (input). |
| `src_rsp_kind` | input | `[1:0]` | — | Source tensor reader/pool signal: response, operation or tensor kind selector (input (width `[1:0]`)). |
| `src_rsp_pool` | input | `1` | — | Source tensor reader/pool signal: response, selected source/weight pool partition index (input). |
| `src_rsp_lease` | input | `[63:0]` | — | Source tensor reader/pool signal: response, job lease token used for ownership checking (input (width `[63:0]`)). |
| `src_rsp_job` | input | `[63:0]` | — | Source tensor reader/pool signal: response, active job identifier (input (width `[63:0]`)). |
| `src_rsp_shared` | input | `[127:0]` | — | Source tensor reader/pool signal: response, shared broadcast read flag across lanes/units (input (width `[127:0]`)). |
| `src_rsp_dense_tail` | input | `[15:0]` | — | Source tensor reader/pool signal: response, dense, partial-tail lane indicator for incomplete last group (input (width `[15:0]`)). |
| `src_rsp_tag` | input | `[31:0]` | — | Source tensor reader/pool signal: response, transaction correlation tag (input (width `[31:0]`)). |
| `src_rsp_ready` | output | `1` | 0 | Source tensor reader/pool signal: response, handshake ready backpressure indicator (output). |
| `rq_req_ready` | input | `1` | — | Requantization (RNE) boundary channel: request, handshake ready backpressure indicator (input). |
| `rq_candidate_req_ready` | input | `1` | — | Requantization (RNE) boundary channel: candidate, request, handshake ready backpressure indicator (input). |
| `rq_req_valid` | output | `1` | 0 | Requantization (RNE) boundary channel: request, handshake valid qualifier (output). |
| `rq_req_kind` | output | `[1:0]` | 9'd0 | Requantization (RNE) boundary channel: request, operation or tensor kind selector (output (width `[1:0]`)). |
| `rq_req_transaction_tag` | output | `[31:0]` | 9'd0 | Requantization (RNE) boundary channel: request, transaction, transaction correlation tag (output (width `[31:0]`)). |
| `rq_req_source_tag` | output | `[31:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: request, source, transaction correlation tag (output (width `[31:0]`)). |
| `rq_req_lane_mask` | output | `[11:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: request, lane, lane or byte bitmask (output (width `[11:0]`)). |
| `rq_req_pixel_index` | output | `[15:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: request, pixel, index (output (width `[15:0]`)). |
| `rq_req_channel_base` | output | `[7:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: request, channel, base address or base index offset (output (width `[7:0]`)). |
| `rq_req_acc` | output | `[383:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: request, 32-bit signed accumulator vector (12x S32) (output (width `[383:0]`)). |
| `rq_req_multiplier` | output | `[287:0]` | 9'd0 | Requantization (RNE) boundary channel: request, 24-bit unsigned fixed-point requantization scale multiplier(s) (output (width `[287:0]`)). |
| `rq_req_shift` | output | `[71:0]` | 9'd0 | Requantization (RNE) boundary channel: request, 6-bit right arithmetic shift count(s) for RNE rounding (output (width `[71:0]`)). |
| `rq_req_relu` | output | `[11:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: request, ReLU zero-clamp enable bit(s) after requantization (output (width `[11:0]`)). |
| `rq_req_source_error` | output | `[11:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: request, source, per-lane or transaction error flag(s) (output (width `[11:0]`)). |
| `rq_rsp_valid` | input | `1` | — | Requantization (RNE) boundary channel: response, handshake valid qualifier (input). |
| `rq_candidate_rsp_valid` | input | `1` | — | Requantization (RNE) boundary channel: candidate, response, handshake valid qualifier (input). |
| `rq_rsp_metadata` | input | `[189:0]` | — | Requantization (RNE) boundary channel: response, metadata (input (width `[189:0]`)). |
| `rq_rsp_payload` | input | `[383:0]` | — | Requantization (RNE) boundary channel: response, payload (input (width `[383:0]`)). |
| `rq_rsp_error` | input | `[11:0]` | — | Requantization (RNE) boundary channel: response, per-lane or transaction error flag(s) (input (width `[11:0]`)). |
| `rq_credits_used` | input | `[2:0]` | — | Requantization (RNE) boundary channel: credits, used (input (width `[2:0]`)). |
| `rq_rsp_ready` | output | `1` | 0 | Requantization (RNE) boundary channel: response, handshake ready backpressure indicator (output). |
| `write_ready` | input | `1` | — | Output/storage write port: handshake ready backpressure indicator (input). |
| `candidate_write_ready` | input | `1` | — | Pre-kill raw candidate output (Spec A4.1) — write, handshake ready backpressure indicator (input). |
| `write_valid` | output | `1` | 0 | Output/storage write port: handshake valid qualifier (output). |
| `write_target` | output | `[1:0]` | — (not assigned in reset branch) | Output/storage write port: target (output (width `[1:0]`)). |
| `write_lease` | output | `[63:0]` | — (not assigned in reset branch) | Output/storage write port: job lease token used for ownership checking (output (width `[63:0]`)). |
| `write_job` | output | `[63:0]` | — (not assigned in reset branch) | Output/storage write port: active job identifier (output (width `[63:0]`)). |
| `write_bank_corr` | output | `[31:0]` | — (not assigned in reset branch) | Output/storage write port: bank, request-response correlation identifier (output (width `[31:0]`)). |
| `write_descriptor_tag` | output | `[31:0]` | — (not assigned in reset branch) | Output/storage write port: descriptor, transaction correlation tag (output (width `[31:0]`)). |
| `write_tag` | output | `[31:0]` | — (not assigned in reset branch) | Output/storage write port: transaction correlation tag (output (width `[31:0]`)). |
| `write_local_pixel` | output | `[7:0]` | — (not assigned in reset branch) | Output/storage write port: local, pixel (output (width `[7:0]`)). |
| `write_global_pixel` | output | `[15:0]` | — (not assigned in reset branch) | Output/storage write port: global tile/pixel coordinate index, pixel (output (width `[15:0]`)). |
| `write_format` | output | `[1:0]` | — (not assigned in reset branch) | Output/storage write port: format (output (width `[1:0]`)). |
| `write_lane_mask` | output | `[11:0]` | — (not assigned in reset branch) | Output/storage write port: lane, lane or byte bitmask (output (width `[11:0]`)). |
| `write_context_tag` | output | `[31:0]` | — (not assigned in reset branch) | Output/storage write port: context, transaction correlation tag (output (width `[31:0]`)). |
| `write_destination_tag` | output | `[31:0]` | — (not assigned in reset branch) | Output/storage write port: destination, transaction correlation tag (output (width `[31:0]`)). |
| `write_value` | output | `[383:0]` | — (not assigned in reset branch) | Output/storage write port: packed INT8 output value slice(s) (output (width `[383:0]`)). |
| `write_error` | output | `[11:0]` | — (not assigned in reset branch) | Output/storage write port: per-lane or transaction error flag(s) (output (width `[11:0]`)). |
| `candidate_add_in_valid` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — add, in, handshake valid qualifier (output). |
| `candidate_add_in_ready` | output | `1` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — add, in, handshake ready backpressure indicator (output). |
| `candidate_add_out_valid` | output | `1` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — add, out, handshake valid qualifier (output). |
| `candidate_add_out_value` | output | `[95:0]` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — add, out, packed INT8 output value slice(s) (output (width `[95:0]`)). |
| `candidate_add_out_lane_mask` | output | `[11:0]` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — add, out, lane, lane or byte bitmask (output (width `[11:0]`)). |
| `candidate_add_out_error` | output | `[11:0]` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — add, out, per-lane or transaction error flag(s) (output (width `[11:0]`)). |
| `candidate_add_out_saturated` | output | `[11:0]` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — add, out, per-lane INT8 saturation flag(s) (output (width `[11:0]`)). |
| `candidate_add_out_tag` | output | `[31:0]` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — add, out, transaction correlation tag (output (width `[31:0]`)). |
| `obs_W` | output | `1` | — (not assigned in reset branch) | Read-only RTL observation probe for W (output). |
| `obs_O` | output | `1` | — (not assigned in reset branch) | Read-only RTL observation probe for O (output). |
| `obs_local_sticky` | output | `1` | 0 | Read-only RTL observation probe for local, sticky (output). |
| `obs_current_code` | output | `[7:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for current, code (output (width `[7:0]`)). |
| `obs_record_origin` | output | `[1:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for record, origin (output (width `[1:0]`)). |
| `obs_record_available` | output | `[4:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for record, available (output (width `[4:0]`)). |
| `obs_transaction_tag` | output | `[31:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for transaction, transaction correlation tag (output (width `[31:0]`)). |
| `obs_context_tag` | output | `[31:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for context, transaction correlation tag (output (width `[31:0]`)). |
| `obs_source_tag` | output | `[31:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for source, transaction correlation tag (output (width `[31:0]`)). |
| `obs_destination_tag` | output | `[31:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for destination, transaction correlation tag (output (width `[31:0]`)). |
| `obs_lane_error` | output | `[11:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for lane, per-lane or transaction error flag(s) (output (width `[11:0]`)). |
| `obs_reference_valid` | output | `1` | — (not assigned in reset branch) | Read-only RTL observation probe for reference, handshake valid qualifier (output). |
| `obs_reference_available` | output | `[6:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for reference, available (output (width `[6:0]`)). |
| `obs_reference_bundle` | output | `[511:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for reference, bundle (output (width `[511:0]`)). |
| `phase` | output | `[2:0]` | 0 | Current internal FSM phase encoding (output (width `[2:0]`)). |
| `pairs_used` | output | `[2:0]` | — (not assigned in reset branch) | Pairs, used (output (width `[2:0]`)). |
| `allocated_pairs` | output | `[7:0]` | 8'd0 | Allocated, pairs (output (width `[7:0]`)). |
| `source_requests` | output | `[8:0]` | 9'd0 | Source, requestuests (output (width `[8:0]`)). |
| `source_responses` | output | `[8:0]` | 9'd0 | Source, responses (output (width `[8:0]`)). |
| `rq_requests` | output | `[8:0]` | 9'd0 | Requantization (RNE) boundary channel: requestuests (output (width `[8:0]`)). |
| `rq_responses` | output | `[8:0]` | 9'd0 | Requantization (RNE) boundary channel: responses (output (width `[8:0]`)). |
| `output_writes` | output | `[7:0]` | 8'd0 | Output, writes (output (width `[7:0]`)). |
| `producer_join_idle` | output | `1` | 0 | Producer, join, idle (output). |
| `numeric_empty` | output | `1` | 0 | Numeric, FIFO/queue empty status flag (output). |
| `fault` | output | `1` | 0 | Sticky module fault indicator asserted upon contract, protocol, or arithmetic violation. |

## 4. Interface Protocol

Primary handshake: `cmd_valid` / `cmd_ready`. A transfer occurs on a rising edge where both are high. The payload must remain stable while valid is high and ready is low. Internal `candidate_*` handshakes are the raw pre-kill view (spec A4.1) and may be consumed on the cycle kill is asserted; public `valid`/`ready` are gated by the block's private-run/kill logic and must not be driven from current-K feedback.

Example transaction (standard valid/ready):

| Cycle | `cmd_valid` | `cmd_ready` | Event |
|---:|---|---|---|
| 0 | 0 | 1 | no transfer |
| 1 | 1 | 0 | payload presented, stalled; payload must hold |
| 2 | 1 | 1 | transfer accepted at this rising edge |
| 3 | 0 | 1 | source may deassert valid |

## 5. Reset Behavior

Synchronous active-low (`rst_n`), per spec A5 convention.

Reset clears protocol/control state only; payload registers and native RAM payloads are not cleared. Outputs not assigned in the reset branch have no defined reset value (column §3).

## 6. Timing Characteristics

Latency/throughput are defined by the implemented pipeline and FSM; the unit TB records the measured value in `reports/rtl_dv_20261109/EVIDENCE.md`. No latency number is asserted here without a measurement.

Clock domain: single `clk` rising edge. No internal CDC.

## 7. Functional Description

C3 M1B82: finite seven-pair ADD controller, always F/K guarded. One unchanged eits_add_vector is the only instantiated numeric block. Shared source/RQ/output services and their raw capacities are external. The parent publishes immutable layout/numeric/full-reference records and owns all LOAD, hub/context/claim commands, DDR retirement and quarantine. Numeric DONE is not a source/output/DDR lease release or a frame commit. First K may advance private numeric work; every semantic record freezes, alignment is then invalid and common reset is mandatory. No retry/abort. Reset clears validity/control only; raw/scaled/config payload is not erased. II2 and warm16/cold>=5 are conditional schedules, not timing/service proofs.

Elaborated behaviour is the RTL itself; the unit TB (Phases 2–6) checks it against the specification §A5.11 and the Python/contract oracles where they exist.

## 8. Algorithm / FSM

State/phase constants extracted from the RTL localparams:

`P_IDLE`, `P_ARMED`, `P_RUN`, `P_DRAIN`, `P_DONE`

Transitions are implemented in the clocked `case`/`if` chain on the state/phase register; the Phase 1 review checked the transition list against the specification diagram (see `reports/rtl_dv_20261109/PHASE1.md`).

## 9. Register Map

Not applicable: this module has no CPU-accessible bus/CSR registers.

## 10. Usage Constraints

- Standard valid/ready stability applies where a handshake pair is listed in §4.
- Guarded blocks: `guard_failed` (F) is registered and stops private work on the next cycle; `guard_kill` (K) is combinationally final and only blocks current-cycle side effects. `candidate_*` outputs are the raw pre-kill view (spec A4.1).
- Common reset must be applied after external DMA/CDC quarantine; payload is not cleared by reset.

## 11. Instantiation Template

```verilog
eits_add_pair_controller u_eits_add_pair_controller (
    .clk (/* input 1 */),
    .rst_n (/* input 1 */),
    .guard_failed (/* input 1 */),
    .guard_kill (/* input 1 */),
    .cmd_valid (/* input 1 */),
    .cmd_config (/* input [1961:0] */),
    .trusted_tag_block_reserved (/* input 1 */),
    .cmd_ready (/* output 1 */),
    .candidate_cmd_ready (/* output 1 */),
    .done_ready (/* input 1 */),
    .done_valid (/* output 1 */),
    .candidate_done_valid (/* output 1 */),
    .done_header (/* output [1241:0] */),
    .done_pairs (/* output [7:0] */),
    .done_useful_bytes (/* output [31:0] */),
    .trusted_source_status (/* input [247:0] */),
    .trusted_rq_status (/* input [91:0] */),
    .trusted_output_status (/* input [529:0] */),
    .src_req_ready (/* input 1 */),
    .src_candidate_req_ready (/* input 1 */),
    .src_req_valid (/* output 1 */),
    .src_req_pool (/* output 1 */),
    .src_req_lease (/* output [63:0] */),
    .src_req_job (/* output [63:0] */),
    .src_req_depth_a (/* output [1:0] */),
    .src_req_depth_b (/* output [1:0] */),
    .src_req_row_a (/* output [9:0] */),
    .src_req_row_b (/* output [9:0] */),
    .src_req_selector (/* output [3:0] */),
    .src_req_packed_s1 (/* output 1 */),
    .src_req_tail (/* output [15:0] */),
    .src_req_tag (/* output [31:0] */),
    .src_rsp_valid (/* input 1 */),
    .src_candidate_rsp_valid (/* input 1 */),
    .src_rsp_kind (/* input [1:0] */),
    .src_rsp_pool (/* input 1 */),
    .src_rsp_lease (/* input [63:0] */),
    .src_rsp_job (/* input [63:0] */),
    .src_rsp_shared (/* input [127:0] */),
    .src_rsp_dense_tail (/* input [15:0] */),
    .src_rsp_tag (/* input [31:0] */),
    .src_rsp_ready (/* output 1 */),
    .rq_req_ready (/* input 1 */),
    .rq_candidate_req_ready (/* input 1 */),
    .rq_req_valid (/* output 1 */),
    .rq_req_kind (/* output [1:0] */),
    .rq_req_transaction_tag (/* output [31:0] */),
    .rq_req_source_tag (/* output [31:0] */),
    .rq_req_lane_mask (/* output [11:0] */),
    .rq_req_pixel_index (/* output [15:0] */),
    .rq_req_channel_base (/* output [7:0] */),
    .rq_req_acc (/* output [383:0] */),
    .rq_req_multiplier (/* output [287:0] */),
    .rq_req_shift (/* output [71:0] */),
    .rq_req_relu (/* output [11:0] */),
    .rq_req_source_error (/* output [11:0] */),
    .rq_rsp_valid (/* input 1 */),
    .rq_candidate_rsp_valid (/* input 1 */),
    .rq_rsp_metadata (/* input [189:0] */),
    .rq_rsp_payload (/* input [383:0] */),
    .rq_rsp_error (/* input [11:0] */),
    .rq_credits_used (/* input [2:0] */),
    .rq_rsp_ready (/* output 1 */),
    .write_ready (/* input 1 */),
    .candidate_write_ready (/* input 1 */),
    .write_valid (/* output 1 */),
    .write_target (/* output [1:0] */),
    .write_lease (/* output [63:0] */),
    .write_job (/* output [63:0] */),
    .write_bank_corr (/* output [31:0] */),
    .write_descriptor_tag (/* output [31:0] */),
    .write_tag (/* output [31:0] */),
    .write_local_pixel (/* output [7:0] */),
    .write_global_pixel (/* output [15:0] */),
    .write_format (/* output [1:0] */),
    .write_lane_mask (/* output [11:0] */),
    .write_context_tag (/* output [31:0] */),
    .write_destination_tag (/* output [31:0] */),
    .write_value (/* output [383:0] */),
    .write_error (/* output [11:0] */),
    .candidate_add_in_valid (/* output 1 */),
    .candidate_add_in_ready (/* output 1 */),
    .candidate_add_out_valid (/* output 1 */),
    .candidate_add_out_value (/* output [95:0] */),
    .candidate_add_out_lane_mask (/* output [11:0] */),
    .candidate_add_out_error (/* output [11:0] */),
    .candidate_add_out_saturated (/* output [11:0] */),
    .candidate_add_out_tag (/* output [31:0] */),
    .obs_W (/* output 1 */),
    .obs_O (/* output 1 */),
    .obs_local_sticky (/* output 1 */),
    .obs_current_code (/* output [7:0] */),
    .obs_record_origin (/* output [1:0] */),
    .obs_record_available (/* output [4:0] */),
    .obs_transaction_tag (/* output [31:0] */),
    .obs_context_tag (/* output [31:0] */),
    .obs_source_tag (/* output [31:0] */),
    .obs_destination_tag (/* output [31:0] */),
    .obs_lane_error (/* output [11:0] */),
    .obs_reference_valid (/* output 1 */),
    .obs_reference_available (/* output [6:0] */),
    .obs_reference_bundle (/* output [511:0] */),
    .phase (/* output [2:0] */),
    .pairs_used (/* output [2:0] */),
    .allocated_pairs (/* output [7:0] */),
    .source_requests (/* output [8:0] */),
    .source_responses (/* output [8:0] */),
    .rq_requests (/* output [8:0] */),
    .rq_responses (/* output [8:0] */),
    .output_writes (/* output [7:0] */),
    .producer_join_idle (/* output 1 */),
    .numeric_empty (/* output 1 */),
    .fault (/* output 1 */)
);
```

