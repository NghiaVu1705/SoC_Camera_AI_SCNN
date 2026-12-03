# eits_mean96_service_frontend

Source: `hardware/fpga/rtl/eits_mean96_service_frontend.v` (lines 70–609). Specification: `docs/Specification.md` §A5.12. Generated from the RTL declaration (ports/parameters verbatim); functional prose is the RTL header contract.

## 1. Module Overview

C15B9 / C15B9C1: separate, UNLINKED, DECLARED_PROPOSAL frontend. Contract: docs/contracts.md [475248:488805], SHA256 83604a62179c668a7efd936c7541cbcbe5c3d60411b0e387b0a30ae28678f515; C1 [488805:491754], SHA256 d12ae16bf08ee67548711b6172adff5f998b75205e8bd45c138b5b97bf5d7019. No instantiated memory, mean, MAC, DSP, or extra numeric pipeline. Existing source-hub / mean aliases were read only. Their source is unchanged. No top/loader/graph/production integration or physical timing claim is made. ALL RECORDS: first-listed field occupies least-significant bits. Identity[1663:0]: graph_sha256[255:0], package_sha256[511:256],

## 2. Parameters

None.

## 3. Ports

| Name | Direction | Width | Reset Value | Description |
|---|---|---|---|---|
| `clk` | input | `1` | — | System clock rising-edge reference. |
| `rst_n` | input | `1` | — | Synchronous active-low reset. |
| `guard_failed` | input | `1` | — | Registered global guard failure flag (F); stops private execution on subsequent cycles. |
| `guard_kill` | input | `1` | — | Combinational global guard kill signal (K); suppresses side effects on the current cycle. |
| `begin_valid` | input | `1` | — | Single-cycle start-of-transaction pulse, handshake valid qualifier (input). |
| `begin_record` | input | `[2279:0]` | — | Single-cycle start-of-transaction pulse, record (input (width `[2279:0]`)). |
| `candidate_begin_ready` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — single-cycle start-of-transaction pulse, handshake ready backpressure indicator (output). |
| `begin_ready` | output | `1` | 0 | Single-cycle start-of-transaction pulse, handshake ready backpressure indicator (output). |
| `certificate_valid` | input | `1` | — | Certificate, handshake valid qualifier (input). |
| `certificate_begin` | input | `[2279:0]` | — | Certificate, single-cycle start-of-transaction pulse (input (width `[2279:0]`)). |
| `certificate_facts` | input | `[15:0]` | — | Certificate, facts (input (width `[15:0]`)). |
| `hub_ctl_valid` | output | `1` | 0 | Source hub interface: ctl, handshake valid qualifier (output). |
| `hub_candidate_ctl_ready` | input | `1` | — | Source hub interface: candidate, ctl, handshake ready backpressure indicator (input). |
| `hub_ctl_op` | output | `[1:0]` | 0 | Source hub interface: ctl, op (output (width `[1:0]`)). |
| `hub_ctl_pool` | output | `1` | — (not assigned in reset branch) | Source hub interface: ctl, selected source/weight pool partition index (output). |
| `hub_ctl_kind` | output | `[1:0]` | — (not assigned in reset branch) | Source hub interface: ctl, operation or tensor kind selector (output (width `[1:0]`)). |
| `hub_ctl_lease` | output | `[63:0]` | — (not assigned in reset branch) | Source hub interface: ctl, job lease token used for ownership checking (output (width `[63:0]`)). |
| `hub_ctl_job` | output | `[63:0]` | — (not assigned in reset branch) | Source hub interface: ctl, active job identifier (output (width `[63:0]`)). |
| `hub_ctl_corr` | output | `[31:0]` | — (not assigned in reset branch) | Source hub interface: ctl, request-response correlation identifier (output (width `[31:0]`)). |
| `hub_ctl_expected_rsp` | output | `[15:0]` | — (not assigned in reset branch) | Source hub interface: ctl, expected, response (output (width `[15:0]`)). |
| `hub_ctl_base_tag` | output | `[31:0]` | — (not assigned in reset branch) | Source hub interface: ctl, base address or base index offset, transaction correlation tag (output (width `[31:0]`)). |
| `hub_ctl_dw_oh` | output | `[3:0]` | — (not assigned in reset branch) | Source hub interface: ctl, dw, oh (output (width `[3:0]`)). |
| `hub_ctl_dw_ow` | output | `[4:0]` | — (not assigned in reset branch) | Source hub interface: ctl, dw, ow (output (width `[4:0]`)). |
| `hub_ctl_dw_sh2` | output | `1` | — (not assigned in reset branch) | Source hub interface: ctl, dw, sh2 (output). |
| `hub_ctl_dw_sw2` | output | `1` | — (not assigned in reset branch) | Source hub interface: ctl, dw, sw2 (output). |
| `hub_ctl_dw_tail_valid` | output | `[11:0]` | — (not assigned in reset branch) | Source hub interface: ctl, dw, partial-tail lane indicator for incomplete last group, handshake valid qualifier (output (width `[11:0]`)). |
| `hub_ctl_stem_gray` | output | `1` | — (not assigned in reset branch) | Source hub interface: ctl, stem, gray (output). |
| `hub_ctl_ocr_edge8` | output | `1` | — (not assigned in reset branch) | Source hub interface: ctl, ocr, edge8 (output). |
| `hub_ctl_dense_packed_s1` | output | `1` | — (not assigned in reset branch) | Source hub interface: ctl, dense, packed, s1 (output). |
| `hub_candidate_ctl_rsp_valid` | input | `1` | — | Source hub interface: candidate, ctl, response, handshake valid qualifier (input). |
| `hub_ctl_rsp_ready` | output | `1` | 0 | Source hub interface: ctl, response, handshake ready backpressure indicator (output). |
| `hub_ctl_rsp_type` | input | `[1:0]` | — | Source hub interface: ctl, response, command/response type code (input (width `[1:0]`)). |
| `hub_ctl_rsp_pool` | input | `1` | — | Source hub interface: ctl, response, selected source/weight pool partition index (input). |
| `hub_ctl_rsp_kind` | input | `[1:0]` | — | Source hub interface: ctl, response, operation or tensor kind selector (input (width `[1:0]`)). |
| `hub_ctl_rsp_lease` | input | `[63:0]` | — | Source hub interface: ctl, response, job lease token used for ownership checking (input (width `[63:0]`)). |
| `hub_ctl_rsp_job` | input | `[63:0]` | — | Source hub interface: ctl, response, active job identifier (input (width `[63:0]`)). |
| `hub_ctl_rsp_corr` | input | `[31:0]` | — | Source hub interface: ctl, response, request-response correlation identifier (input (width `[31:0]`)). |
| `hub_dense_req_valid` | output | `1` | 0 | Source hub interface: dense, request, handshake valid qualifier (output). |
| `hub_candidate_dense_req_ready` | input | `1` | — | Source hub interface: candidate, dense, request, handshake ready backpressure indicator (input). |
| `hub_dense_req_pool` | output | `1` | — (not assigned in reset branch) | Source hub interface: dense, request, selected source/weight pool partition index (output). |
| `hub_dense_req_lease` | output | `[63:0]` | — (not assigned in reset branch) | Source hub interface: dense, request, job lease token used for ownership checking (output (width `[63:0]`)). |
| `hub_dense_req_job` | output | `[63:0]` | — (not assigned in reset branch) | Source hub interface: dense, request, active job identifier (output (width `[63:0]`)). |
| `hub_dense_req_depth_a` | output | `[1:0]` | — (not assigned in reset branch) | Source hub interface: dense, request, depth, operand/port A (output (width `[1:0]`)). |
| `hub_dense_req_depth_b` | output | `[1:0]` | — (not assigned in reset branch) | Source hub interface: dense, request, depth, operand/port B (output (width `[1:0]`)). |
| `hub_dense_req_row_a` | output | `[9:0]` | — (not assigned in reset branch) | Source hub interface: dense, request, BSRAM word address (row index), operand/port A (output (width `[9:0]`)). |
| `hub_dense_req_row_b` | output | `[9:0]` | — (not assigned in reset branch) | Source hub interface: dense, request, BSRAM word address (row index), operand/port B (output (width `[9:0]`)). |
| `hub_dense_req_selector` | output | `[3:0]` | 6'd0 | Source hub interface: dense, request, selector (output (width `[3:0]`)). |
| `hub_dense_req_packed_s1` | output | `1` | — (not assigned in reset branch) | Source hub interface: dense, request, packed, s1 (output). |
| `hub_dense_req_tail_valid` | output | `[15:0]` | — (not assigned in reset branch) | Source hub interface: dense, request, partial-tail lane indicator for incomplete last group, handshake valid qualifier (output (width `[15:0]`)). |
| `hub_dense_req_tag` | output | `[31:0]` | 9'd0 | Source hub interface: dense, request, transaction correlation tag (output (width `[31:0]`)). |
| `hub_candidate_rsp_valid` | input | `1` | — | Source hub interface: candidate, response, handshake valid qualifier (input). |
| `hub_rsp_ready` | output | `1` | 0 | Source hub interface: response, handshake ready backpressure indicator (output). |
| `hub_rsp_kind` | input | `[1:0]` | — | Source hub interface: response, operation or tensor kind selector (input (width `[1:0]`)). |
| `hub_rsp_pool` | input | `1` | — | Source hub interface: response, selected source/weight pool partition index (input). |
| `hub_rsp_lease` | input | `[63:0]` | — | Source hub interface: response, job lease token used for ownership checking (input (width `[63:0]`)). |
| `hub_rsp_job` | input | `[63:0]` | — | Source hub interface: response, active job identifier (input (width `[63:0]`)). |
| `hub_rsp_shared` | input | `[127:0]` | — | Source hub interface: response, shared broadcast read flag across lanes/units (input (width `[127:0]`)). |
| `hub_rsp_dense_tail_valid` | input | `[15:0]` | — | Source hub interface: response, dense, partial-tail lane indicator for incomplete last group, handshake valid qualifier (input (width `[15:0]`)). |
| `hub_rsp_tag` | input | `[31:0]` | — | Source hub interface: response, transaction correlation tag (input (width `[31:0]`)). |
| `hub_packet_fault_now` | input | `1` | — | Source hub interface: packet, fault, now (input). |
| `hub_local_fault_sticky` | input | `1` | — | Source hub interface: local, fault, sticky (input). |
| `hub_observed_collision` | input | `1` | — | Source hub interface: observed, collision (input). |
| `mean_in_valid` | output | `1` | 0 | Mean-pool vector datapath signal: in, handshake valid qualifier (output). |
| `mean_candidate_in_ready` | input | `1` | — | Mean-pool vector datapath signal: candidate, in, handshake ready backpressure indicator (input). |
| `mean_in_kind` | output | `[1:0]` | — (not assigned in reset branch) | Mean-pool vector datapath signal: in, operation or tensor kind selector (output (width `[1:0]`)). |
| `mean_in_first` | output | `1` | 6'd0 | Mean-pool vector datapath signal: in, asserted on the first K-reduction beat of an accumulator group (output). |
| `mean_in_last` | output | `1` | 6'd0 | Mean-pool vector datapath signal: in, asserted on the final K-reduction beat of an accumulator group (output). |
| `mean_in_sample_index` | output | `[5:0]` | 6'd0 | Mean-pool vector datapath signal: in, sample, index (output (width `[5:0]`)). |
| `mean_in_value` | output | `[95:0]` | — (not assigned in reset branch) | Mean-pool vector datapath signal: in, packed INT8 output value slice(s) (output (width `[95:0]`)). |
| `mean_in_lane_mask` | output | `[11:0]` | — (not assigned in reset branch) | Mean-pool vector datapath signal: in, lane, lane or byte bitmask (output (width `[11:0]`)). |
| `mean_in_source_error` | output | `[11:0]` | — (not assigned in reset branch) | Mean-pool vector datapath signal: in, source, per-lane or transaction error flag(s) (output (width `[11:0]`)). |
| `mean_in_tag` | output | `[31:0]` | — (not assigned in reset branch) | Mean-pool vector datapath signal: in, transaction correlation tag (output (width `[31:0]`)). |
| `mean_candidate_out_valid` | input | `1` | — | Mean-pool vector datapath signal: candidate, out, handshake valid qualifier (input). |
| `mean_out_ready` | output | `1` | 0 | Mean-pool vector datapath signal: out, handshake ready backpressure indicator (output). |
| `mean_out_kind` | input | `[1:0]` | — | Mean-pool vector datapath signal: out, operation or tensor kind selector (input (width `[1:0]`)). |
| `mean_out_value` | input | `[95:0]` | — | Mean-pool vector datapath signal: out, packed INT8 output value slice(s) (input (width `[95:0]`)). |
| `mean_out_lane_mask` | input | `[11:0]` | — | Mean-pool vector datapath signal: out, lane, lane or byte bitmask (input (width `[11:0]`)). |
| `mean_out_error` | input | `[11:0]` | — | Mean-pool vector datapath signal: out, per-lane or transaction error flag(s) (input (width `[11:0]`)). |
| `mean_out_tag` | input | `[31:0]` | — | Mean-pool vector datapath signal: out, transaction correlation tag (input (width `[31:0]`)). |
| `mean_out_count` | input | `[5:0]` | — | Mean-pool vector datapath signal: out, element/cycle/beat count (input (width `[5:0]`)). |
| `mean_packet_fault_now` | input | `1` | — | Mean-pool vector datapath signal: packet, fault, now (input). |
| `mean_local_fault_sticky` | input | `1` | — | Mean-pool vector datapath signal: local, fault, sticky (input). |
| `candidate_store_valid` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — store, handshake valid qualifier (output). |
| `store_valid` | output | `1` | 0 | Store, handshake valid qualifier (output). |
| `store_ready` | input | `1` | — | Store, handshake ready backpressure indicator (input). |
| `store_record` | output | `[1929:0]` | 4'd0 | Store, record (output (width `[1929:0]`)). |
| `store_packet_fault_now` | input | `1` | — | Store, packet, fault, now (input). |
| `store_observed_collision` | input | `1` | — | Store, observed, collision (input). |
| `candidate_publication_valid` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — publication, handshake valid qualifier (output). |
| `publication_valid` | output | `1` | 0 | Metadata publication channel: handshake valid qualifier (output). |
| `publication_ready` | input | `1` | — | Metadata publication channel: handshake ready backpressure indicator (input). |
| `publication_record` | output | `[1984:0]` | 96'd0 | Metadata publication channel: record (output (width `[1984:0]`)). |
| `publication_packet_fault_now` | input | `1` | — | Metadata publication channel: packet, fault, now (input). |
| `candidate_result_valid` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — result, handshake valid qualifier (output). |
| `result_valid` | output | `1` | 0 | Result, handshake valid qualifier (output). |
| `result_ready` | input | `1` | — | Result, handshake ready backpressure indicator (input). |
| `result_record` | output | `[2285:0]` | 0 | Result, record (output (width `[2285:0]`)). |
| `result_packet_fault_now` | input | `1` | — | Result, packet, fault, now (input). |
| `parent_cause` | output | `1` | — (not assigned in reset branch) | Conv parent adapter handshake/metadata: cause (output). |
| `parent_observed_cause` | output | `1` | — (not assigned in reset branch) | Conv parent adapter handshake/metadata: observed, cause (output). |
| `fault` | output | `1` | 0 | Sticky module fault indicator asserted upon contract, protocol, or arithmetic violation. |
| `kill` | output | `1` | 0 | Combinational kill suppress signal (output). |
| `diagnostic_valid` | output | `1` | 0 | Latched diagnostic snapshot for handshake valid qualifier (output). |
| `diagnostic_record` | output | `[3543:0]` | 0 | Latched diagnostic snapshot for record (output (width `[3543:0]`)). |

