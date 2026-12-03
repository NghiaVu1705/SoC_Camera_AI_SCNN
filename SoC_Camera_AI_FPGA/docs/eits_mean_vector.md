# eits_mean_vector

Source: `hardware/fpga/rtl/eits_mean_vector.v` (lines 13–236). Specification: `docs/Specification.md` §A4, A6.5. Generated from the RTL declaration (ports/parameters verbatim); functional prose is the RTL header contract.

## 1. Module Overview

C3 M1B60: twelve-lane positive half-up mean36/mean2 stream boundary. Lane0 occupies the least-significant slices. Tags are opaque references; the caller owns full provenance, exact graph masks and output reservations. One accumulator, one biased-sum stage and one output: three group credits. Last input ACK L -> registered quotient L+1 -> earliest output ACK L+2. No source/state RAM, gather, DMA, frame commit or lease release is provided. guard_failed is registered reset-only F; guard_kill is current final K. Candidate observations/capacity never depend on K. out_ready is raw reserved capacity, never current-K gated. Parent observes packet/local sticky faults and candidate errors, NOT the combined fault output. K freezes all records;

## 2. Parameters

None.

## 3. Ports

| Name | Direction | Width | Reset Value | Description |
|---|---|---|---|---|
| `clk` | input | `1` | — | System clock rising-edge reference. |
| `rst_n` | input | `1` | — | Synchronous active-low reset. |
| `guard_failed` | input | `1` | — | Registered global guard failure flag (F); stops private execution on subsequent cycles. |
| `guard_kill` | input | `1` | — | Combinational global guard kill signal (K); suppresses side effects on the current cycle. |
| `in_valid` | input | `1` | — | Input transfer valid indicator (valid/ready handshake). |
| `in_ready` | output | `1` | — (not assigned in reset branch) | Input transfer backpressure ready indicator (valid/ready handshake). |
| `in_kind` | input | `[1:0]` | — | Input stream — operation or tensor kind selector (input (width `[1:0]`)). |
| `in_first` | input | `1` | — | Input stream — asserted on the first K-reduction beat of an accumulator group (input). |
| `in_last` | input | `1` | — | Input stream — asserted on the final K-reduction beat of an accumulator group (input). |
| `in_sample_index` | input | `[5:0]` | — | Input stream — sample, index (input (width `[5:0]`)). |
| `in_value` | input | `[95:0]` | — | Input stream — packed INT8 output value slice(s) (input (width `[95:0]`)). |
| `in_lane_mask` | input | `[11:0]` | — | Input stream — lane, lane or byte bitmask (input (width `[11:0]`)). |
| `in_source_error` | input | `[11:0]` | — | Input stream — source, per-lane or transaction error flag(s) (input (width `[11:0]`)). |
| `in_tag` | input | `[31:0]` | — | Input stream — transaction correlation tag (input (width `[31:0]`)). |
| `out_valid` | output | `1` | 0 | Output transfer valid indicator (valid/ready handshake). |
| `out_ready` | input | `1` | — | Downstream ready acceptance indicator for output transfers. |
| `out_kind` | output | `[1:0]` | — (not assigned in reset branch) | Output stream — operation or tensor kind selector (output (width `[1:0]`)). |
| `out_value` | output | `[95:0]` | — (not assigned in reset branch) | Output stream — packed INT8 output value slice(s) (output (width `[95:0]`)). |
| `out_lane_mask` | output | `[11:0]` | — (not assigned in reset branch) | Output stream — lane, lane or byte bitmask (output (width `[11:0]`)). |
| `out_error` | output | `[11:0]` | — (not assigned in reset branch) | Output stream — per-lane or transaction error flag(s) (output (width `[11:0]`)). |
| `out_tag` | output | `[31:0]` | — (not assigned in reset branch) | Output stream — transaction correlation tag (output (width `[31:0]`)). |
| `out_count` | output | `[5:0]` | — (not assigned in reset branch) | Output stream — element/cycle/beat count (output (width `[5:0]`)). |
| `candidate_in_ready` | output | `1` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — in, handshake ready backpressure indicator (output). |
| `candidate_out_valid` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — out, handshake valid qualifier (output). |
| `credits_used` | output | `[1:0]` | 0 | Credits, used (output (width `[1:0]`)). |
| `empty` | output | `1` | 0 | FIFO/queue empty status flag (output). |
| `fault` | output | `1` | — (not assigned in reset branch) | Sticky module fault indicator asserted upon contract, protocol, or arithmetic violation. |
| `packet_fault_now` | output | `1` | — (not assigned in reset branch) | Packet, fault, now (output). |
| `local_fault_sticky` | output | `1` | 0 | Local, fault, sticky (output). |
| `diagnostic_valid` | output | `1` | 0 | Latched diagnostic snapshot for handshake valid qualifier (output). |
| `diagnostic_code` | output | `[7:0]` | 8'd0 | Latched diagnostic snapshot for code (output (width `[7:0]`)). |
| `diagnostic_tag` | output | `[31:0]` | 32'd0 | Latched diagnostic snapshot for transaction correlation tag (output (width `[31:0]`)). |
| `diagnostic_expected_tag` | output | `[31:0]` | 32'd0 | Latched diagnostic snapshot for expected, transaction correlation tag (output (width `[31:0]`)). |
| `diagnostic_sample_index` | output | `[5:0]` | 6'd0 | Latched diagnostic snapshot for sample, index (output (width `[5:0]`)). |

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

