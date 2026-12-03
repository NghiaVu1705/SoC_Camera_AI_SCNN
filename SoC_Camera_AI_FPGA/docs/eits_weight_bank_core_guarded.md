# eits_weight_bank_core_guarded

Source: `hardware/fpga/rtl/eits_weight_bank_core_guarded.v` (lines 27–1206). Specification: `docs/Specification.md` §A5.1, A6.7. Generated from the RTL declaration (ports/parameters verbatim); functional prose is the RTL header contract.

## 1. Module Overview

Canonical hardware reference; frozen for the software model and demo. C3 M1B122/M1B124: one native 48-SP weight bank, legacy plus final guard. First 59 ports preserve eits_weight_bank_core M18 order/direction/widths. Mode0 preserves recoverable replies, load FAULT and healthy ABORT/RELEASE. Mode1 makes only eligible bad packets terminal; no absent/unavailable fault. P/candidate pop/space/fire/validators/native plans never depend on current K. F stops private admission on a later edge. Final K suppresses physical CE/WRE and public ACK/valid, and freezes EVERY original semantic register/pop. Local sticky alone may capture own first cause under external K with F0. No added payload stage, RAM bank, FIFO, result copy, zeroization or rollback.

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
| `cmd_valid` | input | `1` | — | Command interface: handshake valid qualifier (input). |
| `cmd_ready` | output | `1` | — (not assigned in reset branch) | Command interface: handshake ready backpressure indicator (output). |
| `cmd_op` | input | `[1:0]` | — | Command interface: op (input (width `[1:0]`)). |
| `cmd_owner_tag` | input | `[31:0]` | — | Command interface: owner, transaction correlation tag (input (width `[31:0]`)). |
| `cmd_layer_tag` | input | `[31:0]` | — | Command interface: layer, transaction correlation tag (input (width `[31:0]`)). |
| `cmd_rows` | input | `[9:0]` | — | Command interface: rows (input (width `[9:0]`)). |
| `cmd_words` | input | `[15:0]` | — | Command interface: words (input (width `[15:0]`)). |
| `cmd_load_mode` | input | `[1:0]` | — | Command interface: load, operating mode selector (input (width `[1:0]`)). |
| `cmd_rsp_valid` | output | `1` | 0 | Command interface: response, handshake valid qualifier (output). |
| `cmd_rsp_ready` | input | `1` | — | Command interface: response, handshake ready backpressure indicator (input). |
| `cmd_rsp_op` | output | `[1:0]` | 0 | Command interface: response, op (output (width `[1:0]`)). |
| `cmd_rsp_owner_tag` | output | `[31:0]` | 32'd0 | Command interface: response, owner, transaction correlation tag (output (width `[31:0]`)). |
| `cmd_rsp_layer_tag` | output | `[31:0]` | 32'd0 | Command interface: response, layer, transaction correlation tag (output (width `[31:0]`)). |
| `cmd_rsp_error` | output | `[3:0]` | 0 | Command interface: response, per-lane or transaction error flag(s) (output (width `[3:0]`)). |
| `load_valid` | input | `1` | — | Loader write/control interface: handshake valid qualifier (input). |
| `load_ready` | output | `1` | 2 | Loader write/control interface: handshake ready backpressure indicator (output). |
| `load_owner_tag` | input | `[31:0]` | — | Loader write/control interface: owner, transaction correlation tag (input (width `[31:0]`)). |
| `load_layer_tag` | input | `[31:0]` | — | Loader write/control interface: layer, transaction correlation tag (input (width `[31:0]`)). |
| `load_word_index` | input | `[15:0]` | — | Loader write/control interface: word, index (input (width `[15:0]`)). |
| `load_data` | input | `[31:0]` | — | Loader write/control interface: payload data word/vector (input (width `[31:0]`)). |
| `load_last` | input | `1` | — | Loader write/control interface: asserted on the final K-reduction beat of an accumulator group (input). |
| `bulk_valid` | input | `1` | — | Bulk tile/row transfer interface: handshake valid qualifier (input). |
| `bulk_ready` | output | `1` | 2 | Bulk tile/row transfer interface: handshake ready backpressure indicator (output). |
| `bulk_owner_tag` | input | `[31:0]` | — | Bulk tile/row transfer interface: owner, transaction correlation tag (input (width `[31:0]`)). |
| `bulk_layer_tag` | input | `[31:0]` | — | Bulk tile/row transfer interface: layer, transaction correlation tag (input (width `[31:0]`)). |
| `bulk_word_index` | input | `[15:0]` | — | Bulk tile/row transfer interface: word, index (input (width `[15:0]`)). |
| `bulk_data` | input | `[255:0]` | — | Bulk tile/row transfer interface: payload data word/vector (input (width `[255:0]`)). |
| `bulk_keep` | input | `[31:0]` | — | Bulk tile/row transfer interface: keep (input (width `[31:0]`)). |
| `bulk_last` | input | `1` | — | Bulk tile/row transfer interface: asserted on the final K-reduction beat of an accumulator group (input). |
| `load_done_valid` | output | `1` | 0 | Loader write/control interface: done, handshake valid qualifier (output). |
| `load_done_ready` | input | `1` | — | Loader write/control interface: done, handshake ready backpressure indicator (input). |
| `load_done_owner_tag` | output | `[31:0]` | — (not assigned in reset branch) | Loader write/control interface: done, owner, transaction correlation tag (output (width `[31:0]`)). |
| `load_done_layer_tag` | output | `[31:0]` | — (not assigned in reset branch) | Loader write/control interface: done, layer, transaction correlation tag (output (width `[31:0]`)). |
| `load_done_error` | output | `[3:0]` | 0 | Loader write/control interface: done, per-lane or transaction error flag(s) (output (width `[3:0]`)). |
| `rd_valid` | input | `1` | — | Read channel: handshake valid qualifier (input). |
| `rd_ready` | output | `1` | 0 | Read channel: handshake ready backpressure indicator (output). |
| `rd_owner_tag` | input | `[31:0]` | — | Read channel: owner, transaction correlation tag (input (width `[31:0]`)). |
| `rd_layer_tag` | input | `[31:0]` | — | Read channel: layer, transaction correlation tag (input (width `[31:0]`)). |
| `rd_row` | input | `[9:0]` | — | Read channel: BSRAM word address (row index) (input (width `[9:0]`)). |
| `rd_tag` | input | `[31:0]` | — | Read channel: transaction correlation tag (input (width `[31:0]`)). |
| `rd_rsp_valid` | output | `1` | 0 | Read channel: response, handshake valid qualifier (output). |
| `rd_rsp_ready` | input | `1` | — | Read channel: response, handshake ready backpressure indicator (input). |
| `rd_rsp_owner_tag` | output | `[31:0]` | 32'd0 | Read channel: response, owner, transaction correlation tag (output (width `[31:0]`)). |
| `rd_rsp_layer_tag` | output | `[31:0]` | 32'd0 | Read channel: response, layer, transaction correlation tag (output (width `[31:0]`)). |
| `rd_rsp_row` | output | `[9:0]` | 10'd0 | Read channel: response, BSRAM word address (row index) (output (width `[9:0]`)). |
| `rd_rsp_tag` | output | `[31:0]` | 32'd0 | Read channel: response, transaction correlation tag (output (width `[31:0]`)). |
| `rd_rsp_error` | output | `[3:0]` | 0 | Read channel: response, per-lane or transaction error flag(s) (output (width `[3:0]`)). |
| `rd_rsp_weights` | output | `[1535:0]` | — (not assigned in reset branch) | Read channel: response, weights (output (width `[1535:0]`)). |
| `bank_state` | output | `[2:0]` | — (not assigned in reset branch) | Bank, state (output (width `[2:0]`)). |
| `owned` | output | `1` | — (not assigned in reset branch) | Owned (output). |
| `owner_tag` | output | `[31:0]` | — (not assigned in reset branch) | Current ownership/lease state: transaction correlation tag (output (width `[31:0]`)). |
| `layer_tag` | output | `[31:0]` | — (not assigned in reset branch) | Layer, transaction correlation tag (output (width `[31:0]`)). |
| `layer_valid` | output | `1` | 0 | Layer, handshake valid qualifier (output). |
| `allocated_rows` | output | `[9:0]` | — (not assigned in reset branch) | Allocated, rows (output (width `[9:0]`)). |
| `expected_words` | output | `[15:0]` | — (not assigned in reset branch) | Expected, words (output (width `[15:0]`)). |
| `loaded_words` | output | `[15:0]` | — (not assigned in reset branch) | Bank/partition loaded status flag, words (output (width `[15:0]`)). |
| `fault_code` | output | `[3:0]` | — (not assigned in reset branch) | Encoded fault identifier specifying the detected protocol or data error. |
| `guard_failed` | input | `1` | — | Registered global guard failure flag (F); stops private execution on subsequent cycles. |
| `guard_kill` | input | `1` | — | Combinational global guard kill signal (K); suppresses side effects on the current cycle. |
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
| `candidate_cmd_ready` | output | `1` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — cmd, handshake ready backpressure indicator (output). |
| `candidate_load_ready` | output | `1` | 2 | Pre-kill raw candidate output (Spec A4.1) — load, handshake ready backpressure indicator (output). |
| `candidate_bulk_ready` | output | `1` | 2 | Pre-kill raw candidate output (Spec A4.1) — bulk, handshake ready backpressure indicator (output). |
| `candidate_rd_ready` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — rd, handshake ready backpressure indicator (output). |
| `candidate_cmd_fire` | output | `1` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — cmd, fire (output). |
| `candidate_load_fire` | output | `1` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — load, fire (output). |
| `candidate_bulk_fire` | output | `1` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — bulk, fire (output). |
| `candidate_rd_fire` | output | `1` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — rd, fire (output). |
| `candidate_cmd_rsp_valid` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — cmd, response, handshake valid qualifier (output). |
| `candidate_load_done_valid` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — load, done, handshake valid qualifier (output). |
| `candidate_rd_rsp_valid` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — rd, response, handshake valid qualifier (output). |
| `candidate_cmd_rsp_pop` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — cmd, response, pop (output). |
| `candidate_load_done_pop` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — load, done, pop (output). |
| `candidate_rd_rsp_pop` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — rd, response, pop (output). |
| `candidate_rd_rsp_space` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — rd, response, space (output). |
| `observed_command_error` | output | `[3:0]` | — (not assigned in reset branch) | Observed bus/interface signal for command, per-lane or transaction error flag(s) (output (width `[3:0]`)). |
| `observed_load_error` | output | `[3:0]` | — (not assigned in reset branch) | Observed bus/interface signal for load, per-lane or transaction error flag(s) (output (width `[3:0]`)). |
| `observed_read_error` | output | `[3:0]` | — (not assigned in reset branch) | Observed bus/interface signal for read, per-lane or transaction error flag(s) (output (width `[3:0]`)). |
| `candidate_native_ce` | output | `[47:0]` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — native, BSRAM clock-enable (active high) (output (width `[47:0]`)). |
| `candidate_native_wre` | output | `[47:0]` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — native, wre (output (width `[47:0]`)). |
| `candidate_native_address` | output | `[13:0]` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — native, native RAM word/byte address (output (width `[13:0]`)). |
| `candidate_native_write_data` | output | `[1535:0]` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — native, write, payload data word/vector (output (width `[1535:0]`)). |
| `owner_load_mode` | output | `[1:0]` | 2 | Current ownership/lease state: load, operating mode selector (output (width `[1:0]`)). |
| `owner_load_row` | output | `[8:0]` | — (not assigned in reset branch) | Current ownership/lease state: load, BSRAM word address (row index) (output (width `[8:0]`)). |
| `owner_load_pe` | output | `[3:0]` | — (not assigned in reset branch) | Current ownership/lease state: load, pe (output (width `[3:0]`)). |
| `owner_load_bank` | output | `[1:0]` | — (not assigned in reset branch) | Current ownership/lease state: load, bank (output (width `[1:0]`)). |
| `owner_load_chunk` | output | `[2:0]` | — (not assigned in reset branch) | Current ownership/lease state: load, chunk (output (width `[2:0]`)). |
| `observed_load_word_index` | output | `[15:0]` | — (not assigned in reset branch) | Observed bus/interface signal for load, word, index (output (width `[15:0]`)). |
| `observed_load_word_index_valid` | output | `1` | — (not assigned in reset branch) | Observed bus/interface signal for load, word, index, handshake valid qualifier (output). |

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

