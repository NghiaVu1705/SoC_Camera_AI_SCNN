# eits_weight_bank_core

Source: `hardware/fpga/rtl/eits_weight_bank.v` (lines 153–366). Specification: `docs/Specification.md` §A5.1. Generated from the RTL declaration (ports/parameters verbatim); functional prose is the RTL header contract.

## 1. Module Overview

C3 M1B18 finite single weight bank: 12 PE x 4 SP banks x 512 x 32. 48 native BSRAM instances are requested; placement/resource/timing unproved. No second bank, no inferred RAM, no read/write overlap, no memory-array reset. Primitive authority, installed Gowin 1.9.12.03: IDE/bin/prim_syn.v lines 756, 825: SP DO/DI32, AD14, BLKSEL3, CLK/CE/OCE/RESET/WRE and READ_MODE/WRITE_MODE/BIT_WIDTH/BLK_SEL/RESET_MODE. SHA256 3d8613444b426340066170fb6aa3496a17936be67bea731d7c6d9a3ae3b23a22. UG300-1.3.6E pp4,18-21: SP512x32, AD[13:5] address; AD[3:0] active-high byte enables, AD[4] unused; all four bytes enabled. https://cdn.gowinsemi.com.cn/UG300E.pdf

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
| `cmd_owner_tag` | input | `[31:0]` | — | Command interface: owner, transaction correlation tag (input (width `[31:0]`)). |
| `cmd_layer_tag` | input | `[31:0]` | — | Command interface: layer, transaction correlation tag (input (width `[31:0]`)). |
| `cmd_rows` | input | `[9:0]` | — | Command interface: rows (input (width `[9:0]`)). |
| `cmd_words` | input | `[15:0]` | — | Command interface: words (input (width `[15:0]`)). |
| `cmd_load_mode` | input | `[1:0]` | — | Command interface: load, operating mode selector (input (width `[1:0]`)). |
| `cmd_rsp_valid` | output | `1` | — (not assigned in reset branch) | Command interface: response, handshake valid qualifier (output). |
| `cmd_rsp_ready` | input | `1` | — | Command interface: response, handshake ready backpressure indicator (input). |
| `cmd_rsp_op` | output | `[1:0]` | — (not assigned in reset branch) | Command interface: response, op (output (width `[1:0]`)). |
| `cmd_rsp_owner_tag` | output | `[31:0]` | — (not assigned in reset branch) | Command interface: response, owner, transaction correlation tag (output (width `[31:0]`)). |
| `cmd_rsp_layer_tag` | output | `[31:0]` | — (not assigned in reset branch) | Command interface: response, layer, transaction correlation tag (output (width `[31:0]`)). |
| `cmd_rsp_error` | output | `[3:0]` | — (not assigned in reset branch) | Command interface: response, per-lane or transaction error flag(s) (output (width `[3:0]`)). |
| `load_valid` | input | `1` | — | Loader write/control interface: handshake valid qualifier (input). |
| `load_ready` | output | `1` | — (not assigned in reset branch) | Loader write/control interface: handshake ready backpressure indicator (output). |
| `load_owner_tag` | input | `[31:0]` | — | Loader write/control interface: owner, transaction correlation tag (input (width `[31:0]`)). |
| `load_layer_tag` | input | `[31:0]` | — | Loader write/control interface: layer, transaction correlation tag (input (width `[31:0]`)). |
| `load_word_index` | input | `[15:0]` | — | Loader write/control interface: word, index (input (width `[15:0]`)). |
| `load_data` | input | `[31:0]` | — | Loader write/control interface: payload data word/vector (input (width `[31:0]`)). |
| `load_last` | input | `1` | — | Loader write/control interface: asserted on the final K-reduction beat of an accumulator group (input). |
| `bulk_valid` | input | `1` | — | Bulk tile/row transfer interface: handshake valid qualifier (input). |
| `bulk_ready` | output | `1` | — (not assigned in reset branch) | Bulk tile/row transfer interface: handshake ready backpressure indicator (output). |
| `bulk_owner_tag` | input | `[31:0]` | — | Bulk tile/row transfer interface: owner, transaction correlation tag (input (width `[31:0]`)). |
| `bulk_layer_tag` | input | `[31:0]` | — | Bulk tile/row transfer interface: layer, transaction correlation tag (input (width `[31:0]`)). |
| `bulk_word_index` | input | `[15:0]` | — | Bulk tile/row transfer interface: word, index (input (width `[15:0]`)). |
| `bulk_data` | input | `[255:0]` | — | Bulk tile/row transfer interface: payload data word/vector (input (width `[255:0]`)). |
| `bulk_keep` | input | `[31:0]` | — | Bulk tile/row transfer interface: keep (input (width `[31:0]`)). |
| `bulk_last` | input | `1` | — | Bulk tile/row transfer interface: asserted on the final K-reduction beat of an accumulator group (input). |
| `load_done_valid` | output | `1` | — (not assigned in reset branch) | Loader write/control interface: done, handshake valid qualifier (output). |
| `load_done_ready` | input | `1` | — | Loader write/control interface: done, handshake ready backpressure indicator (input). |
| `load_done_owner_tag` | output | `[31:0]` | — (not assigned in reset branch) | Loader write/control interface: done, owner, transaction correlation tag (output (width `[31:0]`)). |
| `load_done_layer_tag` | output | `[31:0]` | — (not assigned in reset branch) | Loader write/control interface: done, layer, transaction correlation tag (output (width `[31:0]`)). |
| `load_done_error` | output | `[3:0]` | — (not assigned in reset branch) | Loader write/control interface: done, per-lane or transaction error flag(s) (output (width `[3:0]`)). |
| `rd_valid` | input | `1` | — | Read channel: handshake valid qualifier (input). |
| `rd_ready` | output | `1` | — (not assigned in reset branch) | Read channel: handshake ready backpressure indicator (output). |
| `rd_owner_tag` | input | `[31:0]` | — | Read channel: owner, transaction correlation tag (input (width `[31:0]`)). |
| `rd_layer_tag` | input | `[31:0]` | — | Read channel: layer, transaction correlation tag (input (width `[31:0]`)). |
| `rd_row` | input | `[9:0]` | — | Read channel: BSRAM word address (row index) (input (width `[9:0]`)). |
| `rd_tag` | input | `[31:0]` | — | Read channel: transaction correlation tag (input (width `[31:0]`)). |
| `rd_rsp_valid` | output | `1` | — (not assigned in reset branch) | Read channel: response, handshake valid qualifier (output). |
| `rd_rsp_ready` | input | `1` | — | Read channel: response, handshake ready backpressure indicator (input). |
| `rd_rsp_owner_tag` | output | `[31:0]` | — (not assigned in reset branch) | Read channel: response, owner, transaction correlation tag (output (width `[31:0]`)). |
| `rd_rsp_layer_tag` | output | `[31:0]` | — (not assigned in reset branch) | Read channel: response, layer, transaction correlation tag (output (width `[31:0]`)). |
| `rd_rsp_row` | output | `[9:0]` | — (not assigned in reset branch) | Read channel: response, BSRAM word address (row index) (output (width `[9:0]`)). |
| `rd_rsp_tag` | output | `[31:0]` | — (not assigned in reset branch) | Read channel: response, transaction correlation tag (output (width `[31:0]`)). |
| `rd_rsp_error` | output | `[3:0]` | — (not assigned in reset branch) | Read channel: response, per-lane or transaction error flag(s) (output (width `[3:0]`)). |
| `rd_rsp_weights` | output | `[1535:0]` | — (not assigned in reset branch) | Read channel: response, weights (output (width `[1535:0]`)). |
| `bank_state` | output | `[2:0]` | — (not assigned in reset branch) | Bank, state (output (width `[2:0]`)). |
| `owned` | output | `1` | — (not assigned in reset branch) | Owned (output). |
| `owner_tag` | output | `[31:0]` | — (not assigned in reset branch) | Current ownership/lease state: transaction correlation tag (output (width `[31:0]`)). |
| `layer_tag` | output | `[31:0]` | — (not assigned in reset branch) | Layer, transaction correlation tag (output (width `[31:0]`)). |
| `layer_valid` | output | `1` | — (not assigned in reset branch) | Layer, handshake valid qualifier (output). |
| `allocated_rows` | output | `[9:0]` | — (not assigned in reset branch) | Allocated, rows (output (width `[9:0]`)). |
| `expected_words` | output | `[15:0]` | — (not assigned in reset branch) | Expected, words (output (width `[15:0]`)). |
| `loaded_words` | output | `[15:0]` | — (not assigned in reset branch) | Bank/partition loaded status flag, words (output (width `[15:0]`)). |
| `fault_code` | output | `[3:0]` | — (not assigned in reset branch) | Encoded fault identifier specifying the detected protocol or data error. |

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

C3 M1B18 finite single weight bank: 12 PE x 4 SP banks x 512 x 32. 48 native BSRAM instances are requested; placement/resource/timing unproved. No second bank, no inferred RAM, no read/write overlap, no memory-array reset. Primitive authority, installed Gowin 1.9.12.03: IDE/bin/prim_syn.v lines 756, 825: SP DO/DI32, AD14, BLKSEL3, CLK/CE/OCE/RESET/WRE and READ_MODE/WRITE_MODE/BIT_WIDTH/BLK_SEL/RESET_MODE. SHA256 3d8613444b426340066170fb6aa3496a17936be67bea731d7c6d9a3ae3b23a22. UG300-1.3.6E pp4,18-21: SP512x32, AD[13:5] address; AD[3:0] active-high byte enables, AD[4] unused; all four bytes enabled. https://cdn.gowinsemi.com.cn/UG300E.pdf

Elaborated behaviour is the RTL itself; the unit TB (Phases 2–6) checks it against the specification §A5.1 and the Python/contract oracles where they exist.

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
eits_weight_bank_core u_eits_weight_bank_core (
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
    .fault_code (/* output [3:0] */)
);
```

