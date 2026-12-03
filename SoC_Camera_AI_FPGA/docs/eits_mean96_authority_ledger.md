# eits_mean96_authority_ledger

Source: `hardware/fpga/rtl/eits_mean96_authority_ledger.v` (lines 8–1309). Specification: `docs/Specification.md` §A8.2. Generated from the RTL declaration (ports/parameters verbatim); functional prose is the RTL header contract.

## 1. Module Overview

C15B10: unlinked LOCAL_LEDGER_ONLY metadata/reservation/custody ledger. Public contract: docs/contracts.md [532482:562983], SHA256 2f7b59f41f0ca57c46cc6a5a70fcd87a56455ef44f649ea6cbf5d8d745f1e40a. Catalogue has exactly zero entries. No authority resolver, physical allocator, persistent namespace, genuine-event bridge, memory, mean or numeric pipeline. Inputs are observations/declarations, not proof of their hardware origin. 74 ordered ports: input20/32030 bits, output54/54498 bits. No parameters.

## 2. Parameters

None.

## 3. Ports

| Name | Direction | Width | Reset Value | Description |
|---|---|---|---|---|
| `clk` | input | `1` | — | System clock rising-edge reference. |
| `rst_n` | input | `1` | — | Synchronous active-low reset. |
| `ledger_cold_reset_n` | input | `1` | — | Ledger, cold, reset, n (input). |
| `guard_failed` | input | `1` | — | Registered global guard failure flag (F); stops private execution on subsequent cycles. |
| `guard_kill` | input | `1` | — | Combinational global guard kill signal (K); suppresses side effects on the current cycle. |
| `reserve_valid` | input | `1` | — | Reserve, handshake valid qualifier (input). |
| `reserve_begin` | input | `[2279:0]` | — | Reserve, single-cycle start-of-transaction pulse (input (width `[2279:0]`)). |
| `reserve_candidate_ready` | output | `1` | 0 | Reserve, candidate, handshake ready backpressure indicator (output). |
| `reserve_ready` | output | `1` | 0 | Reserve, handshake ready backpressure indicator (output). |
| `next_registry_ref` | output | `[63:0]` | 64'd1 | Next, registry, ref (output (width `[63:0]`)). |
| `namespace_exhausted` | output | `1` | 0 | Namespace, exhausted (output). |
| `raw_presented` | input | `[9739:0]` | — | Unmasked raw storage/interface signal for presented (input (width `[9739:0]`)). |
| `ap_sample_now` | input | `[9311:0]` | — | Ap, sample, now (input (width `[9311:0]`)). |
| `final_qualification` | input | `1` | — | Final, qualification (input). |
| `ref_observations` | input | `[4403:0]` | — | Ref, observations (input (width `[4403:0]`)). |
| `ref_candidate_ready` | output | `[5:0]` | — (not assigned in reset branch) | Ref, candidate, handshake ready backpressure indicator (output (width `[5:0]`)). |
| `head_bind_valid` | input | `1` | — | Head, bind, handshake valid qualifier (input). |
| `head_bind_record` | input | `[2500:0]` | — | Head, bind, record (input (width `[2500:0]`)). |
| `head_bind_candidate_ready` | output | `1` | 0 | Head, bind, candidate, handshake ready backpressure indicator (output). |
| `head_bind_ready` | output | `1` | 0 | Head, bind, handshake ready backpressure indicator (output). |
| `head_observation` | input | `[1499:0]` | — | Head, observation (input (width `[1499:0]`)). |
| `head_event_candidate_ready` | output | `1` | — (not assigned in reset branch) | Head, event, candidate, handshake ready backpressure indicator (output). |
| `publication_valid` | input | `1` | — | Metadata publication channel: handshake valid qualifier (input). |
| `result_valid` | input | `1` | — | Result, handshake valid qualifier (input). |
| `publication_candidate_ready` | output | `1` | 0 | Metadata publication channel: candidate, handshake ready backpressure indicator (output). |
| `publication_ready` | output | `1` | 0 | Metadata publication channel: handshake ready backpressure indicator (output). |
| `result_candidate_ready` | output | `1` | 0 | Result, candidate, handshake ready backpressure indicator (output). |
| `result_ready` | output | `1` | 0 | Result, handshake ready backpressure indicator (output). |
| `published_valid` | output | `1` | 0 | Published, handshake valid qualifier (output). |
| `published_record` | output | `[1984:0]` | — (not assigned in reset branch) | Published, record (output (width `[1984:0]`)). |
| `caller_result_candidate_valid` | output | `1` | 0 | Caller, result, candidate, handshake valid qualifier (output). |
| `caller_result_valid` | output | `1` | 0 | Caller, result, handshake valid qualifier (output). |
| `caller_result_record` | output | `[2285:0]` | — (not assigned in reset branch) | Caller, result, record (output (width `[2285:0]`)). |
| `caller_result_ready` | input | `1` | — | Caller, result, handshake ready backpressure indicator (input). |
| `retire_valid` | input | `1` | — | Transaction retirement signal: handshake valid qualifier (input). |
| `retire_begin` | input | `[2279:0]` | — | Transaction retirement signal: single-cycle start-of-transaction pulse (input (width `[2279:0]`)). |
| `retire_candidate_ready` | output | `1` | 0 | Transaction retirement signal: candidate, handshake ready backpressure indicator (output). |
| `retire_ready` | output | `1` | 0 | Transaction retirement signal: handshake ready backpressure indicator (output). |
| `retire_reply_candidate_valid` | output | `1` | 0 | Transaction retirement signal: reply, candidate, handshake valid qualifier (output). |
| `retire_reply_valid` | output | `1` | 0 | Transaction retirement signal: reply, handshake valid qualifier (output). |
| `retire_reply_record` | output | `[2283:0]` | — (not assigned in reset branch) | Transaction retirement signal: reply, record (output (width `[2283:0]`)). |
| `retire_reply_ready` | input | `1` | — | Transaction retirement signal: reply, handshake ready backpressure indicator (input). |
| `contribution_valid` | output | `1` | 0 | Contribution, handshake valid qualifier (output). |
| `contribution_record` | output | `[2353:0]` | 0 | Contribution, record (output (width `[2353:0]`)). |
| `phase` | output | `[3:0]` | 0 | Current internal FSM phase encoding (output (width `[3:0]`)). |
| `head_phase` | output | `[2:0]` | 7 | Head, current internal FSM phase encoding (output (width `[2:0]`)). |
| `local_W` | output | `1` | — (not assigned in reset branch) | Local, W (output). |
| `local_O` | output | `1` | — (not assigned in reset branch) | Local, O (output). |
| `local_sticky` | output | `1` | 0 | Local, sticky (output). |
| `failed` | output | `1` | 0 | Registered failure latch (output). |
| `kill_request` | output | `1` | 0 | Combinational kill suppress signal, requestuest (output). |
| `diagnostic_valid` | output | `1` | — (not assigned in reset branch) | Latched diagnostic snapshot for handshake valid qualifier (output). |
| `diagnostic_header` | output | `[28:0]` | — (not assigned in reset branch) | Latched diagnostic snapshot for header (output (width `[28:0]`)). |
| `diagnostic_packet` | output | `[2623:0]` | — (not assigned in reset branch) | Latched diagnostic snapshot for packet (output (width `[2623:0]`)). |
| `diagnostic_previous` | output | `[15216:0]` | — (not assigned in reset branch) | Latched diagnostic snapshot for previous (output (width `[15216:0]`)). |
| `diagnostic_owner_begin` | output | `[2279:0]` | — (not assigned in reset branch) | Latched diagnostic snapshot for owner, single-cycle start-of-transaction pulse (output (width `[2279:0]`)). |
| `retention_valid` | output | `1` | 0 | Cross-frame state retention control/status: handshake valid qualifier (output). |
| `retention_begin` | output | `[2279:0]` | — (not assigned in reset branch) | Cross-frame state retention control/status: single-cycle start-of-transaction pulse (output (width `[2279:0]`)). |
| `retention_head_binding` | output | `[2500:0]` | — (not assigned in reset branch) | Cross-frame state retention control/status: head, binding (output (width `[2500:0]`)). |
| `retention_ref_valid` | output | `[11:0]` | — (not assigned in reset branch) | Cross-frame state retention control/status: ref, handshake valid qualifier (output (width `[11:0]`)). |
| `retention_refs` | output | `[4379:0]` | — (not assigned in reset branch) | Cross-frame state retention control/status: refs (output (width `[4379:0]`)). |
| `retention_written_mask` | output | `[95:0]` | 96'd0 | Cross-frame state retention control/status: written, lane or byte bitmask (output (width `[95:0]`)). |
| `retention_counters` | output | `[77:0]` | 10'd0 | Cross-frame state retention control/status: counters (output (width `[77:0]`)). |
| `retention_snapshot` | output | `[15216:0]` | — (not assigned in reset branch) | Cross-frame state retention control/status: snapshot (output (width `[15216:0]`)). |
| `retention_dense_valid` | output | `1` | — (not assigned in reset branch) | Cross-frame state retention control/status: dense, handshake valid qualifier (output). |
| `retention_dense_ticket` | output | `[384:0]` | — (not assigned in reset branch) | Cross-frame state retention control/status: dense, ticket (output (width `[384:0]`)). |
| `retention_mean_valid` | output | `1` | — (not assigned in reset branch) | Cross-frame state retention control/status: mean, handshake valid qualifier (output). |
| `retention_mean_ticket` | output | `[214:0]` | — (not assigned in reset branch) | Cross-frame state retention control/status: mean, ticket (output (width `[214:0]`)). |
| `retention_scatter_valid` | output | `1` | — (not assigned in reset branch) | Cross-frame state retention control/status: scatter, handshake valid qualifier (output). |
| `retention_scatter_record` | output | `[159:0]` | — (not assigned in reset branch) | Cross-frame state retention control/status: scatter, record (output (width `[159:0]`)). |
| `retention_phase` | output | `[3:0]` | 0 | Cross-frame state retention control/status: current internal FSM phase encoding (output (width `[3:0]`)). |
| `retention_head_phase` | output | `[2:0]` | 7 | Cross-frame state retention control/status: head, current internal FSM phase encoding (output (width `[2:0]`)). |
| `history_unknown` | output | `1` | 1'b1 | History, unknown (output). |
| `quarantine_mask` | output | `[1:0]` | 1'b1 | Quarantine, lane or byte bitmask (output (width `[1:0]`)). |