## 4. Interface Protocol

Primary handshake: `begin_valid` / `begin_ready`. A transfer occurs on a rising edge where both are high. The payload must remain stable while valid is high and ready is low. Internal `candidate_*` handshakes are the raw pre-kill view (spec A4.1) and may be consumed on the cycle kill is asserted; public `valid`/`ready` are gated by the block's private-run/kill logic and must not be driven from current-K feedback.

Example transaction (standard valid/ready):

| Cycle | `begin_valid` | `begin_ready` | Event |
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

C15B9 / C15B9C1: separate, UNLINKED, DECLARED_PROPOSAL frontend. Contract: docs/contracts.md [475248:488805], SHA256 83604a62179c668a7efd936c7541cbcbe5c3d60411b0e387b0a30ae28678f515; C1 [488805:491754], SHA256 d12ae16bf08ee67548711b6172adff5f998b75205e8bd45c138b5b97bf5d7019. No instantiated memory, mean, MAC, DSP, or extra numeric pipeline. Existing source-hub / mean aliases were read only. Their source is unchanged. No top/loader/graph/production integration or physical timing claim is made. ALL RECORDS: first-listed field occupies least-significant bits. Identity[1663:0]: graph_sha256[255:0], package_sha256[511:256],

Elaborated behaviour is the RTL itself; the unit TB (Phases 2–6) checks it against the specification §A5.12 and the Python/contract oracles where they exist.