Canonical hardware reference; frozen for the software model and demo. C3 M1B122/M1B124: one native 48-SP weight bank, legacy plus final guard. First 59 ports preserve eits_weight_bank_core M18 order/direction/widths. Mode0 preserves recoverable replies, load FAULT and healthy ABORT/RELEASE. Mode1 makes only eligible bad packets terminal; no absent/unavailable fault. P/candidate pop/space/fire/validators/native plans never depend on current K. F stops private admission on a later edge. Final K suppresses physical CE/WRE and public ACK/valid, and freezes EVERY original semantic register/pop. Local sticky alone may capture own first cause under external K with F0. No added payload stage, RAM bank, FIFO, result copy, zeroization or rollback.

Elaborated behaviour is the RTL itself; the unit TB (Phases 2–6) checks it against the specification §A5.1, A6.7 and the Python/contract oracles where they exist.

## 8. Algorithm / FSM

State/phase constants extracted from the RTL localparams:

`C_LOAD`, `C_COMPUTE`, `C_RELEASE`, `C_ABORT`, `E_NONE`, `E_STATE`, `E_OWNER`, `E_LAYER`, `E_ROWS`, `E_LENGTH`, `E_SEQUENCE`, `E_LAST`, `E_ADDRESS`, `E_ABORT`, `E_MODE`, `E_KEEP`

