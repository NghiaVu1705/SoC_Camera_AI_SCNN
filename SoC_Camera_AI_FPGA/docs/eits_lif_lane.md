# eits_lif_lane

Source: `hardware/fpga/rtl/eits_lif_lane.v` (lines 4–75). Specification: `docs/Specification.md` §A4, A6.4. Generated from the RTL declaration (ports/parameters verbatim); functional prose is the RTL header contract.

## 1. Module Overview

One channel's scalar update; map ownership/epoch/atomic commit are external. Leak3, S16 clipping before threshold comparison, then soft reset. Widen update to33bits so arbitrary valid INT32 current cannot wrap.

## 2. Parameters

| Parameter | Default | Legal Range | Description |
|---|---|---|---|
| `TAG_W` | `32` | declared default; other values not exercised by the unit TB | width/behaviour parameter |

Cross-parameter constraints: see the RTL use of each parameter; no additional constraint is asserted here.

## 3. Ports

| Name | Direction | Width | Reset Value | Description |
|---|---|---|---|---|
| `clk` | input | `1` | — | System clock rising-edge reference. |
| `rst_n` | input | `1` | — | Synchronous active-low reset. |
| `in_valid` | input | `1` | — | Input transfer valid indicator (valid/ready handshake). |
| `in_ready` | output | `1` | — (not assigned in reset branch) | Input transfer backpressure ready indicator (valid/ready handshake). |
| `in_state_valid` | input | `1` | — | Input stream — state, handshake valid qualifier (input). |
| `in_old_state` | input | `[15:0]` | — | Input stream — old, state (input (width `[15:0]`)). |
| `in_current` | input | `[31:0]` | — | Input stream — current (input (width `[31:0]`)). |
| `in_threshold` | input | `[15:0]` | — | Input stream — membrane firing threshold (S32/Q-format) (input (width `[15:0]`)). |
| `in_tag` | input | `[TAG_W-1:0]` | — | Input stream — transaction correlation tag (input (width `[TAG_W-1:0]`)). |
| `out_valid` | output | `1` | 0 | Output transfer valid indicator (valid/ready handshake). |
| `out_ready` | input | `1` | — | Downstream ready acceptance indicator for output transfers. |
| `out_state` | output | `[15:0]` | — (not assigned in reset branch) | Output stream — state (output (width `[15:0]`)). |
| `out_spike` | output | `1` | — (not assigned in reset branch) | Output stream — spike (output). |
| `out_saturated` | output | `1` | — (not assigned in reset branch) | Output stream — per-lane INT8 saturation flag(s) (output). |
| `out_error` | output | `1` | — (not assigned in reset branch) | Output stream — per-lane or transaction error flag(s) (output). |
| `out_tag` | output | `[TAG_W-1:0]` | — (not assigned in reset branch) | Output stream — transaction correlation tag (output (width `[TAG_W-1:0]`)). |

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

Latency: 3 cycles (A4, A6.4).

Clock domain: single `clk` rising edge. No internal CDC.

## 7. Functional Description

One channel's scalar update; map ownership/epoch/atomic commit are external. Leak3, S16 clipping before threshold comparison, then soft reset. Widen update to33bits so arbitrary valid INT32 current cannot wrap.

Elaborated behaviour is the RTL itself; the unit TB (Phases 2–6) checks it against the specification §A4, A6.4 and the Python/contract oracles where they exist.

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
eits_lif_lane #(
    .TAG_W (32)
) u_eits_lif_lane (
    .clk (/* input 1 */),
    .rst_n (/* input 1 */),
    .in_valid (/* input 1 */),
    .in_ready (/* output 1 */),
    .in_state_valid (/* input 1 */),
    .in_old_state (/* input [15:0] */),
    .in_current (/* input [31:0] */),
    .in_threshold (/* input [15:0] */),
    .in_tag (/* input [TAG_W-1:0] */),
    .out_valid (/* output 1 */),
    .out_ready (/* input 1 */),
    .out_state (/* output [15:0] */),
    .out_spike (/* output 1 */),
    .out_saturated (/* output 1 */),
    .out_error (/* output 1 */),
    .out_tag (/* output [TAG_W-1:0] */)
);
```

