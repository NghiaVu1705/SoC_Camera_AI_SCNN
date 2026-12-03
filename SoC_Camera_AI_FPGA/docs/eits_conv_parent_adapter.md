# eits_conv_parent_adapter

Source: `hardware/fpga/rtl/eits_conv_parent_adapter.v` (lines 20–873). Specification: `docs/Specification.md` §A5.10. Generated from the RTL declaration (ports/parameters verbatim); functional prose is the RTL header contract.

## 1. Module Overview

M1B173 full512 two-call reference mapping trial SHA256: M1B172 dual full-proof mapping trial SHA256: C3 M1B162 metadata publication/native PLAN parent; always F/K guarded. Frozen M1B162 chapter SHA256 (exact leading LF, before M1S4): Frozen M1B165 cause-specific diagnostic amendment SHA256 (before M1S5): M1B167 registered registry lifetime SHA256: Exactly one PROOF2549 and 75 control bits; no COMMAND/payload snapshot, child, RAM, numerical stage, per-pixel ring or speculative PLAN advance. Parent COMMAND immutability, finite/package/full-command verification, physical publication and retirement flags are trusted upstream promises.

## 2. Parameters

None.

## 3. Ports

| Name | Direction | Width | Reset Value | Description |
|---|---|---|---|---|
| `clk` | input | `1` | — | System clock rising-edge reference. |
| `rst_n` | input | `1` | — | Synchronous active-low reset. |
| `guard_failed` | input | `1` | — | Registered global guard failure flag (F); stops private execution on subsequent cycles. |
| `guard_kill` | input | `1` | — | Combinational global guard kill signal (K); suppresses side effects on the current cycle. |
| `setup_valid` | input | `1` | — | Setup, handshake valid qualifier (input). |
| `setup_command` | input | `[3311:0]` | — | Setup, command (input (width `[3311:0]`)). |
| `proof_valid` | input | `1` | — | Proof, handshake valid qualifier (input). |
| `proof_record` | input | `[2548:0]` | — | Proof, record (input (width `[2548:0]`)). |
| `conv_cmd_ready` | input | `1` | — | Convolution datapath interface: cmd, handshake ready backpressure indicator (input). |
| `conv_candidate_cmd_ready` | input | `1` | — | Convolution datapath interface: candidate, cmd, handshake ready backpressure indicator (input). |
| `conv_retained_command` | input | `[3311:0]` | — | Convolution datapath interface: retained, command (input (width `[3311:0]`)). |
| `conv_plan_ready` | input | `1` | — | Convolution datapath interface: plan, handshake ready backpressure indicator (input). |
| `conv_candidate_plan_ready` | input | `1` | — | Convolution datapath interface: candidate, plan, handshake ready backpressure indicator (input). |
| `conv_done_valid` | input | `1` | — | Convolution datapath interface: done, handshake valid qualifier (input). |
| `conv_candidate_done_valid` | input | `1` | — | Convolution datapath interface: candidate, done, handshake valid qualifier (input). |
| `conv_done_ready` | input | `1` | — | Convolution datapath interface: done, handshake ready backpressure indicator (input). |
| `conv_done_record` | input | `[148:0]` | — | Convolution datapath interface: done, record (input (width `[148:0]`)). |
| `parent_source_status` | input | `[135:0]` | — | Conv parent adapter handshake/metadata: source, status (input (width `[135:0]`)). |
| `parent_weight_bind` | input | `[142:0]` | — | Conv parent adapter handshake/metadata: packed INT8 weight lanes (12x 16x S8), bind (input (width `[142:0]`)). |
| `parent_output_bind` | input | `[532:0]` | — | Conv parent adapter handshake/metadata: output, bind (input (width `[532:0]`)). |
| `parent_weight_read_reserved` | input | `1` | — | Conv parent adapter handshake/metadata: packed INT8 weight lanes (12x 16x S8), read, reserved (input). |
| `parent_output_fill_reserved` | input | `1` | — | Conv parent adapter handshake/metadata: output, fill, reserved (input). |
| `parent_numeric_registry_verified` | input | `1` | — | Conv parent adapter handshake/metadata: numeric, registry, verified (input). |
| `parent_numeric_quiescent` | input | `1` | — | Conv parent adapter handshake/metadata: numeric, quiescent (input). |
| `parent_hub_empty_raw` | input | `1` | — | Conv parent adapter handshake/metadata: hub, FIFO/queue empty status flag, raw (input). |
| `parent_weight_read_idle_raw` | input | `1` | — | Conv parent adapter handshake/metadata: packed INT8 weight lanes (12x 16x S8), read, idle, raw (input). |
| `release_valid` | input | `1` | — | Release, handshake valid qualifier (input). |
| `release_record` | input | `[2586:0]` | — | Release, record (input (width `[2586:0]`)). |
| `setup_ready` | output | `1` | 0 | Setup, handshake ready backpressure indicator (output). |
| `candidate_setup_ready` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — setup, handshake ready backpressure indicator (output). |
| `conv_cmd_valid` | output | `1` | 0 | Convolution datapath interface: cmd, handshake valid qualifier (output). |
| `conv_cmd_record` | output | `[3311:0]` | — (not assigned in reset branch) | Convolution datapath interface: cmd, record (output (width `[3311:0]`)). |
| `conv_cmd_registry_valid` | output | `1` | — (not assigned in reset branch) | Convolution datapath interface: cmd, registry, handshake valid qualifier (output). |
| `conv_plan_valid` | output | `1` | 0 | Convolution datapath interface: plan, handshake valid qualifier (output). |
| `conv_plan_record` | output | `[284:0]` | 0 | Convolution datapath interface: plan, record (output (width `[284:0]`)). |
| `conv_plan_certified` | output | `1` | 0 | Convolution datapath interface: plan, certified (output). |
| `release_ready` | output | `1` | 0 | Release, handshake ready backpressure indicator (output). |
| `candidate_release_ready` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — release, handshake ready backpressure indicator (output). |
| `retained_publication_valid` | output | `1` | — (not assigned in reset branch) | Retained, publication, handshake valid qualifier (output). |
| `command_accepted` | output | `1` | — (not assigned in reset branch) | Command, accepted (output). |
| `retained_proof` | output | `[2548:0]` | — (not assigned in reset branch) | Retained, proof (output (width `[2548:0]`)). |
| `adapter_phase` | output | `[1:0]` | 0 | Adapter, current internal FSM phase encoding (output (width `[1:0]`)). |
| `plan_exhausted` | output | `1` | 1'b1 | Plan, exhausted (output). |
| `plan_index` | output | `[10:0]` | 11'd0 | Plan, index (output (width `[10:0]`)). |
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
| `observed_command` | output | `[3311:0]` | — (not assigned in reset branch) | Observed bus/interface signal for command (output (width `[3311:0]`)). |
| `observed_proof` | output | `[2548:0]` | — (not assigned in reset branch) | Observed bus/interface signal for proof (output (width `[2548:0]`)). |
| `observed_release` | output | `[2586:0]` | — (not assigned in reset branch) | Observed bus/interface signal for release (output (width `[2586:0]`)). |
| `observed_parent_bindings` | output | `[817:0]` | — (not assigned in reset branch) | Observed bus/interface signal for parent, bindings (output (width `[817:0]`)). |
| `observed_done` | output | `[148:0]` | — (not assigned in reset branch) | Observed bus/interface signal for done (output (width `[148:0]`)). |
| `observed_extension_available` | output | `[4:0]` | — (not assigned in reset branch) | Observed bus/interface signal for block-extension/sub-row coordinate, available (output (width `[4:0]`)). |
| `observed_reference_bundle` | output | `[511:0]` | — (not assigned in reset branch) | Observed bus/interface signal for reference, bundle (output (width `[511:0]`)). |
| `observed_reference_available` | output | `[6:0]` | — (not assigned in reset branch) | Observed bus/interface signal for reference, available (output (width `[6:0]`)). |
| `observed_reference_valid` | output | `1` | — (not assigned in reset branch) | Observed bus/interface signal for reference, handshake valid qualifier (output). |

