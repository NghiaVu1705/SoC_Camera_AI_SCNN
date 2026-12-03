# eits_mean96_adapter

Source: `hardware/fpga/rtl/eits_mean96_adapter.v` (lines 13–840). Specification: `docs/Specification.md` §A5.12. Generated from the RTL declaration (ports/parameters verbatim); functional prose is the RTL header contract.

## 1. Module Overview

C15B9AP: UNLINKED Mean96 adapter, no production authority publisher. docs/contracts.md [502577:532482], 29905B/164LF, SHA256 a40b193ae916b14cc593b50dd5301ea161ba6477b85642b1a72476811665a86a. First listed fields occupy LS bits. Unit/lane zero is the LS slice. All shared hub/mean/pool inputs must be literal observations of the SAME external instances and common fault domain. No allocator, loaded-coverage, DMA closure, registry membership or reservation is minted by this module. O10 reads OLD PreviousEdge only. Current actual transfers never cause K. Validation holds are not queues: they cannot replay, accept or release work. Reset aborts validity only; the external supervisor retains failed leases,

## 2. Parameters

None.

## 3. Ports

| Name | Direction | Width | Reset Value | Description |
|---|---|---|---|---|
| `clk` | input | `1` | — | System clock rising-edge reference. |
| `rst_n` | input | `1` | — | Synchronous active-low reset. |
| `guard_failed` | input | `1` | — | Registered global guard failure flag (F); stops private execution on subsequent cycles. |
| `guard_kill` | input | `1` | — | Combinational global guard kill signal (K); suppresses side effects on the current cycle. |
| `begin_valid` | input | `1` | — | Single-cycle start-of-transaction pulse, handshake valid qualifier (input). |
| `begin_record` | input | `[2279:0]` | — | Single-cycle start-of-transaction pulse, record (input (width `[2279:0]`)). |
| `candidate_begin_ready` | output | `1` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — single-cycle start-of-transaction pulse, handshake ready backpressure indicator (output). |
| `begin_ready` | output | `1` | — (not assigned in reset branch) | Single-cycle start-of-transaction pulse, handshake ready backpressure indicator (output). |
| `authority_valid` | input | `1` | — | MEAN96 ledger authority record field: handshake valid qualifier (input). |
| `authority_begin` | input | `[2279:0]` | — | MEAN96 ledger authority record field: single-cycle start-of-transaction pulse (input (width `[2279:0]`)). |
| `authority_facts` | input | `[23:0]` | — | MEAN96 ledger authority record field: facts (input (width `[23:0]`)). |
| `pool_lease_active` | input | `[1:0]` | — | Indicates an active job lease owns the storage bank. |
| `pool_loaded` | input | `[1:0]` | — | Indicates the active pool partition has completed loading. |
| `pool_generation` | input | `[127:0]` | — | Epoch/generation identifier bound to the current pool allocation. |
| `hub_ctl_valid` | output | `1` | — (not assigned in reset branch) | Source hub interface: ctl, handshake valid qualifier (output). |
| `hub_ctl_request` | output | `[238:0]` | — (not assigned in reset branch) | Source hub interface: ctl, requestuest (output (width `[238:0]`)). |
| `hub_raw_ctl_ready` | input | `1` | — | Source hub interface: raw, ctl, handshake ready backpressure indicator (input). |
| `hub_actual_ctl_ready` | input | `1` | — | Source hub interface: actual, ctl, handshake ready backpressure indicator (input). |
| `hub_raw_reply_valid` | input | `1` | — | Source hub interface: raw, reply, handshake valid qualifier (input). |
| `hub_actual_reply_valid` | input | `1` | — | Source hub interface: actual, reply, handshake valid qualifier (input). |
| `hub_reply` | input | `[164:0]` | — | Source hub interface: reply (input (width `[164:0]`)). |
| `hub_reply_ready` | output | `1` | — (not assigned in reset branch) | Source hub interface: reply, handshake ready backpressure indicator (output). |
| `hub_dense_valid` | output | `1` | — (not assigned in reset branch) | Source hub interface: dense, handshake valid qualifier (output). |
| `hub_dense_request` | output | `[205:0]` | — (not assigned in reset branch) | Source hub interface: dense, requestuest (output (width `[205:0]`)). |
| `hub_raw_dense_ready` | input | `1` | — | Source hub interface: raw, dense, handshake ready backpressure indicator (input). |
| `hub_actual_dense_ready` | input | `1` | — | Source hub interface: actual, dense, handshake ready backpressure indicator (input). |
| `hub_raw_response_valid` | input | `1` | — | Source hub interface: raw, response, handshake valid qualifier (input). |
| `hub_actual_response_valid` | input | `1` | — | Source hub interface: actual, response, handshake valid qualifier (input). |
| `hub_response` | input | `[306:0]` | — | Source hub interface: response (input (width `[306:0]`)). |
| `hub_response_ready` | output | `1` | — (not assigned in reset branch) | Source hub interface: response, handshake ready backpressure indicator (output). |
| `hub_load_valid` | output | `1` | — (not assigned in reset branch) | Source hub interface: load, handshake valid qualifier (output). |
| `hub_load_pool` | output | `1` | — (not assigned in reset branch) | Source hub interface: load, selected source/weight pool partition index (output). |
| `hub_load_lease` | output | `[63:0]` | — (not assigned in reset branch) | Source hub interface: load, job lease token used for ownership checking (output (width `[63:0]`)). |
| `hub_load_a_ce` | output | `[63:0]` | — (not assigned in reset branch) | Source hub interface: load, operand/port A, BSRAM clock-enable (active high) (output (width `[63:0]`)). |
| `hub_load_a_row` | output | `[639:0]` | — (not assigned in reset branch) | Source hub interface: load, operand/port A, BSRAM word address (row index) (output (width `[639:0]`)). |
| `hub_load_a_be` | output | `[127:0]` | — (not assigned in reset branch) | Source hub interface: load, operand/port A, be (output (width `[127:0]`)). |
| `hub_load_a_data` | output | `[1023:0]` | — (not assigned in reset branch) | Source hub interface: load, operand/port A, payload data word/vector (output (width `[1023:0]`)). |
| `hub_raw_load_ready` | input | `1` | — | Source hub interface: raw, load, handshake ready backpressure indicator (input). |
| `hub_actual_load_ready` | input | `1` | — | Source hub interface: actual, load, handshake ready backpressure indicator (input). |
| `hub_owner_valid` | input | `1` | — | Source hub interface: owner, handshake valid qualifier (input). |
| `hub_owner_record` | input | `[210:0]` | — | Source hub interface: owner, record (input (width `[210:0]`)). |
| `hub_observation` | input | `[173:0]` | — | Source hub interface: observation (input (width `[173:0]`)). |
| `hub_fault_code` | input | `[3:0]` | — | Source hub interface: fault, code (input (width `[3:0]`)). |
| `hub_raw_native` | input | `[2623:0]` | — | Source hub interface: raw, native (input (width `[2623:0]`)). |
| `hub_actual_native` | input | `[4419:0]` | — | Source hub interface: actual, native (input (width `[4419:0]`)). |
| `hub_guard_failed` | output | `1` | 0 | Source hub interface: guard, registered failure latch (output). |
| `hub_guard_kill` | output | `1` | 0 | Source hub interface: guard, combinational kill suppress signal (output). |
| `mean_in_valid` | output | `1` | — (not assigned in reset branch) | Mean-pool vector datapath signal: in, handshake valid qualifier (output). |
| `mean_input` | output | `[161:0]` | — (not assigned in reset branch) | Mean-pool vector datapath signal: input (output (width `[161:0]`)). |
| `mean_raw_in_ready` | input | `1` | — | Mean-pool vector datapath signal: raw, in, handshake ready backpressure indicator (input). |
| `mean_actual_in_ready` | input | `1` | — | Mean-pool vector datapath signal: actual, in, handshake ready backpressure indicator (input). |
| `mean_raw_out_valid` | input | `1` | — | Mean-pool vector datapath signal: raw, out, handshake valid qualifier (input). |
| `mean_actual_out_valid` | input | `1` | — | Mean-pool vector datapath signal: actual, out, handshake valid qualifier (input). |
| `mean_output` | input | `[159:0]` | — | Mean-pool vector datapath signal: output (input (width `[159:0]`)). |
| `mean_out_ready` | output | `1` | — (not assigned in reset branch) | Mean-pool vector datapath signal: out, handshake ready backpressure indicator (output). |
| `mean_credits_used` | input | `[1:0]` | — | Mean-pool vector datapath signal: credits, used (input (width `[1:0]`)). |
| `mean_observation` | input | `[80:0]` | — | Mean-pool vector datapath signal: observation (input (width `[80:0]`)). |
| `mean_guard_failed` | output | `1` | 0 | Mean-pool vector datapath signal: guard, registered failure latch (output). |
| `mean_guard_kill` | output | `1` | 0 | Mean-pool vector datapath signal: guard, combinational kill suppress signal (output). |
| `publication_valid` | output | `1` | — (not assigned in reset branch) | Metadata publication channel: handshake valid qualifier (output). |
| `publication_record` | output | `[1984:0]` | — (not assigned in reset branch) | Metadata publication channel: record (output (width `[1984:0]`)). |
| `publication_reserved_ready` | input | `1` | — | Metadata publication channel: reserved, handshake ready backpressure indicator (input). |
| `candidate_result_valid` | output | `1` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — result, handshake valid qualifier (output). |
| `result_valid` | output | `1` | — (not assigned in reset branch) | Result, handshake valid qualifier (output). |
| `result_record` | output | `[2285:0]` | — (not assigned in reset branch) | Result, record (output (width `[2285:0]`)). |
| `result_reserved_ready` | input | `1` | — | Result, reserved, handshake ready backpressure indicator (input). |
| `owner_present` | output | `1` | 0 | Current ownership/lease state: present (output). |
| `owner_begin` | output | `[2279:0]` | — (not assigned in reset branch) | Current ownership/lease state: single-cycle start-of-transaction pulse (output (width `[2279:0]`)). |
| `written_mask` | output | `[95:0]` | 96'd0 | Written, lane or byte bitmask (output (width `[95:0]`)). |
| `fault` | output | `1` | 0 | Sticky module fault indicator asserted upon contract, protocol, or arithmetic violation. |
| `kill` | output | `1` | 0 | Combinational kill suppress signal (output). |
| `diagnostic_valid` | output | `1` | 0 | Latched diagnostic snapshot for handshake valid qualifier (output). |
| `diagnostic_header` | output | `[24:0]` | 0 | Latched diagnostic snapshot for header (output (width `[24:0]`)). |
| `diagnostic_packet` | output | `[2623:0]` | 0 | Latched diagnostic snapshot for packet (output (width `[2623:0]`)). |
| `diagnostic_previous_edge` | output | `[9311:0]` | 0 | Latched diagnostic snapshot for previous, edge (output (width `[9311:0]`)). |
| `frontend_diagnostic_valid` | output | `1` | 0 | Frontend, diagnostic, handshake valid qualifier (output). |
| `frontend_diagnostic_record` | output | `[3543:0]` | 0 | Frontend, diagnostic, record (output (width `[3543:0]`)). |
| `hub_diagnostic_valid` | output | `1` | 0 | Source hub interface: diagnostic, handshake valid qualifier (output). |
| `hub_diagnostic_record` | output | `[173:0]` | 0 | Source hub interface: diagnostic, record (output (width `[173:0]`)). |
| `mean_diagnostic_valid` | output | `1` | 0 | Mean-pool vector datapath signal: diagnostic, handshake valid qualifier (output). |
| `mean_diagnostic_record` | output | `[80:0]` | 0 | Mean-pool vector datapath signal: diagnostic, record (output (width `[80:0]`)). |