## 8. Algorithm / FSM

State/phase constants extracted from the RTL localparams:

`IDLE`, `BIND_REQ`, `BIND_RSP`, `START_REQ`, `START_RSP`, `GATHER_REQ`, `GATHER_RSP`, `MEAN_INPUT`, `MEAN_OUTPUT`, `SCATTER`, `PUBLISH`, `SOURCE_DONE`, `RELEASE_REQ`, `RELEASE_RSP`, `RESULT`

Transitions are implemented in the clocked `case`/`if` chain on the state/phase register; the Phase 1 review checked the transition list against the specification diagram (see `reports/rtl_dv_20261109/PHASE1.md`).

## 9. Register Map

Not applicable: this module has no CPU-accessible bus/CSR registers.

## 10. Usage Constraints

- Standard valid/ready stability applies where a handshake pair is listed in §4.
- Guarded blocks: `guard_failed` (F) is registered and stops private work on the next cycle; `guard_kill` (K) is combinationally final and only blocks current-cycle side effects. `candidate_*` outputs are the raw pre-kill view (spec A4.1).
- Common reset must be applied after external DMA/CDC quarantine; payload is not cleared by reset.

## 11. Instantiation Template

```verilog
eits_mean96_service_frontend u_eits_mean96_service_frontend (
    .clk (/* input 1 */),
    .rst_n (/* input 1 */),
    .guard_failed (/* input 1 */),
    .guard_kill (/* input 1 */),
    .begin_valid (/* input 1 */),
    .begin_record (/* input [2279:0] */),
    .candidate_begin_ready (/* output 1 */),
    .begin_ready (/* output 1 */),
    .certificate_valid (/* input 1 */),
    .certificate_begin (/* input [2279:0] */),
    .certificate_facts (/* input [15:0] */),
    .hub_ctl_valid (/* output 1 */),
    .hub_candidate_ctl_ready (/* input 1 */),
    .hub_ctl_op (/* output [1:0] */),
    .hub_ctl_pool (/* output 1 */),
    .hub_ctl_kind (/* output [1:0] */),
    .hub_ctl_lease (/* output [63:0] */),
    .hub_ctl_job (/* output [63:0] */),
    .hub_ctl_corr (/* output [31:0] */),
    .hub_ctl_expected_rsp (/* output [15:0] */),
    .hub_ctl_base_tag (/* output [31:0] */),
    .hub_ctl_dw_oh (/* output [3:0] */),
    .hub_ctl_dw_ow (/* output [4:0] */),
    .hub_ctl_dw_sh2 (/* output 1 */),
    .hub_ctl_dw_sw2 (/* output 1 */),
    .hub_ctl_dw_tail_valid (/* output [11:0] */),
    .hub_ctl_stem_gray (/* output 1 */),
    .hub_ctl_ocr_edge8 (/* output 1 */),
    .hub_ctl_dense_packed_s1 (/* output 1 */),
    .hub_candidate_ctl_rsp_valid (/* input 1 */),
    .hub_ctl_rsp_ready (/* output 1 */),
    .hub_ctl_rsp_type (/* input [1:0] */),
    .hub_ctl_rsp_pool (/* input 1 */),
    .hub_ctl_rsp_kind (/* input [1:0] */),
    .hub_ctl_rsp_lease (/* input [63:0] */),
    .hub_ctl_rsp_job (/* input [63:0] */),
    .hub_ctl_rsp_corr (/* input [31:0] */),
    .hub_dense_req_valid (/* output 1 */),
    .hub_candidate_dense_req_ready (/* input 1 */),
    .hub_dense_req_pool (/* output 1 */),
    .hub_dense_req_lease (/* output [63:0] */),
    .hub_dense_req_job (/* output [63:0] */),
    .hub_dense_req_depth_a (/* output [1:0] */),
    .hub_dense_req_depth_b (/* output [1:0] */),
    .hub_dense_req_row_a (/* output [9:0] */),
    .hub_dense_req_row_b (/* output [9:0] */),
    .hub_dense_req_selector (/* output [3:0] */),
    .hub_dense_req_packed_s1 (/* output 1 */),
    .hub_dense_req_tail_valid (/* output [15:0] */),
    .hub_dense_req_tag (/* output [31:0] */),
    .hub_candidate_rsp_valid (/* input 1 */),
    .hub_rsp_ready (/* output 1 */),
    .hub_rsp_kind (/* input [1:0] */),
    .hub_rsp_pool (/* input 1 */),
    .hub_rsp_lease (/* input [63:0] */),
    .hub_rsp_job (/* input [63:0] */),
    .hub_rsp_shared (/* input [127:0] */),
    .hub_rsp_dense_tail_valid (/* input [15:0] */),
    .hub_rsp_tag (/* input [31:0] */),
    .hub_packet_fault_now (/* input 1 */),
    .hub_local_fault_sticky (/* input 1 */),
    .hub_observed_collision (/* input 1 */),
    .mean_in_valid (/* output 1 */),
    .mean_candidate_in_ready (/* input 1 */),
    .mean_in_kind (/* output [1:0] */),
    .mean_in_first (/* output 1 */),
    .mean_in_last (/* output 1 */),
    .mean_in_sample_index (/* output [5:0] */),
    .mean_in_value (/* output [95:0] */),
    .mean_in_lane_mask (/* output [11:0] */),
    .mean_in_source_error (/* output [11:0] */),
    .mean_in_tag (/* output [31:0] */),
    .mean_candidate_out_valid (/* input 1 */),
    .mean_out_ready (/* output 1 */),
    .mean_out_kind (/* input [1:0] */),
    .mean_out_value (/* input [95:0] */),
    .mean_out_lane_mask (/* input [11:0] */),
    .mean_out_error (/* input [11:0] */),
    .mean_out_tag (/* input [31:0] */),
    .mean_out_count (/* input [5:0] */),
    .mean_packet_fault_now (/* input 1 */),
    .mean_local_fault_sticky (/* input 1 */),
    .candidate_store_valid (/* output 1 */),
    .store_valid (/* output 1 */),
    .store_ready (/* input 1 */),
    .store_record (/* output [1929:0] */),
    .store_packet_fault_now (/* input 1 */),
    .store_observed_collision (/* input 1 */),
    .candidate_publication_valid (/* output 1 */),
    .publication_valid (/* output 1 */),
    .publication_ready (/* input 1 */),
    .publication_record (/* output [1984:0] */),
    .publication_packet_fault_now (/* input 1 */),
    .candidate_result_valid (/* output 1 */),
    .result_valid (/* output 1 */),
    .result_ready (/* input 1 */),
    .result_record (/* output [2285:0] */),
    .result_packet_fault_now (/* input 1 */),
    .parent_cause (/* output 1 */),
    .parent_observed_cause (/* output 1 */),
    .fault (/* output 1 */),
    .kill (/* output 1 */),
    .diagnostic_valid (/* output 1 */),
    .diagnostic_record (/* output [3543:0] */)
);
```

