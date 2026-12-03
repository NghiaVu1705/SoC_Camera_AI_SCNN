# eits_conv_tile_controller

Source: `hardware/fpga/rtl/eits_conv_tile_controller.v` (lines 28–1008). Specification: `docs/Specification.md` §A5.3. Generated from the RTL declaration (ports/parameters verbatim); functional prose is the RTL header contract.

## 1. Module Overview

C3 M149: ordered overlapped CONV tile x OC12 controller, always F/K guarded. Frozen M1B145 chapter SHA256: M1B150 clarification SHA256: M1B152 lifetime clarification SHA256: M1B155 unconditional lifetime invariant SHA256: M1B160 packed-S1 PLAN selector amendment SHA256: M1B161 full512 combinational reference tree SHA256: M1B163 full335 combinational accepted-output descriptor tree SHA256: M1B164 descriptor alias strict-lint disposition SHA256: R18C private comparison operand amendment SHA256:

## 2. Parameters

None.

## 3. Ports

| Name | Direction | Width | Reset Value | Description |
|---|---|---|---|---|
| `clk` | input | `1` | — | System clock rising-edge reference. |
| `rst_n` | input | `1` | — | Synchronous active-low reset. |
| `guard_failed` | input | `1` | — | Registered global guard failure flag (F); stops private execution on subsequent cycles. |
| `guard_kill` | input | `1` | — | Combinational global guard kill signal (K); suppresses side effects on the current cycle. |
| `cmd_valid` | input | `1` | — | Command interface: handshake valid qualifier (input). |
| `cmd_ready` | output | `1` | 0 | Command interface: handshake ready backpressure indicator (output). |
| `candidate_cmd_ready` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — cmd, handshake ready backpressure indicator (output). |
| `cmd_config` | input | `[3311:0]` | — | Command interface: config (input (width `[3311:0]`)). |
| `cmd_registry_valid` | input | `1` | — | Command interface: registry, handshake valid qualifier (input). |
| `plan_valid` | input | `1` | — | Plan, handshake valid qualifier (input). |
| `plan_ready` | output | `1` | 0 | Plan, handshake ready backpressure indicator (output). |
| `candidate_plan_ready` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — plan, handshake ready backpressure indicator (output). |
| `plan_record` | input | `[284:0]` | — | Plan, record (input (width `[284:0]`)). |
| `plan_certified` | input | `1` | — | Plan, certified (input). |
| `source_pool_status` | input | `[135:0]` | — | Source, selected source/weight pool partition index, status (input (width `[135:0]`)). |
| `weight_binding` | input | `[142:0]` | — | Packed INT8 weight lanes (12x 16x S8), binding (input (width `[142:0]`)). |
| `output_binding` | input | `[532:0]` | — | Output, binding (input (width `[532:0]`)). |
| `weight_read_reserved` | input | `1` | — | Packed INT8 weight lanes (12x 16x S8), read, reserved (input). |
| `output_fill_reserved` | input | `1` | — | Output, fill, reserved (input). |
| `numeric_command_registry_valid` | input | `1` | — | Numeric, command, registry, handshake valid qualifier (input). |
| `numeric_command_quiescent` | input | `1` | — | Numeric, command, quiescent (input). |
| `src_ctl_valid` | output | `1` | 0 | Source tensor reader/pool signal: ctl, handshake valid qualifier (output). |
| `src_ctl_ready` | input | `1` | — | Source tensor reader/pool signal: ctl, handshake ready backpressure indicator (input). |
| `src_candidate_ctl_ready` | input | `1` | — | Source tensor reader/pool signal: candidate, ctl, handshake ready backpressure indicator (input). |
| `src_ctl_record` | output | `[238:0]` | — (not assigned in reset branch) | Source tensor reader/pool signal: ctl, record (output (width `[238:0]`)). |
| `src_ctl_rsp_valid` | input | `1` | — | Source tensor reader/pool signal: ctl, response, handshake valid qualifier (input). |
| `src_candidate_ctl_rsp_valid` | input | `1` | — | Source tensor reader/pool signal: candidate, ctl, response, handshake valid qualifier (input). |
| `src_ctl_rsp_ready` | output | `1` | 0 | Source tensor reader/pool signal: ctl, response, handshake ready backpressure indicator (output). |
| `src_ctl_rsp_record` | input | `[164:0]` | — | Source tensor reader/pool signal: ctl, response, record (input (width `[164:0]`)). |
| `src_dense_valid` | output | `1` | 0 | Source tensor reader/pool signal: dense, handshake valid qualifier (output). |
| `src_dense_ready` | input | `1` | — | Source tensor reader/pool signal: dense, handshake ready backpressure indicator (input). |
| `src_candidate_dense_ready` | input | `1` | — | Source tensor reader/pool signal: candidate, dense, handshake ready backpressure indicator (input). |
| `src_dense_record` | output | `[205:0]` | — (not assigned in reset branch) | Source tensor reader/pool signal: dense, record (output (width `[205:0]`)). |
| `src_rsp_valid` | input | `1` | — | Source tensor reader/pool signal: response, handshake valid qualifier (input). |
| `src_candidate_rsp_valid` | input | `1` | — | Source tensor reader/pool signal: candidate, response, handshake valid qualifier (input). |
| `src_rsp_ready` | output | `1` | — (not assigned in reset branch) | Source tensor reader/pool signal: response, handshake ready backpressure indicator (output). |
| `src_rsp_record` | input | `[1873:0]` | — | Source tensor reader/pool signal: response, record (input (width `[1873:0]`)). |
| `wt_rd_valid` | output | `1` | 0 | Wt, rd, handshake valid qualifier (output). |
| `wt_rd_ready` | input | `1` | — | Wt, rd, handshake ready backpressure indicator (input). |
| `wt_candidate_rd_ready` | input | `1` | — | Wt, candidate, rd, handshake ready backpressure indicator (input). |
| `wt_rd_record` | output | `[105:0]` | — (not assigned in reset branch) | Wt, rd, record (output (width `[105:0]`)). |
| `wt_rsp_valid` | input | `1` | — | Wt, response, handshake valid qualifier (input). |
| `wt_candidate_rsp_valid` | input | `1` | — | Wt, candidate, response, handshake valid qualifier (input). |
| `wt_rsp_ready` | output | `1` | — (not assigned in reset branch) | Wt, response, handshake ready backpressure indicator (output). |
| `wt_rsp_record` | input | `[1645:0]` | — | Wt, response, record (input (width `[1645:0]`)). |
| `num_owner_cmd_valid` | output | `1` | 0 | Numeric domain counter/status: owner, cmd, handshake valid qualifier (output). |
| `num_owner_cmd_ready` | input | `1` | — | Numeric domain counter/status: owner, cmd, handshake ready backpressure indicator (input). |
| `num_owner_cmd_op` | output | `[1:0]` | 0 | Numeric domain counter/status: owner, cmd, op (output (width `[1:0]`)). |
| `num_owner_cmd_producer` | output | `[1:0]` | — (not assigned in reset branch) | Numeric domain counter/status: owner, cmd, producer (output (width `[1:0]`)). |
| `num_owner_cmd_numeric_lease` | output | `[63:0]` | — (not assigned in reset branch) | Numeric domain counter/status: owner, cmd, numeric, job lease token used for ownership checking (output (width `[63:0]`)). |
| `num_owner_cmd_job` | output | `[63:0]` | — (not assigned in reset branch) | Numeric domain counter/status: owner, cmd, active job identifier (output (width `[63:0]`)). |
| `num_owner_cmd_tag` | output | `[31:0]` | 0 | Numeric domain counter/status: owner, cmd, transaction correlation tag (output (width `[31:0]`)). |
| `num_owner_cmd_registry_valid` | output | `1` | — (not assigned in reset branch) | Numeric domain counter/status: owner, cmd, registry, handshake valid qualifier (output). |
| `num_owner_cmd_quiescent` | output | `1` | — (not assigned in reset branch) | Numeric domain counter/status: owner, cmd, quiescent (output). |
| `num_owner_cmd_reference_bundle` | output | `[511:0]` | — (not assigned in reset branch) | Numeric domain counter/status: owner, cmd, reference, bundle (output (width `[511:0]`)). |
| `num_owner_cmd_reference_available` | output | `[6:0]` | — (not assigned in reset branch) | Numeric domain counter/status: owner, cmd, reference, available (output (width `[6:0]`)). |
| `num_owner_cmd_reference_valid` | output | `1` | — (not assigned in reset branch) | Numeric domain counter/status: owner, cmd, reference, handshake valid qualifier (output). |
| `num_owner_status` | input | `[682:0]` | — | Numeric domain counter/status: owner, status (input (width `[682:0]`)). |
| `num_publication` | input | `[90:0]` | — | Numeric domain counter/status: publication (input (width `[90:0]`)). |
| `num_mac_fresh` | input | `1` | — | Numeric domain counter/status: mac, fresh (input). |
| `num_rq_credits` | input | `[2:0]` | — | Numeric domain counter/status: rq, credits (input (width `[2:0]`)). |
| `conv_join_drained` | output | `1` | 0 | Convolution datapath interface: join, indicates all in-flight operations have drained (output). |
| `num_ctx_valid` | output | `1` | 0 | Numeric domain counter/status: ctx, handshake valid qualifier (output). |
| `num_ctx_ready` | input | `1` | — | Numeric domain counter/status: ctx, handshake ready backpressure indicator (input). |
| `num_ctx_producer` | output | `[1:0]` | — (not assigned in reset branch) | Numeric domain counter/status: ctx, producer (output (width `[1:0]`)). |
| `num_ctx_context_tag` | output | `[31:0]` | — (not assigned in reset branch) | Numeric domain counter/status: ctx, context, transaction correlation tag (output (width `[31:0]`)). |
| `num_ctx_destination_lease_tag` | output | `[31:0]` | — (not assigned in reset branch) | Numeric domain counter/status: ctx, destination, job lease token used for ownership checking, transaction correlation tag (output (width `[31:0]`)). |
| `num_ctx_channels` | output | `[7:0]` | — (not assigned in reset branch) | Numeric domain counter/status: ctx, channels (output (width `[7:0]`)). |
| `num_ctx_plane_elements` | output | `[15:0]` | — (not assigned in reset branch) | Numeric domain counter/status: ctx, plane, elements (output (width `[15:0]`)). |
| `num_candidate_ctx_ready` | input | `1` | — | Numeric domain counter/status: candidate, ctx, handshake ready backpressure indicator (input). |
| `num_rq_upstream_fault` | output | `1` | — (not assigned in reset branch) | Numeric domain counter/status: rq, upstream, fault (output). |
| `num_mac_ctx_valid` | output | `1` | 0 | Numeric domain counter/status: mac, ctx, handshake valid qualifier (output). |
| `num_mac_ctx_ready` | input | `1` | — | Numeric domain counter/status: mac, ctx, handshake ready backpressure indicator (input). |
| `num_mac_ctx_bias` | output | `[383:0]` | — (not assigned in reset branch) | Numeric domain counter/status: mac, ctx, packed S32 per-channel bias vector (12x S32) (output (width `[383:0]`)). |
| `num_mac_in_valid` | output | `1` | 16'd0 | Numeric domain counter/status: mac, in, handshake valid qualifier (output). |
| `num_mac_in_ready` | input | `1` | — | Numeric domain counter/status: mac, in, handshake ready backpressure indicator (input). |
| `num_mac_in_activation` | output | `[1535:0]` | — (not assigned in reset branch) | Numeric domain counter/status: mac, in, packed INT8 activation lanes (12x 16x S8) (output (width `[1535:0]`)). |
| `num_mac_in_weight` | output | `[1535:0]` | — (not assigned in reset branch) | Numeric domain counter/status: mac, in, packed INT8 weight lanes (12x 16x S8) (output (width `[1535:0]`)). |
| `num_mac_in_first` | output | `1` | 6'd0 | Numeric domain counter/status: mac, in, asserted on the first K-reduction beat of an accumulator group (output). |
| `num_mac_in_last` | output | `1` | 6'd0 | Numeric domain counter/status: mac, in, asserted on the final K-reduction beat of an accumulator group (output). |
| `num_mac_in_tag` | output | `[31:0]` | 16'd0 | Numeric domain counter/status: mac, in, transaction correlation tag (output (width `[31:0]`)). |
| `num_mac_out_valid` | input | `1` | — | Numeric domain counter/status: mac, out, handshake valid qualifier (input). |
| `num_mac_out_ready` | output | `1` | — (not assigned in reset branch) | Numeric domain counter/status: mac, out, handshake ready backpressure indicator (output). |
| `num_mac_out_acc` | input | `[383:0]` | — | Numeric domain counter/status: mac, out, 32-bit signed accumulator vector (12x S32) (input (width `[383:0]`)). |
| `num_mac_out_error` | input | `[11:0]` | — | Numeric domain counter/status: mac, out, per-lane or transaction error flag(s) (input (width `[11:0]`)). |
| `num_mac_out_lane_tag` | input | `[383:0]` | — | Numeric domain counter/status: mac, out, lane, transaction correlation tag (input (width `[383:0]`)). |
| `num_mac_out_tag` | input | `[31:0]` | — | Numeric domain counter/status: mac, out, transaction correlation tag (input (width `[31:0]`)). |
| `num_mac_busy` | input | `1` | — | Numeric domain counter/status: mac, active execution busy status (input). |
| `num_mac_coherence_fault` | input | `1` | — | Numeric domain counter/status: mac, coherence, fault (input). |
| `num_candidate_mac_ctx_ready` | input | `1` | — | Numeric domain counter/status: candidate, mac, ctx, handshake ready backpressure indicator (input). |
| `num_candidate_mac_in_ready` | input | `1` | — | Numeric domain counter/status: candidate, mac, in, handshake ready backpressure indicator (input). |
| `num_candidate_mac_out_valid` | input | `1` | — | Numeric domain counter/status: candidate, mac, out, handshake valid qualifier (input). |
| `num_conv_rq_req_valid` | output | `1` | — (not assigned in reset branch) | Numeric domain counter/status: conv, rq, request, handshake valid qualifier (output). |
| `num_conv_rq_req_ready` | input | `1` | — | Numeric domain counter/status: conv, rq, request, handshake ready backpressure indicator (input). |
| `num_conv_rq_candidate_req_ready` | input | `1` | — | Numeric domain counter/status: conv, rq, candidate, request, handshake ready backpressure indicator (input). |
| `num_conv_rq_req_kind` | output | `[1:0]` | — (not assigned in reset branch) | Numeric domain counter/status: conv, rq, request, operation or tensor kind selector (output (width `[1:0]`)). |
| `num_conv_rq_req_transaction_tag` | output | `[31:0]` | 8'd0 | Numeric domain counter/status: conv, rq, request, transaction, transaction correlation tag (output (width `[31:0]`)). |
| `num_conv_rq_req_source_tag` | output | `[31:0]` | — (not assigned in reset branch) | Numeric domain counter/status: conv, rq, request, source, transaction correlation tag (output (width `[31:0]`)). |
| `num_conv_rq_req_lane_mask` | output | `[11:0]` | — (not assigned in reset branch) | Numeric domain counter/status: conv, rq, request, lane, lane or byte bitmask (output (width `[11:0]`)). |
| `num_conv_rq_req_pixel_index` | output | `[15:0]` | 16'd0 | Numeric domain counter/status: conv, rq, request, pixel, index (output (width `[15:0]`)). |
| `num_conv_rq_req_channel_base` | output | `[7:0]` | — (not assigned in reset branch) | Numeric domain counter/status: conv, rq, request, channel, base address or base index offset (output (width `[7:0]`)). |
| `num_conv_rq_req_acc` | output | `[383:0]` | — (not assigned in reset branch) | Numeric domain counter/status: conv, rq, request, 32-bit signed accumulator vector (12x S32) (output (width `[383:0]`)). |
| `num_conv_rq_req_multiplier` | output | `[287:0]` | — (not assigned in reset branch) | Numeric domain counter/status: conv, rq, request, 24-bit unsigned fixed-point requantization scale multiplier(s) (output (width `[287:0]`)). |
| `num_conv_rq_req_shift` | output | `[71:0]` | — (not assigned in reset branch) | Numeric domain counter/status: conv, rq, request, 6-bit right arithmetic shift count(s) for RNE rounding (output (width `[71:0]`)). |
| `num_conv_rq_req_relu` | output | `[11:0]` | — (not assigned in reset branch) | Numeric domain counter/status: conv, rq, request, ReLU zero-clamp enable bit(s) after requantization (output (width `[11:0]`)). |
| `num_conv_rq_req_source_error` | output | `[11:0]` | — (not assigned in reset branch) | Numeric domain counter/status: conv, rq, request, source, per-lane or transaction error flag(s) (output (width `[11:0]`)). |
| `num_conv_rq_candidate_rsp_valid` | input | `1` | — | Numeric domain counter/status: conv, rq, candidate, response, handshake valid qualifier (input). |
| `num_conv_rq_rsp_valid` | input | `1` | — | Numeric domain counter/status: conv, rq, response, handshake valid qualifier (input). |
| `num_conv_rq_rsp_ready` | output | `1` | — (not assigned in reset branch) | Numeric domain counter/status: conv, rq, response, handshake ready backpressure indicator (output). |
| `num_conv_rq_rsp_metadata` | input | `[189:0]` | — | Numeric domain counter/status: conv, rq, response, metadata (input (width `[189:0]`)). |
| `num_conv_rq_rsp_payload` | input | `[383:0]` | — | Numeric domain counter/status: conv, rq, response, payload (input (width `[383:0]`)). |
| `num_conv_rq_rsp_error` | input | `[11:0]` | — | Numeric domain counter/status: conv, rq, response, per-lane or transaction error flag(s) (input (width `[11:0]`)). |
| `out_write_valid` | output | `1` | — (not assigned in reset branch) | Output stream — write, handshake valid qualifier (output). |
| `out_write_ready` | input | `1` | — | Output stream — write, handshake ready backpressure indicator (input). |
| `out_candidate_write_ready` | input | `1` | — | Output stream — candidate, write, handshake ready backpressure indicator (input). |
| `out_write_record` | output | `[723:0]` | 16'd0 | Output stream — write, record (output (width `[723:0]`)). |
| `weight_retire_valid` | output | `1` | 0 | Packed INT8 weight lanes (12x 16x S8), retire, handshake valid qualifier (output). |
| `candidate_weight_retire_valid` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — packed INT8 weight lanes (12x 16x S8), retire, handshake valid qualifier (output). |
| `weight_retire_ready` | input | `1` | — | Packed INT8 weight lanes (12x 16x S8), retire, handshake ready backpressure indicator (input). |
| `weight_retire_record` | output | `[287:0]` | — (not assigned in reset branch) | Packed INT8 weight lanes (12x 16x S8), retire, record (output (width `[287:0]`)). |
| `done_valid` | output | `1` | 0 | Done, handshake valid qualifier (output). |
| `candidate_done_valid` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — done, handshake valid qualifier (output). |
| `done_ready` | input | `1` | — | Done, handshake ready backpressure indicator (input). |
| `done_record` | output | `[148:0]` | 8'd0 | Done, record (output (width `[148:0]`)). |
| `retained_command` | output | `[3311:0]` | — (not assigned in reset branch) | Retained, command (output (width `[3311:0]`)). |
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
| `resolved_reference_valid` | input | `1` | — | Resolved, reference, handshake valid qualifier (input). |
| `resolved_reference_available` | input | `[6:0]` | — | Resolved, reference, available (input (width `[6:0]`)). |
| `resolved_reference_bundle` | input | `[511:0]` | — | Resolved, reference, bundle (input (width `[511:0]`)). |
| `obs_reference_valid` | output | `1` | — (not assigned in reset branch) | Read-only RTL observation probe for reference, handshake valid qualifier (output). |
| `obs_reference_available` | output | `[6:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for reference, available (output (width `[6:0]`)). |
| `obs_reference_bundle` | output | `[511:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for reference, bundle (output (width `[511:0]`)). |
| `obs_command_valid` | output | `1` | — (not assigned in reset branch) | Read-only RTL observation probe for command, handshake valid qualifier (output). |
| `obs_command_config` | output | `[3311:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for command, config (output (width `[3311:0]`)). |
| `obs_plan_valid` | output | `1` | — (not assigned in reset branch) | Read-only RTL observation probe for plan, handshake valid qualifier (output). |
| `obs_plan_record` | output | `[284:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for plan, record (output (width `[284:0]`)). |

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

C3 M149: ordered overlapped CONV tile x OC12 controller, always F/K guarded. Frozen M1B145 chapter SHA256: M1B150 clarification SHA256: M1B152 lifetime clarification SHA256: M1B155 unconditional lifetime invariant SHA256: M1B160 packed-S1 PLAN selector amendment SHA256: M1B161 full512 combinational reference tree SHA256: M1B163 full335 combinational accepted-output descriptor tree SHA256: M1B164 descriptor alias strict-lint disposition SHA256: R18C private comparison operand amendment SHA256:

Elaborated behaviour is the RTL itself; the unit TB (Phases 2–6) checks it against the specification §A5.3 and the Python/contract oracles where they exist.

## 8. Algorithm / FSM

State/phase constants extracted from the RTL localparams:

`IDLE`, `WAIT_NUM_PERMIT`, `NUM_ACQUIRE`, `RQ_CTX`, `MAC_CTX`, `SRC_BIND`, `SRC_BIND_REPLY`, `SRC_START`, `SRC_START_REPLY`, `RUN`, `DRAIN`, `SRC_DONE_REPLY`, `SRC_RELEASE`, `SRC_RELEASE_REPLY`, `WEIGHT_RETIRE`, `WAIT_NUM_RELEASE_PERMIT`, `NUM_RELEASE`, `DONE`, `DENSE`, `STEM`, `OCR`

Transitions are implemented in the clocked `case`/`if` chain on the state/phase register; the Phase 1 review checked the transition list against the specification diagram (see `reports/rtl_dv_20261109/PHASE1.md`).

## 9. Register Map

Not applicable: this module has no CPU-accessible bus/CSR registers.

## 10. Usage Constraints

- Standard valid/ready stability applies where a handshake pair is listed in §4.
- Guarded blocks: `guard_failed` (F) is registered and stops private work on the next cycle; `guard_kill` (K) is combinationally final and only blocks current-cycle side effects. `candidate_*` outputs are the raw pre-kill view (spec A4.1).
- Common reset must be applied after external DMA/CDC quarantine; payload is not cleared by reset.

## 11. Instantiation Template

```verilog
eits_conv_tile_controller u_eits_conv_tile_controller (
    .clk (/* input 1 */),
    .rst_n (/* input 1 */),
    .guard_failed (/* input 1 */),
    .guard_kill (/* input 1 */),
    .cmd_valid (/* input 1 */),
    .cmd_ready (/* output 1 */),
    .candidate_cmd_ready (/* output 1 */),
    .cmd_config (/* input [3311:0] */),
    .cmd_registry_valid (/* input 1 */),
    .plan_valid (/* input 1 */),
    .plan_ready (/* output 1 */),
    .candidate_plan_ready (/* output 1 */),
    .plan_record (/* input [284:0] */),
    .plan_certified (/* input 1 */),
    .source_pool_status (/* input [135:0] */),
    .weight_binding (/* input [142:0] */),
    .output_binding (/* input [532:0] */),
    .weight_read_reserved (/* input 1 */),
    .output_fill_reserved (/* input 1 */),
    .numeric_command_registry_valid (/* input 1 */),
    .numeric_command_quiescent (/* input 1 */),
    .src_ctl_valid (/* output 1 */),
    .src_ctl_ready (/* input 1 */),
    .src_candidate_ctl_ready (/* input 1 */),
    .src_ctl_record (/* output [238:0] */),
    .src_ctl_rsp_valid (/* input 1 */),
    .src_candidate_ctl_rsp_valid (/* input 1 */),
    .src_ctl_rsp_ready (/* output 1 */),
    .src_ctl_rsp_record (/* input [164:0] */),
    .src_dense_valid (/* output 1 */),
    .src_dense_ready (/* input 1 */),
    .src_candidate_dense_ready (/* input 1 */),
    .src_dense_record (/* output [205:0] */),
    .src_rsp_valid (/* input 1 */),
    .src_candidate_rsp_valid (/* input 1 */),
    .src_rsp_ready (/* output 1 */),
    .src_rsp_record (/* input [1873:0] */),
    .wt_rd_valid (/* output 1 */),
    .wt_rd_ready (/* input 1 */),
    .wt_candidate_rd_ready (/* input 1 */),
    .wt_rd_record (/* output [105:0] */),
    .wt_rsp_valid (/* input 1 */),
    .wt_candidate_rsp_valid (/* input 1 */),
    .wt_rsp_ready (/* output 1 */),
    .wt_rsp_record (/* input [1645:0] */),
    .num_owner_cmd_valid (/* output 1 */),
    .num_owner_cmd_ready (/* input 1 */),
    .num_owner_cmd_op (/* output [1:0] */),
    .num_owner_cmd_producer (/* output [1:0] */),
    .num_owner_cmd_numeric_lease (/* output [63:0] */),
    .num_owner_cmd_job (/* output [63:0] */),
    .num_owner_cmd_tag (/* output [31:0] */),
    .num_owner_cmd_registry_valid (/* output 1 */),
    .num_owner_cmd_quiescent (/* output 1 */),
    .num_owner_cmd_reference_bundle (/* output [511:0] */),
    .num_owner_cmd_reference_available (/* output [6:0] */),
    .num_owner_cmd_reference_valid (/* output 1 */),
    .num_owner_status (/* input [682:0] */),
    .num_publication (/* input [90:0] */),
    .num_mac_fresh (/* input 1 */),
    .num_rq_credits (/* input [2:0] */),
    .conv_join_drained (/* output 1 */),
    .num_ctx_valid (/* output 1 */),
    .num_ctx_ready (/* input 1 */),
    .num_ctx_producer (/* output [1:0] */),
    .num_ctx_context_tag (/* output [31:0] */),
    .num_ctx_destination_lease_tag (/* output [31:0] */),
    .num_ctx_channels (/* output [7:0] */),
    .num_ctx_plane_elements (/* output [15:0] */),
    .num_candidate_ctx_ready (/* input 1 */),
    .num_rq_upstream_fault (/* output 1 */),
    .num_mac_ctx_valid (/* output 1 */),
    .num_mac_ctx_ready (/* input 1 */),
    .num_mac_ctx_bias (/* output [383:0] */),
    .num_mac_in_valid (/* output 1 */),
    .num_mac_in_ready (/* input 1 */),
    .num_mac_in_activation (/* output [1535:0] */),
    .num_mac_in_weight (/* output [1535:0] */),
    .num_mac_in_first (/* output 1 */),
    .num_mac_in_last (/* output 1 */),
    .num_mac_in_tag (/* output [31:0] */),
    .num_mac_out_valid (/* input 1 */),
    .num_mac_out_ready (/* output 1 */),
    .num_mac_out_acc (/* input [383:0] */),
    .num_mac_out_error (/* input [11:0] */),
    .num_mac_out_lane_tag (/* input [383:0] */),
    .num_mac_out_tag (/* input [31:0] */),
    .num_mac_busy (/* input 1 */),
    .num_mac_coherence_fault (/* input 1 */),
    .num_candidate_mac_ctx_ready (/* input 1 */),
    .num_candidate_mac_in_ready (/* input 1 */),
    .num_candidate_mac_out_valid (/* input 1 */),
    .num_conv_rq_req_valid (/* output 1 */),
    .num_conv_rq_req_ready (/* input 1 */),
    .num_conv_rq_candidate_req_ready (/* input 1 */),
    .num_conv_rq_req_kind (/* output [1:0] */),
    .num_conv_rq_req_transaction_tag (/* output [31:0] */),
    .num_conv_rq_req_source_tag (/* output [31:0] */),
    .num_conv_rq_req_lane_mask (/* output [11:0] */),
    .num_conv_rq_req_pixel_index (/* output [15:0] */),
    .num_conv_rq_req_channel_base (/* output [7:0] */),
    .num_conv_rq_req_acc (/* output [383:0] */),
    .num_conv_rq_req_multiplier (/* output [287:0] */),
    .num_conv_rq_req_shift (/* output [71:0] */),
    .num_conv_rq_req_relu (/* output [11:0] */),
    .num_conv_rq_req_source_error (/* output [11:0] */),
    .num_conv_rq_candidate_rsp_valid (/* input 1 */),
    .num_conv_rq_rsp_valid (/* input 1 */),
    .num_conv_rq_rsp_ready (/* output 1 */),
    .num_conv_rq_rsp_metadata (/* input [189:0] */),
    .num_conv_rq_rsp_payload (/* input [383:0] */),
    .num_conv_rq_rsp_error (/* input [11:0] */),
    .out_write_valid (/* output 1 */),
    .out_write_ready (/* input 1 */),
    .out_candidate_write_ready (/* input 1 */),
    .out_write_record (/* output [723:0] */),
    .weight_retire_valid (/* output 1 */),
    .candidate_weight_retire_valid (/* output 1 */),
    .weight_retire_ready (/* input 1 */),
    .weight_retire_record (/* output [287:0] */),
    .done_valid (/* output 1 */),
    .candidate_done_valid (/* output 1 */),
    .done_ready (/* input 1 */),
    .done_record (/* output [148:0] */),
    .retained_command (/* output [3311:0] */),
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
    .resolved_reference_valid (/* input 1 */),
    .resolved_reference_available (/* input [6:0] */),
    .resolved_reference_bundle (/* input [511:0] */),
    .obs_reference_valid (/* output 1 */),
    .obs_reference_available (/* output [6:0] */),
    .obs_reference_bundle (/* output [511:0] */),
    .obs_command_valid (/* output 1 */),
    .obs_command_config (/* output [3311:0] */),
    .obs_plan_valid (/* output 1 */),
    .obs_plan_record (/* output [284:0] */)
);
```

