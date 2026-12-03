# eits_mac_pe

Source: `hardware/fpga/rtl/eits_mac_pe.v` (lines 6–115). Specification: `docs/Specification.md` §A4, A6.2. Generated from the RTL declaration (ports/parameters verbatim); functional prose is the RTL header contract.

## 1. Module Overview

One finite SIMD16 PE. Context is loaded only while every transaction is idle. A first/last tagged block stream forms each INT32 convolution output. Accumulation is widened to33bits; overflow is an error, never a valid wrap. Staged numeric helper. Native synthesis is scoped mapping evidence only; independent functional DV and whole-chip routed timing remain open.

## 2. Parameters

| Parameter | Default | Legal Range | Description |
|---|---|---|---|
| `TAG_W` | `32` | declared default; other values not exercised by the unit TB | width/behaviour parameter |
| `MAX_BLOCKS` | `64` | declared default; other values not exercised by the unit TB | width/behaviour parameter |

Cross-parameter constraints: see the RTL use of each parameter; no additional constraint is asserted here.

## 3. Ports

| Name | Direction | Width | Reset Value | Description |
|---|---|---|---|---|
| `clk` | input | `1` | — | System clock rising-edge reference. |
| `rst_n` | input | `1` | — | Synchronous active-low reset. |
| `ctx_valid` | input | `1` | — | MAC accumulator bias context channel: handshake valid qualifier (input). |
| `ctx_ready` | output | `1` | 0 | MAC accumulator bias context channel: handshake ready backpressure indicator (output). |
| `ctx_bias` | input | `[31:0]` | — | MAC accumulator bias context channel: packed S32 per-channel bias vector (12x S32) (input (width `[31:0]`)). |
| `in_valid` | input | `1` | — | Input transfer valid indicator (valid/ready handshake). |
| `in_ready` | output | `1` | 0 | Input transfer backpressure ready indicator (valid/ready handshake). |
| `in_activation` | input | `[127:0]` | — | Input stream — packed INT8 activation lanes (12x 16x S8) (input (width `[127:0]`)). |
| `in_weight` | input | `[127:0]` | — | Input stream — packed INT8 weight lanes (12x 16x S8) (input (width `[127:0]`)). |
| `in_first` | input | `1` | — | Input stream — asserted on the first K-reduction beat of an accumulator group (input). |
| `in_last` | input | `1` | — | Input stream — asserted on the final K-reduction beat of an accumulator group (input). |
| `in_tag` | input | `[TAG_W-1:0]` | — | Input stream — transaction correlation tag (input (width `[TAG_W-1:0]`)). |
| `out_valid` | output | `1` | 0 | Output transfer valid indicator (valid/ready handshake). |
| `out_ready` | input | `1` | — | Downstream ready acceptance indicator for output transfers. |
| `out_acc` | output | `[31:0]` | — (not assigned in reset branch) | Output stream — 32-bit signed accumulator vector (12x S32) (output (width `[31:0]`)). |
| `out_error` | output | `1` | — (not assigned in reset branch) | Output stream — per-lane or transaction error flag(s) (output). |
| `out_tag` | output | `[TAG_W-1:0]` | — (not assigned in reset branch) | Output stream — transaction correlation tag (output (width `[TAG_W-1:0]`)). |
| `busy` | output | `1` | 0 | High while the module has an active operation or outstanding transaction in flight. |
| `input_context_loaded` | output | `1` | 0 | Input, context, bank/partition loaded status flag (output). |
| `input_waiting_result_ack` | output | `1` | 0 | Input, waiting, result, ack (output). |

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

Latency: 6 cycles for the last block (dot16 chain; A6.2).

Clock domain: single `clk` rising edge. No internal CDC.

## 7. Functional Description

One finite SIMD16 PE. Context is loaded only while every transaction is idle. A first/last tagged block stream forms each INT32 convolution output. Accumulation is widened to33bits; overflow is an error, never a valid wrap. Staged numeric helper. Native synthesis is scoped mapping evidence only; independent functional DV and whole-chip routed timing remain open.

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
eits_mac_pe #(
    .TAG_W (32),
    .MAX_BLOCKS (64)
) u_eits_mac_pe (
    .clk (/* input 1 */),
    .rst_n (/* input 1 */),
    .ctx_valid (/* input 1 */),
    .ctx_ready (/* output 1 */),
    .ctx_bias (/* input [31:0] */),
    .in_valid (/* input 1 */),
    .in_ready (/* output 1 */),
    .in_activation (/* input [127:0] */),
    .in_weight (/* input [127:0] */),
    .in_first (/* input 1 */),
    .in_last (/* input 1 */),
    .in_tag (/* input [TAG_W-1:0] */),
    .out_valid (/* output 1 */),
    .out_ready (/* input 1 */),
    .out_acc (/* output [31:0] */),
    .out_error (/* output 1 */),
    .out_tag (/* output [TAG_W-1:0] */),
    .busy (/* output 1 */),
    .input_context_loaded (/* output 1 */),
    .input_waiting_result_ack (/* output 1 */)
);
```