## 4. Interface Protocol

Primary handshake: `setup_valid` / `setup_ready`. A transfer occurs on a rising edge where both are high. The payload must remain stable while valid is high and ready is low. Internal `candidate_*` handshakes are the raw pre-kill view (spec A4.1) and may be consumed on the cycle kill is asserted; public `valid`/`ready` are gated by the block's private-run/kill logic and must not be driven from current-K feedback.

Example transaction (standard valid/ready):

| Cycle | `setup_valid` | `setup_ready` | Event |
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

M1B173 full512 two-call reference mapping trial SHA256: M1B172 dual full-proof mapping trial SHA256: C3 M1B162 metadata publication/native PLAN parent; always F/K guarded. Frozen M1B162 chapter SHA256 (exact leading LF, before M1S4): Frozen M1B165 cause-specific diagnostic amendment SHA256 (before M1S5): M1B167 registered registry lifetime SHA256: Exactly one PROOF2549 and 75 control bits; no COMMAND/payload snapshot, child, RAM, numerical stage, per-pixel ring or speculative PLAN advance. Parent COMMAND immutability, finite/package/full-command verification, physical publication and retirement flags are trusted upstream promises.

Elaborated behaviour is the RTL itself; the unit TB (Phases 2–6) checks it against the specification §A5.10 and the Python/contract oracles where they exist.

