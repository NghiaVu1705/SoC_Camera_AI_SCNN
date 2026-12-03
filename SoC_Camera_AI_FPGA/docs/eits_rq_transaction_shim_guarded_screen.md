# eits_rq_transaction_shim_guarded_screen

Source: `hardware/fpga/rtl/eits_rq_transaction_shim_guarded_screen.v` (lines 3–157). Specification: `docs/Specification.md` §A5.6, A6.6. Generated from the RTL declaration (ports/parameters verbatim); functional prose is the RTL header contract.

## 1. Module Overview

M1B72 synthesis-only structural top: all guarded ports remain live. Explicit mode1; no storage, validator, stimulus, or functional execution.

## 2. Parameters

None.

## 3. Ports

| Name | Direction | Width | Reset Value | Description |
|---|---|---|---|---|
| `clk` | input | `1` | — | System clock rising-edge reference. |
| `rst_n` | input | `1` | — | Synchronous active-low reset. |
| `mac_idle` | input | `1` | — | MAC datapath / context channel: idle (input). |
| `producer_join_idle` | input | `1` | — | Producer, join, idle (input). |
| `upstream_fault` | input | `1` | — | Upstream, fault (input). |
| `ctx_valid` | input | `1` | — | MAC accumulator bias context channel: handshake valid qualifier (input). |
| `ctx_ready` | output | `1` | — (not assigned in reset branch) | MAC accumulator bias context channel: handshake ready backpressure indicator (output). |
| `ctx_producer` | input | `[1:0]` | — | MAC accumulator bias context channel: producer (input (width `[1:0]`)). |
| `ctx_context_tag` | input | `[31:0]` | — | MAC accumulator bias context channel: context, transaction correlation tag (input (width `[31:0]`)). |
| `ctx_destination_lease_tag` | input | `[31:0]` | — | MAC accumulator bias context channel: destination, job lease token used for ownership checking, transaction correlation tag (input (width `[31:0]`)). |
| `ctx_channels` | input | `[7:0]` | — | MAC accumulator bias context channel: channels (input (width `[7:0]`)). |
| `ctx_plane_elements` | input | `[15:0]` | — | MAC accumulator bias context channel: plane, elements (input (width `[15:0]`)). |
| `req_valid` | input | `1` | — | Request channel: handshake valid qualifier (input). |
| `req_ready` | output | `1` | — (not assigned in reset branch) | Request channel: handshake ready backpressure indicator (output). |
| `req_kind` | input | `[1:0]` | — | Request channel: operation or tensor kind selector (input (width `[1:0]`)). |
| `req_transaction_tag` | input | `[31:0]` | — | Request channel: transaction, transaction correlation tag (input (width `[31:0]`)). |
| `req_source_tag` | input | `[31:0]` | — | Request channel: source, transaction correlation tag (input (width `[31:0]`)). |
| `req_lane_mask` | input | `[11:0]` | — | Request channel: lane, lane or byte bitmask (input (width `[11:0]`)). |
| `req_pixel_index` | input | `[15:0]` | — | Request channel: pixel, index (input (width `[15:0]`)). |
| `req_channel_base` | input | `[7:0]` | — | Request channel: channel, base address or base index offset (input (width `[7:0]`)). |
| `req_acc` | input | `[383:0]` | — | Request channel: 32-bit signed accumulator vector (12x S32) (input (width `[383:0]`)). |
| `req_multiplier` | input | `[287:0]` | — | Request channel: 24-bit unsigned fixed-point requantization scale multiplier(s) (input (width `[287:0]`)). |
| `req_shift` | input | `[71:0]` | — | Request channel: 6-bit right arithmetic shift count(s) for RNE rounding (input (width `[71:0]`)). |
| `req_relu` | input | `[11:0]` | — | Request channel: ReLU zero-clamp enable bit(s) after requantization (input (width `[11:0]`)). |
| `req_source_error` | input | `[11:0]` | — | Request channel: source, per-lane or transaction error flag(s) (input (width `[11:0]`)). |
| `rsp_valid` | output | `1` | — (not assigned in reset branch) | Unified response channel: handshake valid qualifier (output). |
| `rsp_ready` | input | `1` | — | Unified response channel: handshake ready backpressure indicator (input). |
| `rsp_metadata` | output | `[189:0]` | — (not assigned in reset branch) | Unified response channel: metadata (output (width `[189:0]`)). |
| `rsp_payload` | output | `[383:0]` | — (not assigned in reset branch) | Unified response channel: payload (output (width `[383:0]`)). |
| `rsp_error` | output | `[11:0]` | — (not assigned in reset branch) | Unified response channel: per-lane or transaction error flag(s) (output (width `[11:0]`)). |
| `rq_in_valid` | output | `1` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: in, handshake valid qualifier (output). |
| `rq_in_ready` | input | `1` | — | Requantization (RNE) boundary channel: in, handshake ready backpressure indicator (input). |
| `rq_in_acc` | output | `[383:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: in, 32-bit signed accumulator vector (12x S32) (output (width `[383:0]`)). |
| `rq_in_multiplier` | output | `[287:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: in, 24-bit unsigned fixed-point requantization scale multiplier(s) (output (width `[287:0]`)). |
| `rq_in_shift` | output | `[71:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: in, 6-bit right arithmetic shift count(s) for RNE rounding (output (width `[71:0]`)). |
| `rq_in_relu` | output | `[11:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: in, ReLU zero-clamp enable bit(s) after requantization (output (width `[11:0]`)). |
| `rq_in_tag` | output | `[31:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: in, transaction correlation tag (output (width `[31:0]`)). |
| `rq_out_valid` | input | `1` | — | Requantization (RNE) boundary channel: out, handshake valid qualifier (input). |
| `rq_out_ready` | output | `1` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: out, handshake ready backpressure indicator (output). |
| `rq_out_value` | input | `[95:0]` | — | Requantization (RNE) boundary channel: out, packed INT8 output value slice(s) (input (width `[95:0]`)). |
| `rq_out_error` | input | `[11:0]` | — | Requantization (RNE) boundary channel: out, per-lane or transaction error flag(s) (input (width `[11:0]`)). |
| `rq_out_scaled32` | input | `[383:0]` | — | Requantization (RNE) boundary channel: out, pre-clamp scaled S32 debug/intermediate vector (input (width `[383:0]`)). |
| `rq_out_scaled32_error` | input | `[11:0]` | — | Requantization (RNE) boundary channel: out, pre-clamp scaled S32 debug/intermediate vector, per-lane or transaction error flag(s) (input (width `[11:0]`)). |
| `rq_out_lane_tag` | input | `[383:0]` | — | Requantization (RNE) boundary channel: out, lane, transaction correlation tag (input (width `[383:0]`)). |
| `rq_out_tag` | input | `[31:0]` | — | Requantization (RNE) boundary channel: out, transaction correlation tag (input (width `[31:0]`)). |
| `rq_coherence_fault` | input | `1` | — | Requantization (RNE) boundary channel: coherence, fault (input). |
| `credits_used` | output | `[2:0]` | — (not assigned in reset branch) | Credits, used (output (width `[2:0]`)). |
| `empty` | output | `1` | — (not assigned in reset branch) | FIFO/queue empty status flag (output). |
| `fault` | output | `1` | — (not assigned in reset branch) | Sticky module fault indicator asserted upon contract, protocol, or arithmetic violation. |
| `diagnostic_valid` | output | `1` | — (not assigned in reset branch) | Latched diagnostic snapshot for handshake valid qualifier (output). |
| `diagnostic_code` | output | `[7:0]` | — (not assigned in reset branch) | Latched diagnostic snapshot for code (output (width `[7:0]`)). |
| `diagnostic_transaction_tag` | output | `[31:0]` | — (not assigned in reset branch) | Latched diagnostic snapshot for transaction, transaction correlation tag (output (width `[31:0]`)). |
| `diagnostic_context_tag` | output | `[31:0]` | — (not assigned in reset branch) | Latched diagnostic snapshot for context, transaction correlation tag (output (width `[31:0]`)). |
| `diagnostic_source_tag` | output | `[31:0]` | — (not assigned in reset branch) | Latched diagnostic snapshot for source, transaction correlation tag (output (width `[31:0]`)). |
| `diagnostic_lane_error` | output | `[11:0]` | — (not assigned in reset branch) | Latched diagnostic snapshot for lane, per-lane or transaction error flag(s) (output (width `[11:0]`)). |
| `guard_failed` | input | `1` | — | Registered global guard failure flag (F); stops private execution on subsequent cycles. |
| `guard_kill` | input | `1` | — | Combinational global guard kill signal (K); suppresses side effects on the current cycle. |
| `obs_W` | output | `1` | — (not assigned in reset branch) | Read-only RTL observation probe for W (output). |
| `obs_O` | output | `1` | — (not assigned in reset branch) | Read-only RTL observation probe for O (output). |
| `obs_local_sticky` | output | `1` | — (not assigned in reset branch) | Read-only RTL observation probe for local, sticky (output). |
| `obs_current_code` | output | `[7:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for current, code (output (width `[7:0]`)). |
| `obs_record_origin` | output | `[1:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for record, origin (output (width `[1:0]`)). |
| `obs_record_available` | output | `[4:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for record, available (output (width `[4:0]`)). |
| `obs_transaction_tag` | output | `[31:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for transaction, transaction correlation tag (output (width `[31:0]`)). |
| `obs_context_tag` | output | `[31:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for context, transaction correlation tag (output (width `[31:0]`)). |
| `obs_source_tag` | output | `[31:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for source, transaction correlation tag (output (width `[31:0]`)). |
| `obs_destination_tag` | output | `[31:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for destination, transaction correlation tag (output (width `[31:0]`)). |
| `obs_lane_error` | output | `[11:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for lane, per-lane or transaction error flag(s) (output (width `[11:0]`)). |
| `candidate_ctx_ready` | output | `1` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — ctx, handshake ready backpressure indicator (output). |
| `candidate_req_ready` | output | `1` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — request, handshake ready backpressure indicator (output). |
| `candidate_rsp_valid` | output | `1` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — response, handshake valid qualifier (output). |
| `candidate_fifo_pop` | output | `1` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — fifo, pop (output). |
| `candidate_fifo_space` | output | `1` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — fifo, space (output). |
| `candidate_stage4_valid` | output | `1` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — stage4, handshake valid qualifier (output). |
| `candidate_stage4_metadata` | output | `[189:0]` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — stage4, metadata (output (width `[189:0]`)). |

## 4. Interface Protocol

Primary handshake: `ctx_valid` / `ctx_ready`. A transfer occurs on a rising edge where both are high. The payload must remain stable while valid is high and ready is low. Internal `candidate_*` handshakes are the raw pre-kill view (spec A4.1) and may be consumed on the cycle kill is asserted; public `valid`/`ready` are gated by the block's private-run/kill logic and must not be driven from current-K feedback.

Example transaction (standard valid/ready):

| Cycle | `ctx_valid` | `ctx_ready` | Event |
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

M1B72 synthesis-only structural top: all guarded ports remain live. Explicit mode1; no storage, validator, stimulus, or functional execution.

Elaborated behaviour is the RTL itself; the unit TB (Phases 2–6) checks it against the specification §A5.6, A6.6 and the Python/contract oracles where they exist.

## 8. Algorithm / FSM

No FSM state localparams detected; behaviour is combinational/datapath or counter-based (see §7).

## 9. Register Map

Not applicable: this module has no CPU-accessible bus/CSR registers.

## 10. Usage Constraints

- Standard valid/ready stability applies where a handshake pair is listed in §4.
- Guarded blocks: `guard_failed` (F) is registered and stops private work on the next cycle; `guard_kill` (K) is combinationally final and only blocks current-cycle side effects. `candidate_*` outputs are the raw pre-kill view (spec A4.1).
- Common reset must be applied after external DMA/CDC quarantine; payload is not cleared by reset.

## 11. Instantiation Template

```verilog
eits_rq_transaction_shim_guarded_screen u_eits_rq_transaction_shim_guarded_screen (
    .clk (/* input 1 */),
    .rst_n (/* input 1 */),
    .mac_idle (/* input 1 */),
    .producer_join_idle (/* input 1 */),
    .upstream_fault (/* input 1 */),
    .ctx_valid (/* input 1 */),
    .ctx_ready (/* output 1 */),
    .ctx_producer (/* input [1:0] */),
    .ctx_context_tag (/* input [31:0] */),
    .ctx_destination_lease_tag (/* input [31:0] */),
    .ctx_channels (/* input [7:0] */),
    .ctx_plane_elements (/* input [15:0] */),
    .req_valid (/* input 1 */),
    .req_ready (/* output 1 */),
    .req_kind (/* input [1:0] */),
    .req_transaction_tag (/* input [31:0] */),
    .req_source_tag (/* input [31:0] */),
    .req_lane_mask (/* input [11:0] */),
    .req_pixel_index (/* input [15:0] */),
    .req_channel_base (/* input [7:0] */),
    .req_acc (/* input [383:0] */),
    .req_multiplier (/* input [287:0] */),
    .req_shift (/* input [71:0] */),
    .req_relu (/* input [11:0] */),
    .req_source_error (/* input [11:0] */),
    .rsp_valid (/* output 1 */),
    .rsp_ready (/* input 1 */),
    .rsp_metadata (/* output [189:0] */),
    .rsp_payload (/* output [383:0] */),
    .rsp_error (/* output [11:0] */),
    .rq_in_valid (/* output 1 */),
    .rq_in_ready (/* input 1 */),
    .rq_in_acc (/* output [383:0] */),
    .rq_in_multiplier (/* output [287:0] */),
    .rq_in_shift (/* output [71:0] */),
    .rq_in_relu (/* output [11:0] */),
    .rq_in_tag (/* output [31:0] */),
    .rq_out_valid (/* input 1 */),
    .rq_out_ready (/* output 1 */),
    .rq_out_value (/* input [95:0] */),
    .rq_out_error (/* input [11:0] */),
    .rq_out_scaled32 (/* input [383:0] */),
    .rq_out_scaled32_error (/* input [11:0] */),
    .rq_out_lane_tag (/* input [383:0] */),
    .rq_out_tag (/* input [31:0] */),
    .rq_coherence_fault (/* input 1 */),
    .credits_used (/* output [2:0] */),
    .empty (/* output 1 */),
    .fault (/* output 1 */),
    .diagnostic_valid (/* output 1 */),
    .diagnostic_code (/* output [7:0] */),
    .diagnostic_transaction_tag (/* output [31:0] */),
    .diagnostic_context_tag (/* output [31:0] */),
    .diagnostic_source_tag (/* output [31:0] */),
    .diagnostic_lane_error (/* output [11:0] */),
    .guard_failed (/* input 1 */),
    .guard_kill (/* input 1 */),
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
    .candidate_ctx_ready (/* output 1 */),
    .candidate_req_ready (/* output 1 */),
    .candidate_rsp_valid (/* output 1 */),
    .candidate_fifo_pop (/* output 1 */),
    .candidate_fifo_space (/* output 1 */),
    .candidate_stage4_valid (/* output 1 */),
    .candidate_stage4_metadata (/* output [189:0] */)
);
```

