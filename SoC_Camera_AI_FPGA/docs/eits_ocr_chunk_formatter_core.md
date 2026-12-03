# eits_ocr_chunk_formatter_core

Source: `hardware/fpga/rtl/eits_ocr_chunk_formatter.v` (lines 104–522). Specification: `docs/Specification.md` §A5.13. Generated from the RTL declaration (ports/parameters verbatim); functional prose is the RTL header contract.

## 1. Module Overview

C3 M1B23 production candidate for frozen /graphs/4/layers/10 context_1x5. Mandatory synchronous active-low reset, defined binary single-clock inputs. Cin128, KH1/KW5/stride1, Ho1, OW16/8, materialized patch1x20/1x12. Dense8x4 source layout: stripe=channel%8, depth0, channelgroup=channel/8. Native unit=pool*32+4*stripe; firstrow=chunk*Ww+floor(pixel/2), Ww10/6. The caller binds graph/layout/tile/OC-group/loaded lease/generation/job. Module tag32 is not full frame identity; zero halo is already materialized. Exactly three40-byte chunks, each eight channels' five ordered taps. Slots are FREE/RESERVED/READY. Reserve BEFORE phase0; phase1 and its final return are guaranteed by that reservation. No raw48-byte buffer or copy stage.

## 2. Parameters

None.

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
| `cmd_edge8` | input | `1` | — | Command interface: edge8 (input). |
| `cmd_base_tag` | input | `[31:0]` | — | Command interface: base address or base index offset, transaction correlation tag (input (width `[31:0]`)). |
| `rsp_valid` | output | `1` | 0 | Unified response channel: handshake valid qualifier (output). |
| `rsp_ready` | input | `1` | — | Unified response channel: handshake ready backpressure indicator (input). |
| `rsp_activation` | output | `[127:0]` | — (not assigned in reset branch) | Unified response channel: packed INT8 activation lanes (12x 16x S8) (output (width `[127:0]`)). |
| `rsp_pool` | output | `1` | — (not assigned in reset branch) | Unified response channel: selected source/weight pool partition index (output). |
| `rsp_edge8` | output | `1` | — (not assigned in reset branch) | Unified response channel: edge8 (output). |
| `rsp_pixel` | output | `[3:0]` | — (not assigned in reset branch) | Unified response channel: pixel (output (width `[3:0]`)). |
| `rsp_k_block` | output | `[5:0]` | — (not assigned in reset branch) | Unified response channel: k, block (output (width `[5:0]`)). |
| `rsp_first` | output | `1` | — (not assigned in reset branch) | Unified response channel: asserted on the first K-reduction beat of an accumulator group (output). |
| `rsp_last` | output | `1` | — (not assigned in reset branch) | Unified response channel: asserted on the final K-reduction beat of an accumulator group (output). |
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

C3 M1B23 production candidate for frozen /graphs/4/layers/10 context_1x5. Mandatory synchronous active-low reset, defined binary single-clock inputs. Cin128, KH1/KW5/stride1, Ho1, OW16/8, materialized patch1x20/1x12. Dense8x4 source layout: stripe=channel%8, depth0, channelgroup=channel/8. Native unit=pool*32+4*stripe; firstrow=chunk*Ww+floor(pixel/2), Ww10/6. The caller binds graph/layout/tile/OC-group/loaded lease/generation/job. Module tag32 is not full frame identity; zero halo is already materialized. Exactly three40-byte chunks, each eight channels' five ordered taps. Slots are FREE/RESERVED/READY. Reserve BEFORE phase0; phase1 and its final return are guaranteed by that reservation. No raw48-byte buffer or copy stage.

Elaborated behaviour is the RTL itself; the unit TB (Phases 2–6) checks it against the specification §A5.13 and the Python/contract oracles where they exist.

## 8. Algorithm / FSM

State/phase constants extracted from the RTL localparams:

`S_FREE`, `S_RESERVED`, `S_READY`

Transitions are implemented in the clocked `case`/`if` chain on the state/phase register; the Phase 1 review checked the transition list against the specification diagram (see `reports/rtl_dv_20261109/PHASE1.md`).

## 9. Register Map

Not applicable: this module has no CPU-accessible bus/CSR registers.

## 10. Usage Constraints

- Standard valid/ready stability applies where a handshake pair is listed in §4.
- Guarded blocks: `guard_failed` (F) is registered and stops private work on the next cycle; `guard_kill` (K) is combinationally final and only blocks current-cycle side effects. `candidate_*` outputs are the raw pre-kill view (spec A4.1).
- Common reset must be applied after external DMA/CDC quarantine; payload is not cleared by reset.

## 11. Instantiation Template

```verilog
eits_ocr_chunk_formatter_core u_eits_ocr_chunk_formatter_core (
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
    .cmd_edge8 (/* input 1 */),
    .cmd_base_tag (/* input [31:0] */),
    .rsp_valid (/* output 1 */),
    .rsp_ready (/* input 1 */),
    .rsp_activation (/* output [127:0] */),
    .rsp_pool (/* output 1 */),
    .rsp_edge8 (/* output 1 */),
    .rsp_pixel (/* output [3:0] */),
    .rsp_k_block (/* output [5:0] */),
    .rsp_first (/* output 1 */),
    .rsp_last (/* output 1 */),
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

