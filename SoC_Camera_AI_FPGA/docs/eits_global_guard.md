# eits_global_guard

Source: `hardware/fpga/rtl/eits_global_guard.v` (lines 10–200). Specification: `docs/Specification.md` §A4.1, A5.6. Generated from the RTL declaration (ports/parameters verbatim); functional prose is the RTL header contract.

## 1. Module Overview

C3 M1B67: reset-only global failure latch and first-fault diagnostic. Slots are fixed: 0 hub, 1 RQ, 2 state, 3 output, 4 joins; slot0 is LSB. Inputs must be original pre-kill observations and coherent current records. K must not feed these records, validators, capacity, or candidate handshakes. F may stop private work next cycle; K is only a final side-effect guard. No child, registry, DDR, release, retry, or diagnostic-clear logic exists here. Common synchronous reset clears control validity, not retained payload data. Unknown references retain available literal fields with reference_valid=0. Raw diagnostic fields while diagnostic_valid=0 are not semantic records.

## 2. Parameters

None.

## 3. Ports

| Name | Direction | Width | Reset Value | Description |
|---|---|---|---|---|
| `clk` | input | `1` | — | System clock rising-edge reference. |
| `rst_n` | input | `1` | — | Synchronous active-low reset. |
| `parent_cause` | input | `1` | — | Conv parent adapter handshake/metadata: cause (input). |
| `parent_code` | input | `[7:0]` | — | Conv parent adapter handshake/metadata: code (input (width `[7:0]`)). |
| `parent_origin` | input | `[1:0]` | — | Conv parent adapter handshake/metadata: origin (input (width `[1:0]`)). |
| `parent_available` | input | `[4:0]` | — | Conv parent adapter handshake/metadata: available (input (width `[4:0]`)). |
| `parent_transaction_tag` | input | `[31:0]` | — | Conv parent adapter handshake/metadata: transaction, transaction correlation tag (input (width `[31:0]`)). |
| `parent_context_tag` | input | `[31:0]` | — | Conv parent adapter handshake/metadata: context, transaction correlation tag (input (width `[31:0]`)). |
| `parent_source_tag` | input | `[31:0]` | — | Conv parent adapter handshake/metadata: source, transaction correlation tag (input (width `[31:0]`)). |
| `parent_destination_tag` | input | `[31:0]` | — | Conv parent adapter handshake/metadata: destination, transaction correlation tag (input (width `[31:0]`)). |
| `parent_lane_error` | input | `[11:0]` | — | Conv parent adapter handshake/metadata: lane, per-lane or transaction error flag(s) (input (width `[11:0]`)). |
| `parent_reference_valid` | input | `1` | — | Conv parent adapter handshake/metadata: reference, handshake valid qualifier (input). |
| `parent_reference_available` | input | `[6:0]` | — | Conv parent adapter handshake/metadata: reference, available (input (width `[6:0]`)). |
| `parent_reference_bundle` | input | `[511:0]` | — | Conv parent adapter handshake/metadata: reference, bundle (input (width `[511:0]`)). |
| `module_W` | input | `[4:0]` | — | Module-level identity/status field: W (input (width `[4:0]`)). |
| `module_O` | input | `[4:0]` | — | Module-level identity/status field: O (input (width `[4:0]`)). |
| `module_local_sticky` | input | `[4:0]` | — | Module-level identity/status field: local, sticky (input (width `[4:0]`)). |
| `module_code` | input | `[39:0]` | — | Module-level identity/status field: code (input (width `[39:0]`)). |
| `module_origin` | input | `[9:0]` | — | Module-level identity/status field: origin (input (width `[9:0]`)). |
| `module_available` | input | `[24:0]` | — | Module-level identity/status field: available (input (width `[24:0]`)). |
| `module_transaction_tag` | input | `[159:0]` | — | Module-level identity/status field: transaction, transaction correlation tag (input (width `[159:0]`)). |
| `module_context_tag` | input | `[159:0]` | — | Module-level identity/status field: context, transaction correlation tag (input (width `[159:0]`)). |
| `module_source_tag` | input | `[159:0]` | — | Module-level identity/status field: source, transaction correlation tag (input (width `[159:0]`)). |
| `module_destination_tag` | input | `[159:0]` | — | Module-level identity/status field: destination, transaction correlation tag (input (width `[159:0]`)). |
| `module_lane_error` | input | `[59:0]` | — | Module-level identity/status field: lane, per-lane or transaction error flag(s) (input (width `[59:0]`)). |
| `module_reference_valid` | input | `[4:0]` | — | Module-level identity/status field: reference, handshake valid qualifier (input (width `[4:0]`)). |
| `module_reference_available` | input | `[34:0]` | — | Module-level identity/status field: reference, available (input (width `[34:0]`)). |
| `module_reference_bundle` | input | `[2559:0]` | — | Module-level identity/status field: reference, bundle (input (width `[2559:0]`)). |
| `failed` | output | `1` | 0 | Registered failure latch (output). |
| `kill` | output | `1` | 0 | Combinational kill suppress signal (output). |
| `diagnostic_valid` | output | `1` | 0 | Latched diagnostic snapshot for handshake valid qualifier (output). |
| `diagnostic_module` | output | `[3:0]` | 4'd0 | Latched diagnostic snapshot for module (output (width `[3:0]`)). |
| `diagnostic_category` | output | `[1:0]` | 2'd0 | Latched diagnostic snapshot for category (output (width `[1:0]`)). |
| `diagnostic_code` | output | `[7:0]` | 8'd0 | Latched diagnostic snapshot for code (output (width `[7:0]`)). |
| `diagnostic_origin` | output | `[1:0]` | — (not assigned in reset branch) | Latched diagnostic snapshot for origin (output (width `[1:0]`)). |
| `diagnostic_available` | output | `[4:0]` | — (not assigned in reset branch) | Latched diagnostic snapshot for available (output (width `[4:0]`)). |
| `diagnostic_transaction_tag` | output | `[31:0]` | — (not assigned in reset branch) | Latched diagnostic snapshot for transaction, transaction correlation tag (output (width `[31:0]`)). |
| `diagnostic_context_tag` | output | `[31:0]` | — (not assigned in reset branch) | Latched diagnostic snapshot for context, transaction correlation tag (output (width `[31:0]`)). |
| `diagnostic_source_tag` | output | `[31:0]` | — (not assigned in reset branch) | Latched diagnostic snapshot for source, transaction correlation tag (output (width `[31:0]`)). |
| `diagnostic_destination_tag` | output | `[31:0]` | — (not assigned in reset branch) | Latched diagnostic snapshot for destination, transaction correlation tag (output (width `[31:0]`)). |
| `diagnostic_lane_error` | output | `[11:0]` | — (not assigned in reset branch) | Latched diagnostic snapshot for lane, per-lane or transaction error flag(s) (output (width `[11:0]`)). |
| `diagnostic_reference_valid` | output | `1` | — (not assigned in reset branch) | Latched diagnostic snapshot for reference, handshake valid qualifier (output). |
| `diagnostic_reference_available` | output | `[6:0]` | — (not assigned in reset branch) | Latched diagnostic snapshot for reference, available (output (width `[6:0]`)). |
| `diagnostic_reference_bundle` | output | `[511:0]` | — (not assigned in reset branch) | Latched diagnostic snapshot for reference, bundle (output (width `[511:0]`)). |