## 4. Interface Protocol

Primary handshake: `reserve_valid` / `reserve_ready`. A transfer occurs on a rising edge where both are high. The payload must remain stable while valid is high and ready is low. Internal `candidate_*` handshakes are the raw pre-kill view (spec A4.1) and may be consumed on the cycle kill is asserted; public `valid`/`ready` are gated by the block's private-run/kill logic and must not be driven from current-K feedback.

Example transaction (standard valid/ready):

| Cycle | `reserve_valid` | `reserve_ready` | Event |
|---:|---|---|---|
| 0 | 0 | 1 | no transfer |
| 1 | 1 | 0 | payload presented, stalled; payload must hold |
| 2 | 1 | 1 | transfer accepted at this rising edge |
| 3 | 0 | 1 | source may deassert valid |

## 5. Reset Behavior

Control resets synchronously on the common `rst_n`; the ledger has its own `ledger_cold_reset_n` branch (spec A8.2). `history_q` is set to 1 and `quarantine_q` to 2'b11 only in that branch, which makes `contribution_valid` permanently 0 (fail-closed by design).

Reset clears protocol/control state only; payload registers and native RAM payloads are not cleared. Outputs not assigned in the reset branch have no defined reset value (column §3).

## 6. Timing Characteristics

Latency/throughput are defined by the implemented pipeline and FSM; the unit TB records the measured value in `reports/rtl_dv_20261109/EVIDENCE.md`. No latency number is asserted here without a measurement.

