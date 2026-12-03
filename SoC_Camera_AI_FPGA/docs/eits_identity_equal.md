# eits_identity_equal

Source: `hardware/fpga/rtl/eits_source_hub.v` (lines 1210–1254). Specification: `docs/Specification.md` §A4. Generated from the RTL declaration (ports/parameters verbatim); functional prose is the RTL header contract.

## 1. Module Overview

C3 M1B28: finite source transport owner, ONE full64DPB source pool. Mandatory common synchronous active-low reset; defined binary inputs. No response FIFO/copy stage, private reset/abort, DMA/CRC/layout proof or numeric/MAC/output completion is provided here. Trusted flags and generation are atomically published upstream and retained through RELEASE_ACK. W uses public packets/trusted flags/wrapper registers ONLY. W/O suppress physical CE/public handshakes immediately and latch a terminal fault. Current W/O NEVER drive core inputs; registered fault_q does. First-W/O hidden private acceptance/capture/pop is allowed even with physical CE0. Failed payload is invalid: no retry/release/resume, mandatory common reset.

## 2. Parameters

| Parameter | Default | Legal Range | Description |
|---|---|---|---|
| `WIDTH` | `64` | declared default; other values not exercised by the unit TB | width/behaviour parameter |
| `PAIR_TREE` | `0` | declared default; other values not exercised by the unit TB | width/behaviour parameter |

Cross-parameter constraints: see the RTL use of each parameter; no additional constraint is asserted here.

## 3. Ports

| Name | Direction | Width | Reset Value | Description |
|---|---|---|---|---|
| `lhs` | input | `[WIDTH-1:0]` | — | Lhs (input (width `[WIDTH-1:0]`)). |
| `rhs` | input | `[WIDTH-1:0]` | — | Rhs (input (width `[WIDTH-1:0]`)). |
| `equal` | output | `1` | — (not assigned in reset branch) | Equal (output). |

## 4. Interface Protocol

No valid/ready pair detected by name; drive inputs from the enclosing controller and sample outputs when their associated valid/strobe (if any) is high. See the port list.

## 5. Reset Behavior

Synchronous active-low (`rst_n`), per spec A5 convention.

Reset clears protocol/control state only; payload registers and native RAM payloads are not cleared. Outputs not assigned in the reset branch have no defined reset value (column §3).

## 6. Timing Characteristics

Latency/throughput are defined by the implemented pipeline and FSM; the unit TB records the measured value in `reports/rtl_dv_20261109/EVIDENCE.md`. No latency number is asserted here without a measurement.

Clock domain: single `clk` rising edge. No internal CDC.

## 7. Functional Description

C3 M1B28: finite source transport owner, ONE full64DPB source pool. Mandatory common synchronous active-low reset; defined binary inputs. No response FIFO/copy stage, private reset/abort, DMA/CRC/layout proof or numeric/MAC/output completion is provided here. Trusted flags and generation are atomically published upstream and retained through RELEASE_ACK. W uses public packets/trusted flags/wrapper registers ONLY. W/O suppress physical CE/public handshakes immediately and latch a terminal fault. Current W/O NEVER drive core inputs; registered fault_q does. First-W/O hidden private acceptance/capture/pop is allowed even with physical CE0. Failed payload is invalid: no retry/release/resume, mandatory common reset.

Elaborated behaviour is the RTL itself; the unit TB (Phases 2–6) checks it against the specification §A4 and the Python/contract oracles where they exist.

## 8. Algorithm / FSM

State/phase constants extracted from the RTL localparams:

`P_EMPTY`, `P_BOUND`, `P_RUN`, `P_DRAIN`, `P_DONE_ACK`, `P_RELEASE`, `P_RELEASE_ACK`, `K_DENSE`, `K_DW`, `K_STEM`, `K_OCR`, `C_BIND`, `C_START`, `C_RELEASE`, `R_DONE`, `R_RELEASE`

Transitions are implemented in the clocked `case`/`if` chain on the state/phase register; the Phase 1 review checked the transition list against the specification diagram (see `reports/rtl_dv_20261109/PHASE1.md`).

## 9. Register Map

Not applicable: this module has no CPU-accessible bus/CSR registers.

## 10. Usage Constraints

- Standard valid/ready stability applies where a handshake pair is listed in §4.
- Guarded blocks: `guard_failed` (F) is registered and stops private work on the next cycle; `guard_kill` (K) is combinationally final and only blocks current-cycle side effects. `candidate_*` outputs are the raw pre-kill view (spec A4.1).
- Common reset must be applied after external DMA/CDC quarantine; payload is not cleared by reset.

## 11. Instantiation Template

```verilog
eits_identity_equal #(
    .WIDTH (64),
    .PAIR_TREE (0)
) u_eits_identity_equal (
    .lhs (/* input [WIDTH-1:0] */),
    .rhs (/* input [WIDTH-1:0] */),
    .equal (/* output 1 */)
);
```

