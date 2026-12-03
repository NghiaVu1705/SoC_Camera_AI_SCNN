# eits_numeric_boundary

Source: `hardware/fpga/rtl/eits_numeric_boundary.v` (lines 4–72). Specification: `docs/Specification.md` §A4. Generated from the RTL declaration (ports/parameters verbatim); functional prose is the RTL header contract.

## 1. Module Overview

Staged external boundary for the production numeric helper sources. It is neither the neural graph engine nor the complete traffic SoC. The opaque runner drives only these ports; no internal observables are exported.

## 2. Parameters

None.

## 3. Ports

| Name | Direction | Width | Reset Value | Description |
|---|---|---|---|---|
| `clk` | input | `1` | — | System clock rising-edge reference. |
| `rst_n` | input | `1` | — | Synchronous active-low reset. |
| `dot_in_valid` | input | `1` | — | Dot, in, handshake valid qualifier (input). |
| `dot_out_ready` | input | `1` | — | Dot, out, handshake ready backpressure indicator (input). |
| `dot_in_ready` | output | `1` | — (not assigned in reset branch) | Dot, in, handshake ready backpressure indicator (output). |
| `dot_out_valid` | output | `1` | — (not assigned in reset branch) | Dot, out, handshake valid qualifier (output). |
| `dot_activation` | input | `[127:0]` | — | Dot, packed INT8 activation lanes (12x 16x S8) (input (width `[127:0]`)). |
| `dot_weight` | input | `[127:0]` | — | Dot, packed INT8 weight lanes (12x 16x S8) (input (width `[127:0]`)). |
| `dot_in_tag` | input | `[31:0]` | — | Dot, in, transaction correlation tag (input (width `[31:0]`)). |
| `dot_sum` | output | `[31:0]` | — (not assigned in reset branch) | Dot, sum (output (width `[31:0]`)). |
| `dot_out_tag` | output | `[31:0]` | — (not assigned in reset branch) | Dot, out, transaction correlation tag (output (width `[31:0]`)). |
| `pe_ctx_valid` | input | `1` | — | Systolic/SIMD16 processing element interface: ctx, handshake valid qualifier (input). |
| `pe_ctx_ready` | output | `1` | — (not assigned in reset branch) | Systolic/SIMD16 processing element interface: ctx, handshake ready backpressure indicator (output). |
| `pe_bias` | input | `[31:0]` | — | Systolic/SIMD16 processing element interface: packed S32 per-channel bias vector (12x S32) (input (width `[31:0]`)). |
| `pe_in_valid` | input | `1` | — | Systolic/SIMD16 processing element interface: in, handshake valid qualifier (input). |
| `pe_in_first` | input | `1` | — | Systolic/SIMD16 processing element interface: in, asserted on the first K-reduction beat of an accumulator group (input). |
| `pe_in_last` | input | `1` | — | Systolic/SIMD16 processing element interface: in, asserted on the final K-reduction beat of an accumulator group (input). |
| `pe_out_ready` | input | `1` | — | Systolic/SIMD16 processing element interface: out, handshake ready backpressure indicator (input). |
| `pe_in_ready` | output | `1` | — (not assigned in reset branch) | Systolic/SIMD16 processing element interface: in, handshake ready backpressure indicator (output). |
| `pe_out_valid` | output | `1` | — (not assigned in reset branch) | Systolic/SIMD16 processing element interface: out, handshake valid qualifier (output). |
| `pe_out_error` | output | `1` | — (not assigned in reset branch) | Systolic/SIMD16 processing element interface: out, per-lane or transaction error flag(s) (output). |
| `pe_busy` | output | `1` | — (not assigned in reset branch) | Systolic/SIMD16 processing element interface: active execution busy status (output). |
| `pe_activation` | input | `[127:0]` | — | Systolic/SIMD16 processing element interface: packed INT8 activation lanes (12x 16x S8) (input (width `[127:0]`)). |
| `pe_weight` | input | `[127:0]` | — | Systolic/SIMD16 processing element interface: packed INT8 weight lanes (12x 16x S8) (input (width `[127:0]`)). |
| `pe_in_tag` | input | `[31:0]` | — | Systolic/SIMD16 processing element interface: in, transaction correlation tag (input (width `[31:0]`)). |
| `pe_acc` | output | `[31:0]` | — (not assigned in reset branch) | Systolic/SIMD16 processing element interface: 32-bit signed accumulator vector (12x S32) (output (width `[31:0]`)). |
| `pe_out_tag` | output | `[31:0]` | — (not assigned in reset branch) | Systolic/SIMD16 processing element interface: out, transaction correlation tag (output (width `[31:0]`)). |
| `rq_in_valid` | input | `1` | — | Requantization (RNE) boundary channel: in, handshake valid qualifier (input). |
| `rq_out_ready` | input | `1` | — | Requantization (RNE) boundary channel: out, handshake ready backpressure indicator (input). |
| `rq_relu` | input | `1` | — | Requantization (RNE) boundary channel: ReLU zero-clamp enable bit(s) after requantization (input). |
| `rq_in_ready` | output | `1` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: in, handshake ready backpressure indicator (output). |
| `rq_out_valid` | output | `1` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: out, handshake valid qualifier (output). |
| `rq_out_error` | output | `1` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: out, per-lane or transaction error flag(s) (output). |
| `rq_acc` | input | `[31:0]` | — | Requantization (RNE) boundary channel: 32-bit signed accumulator vector (12x S32) (input (width `[31:0]`)). |
| `rq_multiplier` | input | `[23:0]` | — | Requantization (RNE) boundary channel: 24-bit unsigned fixed-point requantization scale multiplier(s) (input (width `[23:0]`)). |
| `rq_shift` | input | `[5:0]` | — | Requantization (RNE) boundary channel: 6-bit right arithmetic shift count(s) for RNE rounding (input (width `[5:0]`)). |
| `rq_in_tag` | input | `[31:0]` | — | Requantization (RNE) boundary channel: in, transaction correlation tag (input (width `[31:0]`)). |
| `rq_value` | output | `[7:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: packed INT8 output value slice(s) (output (width `[7:0]`)). |
| `rq_out_tag` | output | `[31:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: out, transaction correlation tag (output (width `[31:0]`)). |
| `rq_scaled32` | output | `[31:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: pre-clamp scaled S32 debug/intermediate vector (output (width `[31:0]`)). |
| `rq_scaled32_error` | output | `1` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: pre-clamp scaled S32 debug/intermediate vector, per-lane or transaction error flag(s) (output). |
| `lif_in_valid` | input | `1` | — | LIF neuron integration/drain signal: in, handshake valid qualifier (input). |
| `lif_out_ready` | input | `1` | — | LIF neuron integration/drain signal: out, handshake ready backpressure indicator (input). |
| `lif_state_valid` | input | `1` | — | LIF neuron integration/drain signal: state, handshake valid qualifier (input). |
| `lif_in_ready` | output | `1` | — (not assigned in reset branch) | LIF neuron integration/drain signal: in, handshake ready backpressure indicator (output). |
| `lif_out_valid` | output | `1` | — (not assigned in reset branch) | LIF neuron integration/drain signal: out, handshake valid qualifier (output). |
| `lif_out_error` | output | `1` | — (not assigned in reset branch) | LIF neuron integration/drain signal: out, per-lane or transaction error flag(s) (output). |
| `lif_old_state` | input | `[15:0]` | — | LIF neuron integration/drain signal: old, state (input (width `[15:0]`)). |
| `lif_current` | input | `[31:0]` | — | LIF neuron integration/drain signal: current (input (width `[31:0]`)). |
| `lif_threshold` | input | `[15:0]` | — | LIF neuron integration/drain signal: membrane firing threshold (S32/Q-format) (input (width `[15:0]`)). |
| `lif_in_tag` | input | `[31:0]` | — | LIF neuron integration/drain signal: in, transaction correlation tag (input (width `[31:0]`)). |
| `lif_state` | output | `[15:0]` | — (not assigned in reset branch) | LIF neuron integration/drain signal: state (output (width `[15:0]`)). |
| `lif_spike` | output | `1` | — (not assigned in reset branch) | LIF neuron integration/drain signal: spike (output). |
| `lif_saturated` | output | `1` | — (not assigned in reset branch) | LIF neuron integration/drain signal: per-lane INT8 saturation flag(s) (output). |
| `lif_out_tag` | output | `[31:0]` | — (not assigned in reset branch) | LIF neuron integration/drain signal: out, transaction correlation tag (output (width `[31:0]`)). |

## 4. Interface Protocol

Primary handshake: `dot_in_valid` / `dot_in_ready`. A transfer occurs on a rising edge where both are high. The payload must remain stable while valid is high and ready is low. Internal `candidate_*` handshakes are the raw pre-kill view (spec A4.1) and may be consumed on the cycle kill is asserted; public `valid`/`ready` are gated by the block's private-run/kill logic and must not be driven from current-K feedback.

Example transaction (standard valid/ready):

| Cycle | `dot_in_valid` | `dot_in_ready` | Event |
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

Staged external boundary for the production numeric helper sources. It is neither the neural graph engine nor the complete traffic SoC. The opaque runner drives only these ports; no internal observables are exported.

Elaborated behaviour is the RTL itself; the unit TB (Phases 2–6) checks it against the specification §A4 and the Python/contract oracles where they exist.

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
eits_numeric_boundary u_eits_numeric_boundary (
    .clk (/* input 1 */),
    .rst_n (/* input 1 */),
    .dot_in_valid (/* input 1 */),
    .dot_out_ready (/* input 1 */),
    .dot_in_ready (/* output 1 */),
    .dot_out_valid (/* output 1 */),
    .dot_activation (/* input [127:0] */),
    .dot_weight (/* input [127:0] */),
    .dot_in_tag (/* input [31:0] */),
    .dot_sum (/* output [31:0] */),
    .dot_out_tag (/* output [31:0] */),
    .pe_ctx_valid (/* input 1 */),
    .pe_ctx_ready (/* output 1 */),
    .pe_bias (/* input [31:0] */),
    .pe_in_valid (/* input 1 */),
    .pe_in_first (/* input 1 */),
    .pe_in_last (/* input 1 */),
    .pe_out_ready (/* input 1 */),
    .pe_in_ready (/* output 1 */),
    .pe_out_valid (/* output 1 */),
    .pe_out_error (/* output 1 */),
    .pe_busy (/* output 1 */),
    .pe_activation (/* input [127:0] */),
    .pe_weight (/* input [127:0] */),
    .pe_in_tag (/* input [31:0] */),
    .pe_acc (/* output [31:0] */),
    .pe_out_tag (/* output [31:0] */),
    .rq_in_valid (/* input 1 */),
    .rq_out_ready (/* input 1 */),
    .rq_relu (/* input 1 */),
    .rq_in_ready (/* output 1 */),
    .rq_out_valid (/* output 1 */),
    .rq_out_error (/* output 1 */),
    .rq_acc (/* input [31:0] */),
    .rq_multiplier (/* input [23:0] */),
    .rq_shift (/* input [5:0] */),
    .rq_in_tag (/* input [31:0] */),
    .rq_value (/* output [7:0] */),
    .rq_out_tag (/* output [31:0] */),
    .rq_scaled32 (/* output [31:0] */),
    .rq_scaled32_error (/* output 1 */),
    .lif_in_valid (/* input 1 */),
    .lif_out_ready (/* input 1 */),
    .lif_state_valid (/* input 1 */),
    .lif_in_ready (/* output 1 */),
    .lif_out_valid (/* output 1 */),
    .lif_out_error (/* output 1 */),
    .lif_old_state (/* input [15:0] */),
    .lif_current (/* input [31:0] */),
    .lif_threshold (/* input [15:0] */),
    .lif_in_tag (/* input [31:0] */),
    .lif_state (/* output [15:0] */),
    .lif_spike (/* output 1 */),
    .lif_saturated (/* output 1 */),
    .lif_out_tag (/* output [31:0] */)
);
```

