# eits_add_vector

Source: `hardware/fpga/rtl/eits_add_vector.v` (lines 7–80). Specification: `docs/Specification.md` §A4, A6.5. Generated from the RTL declaration (ports/parameters verbatim); functional prose is the RTL header contract.

## 1. Module Overview

Paired ADD numeric boundary, C3 M1B44. The caller supplies two already joined S32 operands in common output units. This module does not perform RNE, ReLU, pairing, provenance or lease checks. Lane0 occupies the least-significant input/output slices and mask bits. Input ACK0 has earliest output ACK1; an old output ACK may share an edge with the next input ACK. Common synchronous reset clears validity only.

## 2. Parameters

None.

## 3. Ports

| Name | Direction | Width | Reset Value | Description |
|---|---|---|---|---|
| `clk` | input | `1` | — | System clock rising-edge reference. |
| `rst_n` | input | `1` | — | Synchronous active-low reset. |
| `in_valid` | input | `1` | — | Input transfer valid indicator (valid/ready handshake). |
| `in_ready` | output | `1` | 0 | Input transfer backpressure ready indicator (valid/ready handshake). |
| `in_a` | input | `[383:0]` | — | Input stream — operand/port A (input (width `[383:0]`)). |
| `in_b` | input | `[383:0]` | — | Input stream — operand/port B (input (width `[383:0]`)). |
| `in_lane_mask` | input | `[11:0]` | — | Input stream — lane, lane or byte bitmask (input (width `[11:0]`)). |
| `in_error_a` | input | `[11:0]` | — | Input stream — per-lane or transaction error flag(s), operand/port A (input (width `[11:0]`)). |
| `in_error_b` | input | `[11:0]` | — | Input stream — per-lane or transaction error flag(s), operand/port B (input (width `[11:0]`)). |
| `in_tag` | input | `[31:0]` | — | Input stream — transaction correlation tag (input (width `[31:0]`)). |
| `out_valid` | output | `1` | 0 | Output transfer valid indicator (valid/ready handshake). |
| `out_ready` | input | `1` | — | Downstream ready acceptance indicator for output transfers. |
| `out_value` | output | `[95:0]` | — (not assigned in reset branch) | Output stream — packed INT8 output value slice(s) (output (width `[95:0]`)). |
| `out_lane_mask` | output | `[11:0]` | — (not assigned in reset branch) | Output stream — lane, lane or byte bitmask (output (width `[11:0]`)). |
| `out_error` | output | `[11:0]` | — (not assigned in reset branch) | Output stream — per-lane or transaction error flag(s) (output (width `[11:0]`)). |
| `out_saturated` | output | `[11:0]` | — (not assigned in reset branch) | Output stream — per-lane INT8 saturation flag(s) (output (width `[11:0]`)). |
| `out_tag` | output | `[31:0]` | — (not assigned in reset branch) | Output stream — transaction correlation tag (output (width `[31:0]`)). |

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

Latency: 1 cycle (A4, A6.5).

Clock domain: single `clk` rising edge. No internal CDC.

## 7. Functional Description

Paired ADD numeric boundary, C3 M1B44. The caller supplies two already joined S32 operands in common output units. This module does not perform RNE, ReLU, pairing, provenance or lease checks. Lane0 occupies the least-significant input/output slices and mask bits. Input ACK0 has earliest output ACK1; an old output ACK may share an edge with the next input ACK. Common synchronous reset clears validity only.

Elaborated behaviour is the RTL itself; the unit TB (Phases 2–6) checks it against the specification §A4, A6.5 and the Python/contract oracles where they exist.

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
eits_add_vector u_eits_add_vector (
    .clk (/* input 1 */),
    .rst_n (/* input 1 */),
    .in_valid (/* input 1 */),
    .in_ready (/* output 1 */),
    .in_a (/* input [383:0] */),
    .in_b (/* input [383:0] */),
    .in_lane_mask (/* input [11:0] */),
    .in_error_a (/* input [11:0] */),
    .in_error_b (/* input [11:0] */),
    .in_tag (/* input [31:0] */),
    .out_valid (/* output 1 */),
    .out_ready (/* input 1 */),
    .out_value (/* output [95:0] */),
    .out_lane_mask (/* output [11:0] */),
    .out_error (/* output [11:0] */),
    .out_saturated (/* output [11:0] */),
    .out_tag (/* output [31:0] */)
);
```

