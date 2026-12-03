# eits_lif_state_store

Source: `hardware/fpga/rtl/eits_lif_state_store.v` (lines 54–206). Specification: `docs/Specification.md` §A3.2, A5.7. Generated from the RTL declaration (ports/parameters verbatim); functional prose is the RTL header contract.

## 1. Module Overview

Canonical hardware reference; frozen for the software model and demo. C3 M1B12 candidate: one transactional 64 x 960 x S16 LIF state map. This is storage/ownership only; it does not compute LIF, thresholds, scales, spikes, RNE, result completion, frame timing, or a physical/MMIO ABI. Commands: 0 BEGIN, 1 COMMIT, 2 ABORT, 3 INVALIDATE. cmd_tag is a per-command reply correlation token. COMMIT owner is the BEGIN epoch/frame pair, not cmd_tag. ABORT/INVALIDATE ignore epoch/frame and unconditionally cancel. force_cold affects BEGIN only. The one elastic command reply retains its op/tag/error/warm fields until ACK, including a diagnostic after a fault. Error codes: 0 success, 1 BEGIN while active, 2 nonincreasing same-epoch

## 2. Parameters

None.

## 3. Ports

| Name | Direction | Width | Reset Value | Description |
|---|---|---|---|---|
| `clk` | input | `1` | — | System clock rising-edge reference. |
| `rst_n` | input | `1` | — | Synchronous active-low reset. |
| `cmd_valid` | input | `1` | — | Command interface: handshake valid qualifier (input). |
| `cmd_ready` | output | `1` | — (not assigned in reset branch) | Command interface: handshake ready backpressure indicator (output). |
| `cmd_op` | input | `[1:0]` | — | Command interface: op (input (width `[1:0]`)). |
| `cmd_tag` | input | `[31:0]` | — | Command interface: transaction correlation tag (input (width `[31:0]`)). |
| `cmd_epoch` | input | `[31:0]` | — | Command interface: epoch (input (width `[31:0]`)). |
| `cmd_frame` | input | `[63:0]` | — | Command interface: frame (input (width `[63:0]`)). |
| `cmd_force_cold` | input | `1` | — | Command interface: force, cold (input). |
| `cmd_reply_valid` | output | `1` | 0 | Command interface: reply, handshake valid qualifier (output). |
| `cmd_reply_ready` | input | `1` | — | Command interface: reply, handshake ready backpressure indicator (input). |
| `cmd_reply_op` | output | `[1:0]` | — (not assigned in reset branch) | Command interface: reply, op (output (width `[1:0]`)). |
| `cmd_reply_tag` | output | `[31:0]` | — (not assigned in reset branch) | Command interface: reply, transaction correlation tag (output (width `[31:0]`)). |
| `cmd_reply_error` | output | `[2:0]` | — (not assigned in reset branch) | Command interface: reply, per-lane or transaction error flag(s) (output (width `[2:0]`)). |
| `cmd_reply_warm` | output | `1` | — (not assigned in reset branch) | Command interface: reply, warm (output). |
| `req_valid` | input | `1` | — | Request channel: handshake valid qualifier (input). |
| `req_ready` | output | `1` | — (not assigned in reset branch) | Request channel: handshake ready backpressure indicator (output). |
| `req_group` | input | `[2:0]` | — | Request channel: group (input (width `[2:0]`)). |
| `req_pixel` | input | `[9:0]` | — | Request channel: pixel (input (width `[9:0]`)). |
| `req_tag` | input | `[31:0]` | — | Request channel: transaction correlation tag (input (width `[31:0]`)). |
| `old_valid` | output | `1` | — (not assigned in reset branch) | Previous/evicted state snapshot: handshake valid qualifier (output). |
| `old_ready` | input | `1` | — | Previous/evicted state snapshot: handshake ready backpressure indicator (input). |
| `old_state` | output | `[191:0]` | — (not assigned in reset branch) | Previous/evicted state snapshot: state (output (width `[191:0]`)). |
| `old_group` | output | `[2:0]` | — (not assigned in reset branch) | Previous/evicted state snapshot: group (output (width `[2:0]`)). |
| `old_pixel` | output | `[9:0]` | — (not assigned in reset branch) | Previous/evicted state snapshot: pixel (output (width `[9:0]`)). |
| `old_tag` | output | `[31:0]` | — (not assigned in reset branch) | Previous/evicted state snapshot: transaction correlation tag (output (width `[31:0]`)). |
| `old_tail_mask` | output | `[11:0]` | — (not assigned in reset branch) | Previous/evicted state snapshot: partial-tail lane indicator for incomplete last group, lane or byte bitmask (output (width `[11:0]`)). |
| `old_state_valid` | output | `1` | 0 | Previous/evicted state snapshot: state, handshake valid qualifier (output). |
| `update_valid` | input | `1` | — | State/ledger update signal: handshake valid qualifier (input). |
| `update_ready` | output | `1` | — (not assigned in reset branch) | State/ledger update signal: handshake ready backpressure indicator (output). |
| `update_state` | input | `[191:0]` | — | State/ledger update signal: state (input (width `[191:0]`)). |
| `update_tag` | input | `[31:0]` | — | State/ledger update signal: transaction correlation tag (input (width `[31:0]`)). |
| `update_error` | input | `[11:0]` | — | State/ledger update signal: per-lane or transaction error flag(s) (input (width `[11:0]`)). |
| `global_state_valid` | output | `1` | 0 | Global tile/pixel coordinate index, state, handshake valid qualifier (output). |
| `transaction_active` | output | `1` | 0 | Transaction, active (output). |
| `transaction_warm` | output | `1` | 0 | Transaction, warm (output). |
| `completed_vectors` | output | `[12:0]` | 13'd0 | Completed, vectortors (output (width `[12:0]`)). |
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