## 4. Interface Protocol

Primary handshake: `begin_valid` / `begin_ready`. A transfer occurs on a rising edge where both are high. The payload must remain stable while valid is high and ready is low. Internal `candidate_*` handshakes are the raw pre-kill view (spec A4.1) and may be consumed on the cycle kill is asserted; public `valid`/`ready` are gated by the block's private-run/kill logic and must not be driven from current-K feedback.

Example transaction (standard valid/ready):

| Cycle | `begin_valid` | `begin_ready` | Event |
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

C15B9AP: UNLINKED Mean96 adapter, no production authority publisher. docs/contracts.md [502577:532482], 29905B/164LF, SHA256 a40b193ae916b14cc593b50dd5301ea161ba6477b85642b1a72476811665a86a. First listed fields occupy LS bits. Unit/lane zero is the LS slice. All shared hub/mean/pool inputs must be literal observations of the SAME external instances and common fault domain. No allocator, loaded-coverage, DMA closure, registry membership or reservation is minted by this module. O10 reads OLD PreviousEdge only. Current actual transfers never cause K. Validation holds are not queues: they cannot replay, accept or release work. Reset aborts validity only; the external supervisor retains failed leases,

Elaborated behaviour is the RTL itself; the unit TB (Phases 2–6) checks it against the specification §A5.12 and the Python/contract oracles where they exist.