Transitions are implemented in the clocked `case`/`if` chain on the state/phase register; the Phase 1 review checked the transition list against the specification diagram (see `reports/rtl_dv_20261109/PHASE1.md`).

## 9. Register Map

Not applicable: this module has no CPU-accessible bus/CSR registers.

## 10. Usage Constraints

- Standard valid/ready stability applies where a handshake pair is listed in §4.
- Guarded blocks: `guard_failed` (F) is registered and stops private work on the next cycle; `guard_kill` (K) is combinationally final and only blocks current-cycle side effects. `candidate_*` outputs are the raw pre-kill view (spec A4.1).
- Common reset must be applied after external DMA/CDC quarantine; payload is not cleared by reset.

## 11. Instantiation Template

```verilog
eits_weight_bank_core_guarded #(
    .GLOBAL_GUARD (1'b0)
) u_eits_weight_bank_core_guarded (
    .clk (/* input 1 */),
    .rst_n (/* input 1 */),
    .cmd_valid (/* input 1 */),
    .cmd_ready (/* output 1 */),
    .cmd_op (/* input [1:0] */),
    .cmd_owner_tag (/* input [31:0] */),
    .cmd_layer_tag (/* input [31:0] */),
    .cmd_rows (/* input [9:0] */),
    .cmd_words (/* input [15:0] */),
    .cmd_load_mode (/* input [1:0] */),
    .cmd_rsp_valid (/* output 1 */),
    .cmd_rsp_ready (/* input 1 */),
    .cmd_rsp_op (/* output [1:0] */),
    .cmd_rsp_owner_tag (/* output [31:0] */),
    .cmd_rsp_layer_tag (/* output [31:0] */),
    .cmd_rsp_error (/* output [3:0] */),
    .load_valid (/* input 1 */),
    .load_ready (/* output 1 */),
    .load_owner_tag (/* input [31:0] */),
    .load_layer_tag (/* input [31:0] */),
    .load_word_index (/* input [15:0] */),
    .load_data (/* input [31:0] */),
    .load_last (/* input 1 */),
    .bulk_valid (/* input 1 */),
    .bulk_ready (/* output 1 */),
    .bulk_owner_tag (/* input [31:0] */),
    .bulk_layer_tag (/* input [31:0] */),
    .bulk_word_index (/* input [15:0] */),
    .bulk_data (/* input [255:0] */),
    .bulk_keep (/* input [31:0] */),
    .bulk_last (/* input 1 */),
    .load_done_valid (/* output 1 */),
    .load_done_ready (/* input 1 */),
    .load_done_owner_tag (/* output [31:0] */),
    .load_done_layer_tag (/* output [31:0] */),
    .load_done_error (/* output [3:0] */),
    .rd_valid (/* input 1 */),
    .rd_ready (/* output 1 */),
    .rd_owner_tag (/* input [31:0] */),
    .rd_layer_tag (/* input [31:0] */),
    .rd_row (/* input [9:0] */),
    .rd_tag (/* input [31:0] */),
    .rd_rsp_valid (/* output 1 */),
    .rd_rsp_ready (/* input 1 */),
    .rd_rsp_owner_tag (/* output [31:0] */),
    .rd_rsp_layer_tag (/* output [31:0] */),
    .rd_rsp_row (/* output [9:0] */),
    .rd_rsp_tag (/* output [31:0] */),
    .rd_rsp_error (/* output [3:0] */),
    .rd_rsp_weights (/* output [1535:0] */),
    .bank_state (/* output [2:0] */),
    .owned (/* output 1 */),
    .owner_tag (/* output [31:0] */),
    .layer_tag (/* output [31:0] */),
    .layer_valid (/* output 1 */),
    .allocated_rows (/* output [9:0] */),
    .expected_words (/* output [15:0] */),
    .loaded_words (/* output [15:0] */),
    .fault_code (/* output [3:0] */),
    .guard_failed (/* input 1 */),
    .guard_kill (/* input 1 */),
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
    .candidate_cmd_ready (/* output 1 */),
    .candidate_load_ready (/* output 1 */),
    .candidate_bulk_ready (/* output 1 */),
    .candidate_rd_ready (/* output 1 */),
    .candidate_cmd_fire (/* output 1 */),
    .candidate_load_fire (/* output 1 */),
    .candidate_bulk_fire (/* output 1 */),
    .candidate_rd_fire (/* output 1 */),
    .candidate_cmd_rsp_valid (/* output 1 */),
    .candidate_load_done_valid (/* output 1 */),
    .candidate_rd_rsp_valid (/* output 1 */),
    .candidate_cmd_rsp_pop (/* output 1 */),
    .candidate_load_done_pop (/* output 1 */),
    .candidate_rd_rsp_pop (/* output 1 */),
    .candidate_rd_rsp_space (/* output 1 */),
    .observed_command_error (/* output [3:0] */),
    .observed_load_error (/* output [3:0] */),
    .observed_read_error (/* output [3:0] */),
    .candidate_native_ce (/* output [47:0] */),
    .candidate_native_wre (/* output [47:0] */),
    .candidate_native_address (/* output [13:0] */),
    .candidate_native_write_data (/* output [1535:0] */),
    .owner_load_mode (/* output [1:0] */),
    .owner_load_row (/* output [8:0] */),
    .owner_load_pe (/* output [3:0] */),
    .owner_load_bank (/* output [1:0] */),
    .owner_load_chunk (/* output [2:0] */),
    .observed_load_word_index (/* output [15:0] */),
    .observed_load_word_index_valid (/* output 1 */)
);
```