## 8. Algorithm / FSM

State/phase constants extracted from the RTL localparams:

`EMPTY`, `ARMED`, `ACTIVE`, `RETENTION`

Transitions are implemented in the clocked `case`/`if` chain on the state/phase register; the Phase 1 review checked the transition list against the specification diagram (see `reports/rtl_dv_20261109/PHASE1.md`).

## 9. Register Map

Not applicable: this module has no CPU-accessible bus/CSR registers.

## 10. Usage Constraints

- Standard valid/ready stability applies where a handshake pair is listed in §4.
- Guarded blocks: `guard_failed` (F) is registered and stops private work on the next cycle; `guard_kill` (K) is combinationally final and only blocks current-cycle side effects. `candidate_*` outputs are the raw pre-kill view (spec A4.1).
- Common reset must be applied after external DMA/CDC quarantine; payload is not cleared by reset.

## 11. Instantiation Template

```verilog
eits_conv_parent_adapter u_eits_conv_parent_adapter (
    .clk (/* input 1 */),
    .rst_n (/* input 1 */),
    .guard_failed (/* input 1 */),
    .guard_kill (/* input 1 */),
    .setup_valid (/* input 1 */),
    .setup_command (/* input [3311:0] */),
    .proof_valid (/* input 1 */),
    .proof_record (/* input [2548:0] */),
    .conv_cmd_ready (/* input 1 */),
    .conv_candidate_cmd_ready (/* input 1 */),
    .conv_retained_command (/* input [3311:0] */),
    .conv_plan_ready (/* input 1 */),
    .conv_candidate_plan_ready (/* input 1 */),
    .conv_done_valid (/* input 1 */),
    .conv_candidate_done_valid (/* input 1 */),
    .conv_done_ready (/* input 1 */),
    .conv_done_record (/* input [148:0] */),
    .parent_source_status (/* input [135:0] */),
    .parent_weight_bind (/* input [142:0] */),
    .parent_output_bind (/* input [532:0] */),
    .parent_weight_read_reserved (/* input 1 */),
    .parent_output_fill_reserved (/* input 1 */),
    .parent_numeric_registry_verified (/* input 1 */),
    .parent_numeric_quiescent (/* input 1 */),
    .parent_hub_empty_raw (/* input 1 */),
    .parent_weight_read_idle_raw (/* input 1 */),
    .release_valid (/* input 1 */),
    .release_record (/* input [2586:0] */),
    .setup_ready (/* output 1 */),
    .candidate_setup_ready (/* output 1 */),
    .conv_cmd_valid (/* output 1 */),
    .conv_cmd_record (/* output [3311:0] */),
    .conv_cmd_registry_valid (/* output 1 */),
    .conv_plan_valid (/* output 1 */),
    .conv_plan_record (/* output [284:0] */),
    .conv_plan_certified (/* output 1 */),
    .release_ready (/* output 1 */),
    .candidate_release_ready (/* output 1 */),
    .retained_publication_valid (/* output 1 */),
    .command_accepted (/* output 1 */),
    .retained_proof (/* output [2548:0] */),
    .adapter_phase (/* output [1:0] */),
    .plan_exhausted (/* output 1 */),
    .plan_index (/* output [10:0] */),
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
    .observed_command (/* output [3311:0] */),
    .observed_proof (/* output [2548:0] */),
    .observed_release (/* output [2586:0] */),
    .observed_parent_bindings (/* output [817:0] */),
    .observed_done (/* output [148:0] */),
    .observed_extension_available (/* output [4:0] */),
    .observed_reference_bundle (/* output [511:0] */),
    .observed_reference_available (/* output [6:0] */),
    .observed_reference_valid (/* output 1 */)
);
```