Canonical hardware reference; frozen for the software model and demo. C3 M1B12 candidate: one transactional 64 x 960 x S16 LIF state map. This is storage/ownership only; it does not compute LIF, thresholds, scales, spikes, RNE, result completion, frame timing, or a physical/MMIO ABI. Commands: 0 BEGIN, 1 COMMIT, 2 ABORT, 3 INVALIDATE. cmd_tag is a per-command reply correlation token. COMMIT owner is the BEGIN epoch/frame pair, not cmd_tag. ABORT/INVALIDATE ignore epoch/frame and unconditionally cancel. force_cold affects BEGIN only. The one elastic command reply retains its op/tag/error/warm fields until ACK, including a diagnostic after a fault. Error codes: 0 success, 1 BEGIN while active, 2 nonincreasing same-epoch

Elaborated behaviour is the RTL itself; the unit TB (Phases 2–6) checks it against the specification §A3.2, A5.7 and the Python/contract oracles where they exist.

## 8. Algorithm / FSM

State/phase constants extracted from the RTL localparams:

`OP_BEGIN`, `OP_COMMIT`, `OP_ABORT`, `OP_INVALIDATE`, `ERR_NONE`, `ERR_BEGIN_ACTIVE`, `ERR_BEGIN_IDENTITY`, `ERR_NO_OWNER`, `ERR_OWNER`, `ERR_INCOMPLETE`, `PH_READ`, `PH_PENDING`, `PH_REPLY`, `PH_UPDATE`

Transitions are implemented in the clocked `case`/`if` chain on the state/phase register; the Phase 1 review checked the transition list against the specification diagram (see `reports/rtl_dv_20261109/PHASE1.md`).

## 9. Register Map

Not applicable: this module has no CPU-accessible bus/CSR registers.

## 10. Usage Constraints

- Standard valid/ready stability applies where a handshake pair is listed in §4.
- Guarded blocks: `guard_failed` (F) is registered and stops private work on the next cycle; `guard_kill` (K) is combinationally final and only blocks current-cycle side effects. `candidate_*` outputs are the raw pre-kill view (spec A4.1).
- Common reset must be applied after external DMA/CDC quarantine; payload is not cleared by reset.

## 11. Instantiation Template

```verilog
eits_lif_state_store u_eits_lif_state_store (
    .clk (/* input 1 */),
    .rst_n (/* input 1 */),
    .cmd_valid (/* input 1 */),
    .cmd_ready (/* output 1 */),
    .cmd_op (/* input [1:0] */),
    .cmd_tag (/* input [31:0] */),
    .cmd_epoch (/* input [31:0] */),
    .cmd_frame (/* input [63:0] */),
    .cmd_force_cold (/* input 1 */),
    .cmd_reply_valid (/* output 1 */),
    .cmd_reply_ready (/* input 1 */),
    .cmd_reply_op (/* output [1:0] */),
    .cmd_reply_tag (/* output [31:0] */),
    .cmd_reply_error (/* output [2:0] */),
    .cmd_reply_warm (/* output 1 */),
    .req_valid (/* input 1 */),
    .req_ready (/* output 1 */),
    .req_group (/* input [2:0] */),
    .req_pixel (/* input [9:0] */),
    .req_tag (/* input [31:0] */),
    .old_valid (/* output 1 */),
    .old_ready (/* input 1 */),
    .old_state (/* output [191:0] */),
    .old_group (/* output [2:0] */),
    .old_pixel (/* output [9:0] */),
    .old_tag (/* output [31:0] */),
    .old_tail_mask (/* output [11:0] */),
    .old_state_valid (/* output 1 */),
    .update_valid (/* input 1 */),
    .update_ready (/* output 1 */),
    .update_state (/* input [191:0] */),
    .update_tag (/* input [31:0] */),
    .update_error (/* input [11:0] */),
    .global_state_valid (/* output 1 */),
    .transaction_active (/* output 1 */),
    .transaction_warm (/* output 1 */),
    .completed_vectors (/* output [12:0] */),
    .fault (/* output 1 */)
);
```

