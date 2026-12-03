# eits_dw_row_formatter_core

Source: `hardware/fpga/rtl/eits_dw_row_formatter.v` (lines 104–595). Specification: `docs/Specification.md` §A5.13. Generated from the RTL declaration (ports/parameters verbatim); functional prose is the RTL header contract.

## 1. Module Overview

C3 M1B10 production candidate: independent twelve-lane DW3x3 windows. Single clock, mandatory synchronous active-low reset, binary inputs only. No functional DV/native timing/loaded-data or graph-ownership qualification. Core native ports permit final integration to share ONE unchanged source pool with PW/OCR formatters. Local DW layout uses units2*PE+row_parity; full source capacity remains a separate unchanged two32-unit pool boundary. Loader input slices have the same widths/ordering as eits_source_pool. Command geometry OH1..8, OW1..16, strides1/2 defines materialized-halo patchHp=(OH-1)*SH+3, patchWp=(OW-1)*SW+3. Row word-countWw=ceil(Wp/2). Caller supplies the loaded-valid source lease and channel-group identity.

## 2. Parameters

| Parameter | Default | Legal Range | Description |
|---|---|---|---|
| `TRUSTED_CAPTURED_COMMAND` | `1'b0` | declared default; other values not exercised by the unit TB | width/behaviour parameter |

Cross-parameter constraints: see the RTL use of each parameter; no additional constraint is asserted here.

## 3. Ports

| Name | Direction | Width | Reset Value | Description |
|---|---|---|---|---|
| `clk` | input | `1` | — | System clock rising-edge reference. |
| `rst_n` | input | `1` | — | Synchronous active-low reset. |
| `pool_mode_known` | input | `[1:0]` | — | Indicates active source-pool allocation mode is valid and bound. |
| `pool_mode_load` | input | `[1:0]` | — | Indicates source pool is in batch load mode versus inference read mode. |
| `load_a_ce` | input | `[63:0]` | — | Loader write/control interface: operand/port A, BSRAM clock-enable (active high) (input (width `[63:0]`)). |
| `load_a_row` | input | `[639:0]` | — | Loader write/control interface: operand/port A, BSRAM word address (row index) (input (width `[639:0]`)). |
| `load_a_byte_enable` | input | `[127:0]` | — | Loader write/control interface: operand/port A, byte, enable (input (width `[127:0]`)). |
| `load_a_write_data` | input | `[1023:0]` | — | Loader write/control interface: operand/port A, write, payload data word/vector (input (width `[1023:0]`)). |
| `cmd_valid` | input | `1` | — | Command interface: handshake valid qualifier (input). |
| `cmd_ready` | output | `1` | 0 | Command interface: handshake ready backpressure indicator (output). |
| `cmd_pool` | input | `1` | — | Command interface: selected source/weight pool partition index (input). |
| `cmd_oh` | input | `[3:0]` | — | Command interface: oh (input (width `[3:0]`)). |
| `cmd_ow` | input | `[4:0]` | — | Command interface: ow (input (width `[4:0]`)). |
| `cmd_stride_h2` | input | `1` | — | Command interface: address or tensor row stride, h2 (input). |
| `cmd_stride_w2` | input | `1` | — | Command interface: address or tensor row stride, w2 (input). |
| `cmd_tail_valid` | input | `[11:0]` | — | Command interface: partial-tail lane indicator for incomplete last group, handshake valid qualifier (input (width `[11:0]`)). |
| `cmd_base_tag` | input | `[31:0]` | — | Command interface: base address or base index offset, transaction correlation tag (input (width `[31:0]`)). |
| `rsp_valid` | output | `1` | 0 | Unified response channel: handshake valid qualifier (output). |
| `rsp_ready` | input | `1` | — | Unified response channel: handshake ready backpressure indicator (input). |
| `rsp_activation` | output | `[1535:0]` | — (not assigned in reset branch) | Unified response channel: packed INT8 activation lanes (12x 16x S8) (output (width `[1535:0]`)). |
| `rsp_pool` | output | `1` | — (not assigned in reset branch) | Unified response channel: selected source/weight pool partition index (output). |
| `rsp_pixel_y` | output | `[3:0]` | — (not assigned in reset branch) | Unified response channel: pixel, tile spatial y index (output (width `[3:0]`)). |
| `rsp_pixel_x` | output | `[4:0]` | — (not assigned in reset branch) | Unified response channel: pixel, tile horizontal/spatial x index (output (width `[4:0]`)). |
| `rsp_tail_valid` | output | `[11:0]` | — (not assigned in reset branch) | Unified response channel: partial-tail lane indicator for incomplete last group, handshake valid qualifier (output (width `[11:0]`)). |
| `rsp_tag` | output | `[31:0]` | — (not assigned in reset branch) | Unified response channel: transaction correlation tag (output (width `[31:0]`)). |
| `pool_busy` | output | `[1:0]` | 0 | Source pool storage/status signal: active execution busy status (output (width `[1:0]`)). |
| `busy` | output | `1` | 0 | High while the module has an active operation or outstanding transaction in flight. |
| `fault` | output | `1` | 0 | Sticky module fault indicator asserted upon contract, protocol, or arithmetic violation. |
| `effective_mode_known` | output | `[1:0]` | 0 | Effective, operating mode selector, known/initialized status flag (output (width `[1:0]`)). |
| `effective_mode_load` | output | `[1:0]` | 0 | Effective, operating mode selector, load (output (width `[1:0]`)). |
| `native_a_ce` | output | `[63:0]` | — (not assigned in reset branch) | Physical BSRAM (SP/DPB) native port: operand/port A, BSRAM clock-enable (active high) (output (width `[63:0]`)). |
| `native_a_row` | output | `[639:0]` | — (not assigned in reset branch) | Physical BSRAM (SP/DPB) native port: operand/port A, BSRAM word address (row index) (output (width `[639:0]`)). |
| `native_a_byte_enable` | output | `[127:0]` | — (not assigned in reset branch) | Physical BSRAM (SP/DPB) native port: operand/port A, byte, enable (output (width `[127:0]`)). |
| `native_a_write_data` | output | `[1023:0]` | — (not assigned in reset branch) | Physical BSRAM (SP/DPB) native port: operand/port A, write, payload data word/vector (output (width `[1023:0]`)). |
| `native_a_read_data` | input | `[1023:0]` | — | Physical BSRAM (SP/DPB) native port: operand/port A, read, payload data word/vector (input (width `[1023:0]`)). |
| `native_b_ce` | output | `[63:0]` | — (not assigned in reset branch) | Physical BSRAM (SP/DPB) native port: operand/port B, BSRAM clock-enable (active high) (output (width `[63:0]`)). |
| `native_b_row` | output | `[639:0]` | — (not assigned in reset branch) | Physical BSRAM (SP/DPB) native port: operand/port B, BSRAM word address (row index) (output (width `[639:0]`)). |
| `native_b_read_data` | input | `[1023:0]` | — | Physical BSRAM (SP/DPB) native port: operand/port B, read, payload data word/vector (input (width `[1023:0]`)). |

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