Clock domain: single `clk` rising edge. No internal CDC.

## 7. Functional Description

C15B10: unlinked LOCAL_LEDGER_ONLY metadata/reservation/custody ledger. Public contract: docs/contracts.md [532482:562983], SHA256 2f7b59f41f0ca57c46cc6a5a70fcd87a56455ef44f649ea6cbf5d8d745f1e40a. Catalogue has exactly zero entries. No authority resolver, physical allocator, persistent namespace, genuine-event bridge, memory, mean or numeric pipeline. Inputs are observations/declarations, not proof of their hardware origin. 74 ordered ports: input20/32030 bits, output54/54498 bits. No parameters.

Elaborated behaviour is the RTL itself; the unit TB (Phases 2–6) checks it against the specification §A8.2 and the Python/contract oracles where they exist.

## 8. Algorithm / FSM

State/phase constants extracted from the RTL localparams:

`EMPTY`, `RESERVED`, `ACTIVE`, `PUBLISHED`, `RESULT_PENDING`, `HANDED_OFF`, `RETIRE_WAIT`, `CHECK_FINAL`, `QUARANTINED`, `H_SEAL`, `H_DREQ`, `H_DRSP`, `H_BACKEND`, `H_RETIRE`, `H_RELEASE`, `H_CLOSED`, `H_UNBOUND`

Transitions are implemented in the clocked `case`/`if` chain on the state/phase register; the Phase 1 review checked the transition list against the specification diagram (see `reports/rtl_dv_20261109/PHASE1.md`).

