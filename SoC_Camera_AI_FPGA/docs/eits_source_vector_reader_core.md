# eits_source_vector_reader_core

Source: `hardware/fpga/rtl/eits_source_vector_reader.v` (lines 144–377). Specification: `docs/Specification.md` §A5.13. Generated from the RTL declaration (ports/parameters verbatim); functional prose is the RTL header contract.

## 1. Module Overview

C3 M1B9/M1B13: dense 1x1 / packed-S1 read transport over the unchanged full pool. This module instantiates eits_source_pool (64 DPB, two 65536-byte pools). It does not prove loaded data, address ownership, layout, or graph scheduling. All ports belong to the same clock domain; reset is synchronous and mandatory. Defined binary control/address/metadata inputs are a caller prerequisite. X/Z, internal upset recovery, native timing and functional DV are not qualified. Public ports: pool_mode_known/load[1:0]: per-pool external mode; known=1, load=0 is COMPUTE. load_a_ce[63:0], row[639:0], byte_enable[127:0], write_data[1023:0]: unchanged raw port-A loading slices (unit0 is LSB); no port-B write path.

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
| `req_valid` | input | `1` | — | Request channel: handshake valid qualifier (input). |
| `req_ready` | output | `1` | 0 | Request channel: handshake ready backpressure indicator (output). |
| `req_pool` | input | `1` | — | Request channel: selected source/weight pool partition index (input). |
| `req_depth_a` | input | `[1:0]` | — | Request channel: depth, operand/port A (input (width `[1:0]`)). |
| `req_depth_b` | input | `[1:0]` | — | Request channel: depth, operand/port B (input (width `[1:0]`)). |
| `req_row_a` | input | `[9:0]` | — | Request channel: BSRAM word address (row index), operand/port A (input (width `[9:0]`)). |
| `req_row_b` | input | `[9:0]` | — | Request channel: BSRAM word address (row index), operand/port B (input (width `[9:0]`)). |
| `req_selector` | input | `[3:0]` | — | Request channel: selector (input (width `[3:0]`)). |
| `req_packed_s1` | input | `1` | — | Request channel: packed, s1 (input). |
| `req_tail_valid` | input | `[15:0]` | — | Request channel: partial-tail lane indicator for incomplete last group, handshake valid qualifier (input (width `[15:0]`)). |
| `req_tag` | input | `[31:0]` | — | Request channel: transaction correlation tag (input (width `[31:0]`)). |
| `rsp_valid` | output | `1` | 2'd0 | Unified response channel: handshake valid qualifier (output). |
| `rsp_ready` | input | `1` | — | Unified response channel: handshake ready backpressure indicator (input). |
| `rsp_vector` | output | `[127:0]` | 0 | Unified response channel: vectortor (output (width `[127:0]`)). |
| `rsp_pool` | output | `1` | 0 | Unified response channel: selected source/weight pool partition index (output). |
| `rsp_tail_valid` | output | `[15:0]` | 0 | Unified response channel: partial-tail lane indicator for incomplete last group, handshake valid qualifier (output (width `[15:0]`)). |
| `rsp_tag` | output | `[31:0]` | 0 | Unified response channel: transaction correlation tag (output (width `[31:0]`)). |
| `pool_busy` | output | `[1:0]` | — (not assigned in reset branch) | Source pool storage/status signal: active execution busy status (output (width `[1:0]`)). |
| `fault` | output | `1` | 0 | Sticky module fault indicator asserted upon contract, protocol, or arithmetic violation. |
| `effective_mode_known` | output | `[1:0]` | — (not assigned in reset branch) | Effective, operating mode selector, known/initialized status flag (output (width `[1:0]`)). |
| `effective_mode_load` | output | `[1:0]` | — (not assigned in reset branch) | Effective, operating mode selector, load (output (width `[1:0]`)). |
| `native_a_ce` | output | `[63:0]` | — (not assigned in reset branch) | Physical BSRAM (SP/DPB) native port: operand/port A, BSRAM clock-enable (active high) (output (width `[63:0]`)). |
| `native_a_row` | output | `[639:0]` | — (not assigned in reset branch) | Physical BSRAM (SP/DPB) native port: operand/port A, BSRAM word address (row index) (output (width `[639:0]`)). |
| `native_a_byte_enable` | output | `[127:0]` | — (not assigned in reset branch) | Physical BSRAM (SP/DPB) native port: operand/port A, byte, enable (output (width `[127:0]`)). |
| `native_a_write_data` | output | `[1023:0]` | — (not assigned in reset branch) | Physical BSRAM (SP/DPB) native port: operand/port A, write, payload data word/vector (output (width `[1023:0]`)). |
| `native_b_ce` | output | `[63:0]` | — (not assigned in reset branch) | Physical BSRAM (SP/DPB) native port: operand/port B, BSRAM clock-enable (active high) (output (width `[63:0]`)). |
| `native_b_row` | output | `[639:0]` | — (not assigned in reset branch) | Physical BSRAM (SP/DPB) native port: operand/port B, BSRAM word address (row index) (output (width `[639:0]`)). |
| `native_a_read_data` | input | `[1023:0]` | — | Physical BSRAM (SP/DPB) native port: operand/port A, read, payload data word/vector (input (width `[1023:0]`)). |
| `native_b_read_data` | input | `[1023:0]` | — | Physical BSRAM (SP/DPB) native port: operand/port B, read, payload data word/vector (input (width `[1023:0]`)). |

