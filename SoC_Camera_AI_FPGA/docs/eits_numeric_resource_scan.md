# eits_numeric_resource_scan

Source: `hardware/fpga/rtl/eits_numeric_resource_scan.v` (lines 11–226). Specification: `docs/Specification.md` §A4. Generated from the RTL declaration (ports/parameters verbatim); functional prose is the RTL header contract.

## 1. Module Overview

C3 R19C resource-only scan envelope; eight scalar physical ports. Contract SHA256: cafa9b91c6dbb06c6a52d13552e0ae8c83cba8b426a0aaf6d61a6654ae72d6ca One unchanged numeric child; all 179 ports have literal named connections. Declared storage is 7933 staging + 7933 holding + 5534 snapshot = 21400 bits. Register-local syn_preserve requests do not prove mapped storage retention. Reset reaches only the child. Program bit 0 first while reset is asserted, commit the complete record, hold another reset edge, then release reset. Initial scan payload is unqualified; no executor, handshake or valid filter. Fresh synthesis changes the boundary; this is not unchanged-VG import, functional verification, service timing or complete-device resource proof.

## 2. Parameters

None.

## 3. Ports

| Name | Direction | Width | Reset Value | Description |
|---|---|---|---|---|
| `clk` | input | `1` | — | System clock rising-edge reference. |
| `rst_n` | input | `1` | — | Synchronous active-low reset. |
| `scan_in` | input | `1` | — | Scan, in (input). |
| `input_shift` | input | `1` | — | Input, 6-bit right arithmetic shift count(s) for RNE rounding (input). |
| `input_commit` | input | `1` | — | Input, commit (input). |
| `output_capture` | input | `1` | — | Output, capture (input). |
| `output_shift` | input | `1` | — | Output, 6-bit right arithmetic shift count(s) for RNE rounding (input). |
| `scan_out` | output | `1` | — (not assigned in reset branch) | Scan, out (output). |

## 4. Interface Protocol

No valid/ready pair detected by name; drive inputs from the enclosing controller and sample outputs when their associated valid/strobe (if any) is high. See the port list.

## 5. Reset Behavior

Synchronous active-low (`rst_n`), per spec A5 convention.

Reset clears protocol/control state only; payload registers and native RAM payloads are not cleared. Outputs not assigned in the reset branch have no defined reset value (column §3).

## 6. Timing Characteristics

Latency/throughput are defined by the implemented pipeline and FSM; the unit TB records the measured value in `reports/rtl_dv_20261109/EVIDENCE.md`. No latency number is asserted here without a measurement.

Clock domain: single `clk` rising edge. No internal CDC.

## 7. Functional Description

C3 R19C resource-only scan envelope; eight scalar physical ports. Contract SHA256: cafa9b91c6dbb06c6a52d13552e0ae8c83cba8b426a0aaf6d61a6654ae72d6ca One unchanged numeric child; all 179 ports have literal named connections. Declared storage is 7933 staging + 7933 holding + 5534 snapshot = 21400 bits. Register-local syn_preserve requests do not prove mapped storage retention. Reset reaches only the child. Program bit 0 first while reset is asserted, commit the complete record, hold another reset edge, then release reset. Initial scan payload is unqualified; no executor, handshake or valid filter. Fresh synthesis changes the boundary; this is not unchanged-VG import, functional verification, service timing or complete-device resource proof.

Elaborated behaviour is the RTL itself; the unit TB (Phases 2–6) checks it against the specification §A4 and the Python/contract oracles where they exist.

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
eits_numeric_resource_scan u_eits_numeric_resource_scan (
    .clk (/* input 1 */),
    .rst_n (/* input 1 */),
    .scan_in (/* input 1 */),
    .input_shift (/* input 1 */),
    .input_commit (/* input 1 */),
    .output_capture (/* input 1 */),
    .output_shift (/* input 1 */),
    .scan_out (/* output 1 */)
);
```

