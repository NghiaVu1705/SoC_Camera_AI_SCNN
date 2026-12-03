# eits_lif_vector

Source: `hardware/fpga/rtl/eits_lif_vector.v` (lines 23–111). Specification: `docs/Specification.md` §A6.3, A6.4. Generated from the RTL declaration (ports/parameters verbatim); functional prose is the RTL header contract.

## 1. Module Overview

Twelve scalar LIF lanes with one atomic numeric admission/retirement. Lane 0 is the least-significant packed slice. All lanes participate; an upstream tail uses old/current zero and threshold one, and its retirement mask remains in the upstream copied descriptor, outside this wrapper. The unchanged scalar implements Leak3, a widened S33 update, S16 clipping, threshold comparison and soft reset in three globally stalled stages. Saturation is forwarded as a clipping diagnostic, separately from error. Common synchronous reset clears lane validity and sticky coherence only; it does not zero numeric payload, state RAM, frame ownership or leases. A fault blocks public admission and aggregate ACK until common reset.

## 2. Parameters

None.

## 3. Ports

| Name | Direction | Width | Reset Value | Description |
|---|---|---|---|---|
| `clk` | input | `1` | — | System clock rising-edge reference. |
| `rst_n` | input | `1` | — | Synchronous active-low reset. |
| `in_valid` | input | `1` | — | Input transfer valid indicator (valid/ready handshake). |
| `in_ready` | output | `1` | 0 | Input transfer backpressure ready indicator (valid/ready handshake). |
| `in_state_valid` | input | `1` | — | Input stream — state, handshake valid qualifier (input). |
| `in_old_state` | input | `[191:0]` | — | Input stream — old, state (input (width `[191:0]`)). |
| `in_current` | input | `[383:0]` | — | Input stream — current (input (width `[383:0]`)). |
| `in_threshold` | input | `[191:0]` | — | Input stream — membrane firing threshold (S32/Q-format) (input (width `[191:0]`)). |
| `in_tag` | input | `[31:0]` | — | Input stream — transaction correlation tag (input (width `[31:0]`)). |
| `out_valid` | output | `1` | 0 | Output transfer valid indicator (valid/ready handshake). |
| `out_ready` | input | `1` | — | Downstream ready acceptance indicator for output transfers. |
| `out_state` | output | `[191:0]` | — (not assigned in reset branch) | Output stream — state (output (width `[191:0]`)). |
| `out_spike` | output | `[11:0]` | — (not assigned in reset branch) | Output stream — spike (output (width `[11:0]`)). |
| `out_saturated` | output | `[11:0]` | — (not assigned in reset branch) | Output stream — per-lane INT8 saturation flag(s) (output (width `[11:0]`)). |
| `out_error` | output | `[11:0]` | — (not assigned in reset branch) | Output stream — per-lane or transaction error flag(s) (output (width `[11:0]`)). |
| `out_tag` | output | `[31:0]` | — (not assigned in reset branch) | Output stream — transaction correlation tag (output (width `[31:0]`)). |
| `out_lane_tag` | output | `[383:0]` | — (not assigned in reset branch) | Output stream — lane, transaction correlation tag (output (width `[383:0]`)). |
| `coherence_fault` | output | `1` | 0 | Coherence, fault (output). |

## 4. Interface Protocol

Primary handshake: `in_valid` / `in_ready`. A transfer occurs on a rising edge where both are high. The payload must remain stable while valid is high and ready is low. Internal `candidate_*` handshakes are the raw pre-kill view (spec A4.1) and may be consumed on the cycle kill is asserted; public `valid`/`ready` are gated by the block's private-run/kill logic and must not be driven from current-K feedback.

Example transaction (standard valid/ready):

| Cycle | `in_valid` | `in_ready` | Event |
|---:|---|---|---|
| 0 | 0 | 1 | no transfer |
| 1 | 1 | 0 | payload presented, stalled; payload must hold |
| 2 | 1 | 1 | transfer accepted at this rising edge |
| 3 | 0 | 1 | source may deassert valid |

## 5. Reset Behavior

Synchronous active-low (`rst_n`), per spec A5 convention.

Reset clears protocol/control state only; payload registers and native RAM payloads are not cleared. Outputs not assigned in the reset branch have no defined reset value (column §3).

## 6. Timing Characteristics

Latency: 3 cycles (A6.3, A6.4).

Clock domain: single `clk` rising edge. No internal CDC.

## 7. Functional Description

Twelve scalar LIF lanes with one atomic numeric admission/retirement. Lane 0 is the least-significant packed slice. All lanes participate; an upstream tail uses old/current zero and threshold one, and its retirement mask remains in the upstream copied descriptor, outside this wrapper. The unchanged scalar implements Leak3, a widened S33 update, S16 clipping, threshold comparison and soft reset in three globally stalled stages. Saturation is forwarded as a clipping diagnostic, separately from error. Common synchronous reset clears lane validity and sticky coherence only; it does not zero numeric payload, state RAM, frame ownership or leases. A fault blocks public admission and aggregate ACK until common reset.

Elaborated behaviour is the RTL itself; the unit TB (Phases 2–6) checks it against the specification §A6.3, A6.4 and the Python/contract oracles where they exist.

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
eits_lif_vector u_eits_lif_vector (
    .clk (/* input 1 */),
    .rst_n (/* input 1 */),
    .in_valid (/* input 1 */),
    .in_ready (/* output 1 */),
    .in_state_valid (/* input 1 */),
    .in_old_state (/* input [191:0] */),
    .in_current (/* input [383:0] */),
    .in_threshold (/* input [191:0] */),
    .in_tag (/* input [31:0] */),
    .out_valid (/* output 1 */),
    .out_ready (/* input 1 */),
    .out_state (/* output [191:0] */),
    .out_spike (/* output [11:0] */),
    .out_saturated (/* output [11:0] */),
    .out_error (/* output [11:0] */),
    .out_tag (/* output [31:0] */),
    .out_lane_tag (/* output [383:0] */),
    .coherence_fault (/* output 1 */)
);
```