## 4. Interface Protocol

Primary handshake: `req_valid` / `req_ready`. A transfer occurs on a rising edge where both are high. The payload must remain stable while valid is high and ready is low. Internal `candidate_*` handshakes are the raw pre-kill view (spec A4.1) and may be consumed on the cycle kill is asserted; public `valid`/`ready` are gated by the block's private-run/kill logic and must not be driven from current-K feedback.

Example transaction (standard valid/ready):

| Cycle | `req_valid` | `req_ready` | Event |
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

C3 M1B9/M1B13: dense 1x1 / packed-S1 read transport over the unchanged full pool. This module instantiates eits_source_pool (64 DPB, two 65536-byte pools). It does not prove loaded data, address ownership, layout, or graph scheduling. All ports belong to the same clock domain; reset is synchronous and mandatory. Defined binary control/address/metadata inputs are a caller prerequisite. X/Z, internal upset recovery, native timing and functional DV are not qualified. Public ports: pool_mode_known/load[1:0]: per-pool external mode; known=1, load=0 is COMPUTE. load_a_ce[63:0], row[639:0], byte_enable[127:0], write_data[1023:0]: unchanged raw port-A loading slices (unit0 is LSB); no port-B write path.

Elaborated behaviour is the RTL itself; the unit TB (Phases 2–6) checks it against the specification §A5.13 and the Python/contract oracles where they exist.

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
eits_source_vector_reader_core u_eits_source_vector_reader_core (
    .clk (/* input 1 */),
    .rst_n (/* input 1 */),
    .pool_mode_known (/* input [1:0] */),
    .pool_mode_load (/* input [1:0] */),
    .load_a_ce (/* input [63:0] */),
    .load_a_row (/* input [639:0] */),
    .load_a_byte_enable (/* input [127:0] */),
    .load_a_write_data (/* input [1023:0] */),
    .req_valid (/* input 1 */),
    .req_ready (/* output 1 */),
    .req_pool (/* input 1 */),
    .req_depth_a (/* input [1:0] */),
    .req_depth_b (/* input [1:0] */),
    .req_row_a (/* input [9:0] */),
    .req_row_b (/* input [9:0] */),
    .req_selector (/* input [3:0] */),
    .req_packed_s1 (/* input 1 */),
    .req_tail_valid (/* input [15:0] */),
    .req_tag (/* input [31:0] */),
    .rsp_valid (/* output 1 */),
    .rsp_ready (/* input 1 */),
    .rsp_vector (/* output [127:0] */),
    .rsp_pool (/* output 1 */),
    .rsp_tail_valid (/* output [15:0] */),
    .rsp_tag (/* output [31:0] */),
    .pool_busy (/* output [1:0] */),
    .fault (/* output 1 */),
    .effective_mode_known (/* output [1:0] */),
    .effective_mode_load (/* output [1:0] */),
    .native_a_ce (/* output [63:0] */),
    .native_a_row (/* output [639:0] */),
    .native_a_byte_enable (/* output [127:0] */),
    .native_a_write_data (/* output [1023:0] */),
    .native_b_ce (/* output [63:0] */),
    .native_b_row (/* output [639:0] */),
    .native_a_read_data (/* input [1023:0] */),
    .native_b_read_data (/* input [1023:0] */)
);
```