Latency: 3 cycles (A4, A6.5).

Clock domain: single `clk` rising edge. No internal CDC.

## 7. Functional Description

C3 M1B60: twelve-lane positive half-up mean36/mean2 stream boundary. Lane0 occupies the least-significant slices. Tags are opaque references; the caller owns full provenance, exact graph masks and output reservations. One accumulator, one biased-sum stage and one output: three group credits. Last input ACK L -> registered quotient L+1 -> earliest output ACK L+2. No source/state RAM, gather, DMA, frame commit or lease release is provided. guard_failed is registered reset-only F; guard_kill is current final K. Candidate observations/capacity never depend on K. out_ready is raw reserved capacity, never current-K gated. Parent observes packet/local sticky faults and candidate errors, NOT the combined fault output. K freezes all records;

Elaborated behaviour is the RTL itself; the unit TB (Phases 2–6) checks it against the specification §A4, A6.5 and the Python/contract oracles where they exist.

## 8. Algorithm / FSM

State/phase constants extracted from the RTL localparams:

`KIND_MEAN36`, `KIND_MEAN2`

Transitions are implemented in the clocked `case`/`if` chain on the state/phase register; the Phase 1 review checked the transition list against the specification diagram (see `reports/rtl_dv_20261109/PHASE1.md`).

## 9. Register Map

Not applicable: this module has no CPU-accessible bus/CSR registers.

## 10. Usage Constraints

- Standard valid/ready stability applies where a handshake pair is listed in §4.
- Guarded blocks: `guard_failed` (F) is registered and stops private work on the next cycle; `guard_kill` (K) is combinationally final and only blocks current-cycle side effects. `candidate_*` outputs are the raw pre-kill view (spec A4.1).
- Common reset must be applied after external DMA/CDC quarantine; payload is not cleared by reset.

## 11. Instantiation Template

```verilog
eits_mean_vector u_eits_mean_vector (
    .clk (/* input 1 */),
    .rst_n (/* input 1 */),
    .guard_failed (/* input 1 */),
    .guard_kill (/* input 1 */),
    .in_valid (/* input 1 */),
    .in_ready (/* output 1 */),
    .in_kind (/* input [1:0] */),
    .in_first (/* input 1 */),
    .in_last (/* input 1 */),
    .in_sample_index (/* input [5:0] */),
    .in_value (/* input [95:0] */),
    .in_lane_mask (/* input [11:0] */),
    .in_source_error (/* input [11:0] */),
    .in_tag (/* input [31:0] */),
    .out_valid (/* output 1 */),
    .out_ready (/* input 1 */),
    .out_kind (/* output [1:0] */),
    .out_value (/* output [95:0] */),
    .out_lane_mask (/* output [11:0] */),
    .out_error (/* output [11:0] */),
    .out_tag (/* output [31:0] */),
    .out_count (/* output [5:0] */),
    .candidate_in_ready (/* output 1 */),
    .candidate_out_valid (/* output 1 */),
    .credits_used (/* output [1:0] */),
    .empty (/* output 1 */),
    .fault (/* output 1 */),
    .packet_fault_now (/* output 1 */),
    .local_fault_sticky (/* output 1 */),
    .diagnostic_valid (/* output 1 */),
    .diagnostic_code (/* output [7:0] */),
    .diagnostic_tag (/* output [31:0] */),
    .diagnostic_expected_tag (/* output [31:0] */),
    .diagnostic_sample_index (/* output [5:0] */)
);
```