## 8. Algorithm / FSM

State/phase constants extracted from the RTL localparams:

`S_BEGIN`, `S_BIND`, `S_START`, `S_GATHER`, `S_MEAN`, `S_STORE`, `S_PUBLICATION`, `S_DONE`, `S_RELEASE`, `S_RESULT`

Transitions are implemented in the clocked `case`/`if` chain on the state/phase register; the Phase 1 review checked the transition list against the specification diagram (see `reports/rtl_dv_20261109/PHASE1.md`).

## 9. Register Map

Not applicable: this module has no CPU-accessible bus/CSR registers.

## 10. Usage Constraints

- Standard valid/ready stability applies where a handshake pair is listed in §4.
- Guarded blocks: `guard_failed` (F) is registered and stops private work on the next cycle; `guard_kill` (K) is combinationally final and only blocks current-cycle side effects. `candidate_*` outputs are the raw pre-kill view (spec A4.1).
- Common reset must be applied after external DMA/CDC quarantine; payload is not cleared by reset.

## 11. Instantiation Template

```verilog
eits_mean96_adapter u_eits_mean96_adapter (
    .clk (/* input 1 */),
    .rst_n (/* input 1 */),
    .guard_failed (/* input 1 */),
    .guard_kill (/* input 1 */),
    .begin_valid (/* input 1 */),
    .begin_record (/* input [2279:0] */),
    .candidate_begin_ready (/* output 1 */),
    .begin_ready (/* output 1 */),
    .authority_valid (/* input 1 */),
    .authority_begin (/* input [2279:0] */),
    .authority_facts (/* input [23:0] */),
    .pool_lease_active (/* input [1:0] */),
    .pool_loaded (/* input [1:0] */),
    .pool_generation (/* input [127:0] */),
    .hub_ctl_valid (/* output 1 */),
    .hub_ctl_request (/* output [238:0] */),
    .hub_raw_ctl_ready (/* input 1 */),
    .hub_actual_ctl_ready (/* input 1 */),
    .hub_raw_reply_valid (/* input 1 */),
    .hub_actual_reply_valid (/* input 1 */),
    .hub_reply (/* input [164:0] */),
    .hub_reply_ready (/* output 1 */),
    .hub_dense_valid (/* output 1 */),
    .hub_dense_request (/* output [205:0] */),
    .hub_raw_dense_ready (/* input 1 */),
    .hub_actual_dense_ready (/* input 1 */),
    .hub_raw_response_valid (/* input 1 */),
    .hub_actual_response_valid (/* input 1 */),
    .hub_response (/* input [306:0] */),
    .hub_response_ready (/* output 1 */),
    .hub_load_valid (/* output 1 */),
    .hub_load_pool (/* output 1 */),
    .hub_load_lease (/* output [63:0] */),
    .hub_load_a_ce (/* output [63:0] */),
    .hub_load_a_row (/* output [639:0] */),
    .hub_load_a_be (/* output [127:0] */),
    .hub_load_a_data (/* output [1023:0] */),
    .hub_raw_load_ready (/* input 1 */),
    .hub_actual_load_ready (/* input 1 */),
    .hub_owner_valid (/* input 1 */),
    .hub_owner_record (/* input [210:0] */),
    .hub_observation (/* input [173:0] */),
    .hub_fault_code (/* input [3:0] */),
    .hub_raw_native (/* input [2623:0] */),
    .hub_actual_native (/* input [4419:0] */),
    .hub_guard_failed (/* output 1 */),
    .hub_guard_kill (/* output 1 */),
    .mean_in_valid (/* output 1 */),
    .mean_input (/* output [161:0] */),
    .mean_raw_in_ready (/* input 1 */),
    .mean_actual_in_ready (/* input 1 */),
    .mean_raw_out_valid (/* input 1 */),
    .mean_actual_out_valid (/* input 1 */),
    .mean_output (/* input [159:0] */),
    .mean_out_ready (/* output 1 */),
    .mean_credits_used (/* input [1:0] */),
    .mean_observation (/* input [80:0] */),
    .mean_guard_failed (/* output 1 */),
    .mean_guard_kill (/* output 1 */),
    .publication_valid (/* output 1 */),
    .publication_record (/* output [1984:0] */),
    .publication_reserved_ready (/* input 1 */),
    .candidate_result_valid (/* output 1 */),
    .result_valid (/* output 1 */),
    .result_record (/* output [2285:0] */),
    .result_reserved_ready (/* input 1 */),
    .owner_present (/* output 1 */),
    .owner_begin (/* output [2279:0] */),
    .written_mask (/* output [95:0] */),
    .fault (/* output 1 */),
    .kill (/* output 1 */),
    .diagnostic_valid (/* output 1 */),
    .diagnostic_header (/* output [24:0] */),
    .diagnostic_packet (/* output [2623:0] */),
    .diagnostic_previous_edge (/* output [9311:0] */),
    .frontend_diagnostic_valid (/* output 1 */),
    .frontend_diagnostic_record (/* output [3543:0] */),
    .hub_diagnostic_valid (/* output 1 */),
    .hub_diagnostic_record (/* output [173:0] */),
    .mean_diagnostic_valid (/* output 1 */),
    .mean_diagnostic_record (/* output [80:0] */)
);
```