C3 M1B10 production candidate: independent twelve-lane DW3x3 windows. Single clock, mandatory synchronous active-low reset, binary inputs only. No functional DV/native timing/loaded-data or graph-ownership qualification. Core native ports permit final integration to share ONE unchanged source pool with PW/OCR formatters. Local DW layout uses units2*PE+row_parity; full source capacity remains a separate unchanged two32-unit pool boundary. Loader input slices have the same widths/ordering as eits_source_pool. Command geometry OH1..8, OW1..16, strides1/2 defines materialized-halo patchHp=(OH-1)*SH+3, patchWp=(OW-1)*SW+3. Row word-countWw=ceil(Wp/2). Caller supplies the loaded-valid source lease and channel-group identity.

Elaborated behaviour is the RTL itself; the unit TB (Phases 2–6) checks it against the specification §A5.13 and the Python/contract oracles where they exist.

## 8. Algorithm / FSM

State/phase constants extracted from the RTL localparams:

`ST_IDLE`, `ST_GATHER`, `ST_CAPTURE`, `ST_FILL`, `ST_ISSUE`

Transitions are implemented in the clocked `case`/`if` chain on the state/phase register; the Phase 1 review checked the transition list against the specification diagram (see `reports/rtl_dv_20261109/PHASE1.md`).

## 9. Register Map

Not applicable: this module has no CPU-accessible bus/CSR registers.

## 10. Usage Constraints

- Standard valid/ready stability applies where a handshake pair is listed in §4.
- Guarded blocks: `guard_failed` (F) is registered and stops private work on the next cycle; `guard_kill` (K) is combinationally final and only blocks current-cycle side effects. `candidate_*` outputs are the raw pre-kill view (spec A4.1).
- Common reset must be applied after external DMA/CDC quarantine; payload is not cleared by reset.

## 11. Instantiation Template

```verilog
eits_dw_row_formatter_core #(
    .TRUSTED_CAPTURED_COMMAND (1'b0)
) u_eits_dw_row_formatter_core (
    .clk (/* input 1 */),
    .rst_n (/* input 1 */),
    .pool_mode_known (/* input [1:0] */),
    .pool_mode_load (/* input [1:0] */),
    .load_a_ce (/* input [63:0] */),
    .load_a_row (/* input [639:0] */),
    .load_a_byte_enable (/* input [127:0] */),
    .load_a_write_data (/* input [1023:0] */),
    .cmd_valid (/* input 1 */),
    .cmd_ready (/* output 1 */),
    .cmd_pool (/* input 1 */),
    .cmd_oh (/* input [3:0] */),
    .cmd_ow (/* input [4:0] */),
    .cmd_stride_h2 (/* input 1 */),
    .cmd_stride_w2 (/* input 1 */),
    .cmd_tail_valid (/* input [11:0] */),
    .cmd_base_tag (/* input [31:0] */),
    .rsp_valid (/* output 1 */),
    .rsp_ready (/* input 1 */),
    .rsp_activation (/* output [1535:0] */),
    .rsp_pool (/* output 1 */),
    .rsp_pixel_y (/* output [3:0] */),
    .rsp_pixel_x (/* output [4:0] */),
    .rsp_tail_valid (/* output [11:0] */),
    .rsp_tag (/* output [31:0] */),
    .pool_busy (/* output [1:0] */),
    .busy (/* output 1 */),
    .fault (/* output 1 */),
    .effective_mode_known (/* output [1:0] */),
    .effective_mode_load (/* output [1:0] */),
    .native_a_ce (/* output [63:0] */),
    .native_a_row (/* output [639:0] */),
    .native_a_byte_enable (/* output [127:0] */),
    .native_a_write_data (/* output [1023:0] */),
    .native_a_read_data (/* input [1023:0] */),
    .native_b_ce (/* output [63:0] */),
    .native_b_row (/* output [639:0] */),
    .native_b_read_data (/* input [1023:0] */)
);
```

