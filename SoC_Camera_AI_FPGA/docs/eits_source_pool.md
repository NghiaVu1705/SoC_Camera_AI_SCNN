# eits_source_pool

Source: `hardware/fpga/rtl/eits_source_pool.v` (lines 30–99). Specification: `docs/Specification.md` §A3.4, A4. Generated from the RTL declaration (ports/parameters verbatim); functional prose is the RTL header contract.

## 1. Module Overview

C3 M1B5 primitive/port boundary only: two full 65536-byte source pools. Each pool has 32 native DPB units, each 1024 x 16 data bits (no parity). Fixed packing: unit index = pool*32 + unit; unit0 is the LSB slice. A row slice has 10 bits, a data slice 16 bits, a byte-enable slice 2 bits. pool_mode_known=0 or rst_n=0 disables every native CE/write enable. With a known mode, pool_mode_load=1 permits port A writes only; port B is disabled. pool_mode_load=0 permits A/B reads only; both WEs are zero. This excludes cross-port read/write and write/write collisions by mode. Simultaneous A/B reads, including the same native address, are permitted. The caller must drive defined mode bits in this single clock domain.

## 2. Parameters

None.

## 3. Ports

| Name | Direction | Width | Reset Value | Description |
|---|---|---|---|---|
| `clk` | input | `1` | — | System clock rising-edge reference. |
| `rst_n` | input | `1` | — | Synchronous active-low reset. |
| `pool_mode_known` | input | `[1:0]` | — | Indicates active source-pool allocation mode is valid and bound. |
| `pool_mode_load` | input | `[1:0]` | — | Indicates source pool is in batch load mode versus inference read mode. |
| `port_a_ce` | input | `[63:0]` | — | Port, operand/port A, BSRAM clock-enable (active high) (input (width `[63:0]`)). |
| `port_a_row` | input | `[639:0]` | — | Port, operand/port A, BSRAM word address (row index) (input (width `[639:0]`)). |
| `port_a_byte_enable` | input | `[127:0]` | — | Port, operand/port A, byte, enable (input (width `[127:0]`)). |
| `port_a_write_data` | input | `[1023:0]` | — | Port, operand/port A, write, payload data word/vector (input (width `[1023:0]`)). |
| `port_a_read_data` | output | `[1023:0]` | — (not assigned in reset branch) | Port, operand/port A, read, payload data word/vector (output (width `[1023:0]`)). |
| `port_b_ce` | input | `[63:0]` | — | Port, operand/port B, BSRAM clock-enable (active high) (input (width `[63:0]`)). |
| `port_b_row` | input | `[639:0]` | — | Port, operand/port B, BSRAM word address (row index) (input (width `[639:0]`)). |
| `port_b_read_data` | output | `[1023:0]` | — (not assigned in reset branch) | Port, operand/port B, read, payload data word/vector (output (width `[1023:0]`)). |

## 4. Interface Protocol

No valid/ready pair detected by name; drive inputs from the enclosing controller and sample outputs when their associated valid/strobe (if any) is high. See the port list.

## 5. Reset Behavior

Synchronous active-low (`rst_n`), per spec A5 convention.

Reset clears protocol/control state only; payload registers and native RAM payloads are not cleared. Outputs not assigned in the reset branch have no defined reset value (column §3).

## 6. Timing Characteristics

Latency/throughput are defined by the implemented pipeline and FSM; the unit TB records the measured value in `reports/rtl_dv_20261109/EVIDENCE.md`. No latency number is asserted here without a measurement.

Clock domain: single `clk` rising edge. No internal CDC.

## 7. Functional Description

C3 M1B5 primitive/port boundary only: two full 65536-byte source pools. Each pool has 32 native DPB units, each 1024 x 16 data bits (no parity). Fixed packing: unit index = pool*32 + unit; unit0 is the LSB slice. A row slice has 10 bits, a data slice 16 bits, a byte-enable slice 2 bits. pool_mode_known=0 or rst_n=0 disables every native CE/write enable. With a known mode, pool_mode_load=1 permits port A writes only; port B is disabled. pool_mode_load=0 permits A/B reads only; both WEs are zero. This excludes cross-port read/write and write/write collisions by mode. Simultaneous A/B reads, including the same native address, are permitted. The caller must drive defined mode bits in this single clock domain.

Elaborated behaviour is the RTL itself; the unit TB (Phases 2–6) checks it against the specification §A3.4, A4 and the Python/contract oracles where they exist.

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
eits_source_pool u_eits_source_pool (
    .clk (/* input 1 */),
    .rst_n (/* input 1 */),
    .pool_mode_known (/* input [1:0] */),
    .pool_mode_load (/* input [1:0] */),
    .port_a_ce (/* input [63:0] */),
    .port_a_row (/* input [639:0] */),
    .port_a_byte_enable (/* input [127:0] */),
    .port_a_write_data (/* input [1023:0] */),
    .port_a_read_data (/* output [1023:0] */),
    .port_b_ce (/* input [63:0] */),
    .port_b_row (/* input [639:0] */),
    .port_b_read_data (/* output [1023:0] */)
);
```

