# eits_lif_serial_join

Source: `hardware/fpga/rtl/eits_lif_serial_join.v` (lines 12–873). Specification: `docs/Specification.md` §A5.8. Generated from the RTL declaration (ports/parameters verbatim); functional prose is the RTL header contract.

## 1. Module Overview

C3 M1B92 serialized LIF join, port-only. No child/RAM/numeric instance. One current96 and old192 slot; original RQ FIFO384 goes directly to LIF. Known binary inputs after common reset; parent retains immutable full records and owns all context/control, materialization, backend and DMA. Source-bank generation and logical sourceA tensor lease are DISTINCT. Spike lease here is logical destination lease, not backend bank generation. Integrated parent MUST select GLOBAL_GUARD=1 for this and guarded children, and route common observations into its acyclic final physical/global guard. Raw candidates/publications/capacity never depend on current K/actual ACK. First-K private numeric progress is quarantined; failed sessions reset only.

## 2. Parameters

| Parameter | Default | Legal Range | Description |
|---|---|---|---|
| `GLOBAL_GUARD` | `1'b0` | declared default; other values not exercised by the unit TB | width/behaviour parameter |

Cross-parameter constraints: see the RTL use of each parameter; no additional constraint is asserted here.

## 3. Ports

| Name | Direction | Width | Reset Value | Description |
|---|---|---|---|---|
| `clk` | input | `1` | — | System clock rising-edge reference. |
| `rst_n` | input | `1` | — | Synchronous active-low reset. |
| `guard_failed` | input | `1` | — | Registered global guard failure flag (F); stops private execution on subsequent cycles. |
| `guard_kill` | input | `1` | — | Combinational global guard kill signal (K); suppresses side effects on the current cycle. |
| `cfg_valid` | input | `1` | — | Configuration parameter input/output: handshake valid qualifier (input). |
| `cfg_tag` | input | `[31:0]` | — | Configuration parameter input/output: transaction correlation tag (input (width `[31:0]`)). |
| `cfg_values` | input | `[2943:0]` | — | Configuration parameter input/output: values (input (width `[2943:0]`)). |
| `cfg_registry_valid` | input | `1` | — | Configuration parameter input/output: registry, handshake valid qualifier (input). |
| `cfg_ready` | output | `1` | 0 | Configuration parameter input/output: handshake ready backpressure indicator (output). |
| `session_valid` | input | `1` | — | Session, handshake valid qualifier (input). |
| `session_setup` | input | `[873:0]` | — | Session, setup (input (width `[873:0]`)). |
| `done_ready` | input | `1` | — | Done, handshake ready backpressure indicator (input). |
| `session_ready` | output | `1` | 0 | Session, handshake ready backpressure indicator (output). |
| `done_valid` | output | `1` | 0 | Done, handshake valid qualifier (output). |
| `done_setup` | output | `[873:0]` | — (not assigned in reset branch) | Done, setup (output (width `[873:0]`)). |
| `done_count` | output | `[12:0]` | 13'd0 | Done, element/cycle/beat count (output (width `[12:0]`)). |
| `pub_source_started` | input | `1` | — | Published authority/metadata field: source, started (input). |
| `pub_source_materialization_valid` | input | `1` | — | Published authority/metadata field: source, materialization, handshake valid qualifier (input). |
| `pub_state_begin_acked` | input | `1` | — | Published authority/metadata field: state, single-cycle start-of-transaction pulse, acked (input). |
| `pub_state_warm` | input | `1` | — | Published authority/metadata field: state, warm (input). |
| `pub_rq_context_valid` | input | `1` | — | Published authority/metadata field: rq, context, handshake valid qualifier (input). |
| `pub_rq_producer` | input | `[1:0]` | — | Published authority/metadata field: rq, producer (input (width `[1:0]`)). |
| `pub_rq_context_tag` | input | `[31:0]` | — | Published authority/metadata field: rq, context, transaction correlation tag (input (width `[31:0]`)). |
| `pub_rq_destination_tag` | input | `[31:0]` | — | Published authority/metadata field: rq, destination, transaction correlation tag (input (width `[31:0]`)). |
| `pub_rq_channels` | input | `[7:0]` | — | Published authority/metadata field: rq, channels (input (width `[7:0]`)). |
| `pub_rq_plane` | input | `[15:0]` | — | Published authority/metadata field: rq, plane (input (width `[15:0]`)). |
| `pub_spike_claim_acked` | input | `1` | — | Published authority/metadata field: spike, claim, acked (input). |
| `pub_spike_layout_valid` | input | `1` | — | Published authority/metadata field: spike, layout, handshake valid qualifier (input). |
| `pub_numeric_continuity_valid` | input | `1` | — | Published authority/metadata field: numeric, continuity, handshake valid qualifier (input). |
| `pub_lif_drained` | input | `1` | — | Published authority/metadata field: lif, indicates all in-flight operations have drained (input). |
| `reservation_valid` | input | `1` | — | Reservation, handshake valid qualifier (input). |
| `reservation_tag` | input | `[31:0]` | — | Reservation, transaction correlation tag (input (width `[31:0]`)). |
| `reservation_spike_claim` | input | `[31:0]` | — | Reservation, spike, claim (input (width `[31:0]`)). |
| `retire_pulse` | output | `1` | — (not assigned in reset branch) | Transaction retirement signal: pulse (output). |
| `hub_owner_valid` | input | `1` | — | Source hub interface: owner, handshake valid qualifier (input). |
| `hub_owner_kind` | input | `[1:0]` | — | Source hub interface: owner, operation or tensor kind selector (input (width `[1:0]`)). |
| `hub_owner_pool` | input | `1` | — | Source hub interface: owner, selected source/weight pool partition index (input). |
| `hub_owner_lease` | input | `[63:0]` | — | Source hub interface: owner, job lease token used for ownership checking (input (width `[63:0]`)). |
| `hub_owner_job` | input | `[63:0]` | — | Source hub interface: owner, active job identifier (input (width `[63:0]`)). |
| `hub_owner_corr` | input | `[31:0]` | — | Source hub interface: owner, request-response correlation identifier (input (width `[31:0]`)). |
| `hub_owner_expected` | input | `[15:0]` | — | Source hub interface: owner, expected (input (width `[15:0]`)). |
| `hub_owner_requests` | input | `[15:0]` | — | Source hub interface: owner, requestuests (input (width `[15:0]`)). |
| `hub_owner_responses` | input | `[15:0]` | — | Source hub interface: owner, responses (input (width `[15:0]`)). |
| `state_owner_active` | input | `1` | — | LIF membrane state / lifecycle signal: owner, active (input). |
| `state_owner_epoch` | input | `[31:0]` | — | LIF membrane state / lifecycle signal: owner, epoch (input (width `[31:0]`)). |
| `state_owner_frame` | input | `[63:0]` | — | LIF membrane state / lifecycle signal: owner, frame (input (width `[63:0]`)). |
| `state_owner_phase` | input | `[1:0]` | — | LIF membrane state / lifecycle signal: owner, current internal FSM phase encoding (input (width `[1:0]`)). |
| `state_owner_completed` | input | `[12:0]` | — | LIF membrane state / lifecycle signal: owner, completed (input (width `[12:0]`)). |
| `spike_owner_valid` | input | `1` | — | LIF binary spike storage/stream signal: owner, handshake valid qualifier (input). |
| `spike_owner_lease` | input | `[63:0]` | — | LIF binary spike storage/stream signal: owner, job lease token used for ownership checking (input (width `[63:0]`)). |
| `spike_owner_job` | input | `[63:0]` | — | LIF binary spike storage/stream signal: owner, active job identifier (input (width `[63:0]`)). |
| `spike_owner_claim` | input | `[31:0]` | — | LIF binary spike storage/stream signal: owner, claim (input (width `[31:0]`)). |
| `rq_credits_used` | input | `[2:0]` | — | Requantization (RNE) boundary channel: credits, used (input (width `[2:0]`)). |
| `hub_dense_req_ready` | input | `1` | — | Source hub interface: dense, request, handshake ready backpressure indicator (input). |
| `hub_candidate_dense_ready` | input | `1` | — | Source hub interface: candidate, dense, handshake ready backpressure indicator (input). |
| `hub_dense_req_valid` | output | `1` | 0 | Source hub interface: dense, request, handshake valid qualifier (output). |
| `hub_dense_req_pool` | output | `1` | — (not assigned in reset branch) | Source hub interface: dense, request, selected source/weight pool partition index (output). |
| `hub_dense_req_lease` | output | `[63:0]` | — (not assigned in reset branch) | Source hub interface: dense, request, job lease token used for ownership checking (output (width `[63:0]`)). |
| `hub_dense_req_job` | output | `[63:0]` | — (not assigned in reset branch) | Source hub interface: dense, request, active job identifier (output (width `[63:0]`)). |
| `hub_dense_req_depth_a` | output | `[1:0]` | 3'd0 | Source hub interface: dense, request, depth, operand/port A (output (width `[1:0]`)). |
| `hub_dense_req_depth_b` | output | `[1:0]` | — (not assigned in reset branch) | Source hub interface: dense, request, depth, operand/port B (output (width `[1:0]`)). |
| `hub_dense_req_row_a` | output | `[9:0]` | 3'd0 | Source hub interface: dense, request, BSRAM word address (row index), operand/port A (output (width `[9:0]`)). |
| `hub_dense_req_row_b` | output | `[9:0]` | — (not assigned in reset branch) | Source hub interface: dense, request, BSRAM word address (row index), operand/port B (output (width `[9:0]`)). |
| `hub_dense_req_selector` | output | `[3:0]` | 10'd0 | Source hub interface: dense, request, selector (output (width `[3:0]`)). |
| `hub_dense_req_packed_s1` | output | `1` | — (not assigned in reset branch) | Source hub interface: dense, request, packed, s1 (output). |
| `hub_dense_req_tail_valid` | output | `[15:0]` | — (not assigned in reset branch) | Source hub interface: dense, request, partial-tail lane indicator for incomplete last group, handshake valid qualifier (output (width `[15:0]`)). |
| `hub_dense_req_tag` | output | `[31:0]` | 32'd0 | Source hub interface: dense, request, transaction correlation tag (output (width `[31:0]`)). |
| `hub_candidate_rsp_valid` | input | `1` | — | Source hub interface: candidate, response, handshake valid qualifier (input). |
| `hub_rsp_valid` | input | `1` | — | Source hub interface: response, handshake valid qualifier (input). |
| `hub_rsp_kind` | input | `[1:0]` | — | Source hub interface: response, operation or tensor kind selector (input (width `[1:0]`)). |
| `hub_rsp_pool` | input | `1` | — | Source hub interface: response, selected source/weight pool partition index (input). |
| `hub_rsp_lease` | input | `[63:0]` | — | Source hub interface: response, job lease token used for ownership checking (input (width `[63:0]`)). |
| `hub_rsp_job` | input | `[63:0]` | — | Source hub interface: response, active job identifier (input (width `[63:0]`)). |
| `hub_rsp_shared` | input | `[127:0]` | — | Source hub interface: response, shared broadcast read flag across lanes/units (input (width `[127:0]`)). |
| `hub_rsp_dense_tail_valid` | input | `[15:0]` | — | Source hub interface: response, dense, partial-tail lane indicator for incomplete last group, handshake valid qualifier (input (width `[15:0]`)). |
| `hub_rsp_tag` | input | `[31:0]` | — | Source hub interface: response, transaction correlation tag (input (width `[31:0]`)). |
| `hub_rsp_ready` | output | `1` | 0 | Source hub interface: response, handshake ready backpressure indicator (output). |
| `state_req_ready` | input | `1` | — | LIF membrane state / lifecycle signal: request, handshake ready backpressure indicator (input). |
| `state_candidate_req_ready` | input | `1` | — | LIF membrane state / lifecycle signal: candidate, request, handshake ready backpressure indicator (input). |
| `state_req_valid` | output | `1` | 0 | LIF membrane state / lifecycle signal: request, handshake valid qualifier (output). |
| `state_req_group` | output | `[2:0]` | 3'd0 | LIF membrane state / lifecycle signal: request, group (output (width `[2:0]`)). |
| `state_req_pixel` | output | `[9:0]` | 10'd0 | LIF membrane state / lifecycle signal: request, pixel (output (width `[9:0]`)). |
| `state_req_tag` | output | `[31:0]` | 32'd0 | LIF membrane state / lifecycle signal: request, transaction correlation tag (output (width `[31:0]`)). |
| `state_candidate_old_valid` | input | `1` | — | LIF membrane state / lifecycle signal: candidate, old, handshake valid qualifier (input). |
| `state_old_valid` | input | `1` | — | LIF membrane state / lifecycle signal: old, handshake valid qualifier (input). |
| `state_old_state` | input | `[191:0]` | — | LIF membrane state / lifecycle signal: old, state (input (width `[191:0]`)). |
| `state_old_group` | input | `[2:0]` | — | LIF membrane state / lifecycle signal: old, group (input (width `[2:0]`)). |
| `state_old_pixel` | input | `[9:0]` | — | LIF membrane state / lifecycle signal: old, pixel (input (width `[9:0]`)). |
| `state_old_tag` | input | `[31:0]` | — | LIF membrane state / lifecycle signal: old, transaction correlation tag (input (width `[31:0]`)). |
| `state_old_tail_mask` | input | `[11:0]` | — | LIF membrane state / lifecycle signal: old, partial-tail lane indicator for incomplete last group, lane or byte bitmask (input (width `[11:0]`)). |
| `state_old_state_valid` | input | `1` | — | LIF membrane state / lifecycle signal: old, state, handshake valid qualifier (input). |
| `state_old_ready` | output | `1` | 0 | LIF membrane state / lifecycle signal: old, handshake ready backpressure indicator (output). |
| `state_candidate_update_ready` | input | `1` | — | LIF membrane state / lifecycle signal: candidate, update, handshake ready backpressure indicator (input). |
| `state_update_ready` | input | `1` | — | LIF membrane state / lifecycle signal: update, handshake ready backpressure indicator (input). |
| `state_update_valid` | output | `1` | — (not assigned in reset branch) | LIF membrane state / lifecycle signal: update, handshake valid qualifier (output). |
| `state_update_state` | output | `[191:0]` | — (not assigned in reset branch) | LIF membrane state / lifecycle signal: update, state (output (width `[191:0]`)). |
| `state_update_tag` | output | `[31:0]` | 32'd0 | LIF membrane state / lifecycle signal: update, transaction correlation tag (output (width `[31:0]`)). |
| `state_update_error` | output | `[11:0]` | — (not assigned in reset branch) | LIF membrane state / lifecycle signal: update, per-lane or transaction error flag(s) (output (width `[11:0]`)). |
| `rq_candidate_req_ready` | input | `1` | — | Requantization (RNE) boundary channel: candidate, request, handshake ready backpressure indicator (input). |
| `rq_req_ready` | input | `1` | — | Requantization (RNE) boundary channel: request, handshake ready backpressure indicator (input). |
| `rq_req_valid` | output | `1` | 0 | Requantization (RNE) boundary channel: request, handshake valid qualifier (output). |
| `rq_req_kind` | output | `[1:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: request, operation or tensor kind selector (output (width `[1:0]`)). |
| `rq_req_transaction_tag` | output | `[31:0]` | 32'd0 | Requantization (RNE) boundary channel: request, transaction, transaction correlation tag (output (width `[31:0]`)). |
| `rq_req_source_tag` | output | `[31:0]` | 32'd0 | Requantization (RNE) boundary channel: request, source, transaction correlation tag (output (width `[31:0]`)). |
| `rq_req_lane_mask` | output | `[11:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: request, lane, lane or byte bitmask (output (width `[11:0]`)). |
| `rq_req_pixel_index` | output | `[15:0]` | 10'd0 | Requantization (RNE) boundary channel: request, pixel, index (output (width `[15:0]`)). |
| `rq_req_channel_base` | output | `[7:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: request, channel, base address or base index offset (output (width `[7:0]`)). |
| `rq_req_acc` | output | `[383:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: request, 32-bit signed accumulator vector (12x S32) (output (width `[383:0]`)). |
| `rq_req_multiplier` | output | `[287:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: request, 24-bit unsigned fixed-point requantization scale multiplier(s) (output (width `[287:0]`)). |
| `rq_req_shift` | output | `[71:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: request, 6-bit right arithmetic shift count(s) for RNE rounding (output (width `[71:0]`)). |
| `rq_req_relu` | output | `[11:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: request, ReLU zero-clamp enable bit(s) after requantization (output (width `[11:0]`)). |
| `rq_req_source_error` | output | `[11:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: request, source, per-lane or transaction error flag(s) (output (width `[11:0]`)). |
| `rq_candidate_rsp_valid` | input | `1` | — | Requantization (RNE) boundary channel: candidate, response, handshake valid qualifier (input). |
| `rq_rsp_valid` | input | `1` | — | Requantization (RNE) boundary channel: response, handshake valid qualifier (input). |
| `rq_rsp_metadata` | input | `[189:0]` | — | Requantization (RNE) boundary channel: response, metadata (input (width `[189:0]`)). |
| `rq_rsp_payload` | input | `[383:0]` | — | Requantization (RNE) boundary channel: response, payload (input (width `[383:0]`)). |
| `rq_rsp_error` | input | `[11:0]` | — | Requantization (RNE) boundary channel: response, per-lane or transaction error flag(s) (input (width `[11:0]`)). |
| `rq_rsp_ready` | output | `1` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: response, handshake ready backpressure indicator (output). |
| `lif_in_ready` | input | `1` | — | LIF neuron integration/drain signal: in, handshake ready backpressure indicator (input). |
| `lif_in_valid` | output | `1` | — (not assigned in reset branch) | LIF neuron integration/drain signal: in, handshake valid qualifier (output). |
| `lif_in_state_valid` | output | `1` | — (not assigned in reset branch) | LIF neuron integration/drain signal: in, state, handshake valid qualifier (output). |
| `lif_in_old_state` | output | `[191:0]` | — (not assigned in reset branch) | LIF neuron integration/drain signal: in, old, state (output (width `[191:0]`)). |
| `lif_in_current` | output | `[383:0]` | — (not assigned in reset branch) | LIF neuron integration/drain signal: in, current (output (width `[383:0]`)). |
| `lif_in_threshold` | output | `[191:0]` | — (not assigned in reset branch) | LIF neuron integration/drain signal: in, membrane firing threshold (S32/Q-format) (output (width `[191:0]`)). |
| `lif_in_tag` | output | `[31:0]` | 32'd0 | LIF neuron integration/drain signal: in, transaction correlation tag (output (width `[31:0]`)). |
| `lif_out_valid` | input | `1` | — | LIF neuron integration/drain signal: out, handshake valid qualifier (input). |
| `lif_out_state` | input | `[191:0]` | — | LIF neuron integration/drain signal: out, state (input (width `[191:0]`)). |
| `lif_out_spike` | input | `[11:0]` | — | LIF neuron integration/drain signal: out, spike (input (width `[11:0]`)). |
| `lif_out_saturated` | input | `[11:0]` | — | LIF neuron integration/drain signal: out, per-lane INT8 saturation flag(s) (input (width `[11:0]`)). |
| `lif_out_error` | input | `[11:0]` | — | LIF neuron integration/drain signal: out, per-lane or transaction error flag(s) (input (width `[11:0]`)). |
| `lif_out_tag` | input | `[31:0]` | — | LIF neuron integration/drain signal: out, transaction correlation tag (input (width `[31:0]`)). |
| `lif_out_lane_tag` | input | `[383:0]` | — | LIF neuron integration/drain signal: out, lane, transaction correlation tag (input (width `[383:0]`)). |
| `lif_coherence_fault` | input | `1` | — | LIF neuron integration/drain signal: coherence, fault (input). |
| `lif_out_ready` | output | `1` | — (not assigned in reset branch) | LIF neuron integration/drain signal: out, handshake ready backpressure indicator (output). |
| `spike_candidate_ready` | input | `1` | — | LIF binary spike storage/stream signal: candidate, handshake ready backpressure indicator (input). |
| `spike_ready` | input | `1` | — | LIF binary spike storage/stream signal: handshake ready backpressure indicator (input). |
| `spike_valid` | output | `1` | — (not assigned in reset branch) | LIF binary spike storage/stream signal: handshake valid qualifier (output). |
| `spike_tag` | output | `[31:0]` | 32'd0 | LIF binary spike storage/stream signal: transaction correlation tag (output (width `[31:0]`)). |
| `spike_group` | output | `[2:0]` | 3'd0 | LIF binary spike storage/stream signal: group (output (width `[2:0]`)). |
| `spike_pixel` | output | `[9:0]` | 10'd0 | LIF binary spike storage/stream signal: pixel (output (width `[9:0]`)). |
| `spike_lane_mask` | output | `[11:0]` | — (not assigned in reset branch) | LIF binary spike storage/stream signal: lane, lane or byte bitmask (output (width `[11:0]`)). |
| `spike_value` | output | `[11:0]` | — (not assigned in reset branch) | LIF binary spike storage/stream signal: packed INT8 output value slice(s) (output (width `[11:0]`)). |
| `spike_saturated` | output | `[11:0]` | — (not assigned in reset branch) | LIF binary spike storage/stream signal: per-lane INT8 saturation flag(s) (output (width `[11:0]`)). |
| `spike_error` | output | `[11:0]` | — (not assigned in reset branch) | LIF binary spike storage/stream signal: per-lane or transaction error flag(s) (output (width `[11:0]`)). |
| `spike_lease` | output | `[63:0]` | — (not assigned in reset branch) | LIF binary spike storage/stream signal: job lease token used for ownership checking (output (width `[63:0]`)). |
| `spike_job` | output | `[63:0]` | — (not assigned in reset branch) | LIF binary spike storage/stream signal: active job identifier (output (width `[63:0]`)). |
| `spike_claim` | output | `[31:0]` | — (not assigned in reset branch) | LIF binary spike storage/stream signal: claim (output (width `[31:0]`)). |
| `spike_cfg_tag` | output | `[31:0]` | — (not assigned in reset branch) | LIF binary spike storage/stream signal: cfg, transaction correlation tag (output (width `[31:0]`)). |
| `spike_context_tag` | output | `[31:0]` | — (not assigned in reset branch) | LIF binary spike storage/stream signal: context, transaction correlation tag (output (width `[31:0]`)). |
| `spike_destination_tag` | output | `[31:0]` | — (not assigned in reset branch) | LIF binary spike storage/stream signal: destination, transaction correlation tag (output (width `[31:0]`)). |
| `spike_reference_bundle` | output | `[511:0]` | — (not assigned in reset branch) | LIF binary spike storage/stream signal: reference, bundle (output (width `[511:0]`)). |
| `spike_reference_available` | output | `[6:0]` | — (not assigned in reset branch) | LIF binary spike storage/stream signal: reference, available (output (width `[6:0]`)). |
| `spike_reference_valid` | output | `1` | — (not assigned in reset branch) | LIF binary spike storage/stream signal: reference, handshake valid qualifier (output). |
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
| `obs_expected_tag` | output | `[31:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for expected, transaction correlation tag (output (width `[31:0]`)). |
| `obs_expected_tag_available` | output | `1` | — (not assigned in reset branch) | Read-only RTL observation probe for expected, transaction correlation tag, available (output). |
| `candidate_cfg_ready` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — cfg, handshake ready backpressure indicator (output). |
| `candidate_session_ready` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — session, handshake ready backpressure indicator (output). |
| `candidate_done_valid` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — done, handshake valid qualifier (output). |
| `candidate_source_req_fire` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — source, request, fire (output). |
| `candidate_source_capture` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — source, capture (output). |
| `candidate_old_capture` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — old, capture (output). |
| `candidate_rq_admit` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — rq, admit (output). |
| `candidate_lif_admit` | output | `1` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — lif, admit (output). |
| `candidate_retire` | output | `1` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — retire (output). |
| `owner_cfg_valid` | output | `1` | 0 | Current ownership/lease state: cfg, handshake valid qualifier (output). |
| `owner_cfg_tag` | output | `[31:0]` | — (not assigned in reset branch) | Current ownership/lease state: cfg, transaction correlation tag (output (width `[31:0]`)). |
| `owner_active` | output | `1` | — (not assigned in reset branch) | Current ownership/lease state: active (output). |
| `owner_phase` | output | `[2:0]` | 0 | Current ownership/lease state: current internal FSM phase encoding (output (width `[2:0]`)). |
| `owner_setup` | output | `[873:0]` | — (not assigned in reset branch) | Current ownership/lease state: setup (output (width `[873:0]`)). |
| `owner_group` | output | `[2:0]` | 3'd0 | Current ownership/lease state: group (output (width `[2:0]`)). |
| `owner_pixel` | output | `[9:0]` | 10'd0 | Current ownership/lease state: pixel (output (width `[9:0]`)). |
| `owner_count` | output | `[12:0]` | 13'd0 | Current ownership/lease state: element/cycle/beat count (output (width `[12:0]`)). |
| `owner_j` | output | `[31:0]` | 32'd0 | Current ownership/lease state: j (output (width `[31:0]`)). |
| `owner_t` | output | `[31:0]` | 32'd0 | Current ownership/lease state: t (output (width `[31:0]`)). |
| `owner_lane_mask` | output | `[11:0]` | — (not assigned in reset branch) | Current ownership/lease state: lane, lane or byte bitmask (output (width `[11:0]`)). |
| `owner_reference_bundle` | output | `[511:0]` | — (not assigned in reset branch) | Current ownership/lease state: reference, bundle (output (width `[511:0]`)). |
| `owner_reference_available` | output | `[6:0]` | — (not assigned in reset branch) | Current ownership/lease state: reference, available (output (width `[6:0]`)). |
| `owner_reference_valid` | output | `1` | — (not assigned in reset branch) | Current ownership/lease state: reference, handshake valid qualifier (output). |
| `current_valid` | output | `1` | 0 | Current, handshake valid qualifier (output). |
| `current_s8_96` | output | `[95:0]` | — (not assigned in reset branch) | Current, s8, index 96 (output (width `[95:0]`)). |
| `old_held` | output | `1` | 0 | Previous/evicted state snapshot: held (output). |
| `old_state` | output | `[191:0]` | — (not assigned in reset branch) | Previous/evicted state snapshot: state (output (width `[191:0]`)). |
| `state_leg_sent` | output | `1` | 0 | LIF membrane state / lifecycle signal: leg, sent (output). |
| `rq_leg_sent` | output | `1` | 0 | Requantization (RNE) boundary channel: leg, sent (output). |
| `reserved` | output | `1` | 0 | Reserved (output). |
| `rq_to_lif_current` | output | `[383:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: to, lif, current (output (width `[383:0]`)). |
| `busy` | output | `1` | — (not assigned in reset branch) | High while the module has an active operation or outstanding transaction in flight. |
| `empty` | output | `1` | 0 | FIFO/queue empty status flag (output). |
| `fault` | output | `1` | — (not assigned in reset branch) | Sticky module fault indicator asserted upon contract, protocol, or arithmetic violation. |
| `diagnostic_valid` | output | `1` | 0 | Latched diagnostic snapshot for handshake valid qualifier (output). |
| `diagnostic_code` | output | `[7:0]` | 8'd0 | Latched diagnostic snapshot for code (output (width `[7:0]`)). |
| `diagnostic_tag` | output | `[31:0]` | 32'd0 | Latched diagnostic snapshot for transaction correlation tag (output (width `[31:0]`)). |
| `diagnostic_expected_tag` | output | `[31:0]` | 32'd0 | Latched diagnostic snapshot for expected, transaction correlation tag (output (width `[31:0]`)). |

## 4. Interface Protocol

Primary handshake: `cfg_valid` / `cfg_ready`. A transfer occurs on a rising edge where both are high. The payload must remain stable while valid is high and ready is low. Internal `candidate_*` handshakes are the raw pre-kill view (spec A4.1) and may be consumed on the cycle kill is asserted; public `valid`/`ready` are gated by the block's private-run/kill logic and must not be driven from current-K feedback.

Example transaction (standard valid/ready):

| Cycle | `cfg_valid` | `cfg_ready` | Event |
|---:|---|---|---|
| 0 | 0 | 1 | no transfer |
| 1 | 1 | 0 | payload presented, stalled; payload must hold |
| 2 | 1 | 1 | transfer accepted at this rising edge |
| 3 | 0 | 1 | source may deassert valid |

## 5. Reset Behavior

Synchronous active-low `rst_n` like every other block (changed 2026-11-10, decision Q5; previously `negedge rst_n`). Outputs are also gated combinationally by `rst_n` through `private_run` and `fault`.

Reset clears protocol/control state only; payload registers and native RAM payloads are not cleared. Outputs not assigned in the reset branch have no defined reset value (column §3).

## 6. Timing Characteristics

Latency/throughput are defined by the implemented pipeline and FSM; the unit TB records the measured value in `reports/rtl_dv_20261109/EVIDENCE.md`. No latency number is asserted here without a measurement.

Clock domain: single `clk` rising edge. No internal CDC.

## 7. Functional Description

C3 M1B92 serialized LIF join, port-only. No child/RAM/numeric instance. One current96 and old192 slot; original RQ FIFO384 goes directly to LIF. Known binary inputs after common reset; parent retains immutable full records and owns all context/control, materialization, backend and DMA. Source-bank generation and logical sourceA tensor lease are DISTINCT. Spike lease here is logical destination lease, not backend bank generation. Integrated parent MUST select GLOBAL_GUARD=1 for this and guarded children, and route common observations into its acyclic final physical/global guard. Raw candidates/publications/capacity never depend on current K/actual ACK. First-K private numeric progress is quarantined; failed sessions reset only.

Elaborated behaviour is the RTL itself; the unit TB (Phases 2–6) checks it against the specification §A5.8 and the Python/contract oracles where they exist.

## 8. Algorithm / FSM

State/phase constants extracted from the RTL localparams:

`IDLE`, `GATHER`, `SOURCE_WAIT`, `LEGS`, `JOIN`, `LIF_WAIT`, `DONE`, `STATE_READ`, `STATE_PENDING`, `STATE_REPLY`, `STATE_UPDATE`

Transitions are implemented in the clocked `case`/`if` chain on the state/phase register; the Phase 1 review checked the transition list against the specification diagram (see `reports/rtl_dv_20261109/PHASE1.md`).

## 9. Register Map

Not applicable: this module has no CPU-accessible bus/CSR registers.

## 10. Usage Constraints

- Standard valid/ready stability applies where a handshake pair is listed in §4.
- Guarded blocks: `guard_failed` (F) is registered and stops private work on the next cycle; `guard_kill` (K) is combinationally final and only blocks current-cycle side effects. `candidate_*` outputs are the raw pre-kill view (spec A4.1).
- Common reset must be applied after external DMA/CDC quarantine; payload is not cleared by reset.
- Reset is synchronous (2026-11-10, Q5); hold `rst_n` low for at least one `clk` edge with the clock running. The top still distributes one synchronized engine reset.

## 11. Instantiation Template

```verilog
eits_lif_serial_join #(
    .GLOBAL_GUARD (1'b0)
) u_eits_lif_serial_join (
    .clk (/* input 1 */),
    .rst_n (/* input 1 */),
    .guard_failed (/* input 1 */),
    .guard_kill (/* input 1 */),
    .cfg_valid (/* input 1 */),
    .cfg_tag (/* input [31:0] */),
    .cfg_values (/* input [2943:0] */),
    .cfg_registry_valid (/* input 1 */),
    .cfg_ready (/* output 1 */),
    .session_valid (/* input 1 */),
    .session_setup (/* input [873:0] */),
    .done_ready (/* input 1 */),
    .session_ready (/* output 1 */),
    .done_valid (/* output 1 */),
    .done_setup (/* output [873:0] */),
    .done_count (/* output [12:0] */),
    .pub_source_started (/* input 1 */),
    .pub_source_materialization_valid (/* input 1 */),
    .pub_state_begin_acked (/* input 1 */),
    .pub_state_warm (/* input 1 */),
    .pub_rq_context_valid (/* input 1 */),
    .pub_rq_producer (/* input [1:0] */),
    .pub_rq_context_tag (/* input [31:0] */),
    .pub_rq_destination_tag (/* input [31:0] */),
    .pub_rq_channels (/* input [7:0] */),
    .pub_rq_plane (/* input [15:0] */),
    .pub_spike_claim_acked (/* input 1 */),
    .pub_spike_layout_valid (/* input 1 */),
    .pub_numeric_continuity_valid (/* input 1 */),
    .pub_lif_drained (/* input 1 */),
    .reservation_valid (/* input 1 */),
    .reservation_tag (/* input [31:0] */),
    .reservation_spike_claim (/* input [31:0] */),
    .retire_pulse (/* output 1 */),
    .hub_owner_valid (/* input 1 */),
    .hub_owner_kind (/* input [1:0] */),
    .hub_owner_pool (/* input 1 */),
    .hub_owner_lease (/* input [63:0] */),
    .hub_owner_job (/* input [63:0] */),
    .hub_owner_corr (/* input [31:0] */),
    .hub_owner_expected (/* input [15:0] */),
    .hub_owner_requests (/* input [15:0] */),
    .hub_owner_responses (/* input [15:0] */),
    .state_owner_active (/* input 1 */),
    .state_owner_epoch (/* input [31:0] */),
    .state_owner_frame (/* input [63:0] */),
    .state_owner_phase (/* input [1:0] */),
    .state_owner_completed (/* input [12:0] */),
    .spike_owner_valid (/* input 1 */),
    .spike_owner_lease (/* input [63:0] */),
    .spike_owner_job (/* input [63:0] */),
    .spike_owner_claim (/* input [31:0] */),
    .rq_credits_used (/* input [2:0] */),
    .hub_dense_req_ready (/* input 1 */),
    .hub_candidate_dense_ready (/* input 1 */),
    .hub_dense_req_valid (/* output 1 */),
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
    .hub_rsp_valid (/* input 1 */),
    .hub_rsp_kind (/* input [1:0] */),
    .hub_rsp_pool (/* input 1 */),
    .hub_rsp_lease (/* input [63:0] */),
    .hub_rsp_job (/* input [63:0] */),
    .hub_rsp_shared (/* input [127:0] */),
    .hub_rsp_dense_tail_valid (/* input [15:0] */),
    .hub_rsp_tag (/* input [31:0] */),
    .hub_rsp_ready (/* output 1 */),
    .state_req_ready (/* input 1 */),
    .state_candidate_req_ready (/* input 1 */),
    .state_req_valid (/* output 1 */),
    .state_req_group (/* output [2:0] */),
    .state_req_pixel (/* output [9:0] */),
    .state_req_tag (/* output [31:0] */),
    .state_candidate_old_valid (/* input 1 */),
    .state_old_valid (/* input 1 */),
    .state_old_state (/* input [191:0] */),
    .state_old_group (/* input [2:0] */),
    .state_old_pixel (/* input [9:0] */),
    .state_old_tag (/* input [31:0] */),
    .state_old_tail_mask (/* input [11:0] */),
    .state_old_state_valid (/* input 1 */),
    .state_old_ready (/* output 1 */),
    .state_candidate_update_ready (/* input 1 */),
    .state_update_ready (/* input 1 */),
    .state_update_valid (/* output 1 */),
    .state_update_state (/* output [191:0] */),
    .state_update_tag (/* output [31:0] */),
    .state_update_error (/* output [11:0] */),
    .rq_candidate_req_ready (/* input 1 */),
    .rq_req_ready (/* input 1 */),
    .rq_req_valid (/* output 1 */),
    .rq_req_kind (/* output [1:0] */),
    .rq_req_transaction_tag (/* output [31:0] */),
    .rq_req_source_tag (/* output [31:0] */),
    .rq_req_lane_mask (/* output [11:0] */),
    .rq_req_pixel_index (/* output [15:0] */),
    .rq_req_channel_base (/* output [7:0] */),
    .rq_req_acc (/* output [383:0] */),
    .rq_req_multiplier (/* output [287:0] */),
    .rq_req_shift (/* output [71:0] */),
    .rq_req_relu (/* output [11:0] */),
    .rq_req_source_error (/* output [11:0] */),
    .rq_candidate_rsp_valid (/* input 1 */),
    .rq_rsp_valid (/* input 1 */),
    .rq_rsp_metadata (/* input [189:0] */),
    .rq_rsp_payload (/* input [383:0] */),
    .rq_rsp_error (/* input [11:0] */),
    .rq_rsp_ready (/* output 1 */),
    .lif_in_ready (/* input 1 */),
    .lif_in_valid (/* output 1 */),
    .lif_in_state_valid (/* output 1 */),
    .lif_in_old_state (/* output [191:0] */),
    .lif_in_current (/* output [383:0] */),
    .lif_in_threshold (/* output [191:0] */),
    .lif_in_tag (/* output [31:0] */),
    .lif_out_valid (/* input 1 */),
    .lif_out_state (/* input [191:0] */),
    .lif_out_spike (/* input [11:0] */),
    .lif_out_saturated (/* input [11:0] */),
    .lif_out_error (/* input [11:0] */),
    .lif_out_tag (/* input [31:0] */),
    .lif_out_lane_tag (/* input [383:0] */),
    .lif_coherence_fault (/* input 1 */),
    .lif_out_ready (/* output 1 */),
    .spike_candidate_ready (/* input 1 */),
    .spike_ready (/* input 1 */),
    .spike_valid (/* output 1 */),
    .spike_tag (/* output [31:0] */),
    .spike_group (/* output [2:0] */),
    .spike_pixel (/* output [9:0] */),
    .spike_lane_mask (/* output [11:0] */),
    .spike_value (/* output [11:0] */),
    .spike_saturated (/* output [11:0] */),
    .spike_error (/* output [11:0] */),
    .spike_lease (/* output [63:0] */),
    .spike_job (/* output [63:0] */),
    .spike_claim (/* output [31:0] */),
    .spike_cfg_tag (/* output [31:0] */),
    .spike_context_tag (/* output [31:0] */),
    .spike_destination_tag (/* output [31:0] */),
    .spike_reference_bundle (/* output [511:0] */),
    .spike_reference_available (/* output [6:0] */),
    .spike_reference_valid (/* output 1 */),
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
    .obs_expected_tag (/* output [31:0] */),
    .obs_expected_tag_available (/* output 1 */),
    .candidate_cfg_ready (/* output 1 */),
    .candidate_session_ready (/* output 1 */),
    .candidate_done_valid (/* output 1 */),
    .candidate_source_req_fire (/* output 1 */),
    .candidate_source_capture (/* output 1 */),
    .candidate_old_capture (/* output 1 */),
    .candidate_rq_admit (/* output 1 */),
    .candidate_lif_admit (/* output 1 */),
    .candidate_retire (/* output 1 */),
    .owner_cfg_valid (/* output 1 */),
    .owner_cfg_tag (/* output [31:0] */),
    .owner_active (/* output 1 */),
    .owner_phase (/* output [2:0] */),
    .owner_setup (/* output [873:0] */),
    .owner_group (/* output [2:0] */),
    .owner_pixel (/* output [9:0] */),
    .owner_count (/* output [12:0] */),
    .owner_j (/* output [31:0] */),
    .owner_t (/* output [31:0] */),
    .owner_lane_mask (/* output [11:0] */),
    .owner_reference_bundle (/* output [511:0] */),
    .owner_reference_available (/* output [6:0] */),
    .owner_reference_valid (/* output 1 */),
    .current_valid (/* output 1 */),
    .current_s8_96 (/* output [95:0] */),
    .old_held (/* output 1 */),
    .old_state (/* output [191:0] */),
    .state_leg_sent (/* output 1 */),
    .rq_leg_sent (/* output 1 */),
    .reserved (/* output 1 */),
    .rq_to_lif_current (/* output [383:0] */),
    .busy (/* output 1 */),
    .empty (/* output 1 */),
    .fault (/* output 1 */),
    .diagnostic_valid (/* output 1 */),
    .diagnostic_code (/* output [7:0] */),
    .diagnostic_tag (/* output [31:0] */),
    .diagnostic_expected_tag (/* output [31:0] */)
);
```

