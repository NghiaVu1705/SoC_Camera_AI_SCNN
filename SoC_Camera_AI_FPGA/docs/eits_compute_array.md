# eits_compute_array

Source: `hardware/fpga/rtl/eits_compute_array.v` (lines 19–177). Specification: `docs/Specification.md` §A4, A6.3. Generated from the RTL declaration (ports/parameters verbatim); functional prose is the RTL header contract.

## 1. Module Overview

C3 staged fixed array: 12 SIMD16 MAC PEs and 12 independent RNE lanes. Lane0 occupies the least-significant packed slice. S32/S8 values are carried as raw signed bit patterns in packed vectors; arithmetic remains in helpers. Per-PE activation and weight vectors are independent (including depthwise). MAC raw INT32 results are not automatically sent through the RNE boundary. Every context/input/response transfer is atomic across all twelve children. An admissible all-idle MAC context command takes priority over an input block; a context request waiting for idle does not block the current block stream. Per-lane arithmetic errors may differ; they are forwarded, not coherence faults. Unexpected validity/tag/control divergence latches a separate fault.

## 2. Parameters

None.

## 3. Ports

| Name | Direction | Width | Reset Value | Description |
|---|---|---|---|---|
| `clk` | input | `1` | — | System clock rising-edge reference. |
| `rst_n` | input | `1` | — | Synchronous active-low reset. |
| `mac_ctx_valid` | input | `1` | — | MAC datapath / context channel: ctx, handshake valid qualifier (input). |
| `mac_ctx_ready` | output | `1` | 0 | MAC datapath / context channel: ctx, handshake ready backpressure indicator (output). |
| `mac_ctx_bias` | input | `[383:0]` | — | MAC datapath / context channel: ctx, packed S32 per-channel bias vector (12x S32) (input (width `[383:0]`)). |
| `mac_in_valid` | input | `1` | — | MAC datapath / context channel: in, handshake valid qualifier (input). |
| `mac_in_ready` | output | `1` | 0 | MAC datapath / context channel: in, handshake ready backpressure indicator (output). |
| `mac_in_activation` | input | `[1535:0]` | — | MAC datapath / context channel: in, packed INT8 activation lanes (12x 16x S8) (input (width `[1535:0]`)). |
| `mac_in_weight` | input | `[1535:0]` | — | MAC datapath / context channel: in, packed INT8 weight lanes (12x 16x S8) (input (width `[1535:0]`)). |
| `mac_in_first` | input | `1` | — | MAC datapath / context channel: in, asserted on the first K-reduction beat of an accumulator group (input). |
| `mac_in_last` | input | `1` | — | MAC datapath / context channel: in, asserted on the final K-reduction beat of an accumulator group (input). |
| `mac_in_tag` | input | `[31:0]` | — | MAC datapath / context channel: in, transaction correlation tag (input (width `[31:0]`)). |
| `mac_out_valid` | output | `1` | 0 | MAC datapath / context channel: out, handshake valid qualifier (output). |
| `mac_out_ready` | input | `1` | — | MAC datapath / context channel: out, handshake ready backpressure indicator (input). |
| `mac_out_acc` | output | `[383:0]` | — (not assigned in reset branch) | MAC datapath / context channel: out, 32-bit signed accumulator vector (12x S32) (output (width `[383:0]`)). |
| `mac_out_error` | output | `[11:0]` | — (not assigned in reset branch) | MAC datapath / context channel: out, per-lane or transaction error flag(s) (output (width `[11:0]`)). |
| `mac_out_lane_tag` | output | `[383:0]` | — (not assigned in reset branch) | MAC datapath / context channel: out, lane, transaction correlation tag (output (width `[383:0]`)). |
| `mac_out_tag` | output | `[31:0]` | — (not assigned in reset branch) | MAC datapath / context channel: out, transaction correlation tag (output (width `[31:0]`)). |
| `mac_busy` | output | `1` | 0 | MAC datapath / context channel: active execution busy status (output). |
| `mac_coherence_fault` | output | `1` | 0 | MAC datapath / context channel: coherence, fault (output). |
| `rq_in_valid` | input | `1` | — | Requantization (RNE) boundary channel: in, handshake valid qualifier (input). |
| `rq_in_ready` | output | `1` | 0 | Requantization (RNE) boundary channel: in, handshake ready backpressure indicator (output). |
| `rq_in_acc` | input | `[383:0]` | — | Requantization (RNE) boundary channel: in, 32-bit signed accumulator vector (12x S32) (input (width `[383:0]`)). |
| `rq_in_multiplier` | input | `[287:0]` | — | Requantization (RNE) boundary channel: in, 24-bit unsigned fixed-point requantization scale multiplier(s) (input (width `[287:0]`)). |
| `rq_in_shift` | input | `[71:0]` | — | Requantization (RNE) boundary channel: in, 6-bit right arithmetic shift count(s) for RNE rounding (input (width `[71:0]`)). |
| `rq_in_relu` | input | `[11:0]` | — | Requantization (RNE) boundary channel: in, ReLU zero-clamp enable bit(s) after requantization (input (width `[11:0]`)). |
| `rq_in_tag` | input | `[31:0]` | — | Requantization (RNE) boundary channel: in, transaction correlation tag (input (width `[31:0]`)). |
| `rq_out_valid` | output | `1` | 0 | Requantization (RNE) boundary channel: out, handshake valid qualifier (output). |
| `rq_out_ready` | input | `1` | — | Requantization (RNE) boundary channel: out, handshake ready backpressure indicator (input). |
| `rq_out_value` | output | `[95:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: out, packed INT8 output value slice(s) (output (width `[95:0]`)). |
| `rq_out_error` | output | `[11:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: out, per-lane or transaction error flag(s) (output (width `[11:0]`)). |
| `rq_out_scaled32` | output | `[383:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: out, pre-clamp scaled S32 debug/intermediate vector (output (width `[383:0]`)). |
| `rq_out_scaled32_error` | output | `[11:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: out, pre-clamp scaled S32 debug/intermediate vector, per-lane or transaction error flag(s) (output (width `[11:0]`)). |
| `rq_out_lane_tag` | output | `[383:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: out, lane, transaction correlation tag (output (width `[383:0]`)). |
| `rq_out_tag` | output | `[31:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: out, transaction correlation tag (output (width `[31:0]`)). |
| `rq_coherence_fault` | output | `1` | 0 | Requantization (RNE) boundary channel: coherence, fault (output). |

## 4. Interface Protocol

Primary handshake: `mac_ctx_valid` / `mac_ctx_ready`. A transfer occurs on a rising edge where both are high. The payload must remain stable while valid is high and ready is low. Internal `candidate_*` handshakes are the raw pre-kill view (spec A4.1) and may be consumed on the cycle kill is asserted; public `valid`/`ready` are gated by the block's private-run/kill logic and must not be driven from current-K feedback.

Example transaction (standard valid/ready):

| Cycle | `mac_ctx_valid` | `mac_ctx_ready` | Event |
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

C3 staged fixed array: 12 SIMD16 MAC PEs and 12 independent RNE lanes. Lane0 occupies the least-significant packed slice. S32/S8 values are carried as raw signed bit patterns in packed vectors; arithmetic remains in helpers. Per-PE activation and weight vectors are independent (including depthwise). MAC raw INT32 results are not automatically sent through the RNE boundary. Every context/input/response transfer is atomic across all twelve children. An admissible all-idle MAC context command takes priority over an input block; a context request waiting for idle does not block the current block stream. Per-lane arithmetic errors may differ; they are forwarded, not coherence faults. Unexpected validity/tag/control divergence latches a separate fault.

Elaborated behaviour is the RTL itself; the unit TB (Phases 2–6) checks it against the specification §A4, A6.3 and the Python/contract oracles where they exist.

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
eits_compute_array u_eits_compute_array (
    .clk (/* input 1 */),
    .rst_n (/* input 1 */),
    .mac_ctx_valid (/* input 1 */),
    .mac_ctx_ready (/* output 1 */),
    .mac_ctx_bias (/* input [383:0] */),
    .mac_in_valid (/* input 1 */),
    .mac_in_ready (/* output 1 */),
    .mac_in_activation (/* input [1535:0] */),
    .mac_in_weight (/* input [1535:0] */),
    .mac_in_first (/* input 1 */),
    .mac_in_last (/* input 1 */),
    .mac_in_tag (/* input [31:0] */),
    .mac_out_valid (/* output 1 */),
    .mac_out_ready (/* input 1 */),
    .mac_out_acc (/* output [383:0] */),
    .mac_out_error (/* output [11:0] */),
    .mac_out_lane_tag (/* output [383:0] */),
    .mac_out_tag (/* output [31:0] */),
    .mac_busy (/* output 1 */),
    .mac_coherence_fault (/* output 1 */),
    .rq_in_valid (/* input 1 */),
    .rq_in_ready (/* output 1 */),
    .rq_in_acc (/* input [383:0] */),
    .rq_in_multiplier (/* input [287:0] */),
    .rq_in_shift (/* input [71:0] */),
    .rq_in_relu (/* input [11:0] */),
    .rq_in_tag (/* input [31:0] */),
    .rq_out_valid (/* output 1 */),
    .rq_out_ready (/* input 1 */),
    .rq_out_value (/* output [95:0] */),
    .rq_out_error (/* output [11:0] */),
    .rq_out_scaled32 (/* output [383:0] */),
    .rq_out_scaled32_error (/* output [11:0] */),
    .rq_out_lane_tag (/* output [383:0] */),
    .rq_out_tag (/* output [31:0] */),
    .rq_coherence_fault (/* output 1 */)
);
```

