# eits_dot16

Source: `hardware/fpga/rtl/eits_dot16.v` (lines 4–57). Specification: `docs/Specification.md` §A4, A6.2. Generated from the RTL declaration (ports/parameters verbatim); functional prose is the RTL header contract.

## 1. Module Overview

Sixteen independent signed INT8 products and a registered reduction tree. Five registered stages; no accumulation across kernel blocks in this module. Global pipeline stall preserves data/tag/valid when the receiver is blocked.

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
| `in_activation` | input | `[127:0]` | — | Input stream — packed INT8 activation lanes (12x 16x S8) (input (width `[127:0]`)). |
| `in_weight` | input | `[127:0]` | — | Input stream — packed INT8 weight lanes (12x 16x S8) (input (width `[127:0]`)). |
| `in_tag` | input | `[TAG_W-1:0]` | — | Input stream — transaction correlation tag (input (width `[TAG_W-1:0]`)). |
| `out_valid` | output | `1` | 0 | Output transfer valid indicator (valid/ready handshake). |
| `out_ready` | input | `1` | — | Downstream ready acceptance indicator for output transfers. |
| `out_sum` | output | `[31:0]` | — (not assigned in reset branch) | Output stream — sum (output (width `[31:0]`)). |
| `out_tag` | output | `[TAG_W-1:0]` | — (not assigned in reset branch) | Output stream — transaction correlation tag (output (width `[TAG_W-1:0]`)). |
| `pipeline_busy` | output | `1` | 0 | Pipeline, active execution busy status (output). |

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

Latency: 5 cycles (1 product + 4 sum stages; A6.2).

Clock domain: single `clk` rising edge. No internal CDC.

## 7. Functional Description

Sixteen independent signed INT8 products and a registered reduction tree. Five registered stages; no accumulation across kernel blocks in this module. Global pipeline stall preserves data/tag/valid when the receiver is blocked.

Elaborated behaviour is the RTL itself; the unit TB (Phases 2–6) checks it against the specification §A4, A6.2 and the Python/contract oracles where they exist.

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
eits_dot16 #(
    .TAG_W (32)
) u_eits_dot16 (
    .clk (/* input 1 */),
    .rst_n (/* input 1 */),
    .in_valid (/* input 1 */),
    .in_ready (/* output 1 */),
    .in_activation (/* input [127:0] */),
    .in_weight (/* input [127:0] */),
    .in_tag (/* input [TAG_W-1:0] */),
    .out_valid (/* output 1 */),
    .out_ready (/* input 1 */),
    .out_sum (/* output [31:0] */),
    .out_tag (/* output [TAG_W-1:0] */),
    .pipeline_busy (/* output 1 */)
);
```

