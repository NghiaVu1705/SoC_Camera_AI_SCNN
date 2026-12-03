# eits_spike_store_core

Source: `hardware/fpga/rtl/eits_spike_store_core.v` (lines 9–769). Specification: `docs/Specification.md` §A5.9. Generated from the RTL declaration (ports/parameters verbatim); functional prose is the RTL header contract.

## 1. Module Overview

C3 M1B106 dedicated S1 frame store, native-port-only implementation. One physical 8192-byte owner; 7680 semantic bytes and 512 reserved padding. Logical destination lease != physical bank generation. Parent certificates bind full frame/numeric/layout/DDR provenance and retain it through retire. Defined binary inputs after common reset; failed sessions are reset-only. Raw candidates/validation NEVER consume current K or final public ACKs. Integrated parent selects GLOBAL_GUARD=1 and guards every physical endpoint. No RAM, numeric child, DDR engine, ping-pong, RMW or payload zeroization.

## 2. Parameters

| Parameter | Default | Legal Range | Description |
|---|---|---|---|
| `GLOBAL_GUARD` | `1'b0` | declared default; other values not exercised by the unit TB | width/behaviour parameter |

Cross-parameter constraints: see the RTL use of each parameter; no additional constraint is asserted here.

## 3. Ports

| Name | Direction | Width | Reset Value | Description |
|---|---|---|---|---|
| `clk` | input | `1` | — | System clock rising-edge reference. |
| `rst_n` | input | `1` | — | Synchronous active-low reset. |
| `guard_failed` | input | `1` | — | Registered global guard failure flag (F); stops private execution on subsequent cycles. |
| `guard_kill` | input | `1` | — | Combinational global guard kill signal (K); suppresses side effects on the current cycle. |
| `ctl_valid` | input | `1` | — | Control command/response channel: handshake valid qualifier (input). |
| `ctl_op` | input | `[1:0]` | — | Control command/response channel: op (input (width `[1:0]`)). |
| `ctl_tag` | input | `[31:0]` | — | Control command/response channel: transaction correlation tag (input (width `[31:0]`)). |
| `ctl_physical_lease` | input | `[63:0]` | — | Control command/response channel: physical, job lease token used for ownership checking (input (width `[63:0]`)). |
| `ctl_job` | input | `[63:0]` | — | Control command/response channel: active job identifier (input (width `[63:0]`)). |
| `ctl_bank_corr` | input | `[31:0]` | — | Control command/response channel: bank, request-response correlation identifier (input (width `[31:0]`)). |
| `ctl_claim` | input | `[31:0]` | — | Control command/response channel: claim (input (width `[31:0]`)). |
| `ctl_frame_config` | input | `[839:0]` | — | Control command/response channel: frame, config (input (width `[839:0]`)). |
| `ctl_registry_valid` | input | `1` | — | Control command/response channel: registry, handshake valid qualifier (input). |
| `ctl_layout_valid` | input | `1` | — | Control command/response channel: layout, handshake valid qualifier (input). |
| `ctl_backend_done` | input | `1` | — | Control command/response channel: backend, done (input). |
| `ctl_backend_error` | input | `1` | — | Control command/response channel: backend, per-lane or transaction error flag(s) (input). |
| `ctl_backend_useful_bytes` | input | `[31:0]` | — | Control command/response channel: backend, useful, bytes (input (width `[31:0]`)). |
| `ctl_external_refs_zero` | input | `1` | — | Control command/response channel: external, refs, zero (input). |
| `ctl_ready` | output | `1` | 0 | Control command/response channel: handshake ready backpressure indicator (output). |
| `candidate_ctl_ready` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — ctl, handshake ready backpressure indicator (output). |
| `ctl_rsp_ready` | input | `1` | — | Control command/response channel: response, handshake ready backpressure indicator (input). |
| `ctl_rsp_valid` | output | `1` | 0 | Control command/response channel: response, handshake valid qualifier (output). |
| `candidate_ctl_rsp_valid` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — ctl, response, handshake valid qualifier (output). |
| `ctl_rsp_op` | output | `[1:0]` | — (not assigned in reset branch) | Control command/response channel: response, op (output (width `[1:0]`)). |
| `ctl_rsp_tag` | output | `[31:0]` | — (not assigned in reset branch) | Control command/response channel: response, transaction correlation tag (output (width `[31:0]`)). |
| `ctl_rsp_physical_lease` | output | `[63:0]` | — (not assigned in reset branch) | Control command/response channel: response, physical, job lease token used for ownership checking (output (width `[63:0]`)). |
| `ctl_rsp_job` | output | `[63:0]` | — (not assigned in reset branch) | Control command/response channel: response, active job identifier (output (width `[63:0]`)). |
| `ctl_rsp_bank_corr` | output | `[31:0]` | — (not assigned in reset branch) | Control command/response channel: response, bank, request-response correlation identifier (output (width `[31:0]`)). |
| `ctl_rsp_claim` | output | `[31:0]` | — (not assigned in reset branch) | Control command/response channel: response, claim (output (width `[31:0]`)). |
| `spike_valid` | input | `1` | — | LIF binary spike storage/stream signal: handshake valid qualifier (input). |
| `spike_tag` | input | `[31:0]` | — | LIF binary spike storage/stream signal: transaction correlation tag (input (width `[31:0]`)). |
| `spike_group` | input | `[2:0]` | — | LIF binary spike storage/stream signal: group (input (width `[2:0]`)). |
| `spike_pixel` | input | `[9:0]` | — | LIF binary spike storage/stream signal: pixel (input (width `[9:0]`)). |
| `spike_lane_mask` | input | `[11:0]` | — | LIF binary spike storage/stream signal: lane, lane or byte bitmask (input (width `[11:0]`)). |
| `spike_value` | input | `[11:0]` | — | LIF binary spike storage/stream signal: packed INT8 output value slice(s) (input (width `[11:0]`)). |
| `spike_saturated` | input | `[11:0]` | — | LIF binary spike storage/stream signal: per-lane INT8 saturation flag(s) (input (width `[11:0]`)). |
| `spike_error` | input | `[11:0]` | — | LIF binary spike storage/stream signal: per-lane or transaction error flag(s) (input (width `[11:0]`)). |
| `spike_lease` | input | `[63:0]` | — | LIF binary spike storage/stream signal: job lease token used for ownership checking (input (width `[63:0]`)). |
| `spike_job` | input | `[63:0]` | — | LIF binary spike storage/stream signal: active job identifier (input (width `[63:0]`)). |
| `spike_claim` | input | `[31:0]` | — | LIF binary spike storage/stream signal: claim (input (width `[31:0]`)). |
| `spike_cfg_tag` | input | `[31:0]` | — | LIF binary spike storage/stream signal: cfg, transaction correlation tag (input (width `[31:0]`)). |
| `spike_context_tag` | input | `[31:0]` | — | LIF binary spike storage/stream signal: context, transaction correlation tag (input (width `[31:0]`)). |
| `spike_destination_tag` | input | `[31:0]` | — | LIF binary spike storage/stream signal: destination, transaction correlation tag (input (width `[31:0]`)). |
| `spike_reference_bundle` | input | `[511:0]` | — | LIF binary spike storage/stream signal: reference, bundle (input (width `[511:0]`)). |
| `spike_reference_available` | input | `[6:0]` | — | LIF binary spike storage/stream signal: reference, available (input (width `[6:0]`)). |
| `spike_reference_valid` | input | `1` | — | LIF binary spike storage/stream signal: reference, handshake valid qualifier (input). |
| `spike_ready` | output | `1` | 0 | LIF binary spike storage/stream signal: handshake ready backpressure indicator (output). |
| `candidate_spike_ready` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — spike, handshake ready backpressure indicator (output). |
| `drain_valid` | input | `1` | — | Output/storage drain/readout port: handshake valid qualifier (input). |
| `drain_tag` | input | `[31:0]` | — | Output/storage drain/readout port: transaction correlation tag (input (width `[31:0]`)). |
| `drain_word_index` | input | `[11:0]` | — | Output/storage drain/readout port: word, index (input (width `[11:0]`)). |
| `drain_physical_lease` | input | `[63:0]` | — | Output/storage drain/readout port: physical, job lease token used for ownership checking (input (width `[63:0]`)). |
| `drain_job` | input | `[63:0]` | — | Output/storage drain/readout port: active job identifier (input (width `[63:0]`)). |
| `drain_bank_corr` | input | `[31:0]` | — | Output/storage drain/readout port: bank, request-response correlation identifier (input (width `[31:0]`)). |
| `drain_claim` | input | `[31:0]` | — | Output/storage drain/readout port: claim (input (width `[31:0]`)). |
| `drain_ready` | output | `1` | 0 | Output/storage drain/readout port: handshake ready backpressure indicator (output). |
| `candidate_drain_ready` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — drain, handshake ready backpressure indicator (output). |
| `read_rsp_ready` | input | `1` | — | Read interface: response, handshake ready backpressure indicator (input). |
| `read_rsp_valid` | output | `1` | — (not assigned in reset branch) | Read interface: response, handshake valid qualifier (output). |
| `candidate_read_rsp_valid` | output | `1` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — read, response, handshake valid qualifier (output). |
| `read_rsp_data` | output | `[15:0]` | — (not assigned in reset branch) | Read interface: response, payload data word/vector (output (width `[15:0]`)). |
| `read_rsp_metadata` | output | `[235:0]` | — (not assigned in reset branch) | Read interface: response, metadata (output (width `[235:0]`)). |
| `owner_valid` | output | `1` | 0 | Current ownership/lease state: handshake valid qualifier (output). |
| `owner_phase` | output | `[3:0]` | 0 | Current ownership/lease state: current internal FSM phase encoding (output (width `[3:0]`)). |
| `owner_frame_config` | output | `[839:0]` | — (not assigned in reset branch) | Current ownership/lease state: frame, config (output (width `[839:0]`)). |
| `owner_lease` | output | `[63:0]` | — (not assigned in reset branch) | Current ownership/lease state: job lease token used for ownership checking (output (width `[63:0]`)). |
| `owner_job` | output | `[63:0]` | — (not assigned in reset branch) | Current ownership/lease state: active job identifier (output (width `[63:0]`)). |
| `owner_claim` | output | `[31:0]` | — (not assigned in reset branch) | Current ownership/lease state: claim (output (width `[31:0]`)). |
| `owner_physical_lease` | output | `[63:0]` | — (not assigned in reset branch) | Current ownership/lease state: physical, job lease token used for ownership checking (output (width `[63:0]`)). |
| `owner_bank_corr` | output | `[31:0]` | — (not assigned in reset branch) | Current ownership/lease state: bank, request-response correlation identifier (output (width `[31:0]`)). |
| `accepted_vectors` | output | `[12:0]` | 13'd0 | Accepted, vectortors (output (width `[12:0]`)). |
| `native_words_written` | output | `[11:0]` | 12'd0 | Physical BSRAM (SP/DPB) native port: words, written (output (width `[11:0]`)). |
| `drain_words_issued` | output | `[11:0]` | 12'd0 | Output/storage drain/readout port: words, issued (output (width `[11:0]`)). |
| `drain_words_acked` | output | `[11:0]` | 12'd0 | Output/storage drain/readout port: words, acked (output (width `[11:0]`)). |
| `credits_used` | output | `[1:0]` | — (not assigned in reset branch) | Credits, used (output (width `[1:0]`)). |
| `flush_busy` | output | `1` | 0 | Flush, active execution busy status (output). |
| `packed_complete` | output | `1` | 13'd0 | Packed, complete (output). |
| `ddr_committed` | output | `1` | 0 | Ddr, committed (output). |
| `fault` | output | `1` | — (not assigned in reset branch) | Sticky module fault indicator asserted upon contract, protocol, or arithmetic violation. |
| `obs_W` | output | `1` | — (not assigned in reset branch) | Read-only RTL observation probe for W (output). |
| `obs_O` | output | `1` | — (not assigned in reset branch) | Read-only RTL observation probe for O (output). |
| `obs_local_sticky` | output | `1` | 0 | Read-only RTL observation probe for local, sticky (output). |
| `obs_current_code` | output | `[7:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for current, code (output (width `[7:0]`)). |
| `obs_record_origin` | output | `[1:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for record, origin (output (width `[1:0]`)). |
| `obs_record_available` | output | `[4:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for record, available (output (width `[4:0]`)). |
| `obs_transaction_tag` | output | `[31:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for transaction, transaction correlation tag (output (width `[31:0]`)). |
| `obs_context_tag` | output | `[31:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for context, transaction correlation tag (output (width `[31:0]`)). |
| `obs_source_tag` | output | `[31:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for source, transaction correlation tag (output (width `[31:0]`)). |
| `obs_destination_tag` | output | `[31:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for destination, transaction correlation tag (output (width `[31:0]`)). |
| `obs_lane_error` | output | `[11:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for lane, per-lane or transaction error flag(s) (output (width `[11:0]`)). |
| `obs_expected_tag` | output | `[31:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for expected, transaction correlation tag (output (width `[31:0]`)). |
| `obs_expected_tag_available` | output | `1` | — (not assigned in reset branch) | Read-only RTL observation probe for expected, transaction correlation tag, available (output). |
| `obs_reference_valid` | output | `1` | — (not assigned in reset branch) | Read-only RTL observation probe for reference, handshake valid qualifier (output). |
| `obs_reference_available` | output | `[6:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for reference, available (output (width `[6:0]`)). |
| `obs_reference_bundle` | output | `[511:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for reference, bundle (output (width `[511:0]`)). |
| `diagnostic_valid` | output | `1` | 0 | Latched diagnostic snapshot for handshake valid qualifier (output). |
| `diagnostic_code` | output | `[7:0]` | 8'd0 | Latched diagnostic snapshot for code (output (width `[7:0]`)). |
| `diagnostic_tag` | output | `[31:0]` | 32'd0 | Latched diagnostic snapshot for transaction correlation tag (output (width `[31:0]`)). |
| `candidate_native_a_ce` | output | `[3:0]` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — native, operand/port A, BSRAM clock-enable (active high) (output (width `[3:0]`)). |
| `candidate_native_a_write_enable` | output | `[3:0]` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — native, operand/port A, write, enable (output (width `[3:0]`)). |
| `candidate_native_a_row` | output | `[39:0]` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — native, operand/port A, BSRAM word address (row index) (output (width `[39:0]`)). |
| `candidate_native_a_byte_enable` | output | `[7:0]` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — native, operand/port A, byte, enable (output (width `[7:0]`)). |
| `candidate_native_a_write_data` | output | `[63:0]` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — native, operand/port A, write, payload data word/vector (output (width `[63:0]`)). |
| `candidate_native_b_ce` | output | `[3:0]` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — native, operand/port B, BSRAM clock-enable (active high) (output (width `[3:0]`)). |
| `candidate_native_b_row` | output | `[39:0]` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — native, operand/port B, BSRAM word address (row index) (output (width `[39:0]`)). |
| `native_b_read_data` | input | `[63:0]` | — | Physical BSRAM (SP/DPB) native port: operand/port B, read, payload data word/vector (input (width `[63:0]`)). |
| `native_collision` | input | `[3:0]` | — | Physical BSRAM (SP/DPB) native port: collision (input (width `[3:0]`)). |
| `native_a_ce` | output | `[3:0]` | — (not assigned in reset branch) | Physical BSRAM (SP/DPB) native port: operand/port A, BSRAM clock-enable (active high) (output (width `[3:0]`)). |
| `native_a_write_enable` | output | `[3:0]` | — (not assigned in reset branch) | Physical BSRAM (SP/DPB) native port: operand/port A, write, enable (output (width `[3:0]`)). |
| `native_a_row` | output | `[39:0]` | — (not assigned in reset branch) | Physical BSRAM (SP/DPB) native port: operand/port A, BSRAM word address (row index) (output (width `[39:0]`)). |
| `native_a_byte_enable` | output | `[7:0]` | — (not assigned in reset branch) | Physical BSRAM (SP/DPB) native port: operand/port A, byte, enable (output (width `[7:0]`)). |
| `native_a_write_data` | output | `[63:0]` | — (not assigned in reset branch) | Physical BSRAM (SP/DPB) native port: operand/port A, write, payload data word/vector (output (width `[63:0]`)). |
| `native_b_ce` | output | `[3:0]` | — (not assigned in reset branch) | Physical BSRAM (SP/DPB) native port: operand/port B, BSRAM clock-enable (active high) (output (width `[3:0]`)). |
| `native_b_row` | output | `[39:0]` | — (not assigned in reset branch) | Physical BSRAM (SP/DPB) native port: operand/port B, BSRAM word address (row index) (output (width `[39:0]`)). |

## 4. Interface Protocol

Primary handshake: `ctl_valid` / `ctl_ready`. A transfer occurs on a rising edge where both are high. The payload must remain stable while valid is high and ready is low. Internal `candidate_*` handshakes are the raw pre-kill view (spec A4.1) and may be consumed on the cycle kill is asserted; public `valid`/`ready` are gated by the block's private-run/kill logic and must not be driven from current-K feedback.

Example transaction (standard valid/ready):

| Cycle | `ctl_valid` | `ctl_ready` | Event |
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

C3 M1B106 dedicated S1 frame store, native-port-only implementation. One physical 8192-byte owner; 7680 semantic bytes and 512 reserved padding. Logical destination lease != physical bank generation. Parent certificates bind full frame/numeric/layout/DDR provenance and retain it through retire. Defined binary inputs after common reset; failed sessions are reset-only. Raw candidates/validation NEVER consume current K or final public ACKs. Integrated parent selects GLOBAL_GUARD=1 and guards every physical endpoint. No RAM, numeric child, DDR engine, ping-pong, RMW or payload zeroization.

Elaborated behaviour is the RTL itself; the unit TB (Phases 2–6) checks it against the specification §A5.9 and the Python/contract oracles where they exist.

## 8. Algorithm / FSM

State/phase constants extracted from the RTL localparams:

`FREE`, `CLAIM_WAIT`, `FILL`, `FULL`, `SEAL_WAIT`, `DRAIN`, `WAIT_DDR`, `RETIRE_WAIT`, `RETIRED`, `RELEASE_WAIT`, `C_CLAIM`, `C_SEAL`, `C_RETIRE`, `C_RELEASE`

Transitions are implemented in the clocked `case`/`if` chain on the state/phase register; the Phase 1 review checked the transition list against the specification diagram (see `reports/rtl_dv_20261109/PHASE1.md`).

## 9. Register Map

Not applicable: this module has no CPU-accessible bus/CSR registers.

## 10. Usage Constraints

- Standard valid/ready stability applies where a handshake pair is listed in §4.
- Guarded blocks: `guard_failed` (F) is registered and stops private work on the next cycle; `guard_kill` (K) is combinationally final and only blocks current-cycle side effects. `candidate_*` outputs are the raw pre-kill view (spec A4.1).
- Common reset must be applied after external DMA/CDC quarantine; payload is not cleared by reset.

## 11. Instantiation Template

```verilog
eits_spike_store_core #(
    .GLOBAL_GUARD (1'b0)
) u_eits_spike_store_core (
    .clk (/* input 1 */),
    .rst_n (/* input 1 */),
    .guard_failed (/* input 1 */),
    .guard_kill (/* input 1 */),
    .ctl_valid (/* input 1 */),
    .ctl_op (/* input [1:0] */),
    .ctl_tag (/* input [31:0] */),
    .ctl_physical_lease (/* input [63:0] */),
    .ctl_job (/* input [63:0] */),
    .ctl_bank_corr (/* input [31:0] */),
    .ctl_claim (/* input [31:0] */),
    .ctl_frame_config (/* input [839:0] */),
    .ctl_registry_valid (/* input 1 */),
    .ctl_layout_valid (/* input 1 */),
    .ctl_backend_done (/* input 1 */),
    .ctl_backend_error (/* input 1 */),
    .ctl_backend_useful_bytes (/* input [31:0] */),
    .ctl_external_refs_zero (/* input 1 */),
    .ctl_ready (/* output 1 */),
    .candidate_ctl_ready (/* output 1 */),
    .ctl_rsp_ready (/* input 1 */),
    .ctl_rsp_valid (/* output 1 */),
    .candidate_ctl_rsp_valid (/* output 1 */),
    .ctl_rsp_op (/* output [1:0] */),
    .ctl_rsp_tag (/* output [31:0] */),
    .ctl_rsp_physical_lease (/* output [63:0] */),
    .ctl_rsp_job (/* output [63:0] */),
    .ctl_rsp_bank_corr (/* output [31:0] */),
    .ctl_rsp_claim (/* output [31:0] */),
    .spike_valid (/* input 1 */),
    .spike_tag (/* input [31:0] */),
    .spike_group (/* input [2:0] */),
    .spike_pixel (/* input [9:0] */),
    .spike_lane_mask (/* input [11:0] */),
    .spike_value (/* input [11:0] */),
    .spike_saturated (/* input [11:0] */),
    .spike_error (/* input [11:0] */),
    .spike_lease (/* input [63:0] */),
    .spike_job (/* input [63:0] */),
    .spike_claim (/* input [31:0] */),
    .spike_cfg_tag (/* input [31:0] */),
    .spike_context_tag (/* input [31:0] */),
    .spike_destination_tag (/* input [31:0] */),
    .spike_reference_bundle (/* input [511:0] */),
    .spike_reference_available (/* input [6:0] */),
    .spike_reference_valid (/* input 1 */),
    .spike_ready (/* output 1 */),
    .candidate_spike_ready (/* output 1 */),
    .drain_valid (/* input 1 */),
    .drain_tag (/* input [31:0] */),
    .drain_word_index (/* input [11:0] */),
    .drain_physical_lease (/* input [63:0] */),
    .drain_job (/* input [63:0] */),
    .drain_bank_corr (/* input [31:0] */),
    .drain_claim (/* input [31:0] */),
    .drain_ready (/* output 1 */),
    .candidate_drain_ready (/* output 1 */),
    .read_rsp_ready (/* input 1 */),
    .read_rsp_valid (/* output 1 */),
    .candidate_read_rsp_valid (/* output 1 */),
    .read_rsp_data (/* output [15:0] */),
    .read_rsp_metadata (/* output [235:0] */),
    .owner_valid (/* output 1 */),
    .owner_phase (/* output [3:0] */),
    .owner_frame_config (/* output [839:0] */),
    .owner_lease (/* output [63:0] */),
    .owner_job (/* output [63:0] */),
    .owner_claim (/* output [31:0] */),
    .owner_physical_lease (/* output [63:0] */),
    .owner_bank_corr (/* output [31:0] */),
    .accepted_vectors (/* output [12:0] */),
    .native_words_written (/* output [11:0] */),
    .drain_words_issued (/* output [11:0] */),
    .drain_words_acked (/* output [11:0] */),
    .credits_used (/* output [1:0] */),
    .flush_busy (/* output 1 */),
    .packed_complete (/* output 1 */),
    .ddr_committed (/* output 1 */),
    .fault (/* output 1 */),
    .obs_W (/* output 1 */),
    .obs_O (/* output 1 */),
    .obs_local_sticky (/* output 1 */),
    .obs_current_code (/* output [7:0] */),
    .obs_record_origin (/* output [1:0] */),
    .obs_record_available (/* output [4:0] */),
    .obs_transaction_tag (/* output [31:0] */),
    .obs_context_tag (/* output [31:0] */),
    .obs_source_tag (/* output [31:0] */),
    .obs_destination_tag (/* output [31:0] */),
    .obs_lane_error (/* output [11:0] */),
    .obs_expected_tag (/* output [31:0] */),
    .obs_expected_tag_available (/* output 1 */),
    .obs_reference_valid (/* output 1 */),
    .obs_reference_available (/* output [6:0] */),
    .obs_reference_bundle (/* output [511:0] */),
    .diagnostic_valid (/* output 1 */),
    .diagnostic_code (/* output [7:0] */),
    .diagnostic_tag (/* output [31:0] */),
    .candidate_native_a_ce (/* output [3:0] */),
    .candidate_native_a_write_enable (/* output [3:0] */),
    .candidate_native_a_row (/* output [39:0] */),
    .candidate_native_a_byte_enable (/* output [7:0] */),
    .candidate_native_a_write_data (/* output [63:0] */),
    .candidate_native_b_ce (/* output [3:0] */),
    .candidate_native_b_row (/* output [39:0] */),
    .native_b_read_data (/* input [63:0] */),
    .native_collision (/* input [3:0] */),
    .native_a_ce (/* output [3:0] */),
    .native_a_write_enable (/* output [3:0] */),
    .native_a_row (/* output [39:0] */),
    .native_a_byte_enable (/* output [7:0] */),
    .native_a_write_data (/* output [63:0] */),
    .native_b_ce (/* output [3:0] */),
    .native_b_row (/* output [39:0] */)
);
```

