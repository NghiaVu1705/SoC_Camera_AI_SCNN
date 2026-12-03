# eits_shared_numeric_domain

Source: `hardware/fpga/rtl/eits_shared_numeric_domain.v` (lines 13–1010). Specification: `docs/Specification.md` §A5.4. Generated from the RTL declaration (ports/parameters verbatim); functional prose is the RTL header contract.

## 1. Module Overview

C3 M1B131/M1B133: one shared fixed numeric domain, source-aware prototype. One unchanged array (12 SIMD16 MAC PEs + 12 RQ lanes), one guarded transport. No automatic MAC->RQ path, numerical stage/FIFO, graph controller or DMA. Inputs/certificates are defined binary after initial common synchronous reset. The owner command arm snapshot is not a grant. Only actual ACK grants/releases. All semantic ownership/publication records freeze at first local/global K. Numeric children may progress privately at first K; failed sessions never resume. Common reset requires external DMA quarantine and does not erase payload storage. Parent must publish RQ context BEFORE quantized MAC work / join admission; raw S32 heads need no RQ context. Fresh MAC bias ACK must precede any MAC input.

## 2. Parameters

None.

## 3. Ports

| Name | Direction | Width | Reset Value | Description |
|---|---|---|---|---|
| `clk` | input | `1` | — | System clock rising-edge reference. |
| `rst_n` | input | `1` | — | Synchronous active-low reset. |
| `guard_failed` | input | `1` | — | Registered global guard failure flag (F); stops private execution on subsequent cycles. |
| `guard_kill` | input | `1` | — | Combinational global guard kill signal (K); suppresses side effects on the current cycle. |
| `mac_ctx_valid` | input | `1` | — | MAC datapath / context channel: ctx, handshake valid qualifier (input). |
| `mac_ctx_ready` | output | `1` | — (not assigned in reset branch) | MAC datapath / context channel: ctx, handshake ready backpressure indicator (output). |
| `mac_ctx_bias` | input | `[383:0]` | — | MAC datapath / context channel: ctx, packed S32 per-channel bias vector (12x S32) (input (width `[383:0]`)). |
| `mac_in_valid` | input | `1` | — | MAC datapath / context channel: in, handshake valid qualifier (input). |
| `mac_in_ready` | output | `1` | 0 | MAC datapath / context channel: in, handshake ready backpressure indicator (output). |
| `mac_in_activation` | input | `[1535:0]` | — | MAC datapath / context channel: in, packed INT8 activation lanes (12x 16x S8) (input (width `[1535:0]`)). |
| `mac_in_weight` | input | `[1535:0]` | — | MAC datapath / context channel: in, packed INT8 weight lanes (12x 16x S8) (input (width `[1535:0]`)). |
| `mac_in_first` | input | `1` | — | MAC datapath / context channel: in, asserted on the first K-reduction beat of an accumulator group (input). |
| `mac_in_last` | input | `1` | — | MAC datapath / context channel: in, asserted on the final K-reduction beat of an accumulator group (input). |
| `mac_in_tag` | input | `[31:0]` | — | MAC datapath / context channel: in, transaction correlation tag (input (width `[31:0]`)). |
| `mac_out_valid` | output | `1` | — (not assigned in reset branch) | MAC datapath / context channel: out, handshake valid qualifier (output). |
| `mac_out_ready` | input | `1` | — | MAC datapath / context channel: out, handshake ready backpressure indicator (input). |
| `mac_out_acc` | output | `[383:0]` | — (not assigned in reset branch) | MAC datapath / context channel: out, 32-bit signed accumulator vector (12x S32) (output (width `[383:0]`)). |
| `mac_out_error` | output | `[11:0]` | — (not assigned in reset branch) | MAC datapath / context channel: out, per-lane or transaction error flag(s) (output (width `[11:0]`)). |
| `mac_out_lane_tag` | output | `[383:0]` | — (not assigned in reset branch) | MAC datapath / context channel: out, lane, transaction correlation tag (output (width `[383:0]`)). |
| `mac_out_tag` | output | `[31:0]` | — (not assigned in reset branch) | MAC datapath / context channel: out, transaction correlation tag (output (width `[31:0]`)). |
| `mac_busy` | output | `1` | — (not assigned in reset branch) | MAC datapath / context channel: active execution busy status (output). |
| `mac_coherence_fault` | output | `1` | — (not assigned in reset branch) | MAC datapath / context channel: coherence, fault (output). |
| `candidate_mac_ctx_ready` | output | `1` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — mac, ctx, handshake ready backpressure indicator (output). |
| `candidate_mac_in_ready` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — mac, in, handshake ready backpressure indicator (output). |
| `candidate_mac_out_valid` | output | `1` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — mac, out, handshake valid qualifier (output). |
| `owner_cmd_valid` | input | `1` | — | Current ownership/lease state: cmd, handshake valid qualifier (input). |
| `owner_cmd_ready` | output | `1` | — (not assigned in reset branch) | Current ownership/lease state: cmd, handshake ready backpressure indicator (output). |
| `owner_cmd_op` | input | `[1:0]` | — | Current ownership/lease state: cmd, op (input (width `[1:0]`)). |
| `owner_cmd_producer` | input | `[1:0]` | — | Current ownership/lease state: cmd, producer (input (width `[1:0]`)). |
| `owner_cmd_numeric_lease` | input | `[63:0]` | — | Current ownership/lease state: cmd, numeric, job lease token used for ownership checking (input (width `[63:0]`)). |
| `owner_cmd_job` | input | `[63:0]` | — | Current ownership/lease state: cmd, active job identifier (input (width `[63:0]`)). |
| `owner_cmd_tag` | input | `[31:0]` | — | Current ownership/lease state: cmd, transaction correlation tag (input (width `[31:0]`)). |
| `owner_cmd_registry_valid` | input | `1` | — | Current ownership/lease state: cmd, registry, handshake valid qualifier (input). |
| `owner_cmd_quiescent` | input | `1` | — | Current ownership/lease state: cmd, quiescent (input). |
| `owner_cmd_reference_bundle` | input | `[511:0]` | — | Current ownership/lease state: cmd, reference, bundle (input (width `[511:0]`)). |
| `owner_cmd_reference_available` | input | `[6:0]` | — | Current ownership/lease state: cmd, reference, available (input (width `[6:0]`)). |
| `owner_cmd_reference_valid` | input | `1` | — | Current ownership/lease state: cmd, reference, handshake valid qualifier (input). |
| `conv_join_drained` | input | `1` | — | Convolution datapath interface: join, indicates all in-flight operations have drained (input). |
| `add_join_drained` | input | `1` | — | Paired ADD elementwise channel: join, indicates all in-flight operations have drained (input). |
| `lif_join_drained` | input | `1` | — | LIF neuron integration/drain signal: join, indicates all in-flight operations have drained (input). |
| `ctx_valid` | input | `1` | — | MAC accumulator bias context channel: handshake valid qualifier (input). |
| `ctx_ready` | output | `1` | — (not assigned in reset branch) | MAC accumulator bias context channel: handshake ready backpressure indicator (output). |
| `ctx_producer` | input | `[1:0]` | — | MAC accumulator bias context channel: producer (input (width `[1:0]`)). |
| `ctx_context_tag` | input | `[31:0]` | — | MAC accumulator bias context channel: context, transaction correlation tag (input (width `[31:0]`)). |
| `ctx_destination_lease_tag` | input | `[31:0]` | — | MAC accumulator bias context channel: destination, job lease token used for ownership checking, transaction correlation tag (input (width `[31:0]`)). |
| `ctx_channels` | input | `[7:0]` | — | MAC accumulator bias context channel: channels (input (width `[7:0]`)). |
| `ctx_plane_elements` | input | `[15:0]` | — | MAC accumulator bias context channel: plane, elements (input (width `[15:0]`)). |
| `candidate_ctx_ready` | output | `1` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — ctx, handshake ready backpressure indicator (output). |
| `rq_upstream_fault` | input | `1` | — | Requantization (RNE) boundary channel: upstream, fault (input). |
| `owner_valid` | output | `1` | 0 | Current ownership/lease state: handshake valid qualifier (output). |
| `owner_producer` | output | `[1:0]` | 0 | Current ownership/lease state: producer (output (width `[1:0]`)). |
| `owner_numeric_lease` | output | `[63:0]` | — (not assigned in reset branch) | Current ownership/lease state: numeric, job lease token used for ownership checking (output (width `[63:0]`)). |
| `owner_job` | output | `[63:0]` | — (not assigned in reset branch) | Current ownership/lease state: active job identifier (output (width `[63:0]`)). |
| `owner_command_tag` | output | `[31:0]` | — (not assigned in reset branch) | Current ownership/lease state: command, transaction correlation tag (output (width `[31:0]`)). |
| `owner_reference_bundle` | output | `[511:0]` | — (not assigned in reset branch) | Current ownership/lease state: reference, bundle (output (width `[511:0]`)). |
| `owner_reference_available` | output | `[6:0]` | — (not assigned in reset branch) | Current ownership/lease state: reference, available (output (width `[6:0]`)). |
| `owner_reference_valid` | output | `1` | 0 | Current ownership/lease state: reference, handshake valid qualifier (output). |
| `published_ctx_valid` | output | `1` | 0 | Published, ctx, handshake valid qualifier (output). |
| `published_ctx_producer` | output | `[1:0]` | 0 | Published, ctx, producer (output (width `[1:0]`)). |
| `published_context_tag` | output | `[31:0]` | — (not assigned in reset branch) | Published, context, transaction correlation tag (output (width `[31:0]`)). |
| `published_destination_lease_tag` | output | `[31:0]` | — (not assigned in reset branch) | Published, destination, job lease token used for ownership checking, transaction correlation tag (output (width `[31:0]`)). |
| `published_channels` | output | `[7:0]` | — (not assigned in reset branch) | Published, channels (output (width `[7:0]`)). |
| `published_plane_elements` | output | `[15:0]` | — (not assigned in reset branch) | Published, plane, elements (output (width `[15:0]`)). |
| `rq_credits_used` | output | `[2:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: credits, used (output (width `[2:0]`)). |
| `rq_empty` | output | `1` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: FIFO/queue empty status flag (output). |
| `rq_fault` | output | `1` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: fault (output). |
| `rq_coherence_fault` | output | `1` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: coherence, fault (output). |
| `rq_diagnostic_valid` | output | `1` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: diagnostic, handshake valid qualifier (output). |
| `rq_diagnostic_code` | output | `[7:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: diagnostic, code (output (width `[7:0]`)). |
| `rq_diagnostic_transaction_tag` | output | `[31:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: diagnostic, transaction, transaction correlation tag (output (width `[31:0]`)). |
| `rq_diagnostic_context_tag` | output | `[31:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: diagnostic, context, transaction correlation tag (output (width `[31:0]`)). |
| `rq_diagnostic_source_tag` | output | `[31:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: diagnostic, source, transaction correlation tag (output (width `[31:0]`)). |
| `rq_diagnostic_lane_error` | output | `[11:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: diagnostic, lane, per-lane or transaction error flag(s) (output (width `[11:0]`)). |
| `conv_rq_req_valid` | input | `1` | — | Convolution datapath interface: rq, request, handshake valid qualifier (input). |
| `conv_rq_req_ready` | output | `1` | — (not assigned in reset branch) | Convolution datapath interface: rq, request, handshake ready backpressure indicator (output). |
| `conv_rq_candidate_req_ready` | output | `1` | — (not assigned in reset branch) | Convolution datapath interface: rq, candidate, request, handshake ready backpressure indicator (output). |
| `conv_rq_req_kind` | input | `[1:0]` | — | Convolution datapath interface: rq, request, operation or tensor kind selector (input (width `[1:0]`)). |
| `conv_rq_req_transaction_tag` | input | `[31:0]` | — | Convolution datapath interface: rq, request, transaction, transaction correlation tag (input (width `[31:0]`)). |
| `conv_rq_req_source_tag` | input | `[31:0]` | — | Convolution datapath interface: rq, request, source, transaction correlation tag (input (width `[31:0]`)). |
| `conv_rq_req_lane_mask` | input | `[11:0]` | — | Convolution datapath interface: rq, request, lane, lane or byte bitmask (input (width `[11:0]`)). |
| `conv_rq_req_pixel_index` | input | `[15:0]` | — | Convolution datapath interface: rq, request, pixel, index (input (width `[15:0]`)). |
| `conv_rq_req_channel_base` | input | `[7:0]` | — | Convolution datapath interface: rq, request, channel, base address or base index offset (input (width `[7:0]`)). |
| `conv_rq_req_acc` | input | `[383:0]` | — | Convolution datapath interface: rq, request, 32-bit signed accumulator vector (12x S32) (input (width `[383:0]`)). |
| `conv_rq_req_multiplier` | input | `[287:0]` | — | Convolution datapath interface: rq, request, 24-bit unsigned fixed-point requantization scale multiplier(s) (input (width `[287:0]`)). |
| `conv_rq_req_shift` | input | `[71:0]` | — | Convolution datapath interface: rq, request, 6-bit right arithmetic shift count(s) for RNE rounding (input (width `[71:0]`)). |
| `conv_rq_req_relu` | input | `[11:0]` | — | Convolution datapath interface: rq, request, ReLU zero-clamp enable bit(s) after requantization (input (width `[11:0]`)). |
| `conv_rq_req_source_error` | input | `[11:0]` | — | Convolution datapath interface: rq, request, source, per-lane or transaction error flag(s) (input (width `[11:0]`)). |
| `conv_rq_candidate_rsp_valid` | output | `1` | — (not assigned in reset branch) | Convolution datapath interface: rq, candidate, response, handshake valid qualifier (output). |
| `conv_rq_rsp_valid` | output | `1` | — (not assigned in reset branch) | Convolution datapath interface: rq, response, handshake valid qualifier (output). |
| `conv_rq_rsp_ready` | input | `1` | — | Convolution datapath interface: rq, response, handshake ready backpressure indicator (input). |
| `conv_rq_rsp_metadata` | output | `[189:0]` | — (not assigned in reset branch) | Convolution datapath interface: rq, response, metadata (output (width `[189:0]`)). |
| `conv_rq_rsp_payload` | output | `[383:0]` | — (not assigned in reset branch) | Convolution datapath interface: rq, response, payload (output (width `[383:0]`)). |
| `conv_rq_rsp_error` | output | `[11:0]` | — (not assigned in reset branch) | Convolution datapath interface: rq, response, per-lane or transaction error flag(s) (output (width `[11:0]`)). |
| `add_rq_req_valid` | input | `1` | — | Paired ADD elementwise channel: rq, request, handshake valid qualifier (input). |
| `add_rq_req_ready` | output | `1` | — (not assigned in reset branch) | Paired ADD elementwise channel: rq, request, handshake ready backpressure indicator (output). |
| `add_rq_candidate_req_ready` | output | `1` | — (not assigned in reset branch) | Paired ADD elementwise channel: rq, candidate, request, handshake ready backpressure indicator (output). |
| `add_rq_req_kind` | input | `[1:0]` | — | Paired ADD elementwise channel: rq, request, operation or tensor kind selector (input (width `[1:0]`)). |
| `add_rq_req_transaction_tag` | input | `[31:0]` | — | Paired ADD elementwise channel: rq, request, transaction, transaction correlation tag (input (width `[31:0]`)). |
| `add_rq_req_source_tag` | input | `[31:0]` | — | Paired ADD elementwise channel: rq, request, source, transaction correlation tag (input (width `[31:0]`)). |
| `add_rq_req_lane_mask` | input | `[11:0]` | — | Paired ADD elementwise channel: rq, request, lane, lane or byte bitmask (input (width `[11:0]`)). |
| `add_rq_req_pixel_index` | input | `[15:0]` | — | Paired ADD elementwise channel: rq, request, pixel, index (input (width `[15:0]`)). |
| `add_rq_req_channel_base` | input | `[7:0]` | — | Paired ADD elementwise channel: rq, request, channel, base address or base index offset (input (width `[7:0]`)). |
| `add_rq_req_acc` | input | `[383:0]` | — | Paired ADD elementwise channel: rq, request, 32-bit signed accumulator vector (12x S32) (input (width `[383:0]`)). |
| `add_rq_req_multiplier` | input | `[287:0]` | — | Paired ADD elementwise channel: rq, request, 24-bit unsigned fixed-point requantization scale multiplier(s) (input (width `[287:0]`)). |
| `add_rq_req_shift` | input | `[71:0]` | — | Paired ADD elementwise channel: rq, request, 6-bit right arithmetic shift count(s) for RNE rounding (input (width `[71:0]`)). |
| `add_rq_req_relu` | input | `[11:0]` | — | Paired ADD elementwise channel: rq, request, ReLU zero-clamp enable bit(s) after requantization (input (width `[11:0]`)). |
| `add_rq_req_source_error` | input | `[11:0]` | — | Paired ADD elementwise channel: rq, request, source, per-lane or transaction error flag(s) (input (width `[11:0]`)). |
| `add_rq_candidate_rsp_valid` | output | `1` | — (not assigned in reset branch) | Paired ADD elementwise channel: rq, candidate, response, handshake valid qualifier (output). |
| `add_rq_rsp_valid` | output | `1` | — (not assigned in reset branch) | Paired ADD elementwise channel: rq, response, handshake valid qualifier (output). |
| `add_rq_rsp_ready` | input | `1` | — | Paired ADD elementwise channel: rq, response, handshake ready backpressure indicator (input). |
| `add_rq_rsp_metadata` | output | `[189:0]` | — (not assigned in reset branch) | Paired ADD elementwise channel: rq, response, metadata (output (width `[189:0]`)). |
| `add_rq_rsp_payload` | output | `[383:0]` | — (not assigned in reset branch) | Paired ADD elementwise channel: rq, response, payload (output (width `[383:0]`)). |
| `add_rq_rsp_error` | output | `[11:0]` | — (not assigned in reset branch) | Paired ADD elementwise channel: rq, response, per-lane or transaction error flag(s) (output (width `[11:0]`)). |
| `lif_rq_req_valid` | input | `1` | — | LIF neuron integration/drain signal: rq, request, handshake valid qualifier (input). |
| `lif_rq_req_ready` | output | `1` | — (not assigned in reset branch) | LIF neuron integration/drain signal: rq, request, handshake ready backpressure indicator (output). |
| `lif_rq_candidate_req_ready` | output | `1` | — (not assigned in reset branch) | LIF neuron integration/drain signal: rq, candidate, request, handshake ready backpressure indicator (output). |
| `lif_rq_req_kind` | input | `[1:0]` | — | LIF neuron integration/drain signal: rq, request, operation or tensor kind selector (input (width `[1:0]`)). |
| `lif_rq_req_transaction_tag` | input | `[31:0]` | — | LIF neuron integration/drain signal: rq, request, transaction, transaction correlation tag (input (width `[31:0]`)). |
| `lif_rq_req_source_tag` | input | `[31:0]` | — | LIF neuron integration/drain signal: rq, request, source, transaction correlation tag (input (width `[31:0]`)). |
| `lif_rq_req_lane_mask` | input | `[11:0]` | — | LIF neuron integration/drain signal: rq, request, lane, lane or byte bitmask (input (width `[11:0]`)). |
| `lif_rq_req_pixel_index` | input | `[15:0]` | — | LIF neuron integration/drain signal: rq, request, pixel, index (input (width `[15:0]`)). |
| `lif_rq_req_channel_base` | input | `[7:0]` | — | LIF neuron integration/drain signal: rq, request, channel, base address or base index offset (input (width `[7:0]`)). |
| `lif_rq_req_acc` | input | `[383:0]` | — | LIF neuron integration/drain signal: rq, request, 32-bit signed accumulator vector (12x S32) (input (width `[383:0]`)). |
| `lif_rq_req_multiplier` | input | `[287:0]` | — | LIF neuron integration/drain signal: rq, request, 24-bit unsigned fixed-point requantization scale multiplier(s) (input (width `[287:0]`)). |
| `lif_rq_req_shift` | input | `[71:0]` | — | LIF neuron integration/drain signal: rq, request, 6-bit right arithmetic shift count(s) for RNE rounding (input (width `[71:0]`)). |
| `lif_rq_req_relu` | input | `[11:0]` | — | LIF neuron integration/drain signal: rq, request, ReLU zero-clamp enable bit(s) after requantization (input (width `[11:0]`)). |
| `lif_rq_req_source_error` | input | `[11:0]` | — | LIF neuron integration/drain signal: rq, request, source, per-lane or transaction error flag(s) (input (width `[11:0]`)). |
| `lif_rq_candidate_rsp_valid` | output | `1` | — (not assigned in reset branch) | LIF neuron integration/drain signal: rq, candidate, response, handshake valid qualifier (output). |
| `lif_rq_rsp_valid` | output | `1` | — (not assigned in reset branch) | LIF neuron integration/drain signal: rq, response, handshake valid qualifier (output). |
| `lif_rq_rsp_ready` | input | `1` | — | LIF neuron integration/drain signal: rq, response, handshake ready backpressure indicator (input). |
| `lif_rq_rsp_metadata` | output | `[189:0]` | — (not assigned in reset branch) | LIF neuron integration/drain signal: rq, response, metadata (output (width `[189:0]`)). |
| `lif_rq_rsp_payload` | output | `[383:0]` | — (not assigned in reset branch) | LIF neuron integration/drain signal: rq, response, payload (output (width `[383:0]`)). |
| `lif_rq_rsp_error` | output | `[11:0]` | — (not assigned in reset branch) | LIF neuron integration/drain signal: rq, response, per-lane or transaction error flag(s) (output (width `[11:0]`)). |
| `owner_obs_W` | output | `1` | — (not assigned in reset branch) | Current ownership/lease state: obs, W (output). |
| `owner_obs_O` | output | `1` | — (not assigned in reset branch) | Current ownership/lease state: obs, O (output). |
| `owner_obs_local_sticky` | output | `1` | 0 | Current ownership/lease state: obs, local, sticky (output). |
| `owner_obs_current_code` | output | `[7:0]` | — (not assigned in reset branch) | Current ownership/lease state: obs, current, code (output (width `[7:0]`)). |
| `owner_obs_record_origin` | output | `[1:0]` | — (not assigned in reset branch) | Current ownership/lease state: obs, record, origin (output (width `[1:0]`)). |
| `owner_obs_record_available` | output | `[4:0]` | — (not assigned in reset branch) | Current ownership/lease state: obs, record, available (output (width `[4:0]`)). |
| `owner_obs_transaction_tag` | output | `[31:0]` | — (not assigned in reset branch) | Current ownership/lease state: obs, transaction, transaction correlation tag (output (width `[31:0]`)). |
| `owner_obs_context_tag` | output | `[31:0]` | — (not assigned in reset branch) | Current ownership/lease state: obs, context, transaction correlation tag (output (width `[31:0]`)). |
| `owner_obs_source_tag` | output | `[31:0]` | — (not assigned in reset branch) | Current ownership/lease state: obs, source, transaction correlation tag (output (width `[31:0]`)). |
| `owner_obs_destination_tag` | output | `[31:0]` | — (not assigned in reset branch) | Current ownership/lease state: obs, destination, transaction correlation tag (output (width `[31:0]`)). |
| `owner_obs_lane_error` | output | `[11:0]` | — (not assigned in reset branch) | Current ownership/lease state: obs, lane, per-lane or transaction error flag(s) (output (width `[11:0]`)). |
| `owner_obs_reference_valid` | output | `1` | — (not assigned in reset branch) | Current ownership/lease state: obs, reference, handshake valid qualifier (output). |
| `owner_obs_reference_available` | output | `[6:0]` | — (not assigned in reset branch) | Current ownership/lease state: obs, reference, available (output (width `[6:0]`)). |
| `owner_obs_reference_bundle` | output | `[511:0]` | — (not assigned in reset branch) | Current ownership/lease state: obs, reference, bundle (output (width `[511:0]`)). |
| `rq_obs_W` | output | `1` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: obs, W (output). |
| `rq_obs_O` | output | `1` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: obs, O (output). |
| `rq_obs_local_sticky` | output | `1` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: obs, local, sticky (output). |
| `rq_obs_current_code` | output | `[7:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: obs, current, code (output (width `[7:0]`)). |
| `rq_obs_record_origin` | output | `[1:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: obs, record, origin (output (width `[1:0]`)). |
| `rq_obs_record_available` | output | `[4:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: obs, record, available (output (width `[4:0]`)). |
| `rq_obs_transaction_tag` | output | `[31:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: obs, transaction, transaction correlation tag (output (width `[31:0]`)). |
| `rq_obs_context_tag` | output | `[31:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: obs, context, transaction correlation tag (output (width `[31:0]`)). |
| `rq_obs_source_tag` | output | `[31:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: obs, source, transaction correlation tag (output (width `[31:0]`)). |
| `rq_obs_destination_tag` | output | `[31:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: obs, destination, transaction correlation tag (output (width `[31:0]`)). |
| `rq_obs_lane_error` | output | `[11:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: obs, lane, per-lane or transaction error flag(s) (output (width `[11:0]`)). |
| `rq_obs_reference_valid` | output | `1` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: obs, reference, handshake valid qualifier (output). |
| `rq_obs_reference_available` | output | `[6:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: obs, reference, available (output (width `[6:0]`)). |
| `rq_obs_reference_bundle` | output | `[511:0]` | — (not assigned in reset branch) | Requantization (RNE) boundary channel: obs, reference, bundle (output (width `[511:0]`)). |
| `owner_resolved_reference_valid` | input | `1` | — | Current ownership/lease state: resolved, reference, handshake valid qualifier (input). |
| `owner_resolved_reference_available` | input | `[6:0]` | — | Current ownership/lease state: resolved, reference, available (input (width `[6:0]`)). |
| `owner_resolved_reference_bundle` | input | `[511:0]` | — | Current ownership/lease state: resolved, reference, bundle (input (width `[511:0]`)). |
| `rq_resolved_reference_valid` | input | `1` | — | Requantization (RNE) boundary channel: resolved, reference, handshake valid qualifier (input). |
| `rq_resolved_reference_available` | input | `[6:0]` | — | Requantization (RNE) boundary channel: resolved, reference, available (input (width `[6:0]`)). |
| `rq_resolved_reference_bundle` | input | `[511:0]` | — | Requantization (RNE) boundary channel: resolved, reference, bundle (input (width `[511:0]`)). |
| `owner_obs_command_record_valid` | output | `1` | — (not assigned in reset branch) | Current ownership/lease state: obs, command, record, handshake valid qualifier (output). |
| `owner_obs_command_op` | output | `[1:0]` | — (not assigned in reset branch) | Current ownership/lease state: obs, command, op (output (width `[1:0]`)). |
| `owner_obs_command_producer` | output | `[1:0]` | — (not assigned in reset branch) | Current ownership/lease state: obs, command, producer (output (width `[1:0]`)). |
| `owner_obs_command_numeric_lease` | output | `[63:0]` | — (not assigned in reset branch) | Current ownership/lease state: obs, command, numeric, job lease token used for ownership checking (output (width `[63:0]`)). |
| `owner_obs_command_job` | output | `[63:0]` | — (not assigned in reset branch) | Current ownership/lease state: obs, command, active job identifier (output (width `[63:0]`)). |
| `owner_obs_command_tag` | output | `[31:0]` | — (not assigned in reset branch) | Current ownership/lease state: obs, command, transaction correlation tag (output (width `[31:0]`)). |
| `owner_obs_command_registry_valid` | output | `1` | — (not assigned in reset branch) | Current ownership/lease state: obs, command, registry, handshake valid qualifier (output). |
| `owner_obs_command_quiescent` | output | `1` | — (not assigned in reset branch) | Current ownership/lease state: obs, command, quiescent (output). |
| `owner_obs_command_reference_bundle` | output | `[511:0]` | — (not assigned in reset branch) | Current ownership/lease state: obs, command, reference, bundle (output (width `[511:0]`)). |
| `owner_obs_command_reference_available` | output | `[6:0]` | — (not assigned in reset branch) | Current ownership/lease state: obs, command, reference, available (output (width `[6:0]`)). |
| `owner_obs_command_reference_valid` | output | `1` | — (not assigned in reset branch) | Current ownership/lease state: obs, command, reference, handshake valid qualifier (output). |
| `published_mac_context_valid` | output | `1` | 0 | Published, mac, context, handshake valid qualifier (output). |

## 4. Interface Protocol

Primary handshake: `mac_ctx_valid` / `mac_ctx_ready`. A transfer occurs on a rising edge where both are high. The payload must remain stable while valid is high and ready is low. Internal `candidate_*` handshakes are the raw pre-kill view (spec A4.1) and may be consumed on the cycle kill is asserted; public `valid`/`ready` are gated by the block's private-run/kill logic and must not be driven from current-K feedback.

Example transaction (standard valid/ready):

| Cycle | `mac_ctx_valid` | `mac_ctx_ready` | Event |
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

C3 M1B131/M1B133: one shared fixed numeric domain, source-aware prototype. One unchanged array (12 SIMD16 MAC PEs + 12 RQ lanes), one guarded transport. No automatic MAC->RQ path, numerical stage/FIFO, graph controller or DMA. Inputs/certificates are defined binary after initial common synchronous reset. The owner command arm snapshot is not a grant. Only actual ACK grants/releases. All semantic ownership/publication records freeze at first local/global K. Numeric children may progress privately at first K; failed sessions never resume. Common reset requires external DMA quarantine and does not erase payload storage. Parent must publish RQ context BEFORE quantized MAC work / join admission; raw S32 heads need no RQ context. Fresh MAC bias ACK must precede any MAC input.

Elaborated behaviour is the RTL itself; the unit TB (Phases 2–6) checks it against the specification §A5.4 and the Python/contract oracles where they exist.

## 8. Algorithm / FSM

State/phase constants extracted from the RTL localparams:

`CONV`, `ADD`, `LIF`, `ACQUIRE`, `RELEASE`

Transitions are implemented in the clocked `case`/`if` chain on the state/phase register; the Phase 1 review checked the transition list against the specification diagram (see `reports/rtl_dv_20261109/PHASE1.md`).

## 9. Register Map

Not applicable: this module has no CPU-accessible bus/CSR registers.

## 10. Usage Constraints

- Standard valid/ready stability applies where a handshake pair is listed in §4.
- Guarded blocks: `guard_failed` (F) is registered and stops private work on the next cycle; `guard_kill` (K) is combinationally final and only blocks current-cycle side effects. `candidate_*` outputs are the raw pre-kill view (spec A4.1).
- Common reset must be applied after external DMA/CDC quarantine; payload is not cleared by reset.

## 11. Instantiation Template

```verilog
eits_shared_numeric_domain u_eits_shared_numeric_domain (
    .clk (/* input 1 */),
    .rst_n (/* input 1 */),
    .guard_failed (/* input 1 */),
    .guard_kill (/* input 1 */),
    .mac_ctx_valid (/* input 1 */),
    .mac_ctx_ready (/* output 1 */),
    .mac_ctx_bias (/* input [383:0] */),
    .mac_in_valid (/* input 1 */),
    .mac_in_ready (/* output 1 */),
    .mac_in_activation (/* input [1535:0] */),
    .mac_in_weight (/* input [1535:0] */),
    .mac_in_first (/* input 1 */),
    .mac_in_last (/* input 1 */),
    .mac_in_tag (/* input [31:0] */),
    .mac_out_valid (/* output 1 */),
    .mac_out_ready (/* input 1 */),
    .mac_out_acc (/* output [383:0] */),
    .mac_out_error (/* output [11:0] */),
    .mac_out_lane_tag (/* output [383:0] */),
    .mac_out_tag (/* output [31:0] */),
    .mac_busy (/* output 1 */),
    .mac_coherence_fault (/* output 1 */),
    .candidate_mac_ctx_ready (/* output 1 */),
    .candidate_mac_in_ready (/* output 1 */),
    .candidate_mac_out_valid (/* output 1 */),
    .owner_cmd_valid (/* input 1 */),
    .owner_cmd_ready (/* output 1 */),
    .owner_cmd_op (/* input [1:0] */),
    .owner_cmd_producer (/* input [1:0] */),
    .owner_cmd_numeric_lease (/* input [63:0] */),
    .owner_cmd_job (/* input [63:0] */),
    .owner_cmd_tag (/* input [31:0] */),
    .owner_cmd_registry_valid (/* input 1 */),
    .owner_cmd_quiescent (/* input 1 */),
    .owner_cmd_reference_bundle (/* input [511:0] */),
    .owner_cmd_reference_available (/* input [6:0] */),
    .owner_cmd_reference_valid (/* input 1 */),
    .conv_join_drained (/* input 1 */),
    .add_join_drained (/* input 1 */),
    .lif_join_drained (/* input 1 */),
    .ctx_valid (/* input 1 */),
    .ctx_ready (/* output 1 */),
    .ctx_producer (/* input [1:0] */),
    .ctx_context_tag (/* input [31:0] */),
    .ctx_destination_lease_tag (/* input [31:0] */),
    .ctx_channels (/* input [7:0] */),
    .ctx_plane_elements (/* input [15:0] */),
    .candidate_ctx_ready (/* output 1 */),
    .rq_upstream_fault (/* input 1 */),
    .owner_valid (/* output 1 */),
    .owner_producer (/* output [1:0] */),
    .owner_numeric_lease (/* output [63:0] */),
    .owner_job (/* output [63:0] */),
    .owner_command_tag (/* output [31:0] */),
    .owner_reference_bundle (/* output [511:0] */),
    .owner_reference_available (/* output [6:0] */),
    .owner_reference_valid (/* output 1 */),
    .published_ctx_valid (/* output 1 */),
    .published_ctx_producer (/* output [1:0] */),
    .published_context_tag (/* output [31:0] */),
    .published_destination_lease_tag (/* output [31:0] */),
    .published_channels (/* output [7:0] */),
    .published_plane_elements (/* output [15:0] */),
    .rq_credits_used (/* output [2:0] */),
    .rq_empty (/* output 1 */),
    .rq_fault (/* output 1 */),
    .rq_coherence_fault (/* output 1 */),
    .rq_diagnostic_valid (/* output 1 */),
    .rq_diagnostic_code (/* output [7:0] */),
    .rq_diagnostic_transaction_tag (/* output [31:0] */),
    .rq_diagnostic_context_tag (/* output [31:0] */),
    .rq_diagnostic_source_tag (/* output [31:0] */),
    .rq_diagnostic_lane_error (/* output [11:0] */),
    .conv_rq_req_valid (/* input 1 */),
    .conv_rq_req_ready (/* output 1 */),
    .conv_rq_candidate_req_ready (/* output 1 */),
    .conv_rq_req_kind (/* input [1:0] */),
    .conv_rq_req_transaction_tag (/* input [31:0] */),
    .conv_rq_req_source_tag (/* input [31:0] */),
    .conv_rq_req_lane_mask (/* input [11:0] */),
    .conv_rq_req_pixel_index (/* input [15:0] */),
    .conv_rq_req_channel_base (/* input [7:0] */),
    .conv_rq_req_acc (/* input [383:0] */),
    .conv_rq_req_multiplier (/* input [287:0] */),
    .conv_rq_req_shift (/* input [71:0] */),
    .conv_rq_req_relu (/* input [11:0] */),
    .conv_rq_req_source_error (/* input [11:0] */),
    .conv_rq_candidate_rsp_valid (/* output 1 */),
    .conv_rq_rsp_valid (/* output 1 */),
    .conv_rq_rsp_ready (/* input 1 */),
    .conv_rq_rsp_metadata (/* output [189:0] */),
    .conv_rq_rsp_payload (/* output [383:0] */),
    .conv_rq_rsp_error (/* output [11:0] */),
    .add_rq_req_valid (/* input 1 */),
    .add_rq_req_ready (/* output 1 */),
    .add_rq_candidate_req_ready (/* output 1 */),
    .add_rq_req_kind (/* input [1:0] */),
    .add_rq_req_transaction_tag (/* input [31:0] */),
    .add_rq_req_source_tag (/* input [31:0] */),
    .add_rq_req_lane_mask (/* input [11:0] */),
    .add_rq_req_pixel_index (/* input [15:0] */),
    .add_rq_req_channel_base (/* input [7:0] */),
    .add_rq_req_acc (/* input [383:0] */),
    .add_rq_req_multiplier (/* input [287:0] */),
    .add_rq_req_shift (/* input [71:0] */),
    .add_rq_req_relu (/* input [11:0] */),
    .add_rq_req_source_error (/* input [11:0] */),
    .add_rq_candidate_rsp_valid (/* output 1 */),
    .add_rq_rsp_valid (/* output 1 */),
    .add_rq_rsp_ready (/* input 1 */),
    .add_rq_rsp_metadata (/* output [189:0] */),
    .add_rq_rsp_payload (/* output [383:0] */),
    .add_rq_rsp_error (/* output [11:0] */),
    .lif_rq_req_valid (/* input 1 */),
    .lif_rq_req_ready (/* output 1 */),
    .lif_rq_candidate_req_ready (/* output 1 */),
    .lif_rq_req_kind (/* input [1:0] */),
    .lif_rq_req_transaction_tag (/* input [31:0] */),
    .lif_rq_req_source_tag (/* input [31:0] */),
    .lif_rq_req_lane_mask (/* input [11:0] */),
    .lif_rq_req_pixel_index (/* input [15:0] */),
    .lif_rq_req_channel_base (/* input [7:0] */),
    .lif_rq_req_acc (/* input [383:0] */),
    .lif_rq_req_multiplier (/* input [287:0] */),
    .lif_rq_req_shift (/* input [71:0] */),
    .lif_rq_req_relu (/* input [11:0] */),
    .lif_rq_req_source_error (/* input [11:0] */),
    .lif_rq_candidate_rsp_valid (/* output 1 */),
    .lif_rq_rsp_valid (/* output 1 */),
    .lif_rq_rsp_ready (/* input 1 */),
    .lif_rq_rsp_metadata (/* output [189:0] */),
    .lif_rq_rsp_payload (/* output [383:0] */),
    .lif_rq_rsp_error (/* output [11:0] */),
    .owner_obs_W (/* output 1 */),
    .owner_obs_O (/* output 1 */),
    .owner_obs_local_sticky (/* output 1 */),
    .owner_obs_current_code (/* output [7:0] */),
    .owner_obs_record_origin (/* output [1:0] */),
    .owner_obs_record_available (/* output [4:0] */),
    .owner_obs_transaction_tag (/* output [31:0] */),
    .owner_obs_context_tag (/* output [31:0] */),
    .owner_obs_source_tag (/* output [31:0] */),
    .owner_obs_destination_tag (/* output [31:0] */),
    .owner_obs_lane_error (/* output [11:0] */),
    .owner_obs_reference_valid (/* output 1 */),
    .owner_obs_reference_available (/* output [6:0] */),
    .owner_obs_reference_bundle (/* output [511:0] */),
    .rq_obs_W (/* output 1 */),
    .rq_obs_O (/* output 1 */),
    .rq_obs_local_sticky (/* output 1 */),
    .rq_obs_current_code (/* output [7:0] */),
    .rq_obs_record_origin (/* output [1:0] */),
    .rq_obs_record_available (/* output [4:0] */),
    .rq_obs_transaction_tag (/* output [31:0] */),
    .rq_obs_context_tag (/* output [31:0] */),
    .rq_obs_source_tag (/* output [31:0] */),
    .rq_obs_destination_tag (/* output [31:0] */),
    .rq_obs_lane_error (/* output [11:0] */),
    .rq_obs_reference_valid (/* output 1 */),
    .rq_obs_reference_available (/* output [6:0] */),
    .rq_obs_reference_bundle (/* output [511:0] */),
    .owner_resolved_reference_valid (/* input 1 */),
    .owner_resolved_reference_available (/* input [6:0] */),
    .owner_resolved_reference_bundle (/* input [511:0] */),
    .rq_resolved_reference_valid (/* input 1 */),
    .rq_resolved_reference_available (/* input [6:0] */),
    .rq_resolved_reference_bundle (/* input [511:0] */),
    .owner_obs_command_record_valid (/* output 1 */),
    .owner_obs_command_op (/* output [1:0] */),
    .owner_obs_command_producer (/* output [1:0] */),
    .owner_obs_command_numeric_lease (/* output [63:0] */),
    .owner_obs_command_job (/* output [63:0] */),
    .owner_obs_command_tag (/* output [31:0] */),
    .owner_obs_command_registry_valid (/* output 1 */),
    .owner_obs_command_quiescent (/* output 1 */),
    .owner_obs_command_reference_bundle (/* output [511:0] */),
    .owner_obs_command_reference_available (/* output [6:0] */),
    .owner_obs_command_reference_valid (/* output 1 */),
    .published_mac_context_valid (/* output 1 */)
);
```