## 9. Register Map

Not applicable: this module has no CPU-accessible bus/CSR registers.

## 10. Usage Constraints

- Standard valid/ready stability applies where a handshake pair is listed in §4.
- Guarded blocks: `guard_failed` (F) is registered and stops private work on the next cycle; `guard_kill` (K) is combinationally final and only blocks current-cycle side effects. `candidate_*` outputs are the raw pre-kill view (spec A4.1).
- Common reset must be applied after external DMA/CDC quarantine; payload is not cleared by reset.
- Fail-closed: after `ledger_cold_reset_n` history is unknown and quarantine mask is 2'b11, so `contribution_valid` is 0 until an owner-defined evidence source exists (owner decision Q6).

## 11. Instantiation Template

```verilog
eits_mean96_authority_ledger u_eits_mean96_authority_ledger (
    .clk (/* input 1 */),
    .rst_n (/* input 1 */),
    .ledger_cold_reset_n (/* input 1 */),
    .guard_failed (/* input 1 */),
    .guard_kill (/* input 1 */),
    .reserve_valid (/* input 1 */),
    .reserve_begin (/* input [2279:0] */),
    .reserve_candidate_ready (/* output 1 */),
    .reserve_ready (/* output 1 */),
    .next_registry_ref (/* output [63:0] */),
    .namespace_exhausted (/* output 1 */),
    .raw_presented (/* input [9739:0] */),
    .ap_sample_now (/* input [9311:0] */),
    .final_qualification (/* input 1 */),
    .ref_observations (/* input [4403:0] */),
    .ref_candidate_ready (/* output [5:0] */),
    .head_bind_valid (/* input 1 */),
    .head_bind_record (/* input [2500:0] */),
    .head_bind_candidate_ready (/* output 1 */),
    .head_bind_ready (/* output 1 */),
    .head_observation (/* input [1499:0] */),
    .head_event_candidate_ready (/* output 1 */),
    .publication_valid (/* input 1 */),
    .result_valid (/* input 1 */),
    .publication_candidate_ready (/* output 1 */),
    .publication_ready (/* output 1 */),
    .result_candidate_ready (/* output 1 */),
    .result_ready (/* output 1 */),
    .published_valid (/* output 1 */),
    .published_record (/* output [1984:0] */),
    .caller_result_candidate_valid (/* output 1 */),
    .caller_result_valid (/* output 1 */),
    .caller_result_record (/* output [2285:0] */),
    .caller_result_ready (/* input 1 */),
    .retire_valid (/* input 1 */),
    .retire_begin (/* input [2279:0] */),
    .retire_candidate_ready (/* output 1 */),
    .retire_ready (/* output 1 */),
    .retire_reply_candidate_valid (/* output 1 */),
    .retire_reply_valid (/* output 1 */),
    .retire_reply_record (/* output [2283:0] */),
    .retire_reply_ready (/* input 1 */),
    .contribution_valid (/* output 1 */),
    .contribution_record (/* output [2353:0] */),
    .phase (/* output [3:0] */),
    .head_phase (/* output [2:0] */),
    .local_W (/* output 1 */),
    .local_O (/* output 1 */),
    .local_sticky (/* output 1 */),
    .failed (/* output 1 */),
    .kill_request (/* output 1 */),
    .diagnostic_valid (/* output 1 */),
    .diagnostic_header (/* output [28:0] */),
    .diagnostic_packet (/* output [2623:0] */),
    .diagnostic_previous (/* output [15216:0] */),
    .diagnostic_owner_begin (/* output [2279:0] */),
    .retention_valid (/* output 1 */),
    .retention_begin (/* output [2279:0] */),
    .retention_head_binding (/* output [2500:0] */),
    .retention_ref_valid (/* output [11:0] */),
    .retention_refs (/* output [4379:0] */),
    .retention_written_mask (/* output [95:0] */),
    .retention_counters (/* output [77:0] */),
    .retention_snapshot (/* output [15216:0] */),
    .retention_dense_valid (/* output 1 */),
    .retention_dense_ticket (/* output [384:0] */),
    .retention_mean_valid (/* output 1 */),
    .retention_mean_ticket (/* output [214:0] */),
    .retention_scatter_valid (/* output 1 */),
    .retention_scatter_record (/* output [159:0] */),
    .retention_phase (/* output [3:0] */),
    .retention_head_phase (/* output [2:0] */),
    .history_unknown (/* output 1 */),
    .quarantine_mask (/* output [1:0] */)
);
```