## 4. Interface Protocol

No valid/ready pair detected by name; drive inputs from the enclosing controller and sample outputs when their associated valid/strobe (if any) is high. See the port list.

## 5. Reset Behavior

Synchronous active-low (`rst_n`), per spec A5 convention.

Reset clears protocol/control state only; payload registers and native RAM payloads are not cleared. Outputs not assigned in the reset branch have no defined reset value (column §3).

## 6. Timing Characteristics

Latency/throughput are defined by the implemented pipeline and FSM; the unit TB records the measured value in `reports/rtl_dv_20261109/EVIDENCE.md`. No latency number is asserted here without a measurement.

Clock domain: single `clk` rising edge. No internal CDC.

## 7. Functional Description

C3 M1B67: reset-only global failure latch and first-fault diagnostic. Slots are fixed: 0 hub, 1 RQ, 2 state, 3 output, 4 joins; slot0 is LSB. Inputs must be original pre-kill observations and coherent current records. K must not feed these records, validators, capacity, or candidate handshakes. F may stop private work next cycle; K is only a final side-effect guard. No child, registry, DDR, release, retry, or diagnostic-clear logic exists here. Common synchronous reset clears control validity, not retained payload data. Unknown references retain available literal fields with reference_valid=0. Raw diagnostic fields while diagnostic_valid=0 are not semantic records.

Elaborated behaviour is the RTL itself; the unit TB (Phases 2–6) checks it against the specification §A4.1, A5.6 and the Python/contract oracles where they exist.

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
eits_global_guard u_eits_global_guard (
    .clk (/* input 1 */),
    .rst_n (/* input 1 */),
    .parent_cause (/* input 1 */),
    .parent_code (/* input [7:0] */),
    .parent_origin (/* input [1:0] */),
    .parent_available (/* input [4:0] */),
    .parent_transaction_tag (/* input [31:0] */),
    .parent_context_tag (/* input [31:0] */),
    .parent_source_tag (/* input [31:0] */),
    .parent_destination_tag (/* input [31:0] */),
    .parent_lane_error (/* input [11:0] */),
    .parent_reference_valid (/* input 1 */),
    .parent_reference_available (/* input [6:0] */),
    .parent_reference_bundle (/* input [511:0] */),
    .module_W (/* input [4:0] */),
    .module_O (/* input [4:0] */),
    .module_local_sticky (/* input [4:0] */),
    .module_code (/* input [39:0] */),
    .module_origin (/* input [9:0] */),
    .module_available (/* input [24:0] */),
    .module_transaction_tag (/* input [159:0] */),
    .module_context_tag (/* input [159:0] */),
    .module_source_tag (/* input [159:0] */),
    .module_destination_tag (/* input [159:0] */),
    .module_lane_error (/* input [59:0] */),
    .module_reference_valid (/* input [4:0] */),
    .module_reference_available (/* input [34:0] */),
    .module_reference_bundle (/* input [2559:0] */),
    .failed (/* output 1 */),
    .kill (/* output 1 */),
    .diagnostic_valid (/* output 1 */),
    .diagnostic_module (/* output [3:0] */),
    .diagnostic_category (/* output [1:0] */),
    .diagnostic_code (/* output [7:0] */),
    .diagnostic_origin (/* output [1:0] */),
    .diagnostic_available (/* output [4:0] */),
    .diagnostic_transaction_tag (/* output [31:0] */),
    .diagnostic_context_tag (/* output [31:0] */),
    .diagnostic_source_tag (/* output [31:0] */),
    .diagnostic_destination_tag (/* output [31:0] */),
    .diagnostic_lane_error (/* output [11:0] */),
    .diagnostic_reference_valid (/* output 1 */),
    .diagnostic_reference_available (/* output [6:0] */),
    .diagnostic_reference_bundle (/* output [511:0] */)
);
```

