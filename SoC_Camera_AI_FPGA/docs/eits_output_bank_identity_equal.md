# eits_output_bank_identity_equal

Source: `hardware/fpga/rtl/eits_output_store_core.v` (lines 1093–1119). Specification: `docs/Specification.md` §A5.2. Generated from the RTL declaration (ports/parameters verbatim); functional prose is the RTL header contract.

## 1. Module Overview

C3 M1B76 native output-store boundary. Inputs must be known binary after common reset. Tags are correlations, not DDR addresses or full provenance. Only the parent may certify immutable registry membership, external refs, and backend useful-byte retirement. No DMA/frame/numeric proof is supplied. GLOBAL_GUARD=1 adds registered failed/private-stop F and final-only K. Candidate validators/capacity never consume current K or actual public ACK. Local faults freeze semantic state in BOTH modes until common reset. Reset invalidates protocol state; payloads and native RAM are not cleared.

## 2. Parameters

None.

## 3. Ports

| Name | Direction | Width | Reset Value | Description |
|---|---|---|---|---|
| `lhs` | input | `[159:0]` | — | Lhs (input (width `[159:0]`)). |
| `rhs` | input | `[159:0]` | — | Rhs (input (width `[159:0]`)). |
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

C3 M1B76 native output-store boundary. Inputs must be known binary after common reset. Tags are correlations, not DDR addresses or full provenance. Only the parent may certify immutable registry membership, external refs, and backend useful-byte retirement. No DMA/frame/numeric proof is supplied. GLOBAL_GUARD=1 adds registered failed/private-stop F and final-only K. Candidate validators/capacity never consume current K or actual public ACK. Local faults freeze semantic state in BOTH modes until common reset. Reset invalidates protocol state; payloads and native RAM are not cleared.

Elaborated behaviour is the RTL itself; the unit TB (Phases 2–6) checks it against the specification §A5.2 and the Python/contract oracles where they exist.

## 8. Algorithm / FSM

State/phase constants extracted from the RTL localparams:

`BANK_UNBOUND`, `BANK_BIND_WAIT`, `BANK_ACTIVE`, `BANK_RELEASE_WAIT`, `REGION_FREE`, `CLAIM_WAIT`, `FILL`, `FULL`, `SEAL_WAIT`, `DRAIN`, `WAIT_DDR`, `RETIRED`, `RELEASE_WAIT`, `RAW_WAIT`, `RAW_ACTIVE`, `RAW_RELEASE_WAIT`, `BANK_BIND`, `TILE_CLAIM`, `SEAL`, `RETIRE`, `RELEASE`, `RAW_CLAIM`, `RAW_RELEASE`, `BANK_RELEASE`

Transitions are implemented in the clocked `case`/`if` chain on the state/phase register; the Phase 1 review checked the transition list against the specification diagram (see `reports/rtl_dv_20261109/PHASE1.md`).

## 9. Register Map

Not applicable: this module has no CPU-accessible bus/CSR registers.

## 10. Usage Constraints

- Standard valid/ready stability applies where a handshake pair is listed in §4.
- Guarded blocks: `guard_failed` (F) is registered and stops private work on the next cycle; `guard_kill` (K) is combinationally final and only blocks current-cycle side effects. `candidate_*` outputs are the raw pre-kill view (spec A4.1).
- Common reset must be applied after external DMA/CDC quarantine; payload is not cleared by reset.

## 11. Instantiation Template

```verilog
eits_output_bank_identity_equal u_eits_output_bank_identity_equal (
    .lhs (/* input [159:0] */),
    .rhs (/* input [159:0] */),
    .equal (/* output 1 */)
);
```

