# eits_output_store_core

Source: `hardware/fpga/rtl/eits_output_store_core.v` (lines 9–1089). Specification: `docs/Specification.md` §A5.2, A6.8. Generated from the RTL declaration (ports/parameters verbatim); functional prose is the RTL header contract.

## 1. Module Overview

C3 M1B76 native output-store boundary. Inputs must be known binary after common reset. Tags are correlations, not DDR addresses or full provenance. Only the parent may certify immutable registry membership, external refs, and backend useful-byte retirement. No DMA/frame/numeric proof is supplied. GLOBAL_GUARD=1 adds registered failed/private-stop F and final-only K. Candidate validators/capacity never consume current K or actual public ACK. Local faults freeze semantic state in BOTH modes until common reset. Reset invalidates protocol state; payloads and native RAM are not cleared.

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
| `ctl_valid` | input | `1` | — | Control command/response channel: handshake valid qualifier (input). |
| `ctl_op` | input | `[2:0]` | — | Control command/response channel: op (input (width `[2:0]`)). |
| `ctl_target` | input | `[1:0]` | — | Control command/response channel: target (input (width `[1:0]`)). |
| `ctl_lease` | input | `[63:0]` | — | Control command/response channel: job lease token used for ownership checking (input (width `[63:0]`)). |
| `ctl_job` | input | `[63:0]` | — | Control command/response channel: active job identifier (input (width `[63:0]`)). |
| `ctl_bank_corr` | input | `[31:0]` | — | Control command/response channel: bank, request-response correlation identifier (input (width `[31:0]`)). |
| `ctl_tag` | input | `[31:0]` | — | Control command/response channel: transaction correlation tag (input (width `[31:0]`)). |
| `ctl_descriptor_tag` | input | `[31:0]` | — | Control command/response channel: descriptor, transaction correlation tag (input (width `[31:0]`)). |
| `ctl_descriptor` | input | `[334:0]` | — | Control command/response channel: descriptor (input (width `[334:0]`)). |
| `ctl_registry_valid` | input | `1` | — | Control command/response channel: registry, handshake valid qualifier (input). |
| `ctl_backend_done` | input | `1` | — | Control command/response channel: backend, done (input). |
| `ctl_backend_error` | input | `1` | — | Control command/response channel: backend, per-lane or transaction error flag(s) (input). |
| `ctl_backend_useful_bytes` | input | `[31:0]` | — | Control command/response channel: backend, useful, bytes (input (width `[31:0]`)). |
| `ctl_external_refs_zero` | input | `1` | — | Control command/response channel: external, refs, zero (input). |
| `ctl_ready` | output | `1` | 0 | Control command/response channel: handshake ready backpressure indicator (output). |
| `ctl_rsp_ready` | input | `1` | — | Control command/response channel: response, handshake ready backpressure indicator (input). |
| `ctl_rsp_valid` | output | `1` | 0 | Control command/response channel: response, handshake valid qualifier (output). |
| `ctl_rsp_op` | output | `[2:0]` | — (not assigned in reset branch) | Control command/response channel: response, op (output (width `[2:0]`)). |
| `ctl_rsp_target` | output | `[1:0]` | — (not assigned in reset branch) | Control command/response channel: response, target (output (width `[1:0]`)). |
| `ctl_rsp_tag` | output | `[31:0]` | — (not assigned in reset branch) | Control command/response channel: response, transaction correlation tag (output (width `[31:0]`)). |
| `ctl_rsp_lease` | output | `[63:0]` | — (not assigned in reset branch) | Control command/response channel: response, job lease token used for ownership checking (output (width `[63:0]`)). |
| `ctl_rsp_job` | output | `[63:0]` | — (not assigned in reset branch) | Control command/response channel: response, active job identifier (output (width `[63:0]`)). |
| `ctl_rsp_bank_corr` | output | `[31:0]` | — (not assigned in reset branch) | Control command/response channel: response, bank, request-response correlation identifier (output (width `[31:0]`)). |
| `ctl_rsp_descriptor_tag` | output | `[31:0]` | — (not assigned in reset branch) | Control command/response channel: response, descriptor, transaction correlation tag (output (width `[31:0]`)). |
| `write_target` | input | `[1:0]` | — | Output/storage write port: target (input (width `[1:0]`)). |
| `write_lease` | input | `[63:0]` | — | Output/storage write port: job lease token used for ownership checking (input (width `[63:0]`)). |
| `write_job` | input | `[63:0]` | — | Output/storage write port: active job identifier (input (width `[63:0]`)). |
| `write_bank_corr` | input | `[31:0]` | — | Output/storage write port: bank, request-response correlation identifier (input (width `[31:0]`)). |
| `write_descriptor_tag` | input | `[31:0]` | — | Output/storage write port: descriptor, transaction correlation tag (input (width `[31:0]`)). |
| `write_valid` | input | `1` | — | Output/storage write port: handshake valid qualifier (input). |
| `write_tag` | input | `[31:0]` | — | Output/storage write port: transaction correlation tag (input (width `[31:0]`)). |
| `write_local_pixel` | input | `[7:0]` | — | Output/storage write port: local, pixel (input (width `[7:0]`)). |
| `write_global_pixel` | input | `[15:0]` | — | Output/storage write port: global tile/pixel coordinate index, pixel (input (width `[15:0]`)). |
| `write_format` | input | `[1:0]` | — | Output/storage write port: format (input (width `[1:0]`)). |
| `write_lane_mask` | input | `[11:0]` | — | Output/storage write port: lane, lane or byte bitmask (input (width `[11:0]`)). |
| `write_context_tag` | input | `[31:0]` | — | Output/storage write port: context, transaction correlation tag (input (width `[31:0]`)). |
| `write_destination_tag` | input | `[31:0]` | — | Output/storage write port: destination, transaction correlation tag (input (width `[31:0]`)). |
| `write_value` | input | `[383:0]` | — | Output/storage write port: packed INT8 output value slice(s) (input (width `[383:0]`)). |
| `write_error` | input | `[11:0]` | — | Output/storage write port: per-lane or transaction error flag(s) (input (width `[11:0]`)). |
| `write_ready` | output | `1` | — (not assigned in reset branch) | Output/storage write port: handshake ready backpressure indicator (output). |
| `drain_target` | input | `[1:0]` | — | Output/storage drain/readout port: target (input (width `[1:0]`)). |
| `drain_lease` | input | `[63:0]` | — | Output/storage drain/readout port: job lease token used for ownership checking (input (width `[63:0]`)). |
| `drain_job` | input | `[63:0]` | — | Output/storage drain/readout port: active job identifier (input (width `[63:0]`)). |
| `drain_bank_corr` | input | `[31:0]` | — | Output/storage drain/readout port: bank, request-response correlation identifier (input (width `[31:0]`)). |
| `drain_descriptor_tag` | input | `[31:0]` | — | Output/storage drain/readout port: descriptor, transaction correlation tag (input (width `[31:0]`)). |
| `drain_valid` | input | `1` | — | Output/storage drain/readout port: handshake valid qualifier (input). |
| `drain_local_pixel` | input | `[7:0]` | — | Output/storage drain/readout port: local, pixel (input (width `[7:0]`)). |
| `drain_tag` | input | `[31:0]` | — | Output/storage drain/readout port: transaction correlation tag (input (width `[31:0]`)). |
| `drain_ready` | output | `1` | — (not assigned in reset branch) | Output/storage drain/readout port: handshake ready backpressure indicator (output). |
| `raw_write_target` | input | `[1:0]` | — | Unmasked raw storage/interface signal for write, target (input (width `[1:0]`)). |
| `raw_write_lease` | input | `[63:0]` | — | Unmasked raw storage/interface signal for write, job lease token used for ownership checking (input (width `[63:0]`)). |
| `raw_write_job` | input | `[63:0]` | — | Unmasked raw storage/interface signal for write, active job identifier (input (width `[63:0]`)). |
| `raw_write_bank_corr` | input | `[31:0]` | — | Unmasked raw storage/interface signal for write, bank, request-response correlation identifier (input (width `[31:0]`)). |
| `raw_write_descriptor_tag` | input | `[31:0]` | — | Unmasked raw storage/interface signal for write, descriptor, transaction correlation tag (input (width `[31:0]`)). |
| `raw_write_valid` | input | `1` | — | Unmasked raw storage/interface signal for write, handshake valid qualifier (input). |
| `raw_write_tag` | input | `[31:0]` | — | Unmasked raw storage/interface signal for write, transaction correlation tag (input (width `[31:0]`)). |
| `raw_write_unit` | input | `[4:0]` | — | Unmasked raw storage/interface signal for write, RAM bank unit index (0..31) (input (width `[4:0]`)). |
| `raw_write_row` | input | `[9:0]` | — | Unmasked raw storage/interface signal for write, BSRAM word address (row index) (input (width `[9:0]`)). |
| `raw_write_byte_enable` | input | `[1:0]` | — | Unmasked raw storage/interface signal for write, byte, enable (input (width `[1:0]`)). |
| `raw_write_data` | input | `[15:0]` | — | Unmasked raw storage/interface signal for write, payload data word/vector (input (width `[15:0]`)). |
| `raw_write_ready` | output | `1` | — (not assigned in reset branch) | Unmasked raw storage/interface signal for write, handshake ready backpressure indicator (output). |
| `raw_read_target` | input | `[1:0]` | — | Unmasked raw storage/interface signal for read, target (input (width `[1:0]`)). |
| `raw_read_lease` | input | `[63:0]` | — | Unmasked raw storage/interface signal for read, job lease token used for ownership checking (input (width `[63:0]`)). |
| `raw_read_job` | input | `[63:0]` | — | Unmasked raw storage/interface signal for read, active job identifier (input (width `[63:0]`)). |
| `raw_read_bank_corr` | input | `[31:0]` | — | Unmasked raw storage/interface signal for read, bank, request-response correlation identifier (input (width `[31:0]`)). |
| `raw_read_descriptor_tag` | input | `[31:0]` | — | Unmasked raw storage/interface signal for read, descriptor, transaction correlation tag (input (width `[31:0]`)). |
| `raw_read_valid` | input | `1` | — | Unmasked raw storage/interface signal for read, handshake valid qualifier (input). |
| `raw_read_tag` | input | `[31:0]` | — | Unmasked raw storage/interface signal for read, transaction correlation tag (input (width `[31:0]`)). |
| `raw_read_unit` | input | `[4:0]` | — | Unmasked raw storage/interface signal for read, RAM bank unit index (0..31) (input (width `[4:0]`)). |
| `raw_read_row` | input | `[9:0]` | — | Unmasked raw storage/interface signal for read, BSRAM word address (row index) (input (width `[9:0]`)). |
| `raw_read_ready` | output | `1` | — (not assigned in reset branch) | Unmasked raw storage/interface signal for read, handshake ready backpressure indicator (output). |
| `rsp_ready` | input | `1` | — | Unified response channel: handshake ready backpressure indicator (input). |
| `rsp_valid` | output | `1` | 2'd0 | Unified response channel: handshake valid qualifier (output). |
| `rsp_is_raw` | output | `1` | — (not assigned in reset branch) | Unified response channel: is, raw (output). |
| `rsp_target` | output | `[1:0]` | — (not assigned in reset branch) | Unified response channel: target (output (width `[1:0]`)). |
| `rsp_lease` | output | `[63:0]` | — (not assigned in reset branch) | Unified response channel: job lease token used for ownership checking (output (width `[63:0]`)). |
| `rsp_job` | output | `[63:0]` | — (not assigned in reset branch) | Unified response channel: active job identifier (output (width `[63:0]`)). |
| `rsp_bank_corr` | output | `[31:0]` | — (not assigned in reset branch) | Unified response channel: bank, request-response correlation identifier (output (width `[31:0]`)). |
| `rsp_descriptor_tag` | output | `[31:0]` | — (not assigned in reset branch) | Unified response channel: descriptor, transaction correlation tag (output (width `[31:0]`)). |
| `rsp_tag` | output | `[31:0]` | — (not assigned in reset branch) | Unified response channel: transaction correlation tag (output (width `[31:0]`)). |
| `rsp_format` | output | `[1:0]` | — (not assigned in reset branch) | Unified response channel: format (output (width `[1:0]`)). |
| `rsp_lane_mask` | output | `[11:0]` | — (not assigned in reset branch) | Unified response channel: lane, lane or byte bitmask (output (width `[11:0]`)). |
| `rsp_local_pixel` | output | `[7:0]` | — (not assigned in reset branch) | Unified response channel: local, pixel (output (width `[7:0]`)). |
| `rsp_global_pixel` | output | `[15:0]` | — (not assigned in reset branch) | Unified response channel: global tile/pixel coordinate index, pixel (output (width `[15:0]`)). |
| `rsp_context_tag` | output | `[31:0]` | — (not assigned in reset branch) | Unified response channel: context, transaction correlation tag (output (width `[31:0]`)). |
| `rsp_destination_tag` | output | `[31:0]` | — (not assigned in reset branch) | Unified response channel: destination, transaction correlation tag (output (width `[31:0]`)). |
| `rsp_payload` | output | `[383:0]` | — (not assigned in reset branch) | Unified response channel: payload (output (width `[383:0]`)). |
| `rsp_raw_unit` | output | `[4:0]` | — (not assigned in reset branch) | Unified response channel: raw, RAM bank unit index (0..31) (output (width `[4:0]`)). |
| `rsp_raw_row` | output | `[9:0]` | — (not assigned in reset branch) | Unified response channel: raw, BSRAM word address (row index) (output (width `[9:0]`)). |
| `obs_W` | output | `1` | — (not assigned in reset branch) | Read-only RTL observation probe for W (output). |
| `obs_O` | output | `1` | — (not assigned in reset branch) | Read-only RTL observation probe for O (output). |
| `obs_local_sticky` | output | `1` | 0 | Read-only RTL observation probe for local, sticky (output). |
| `obs_current_code` | output | `[7:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for current, code (output (width `[7:0]`)). |
| `obs_record_origin` | output | `[1:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for record, origin (output (width `[1:0]`)). |
| `obs_record_available` | output | `[4:0]` | 0 | Read-only RTL observation probe for record, available (output (width `[4:0]`)). |
| `obs_transaction_tag` | output | `[31:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for transaction, transaction correlation tag (output (width `[31:0]`)). |
| `obs_context_tag` | output | `[31:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for context, transaction correlation tag (output (width `[31:0]`)). |
| `obs_source_tag` | output | `[31:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for source, transaction correlation tag (output (width `[31:0]`)). |
| `obs_destination_tag` | output | `[31:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for destination, transaction correlation tag (output (width `[31:0]`)). |
| `obs_lane_error` | output | `[11:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for lane, per-lane or transaction error flag(s) (output (width `[11:0]`)). |
| `obs_target` | output | `[1:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for target (output (width `[1:0]`)). |
| `obs_descriptor_tag` | output | `[31:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for descriptor, transaction correlation tag (output (width `[31:0]`)). |
| `obs_descriptor_available` | output | `1` | — (not assigned in reset branch) | Read-only RTL observation probe for descriptor, available (output). |
| `obs_expected_descriptor_tag` | output | `[31:0]` | — (not assigned in reset branch) | Read-only RTL observation probe for expected, descriptor, transaction correlation tag (output (width `[31:0]`)). |
| `obs_expected_descriptor_available` | output | `1` | — (not assigned in reset branch) | Read-only RTL observation probe for expected, descriptor, available (output). |
| `candidate_ctl_ready` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — ctl, handshake ready backpressure indicator (output). |
| `candidate_ctl_fire` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — ctl, fire (output). |
| `candidate_write_ready` | output | `1` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — write, handshake ready backpressure indicator (output). |
| `candidate_drain_ready` | output | `1` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — drain, handshake ready backpressure indicator (output). |
| `candidate_raw_write_ready` | output | `1` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — raw, write, handshake ready backpressure indicator (output). |
| `candidate_raw_read_ready` | output | `1` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — raw, read, handshake ready backpressure indicator (output). |
| `candidate_rsp_valid` | output | `1` | 2'd0 | Pre-kill raw candidate output (Spec A4.1) — response, handshake valid qualifier (output). |
| `candidate_fifo_pop` | output | `1` | 2'd0 | Pre-kill raw candidate output (Spec A4.1) — fifo, pop (output). |
| `candidate_fifo_space` | output | `1` | 2'd0 | Pre-kill raw candidate output (Spec A4.1) — fifo, space (output). |
| `candidate_pending_push` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — pending, push (output). |
| `candidate_write_fire` | output | `1` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — write, fire (output). |
| `candidate_read_fire` | output | `1` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — read, fire (output). |
| `candidate_write_is_raw` | output | `1` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — write, is, raw (output). |
| `candidate_read_is_raw` | output | `1` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — read, is, raw (output). |
| `candidate_write_target` | output | `[1:0]` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — write, target (output (width `[1:0]`)). |
| `candidate_read_target` | output | `[1:0]` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — read, target (output (width `[1:0]`)). |
| `candidate_native_a_ce` | output | `[31:0]` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — native, operand/port A, BSRAM clock-enable (active high) (output (width `[31:0]`)). |
| `candidate_native_a_write_enable` | output | `[31:0]` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — native, operand/port A, write, enable (output (width `[31:0]`)). |
| `candidate_native_a_row` | output | `[319:0]` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — native, operand/port A, BSRAM word address (row index) (output (width `[319:0]`)). |
| `candidate_native_a_byte_enable` | output | `[63:0]` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — native, operand/port A, byte, enable (output (width `[63:0]`)). |
| `candidate_native_a_write_data` | output | `[511:0]` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — native, operand/port A, write, payload data word/vector (output (width `[511:0]`)). |
| `candidate_native_b_ce` | output | `[31:0]` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — native, operand/port B, BSRAM clock-enable (active high) (output (width `[31:0]`)). |
| `candidate_native_b_row` | output | `[319:0]` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — native, operand/port B, BSRAM word address (row index) (output (width `[319:0]`)). |
| `owner_bank_phase` | output | `[1:0]` | 0 | Current ownership/lease state: bank, current internal FSM phase encoding (output (width `[1:0]`)). |
| `owner_lease` | output | `[63:0]` | — (not assigned in reset branch) | Current ownership/lease state: job lease token used for ownership checking (output (width `[63:0]`)). |
| `owner_job` | output | `[63:0]` | — (not assigned in reset branch) | Current ownership/lease state: active job identifier (output (width `[63:0]`)). |
| `owner_corr` | output | `[31:0]` | — (not assigned in reset branch) | Current ownership/lease state: request-response correlation identifier (output (width `[31:0]`)). |
| `owner_region_phases` | output | `[15:0]` | — (not assigned in reset branch) | Current ownership/lease state: region, phases (output (width `[15:0]`)). |
| `owner_descriptor_tags` | output | `[127:0]` | — (not assigned in reset branch) | Current ownership/lease state: descriptor, tags (output (width `[127:0]`)). |
| `owner_typed_descriptors` | output | `[669:0]` | — (not assigned in reset branch) | Current ownership/lease state: typed, descriptors (output (width `[669:0]`)). |
| `owner_written` | output | `[17:0]` | — (not assigned in reset branch) | Current ownership/lease state: written (output (width `[17:0]`)). |
| `owner_issued` | output | `[17:0]` | — (not assigned in reset branch) | Current ownership/lease state: issued (output (width `[17:0]`)). |
| `owner_acked` | output | `[17:0]` | — (not assigned in reset branch) | Current ownership/lease state: acked (output (width `[17:0]`)). |
| `owner_read_refs` | output | `[7:0]` | — (not assigned in reset branch) | Current ownership/lease state: read, refs (output (width `[7:0]`)). |
| `read_credits` | output | `[1:0]` | 2'd0 | Read interface: credits (output (width `[1:0]`)). |
| `empty` | output | `1` | 0 | FIFO/queue empty status flag (output). |
| `fault` | output | `1` | — (not assigned in reset branch) | Sticky module fault indicator asserted upon contract, protocol, or arithmetic violation. |
| `diagnostic_valid` | output | `1` | 0 | Latched diagnostic snapshot for handshake valid qualifier (output). |
| `diagnostic_code` | output | `[7:0]` | — (not assigned in reset branch) | Latched diagnostic snapshot for code (output (width `[7:0]`)). |
| `diagnostic_tag` | output | `[31:0]` | — (not assigned in reset branch) | Latched diagnostic snapshot for transaction correlation tag (output (width `[31:0]`)). |
| `diagnostic_descriptor_tag` | output | `[31:0]` | — (not assigned in reset branch) | Latched diagnostic snapshot for descriptor, transaction correlation tag (output (width `[31:0]`)). |
| `native_b_read_data` | input | `[511:0]` | — | Physical BSRAM (SP/DPB) native port: operand/port B, read, payload data word/vector (input (width `[511:0]`)). |
| `native_a_ce` | output | `[31:0]` | — (not assigned in reset branch) | Physical BSRAM (SP/DPB) native port: operand/port A, BSRAM clock-enable (active high) (output (width `[31:0]`)). |
| `native_a_write_enable` | output | `[31:0]` | — (not assigned in reset branch) | Physical BSRAM (SP/DPB) native port: operand/port A, write, enable (output (width `[31:0]`)). |
| `native_a_row` | output | `[319:0]` | — (not assigned in reset branch) | Physical BSRAM (SP/DPB) native port: operand/port A, BSRAM word address (row index) (output (width `[319:0]`)). |
| `native_a_byte_enable` | output | `[63:0]` | — (not assigned in reset branch) | Physical BSRAM (SP/DPB) native port: operand/port A, byte, enable (output (width `[63:0]`)). |
| `native_a_write_data` | output | `[511:0]` | — (not assigned in reset branch) | Physical BSRAM (SP/DPB) native port: operand/port A, write, payload data word/vector (output (width `[511:0]`)). |
| `native_b_ce` | output | `[31:0]` | — (not assigned in reset branch) | Physical BSRAM (SP/DPB) native port: operand/port B, BSRAM clock-enable (active high) (output (width `[31:0]`)). |
| `native_b_row` | output | `[319:0]` | — (not assigned in reset branch) | Physical BSRAM (SP/DPB) native port: operand/port B, BSRAM word address (row index) (output (width `[319:0]`)). |

## 4. Interface Protocol

Primary handshake: `ctl_valid` / `ctl_ready`. A transfer occurs on a rising edge where both are high. The payload must remain stable while valid is high and ready is low. Internal `candidate_*` handshakes are the raw pre-kill view (spec A4.1) and may be consumed on the cycle kill is asserted; public `valid`/`ready` are gated by the block's private-run/kill logic and must not be driven from current-K feedback.

Example transaction (standard valid/ready):

| Cycle | `ctl_valid` | `ctl_ready` | Event |
|---:|---|---|---|
| 0 | 0 | 1 | no transfer |
| 1 | 1 | 0 | payload presented, stalled; payload must hold |
| 2 | 1 | 1 | transfer accepted at this rising edge |
| 3 | 0 | 1 | source may deassert valid |

## 5. Reset Behavior

Synchronous active-low (`rst_n`), per spec A5 convention.

Reset clears protocol/control state only; payload registers and native RAM payloads are not cleared. Outputs not assigned in the reset branch have no defined reset value (column §3).

## 6. Timing Characteristics

Latency: read: <=2 cycles from request to rsp_valid; write accepted per cycle (A5.2).

Clock domain: single `clk` rising edge. No internal CDC.

## 7. Functional Description

C3 M1B76 native output-store boundary. Inputs must be known binary after common reset. Tags are correlations, not DDR addresses or full provenance. Only the parent may certify immutable registry membership, external refs, and backend useful-byte retirement. No DMA/frame/numeric proof is supplied. GLOBAL_GUARD=1 adds registered failed/private-stop F and final-only K. Candidate validators/capacity never consume current K or actual public ACK. Local faults freeze semantic state in BOTH modes until common reset. Reset invalidates protocol state; payloads and native RAM are not cleared.

Elaborated behaviour is the RTL itself; the unit TB (Phases 2–6) checks it against the specification §A5.2, A6.8 and the Python/contract oracles where they exist.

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
eits_output_store_core #(
    .GLOBAL_GUARD (1'b0)
) u_eits_output_store_core (
    .clk (/* input 1 */),
    .rst_n (/* input 1 */),
    .guard_failed (/* input 1 */),
    .guard_kill (/* input 1 */),
    .ctl_valid (/* input 1 */),
    .ctl_op (/* input [2:0] */),
    .ctl_target (/* input [1:0] */),
    .ctl_lease (/* input [63:0] */),
    .ctl_job (/* input [63:0] */),
    .ctl_bank_corr (/* input [31:0] */),
    .ctl_tag (/* input [31:0] */),
    .ctl_descriptor_tag (/* input [31:0] */),
    .ctl_descriptor (/* input [334:0] */),
    .ctl_registry_valid (/* input 1 */),
    .ctl_backend_done (/* input 1 */),
    .ctl_backend_error (/* input 1 */),
    .ctl_backend_useful_bytes (/* input [31:0] */),
    .ctl_external_refs_zero (/* input 1 */),
    .ctl_ready (/* output 1 */),
    .ctl_rsp_ready (/* input 1 */),
    .ctl_rsp_valid (/* output 1 */),
    .ctl_rsp_op (/* output [2:0] */),
    .ctl_rsp_target (/* output [1:0] */),
    .ctl_rsp_tag (/* output [31:0] */),
    .ctl_rsp_lease (/* output [63:0] */),
    .ctl_rsp_job (/* output [63:0] */),
    .ctl_rsp_bank_corr (/* output [31:0] */),
    .ctl_rsp_descriptor_tag (/* output [31:0] */),
    .write_target (/* input [1:0] */),
    .write_lease (/* input [63:0] */),
    .write_job (/* input [63:0] */),
    .write_bank_corr (/* input [31:0] */),
    .write_descriptor_tag (/* input [31:0] */),
    .write_valid (/* input 1 */),
    .write_tag (/* input [31:0] */),
    .write_local_pixel (/* input [7:0] */),
    .write_global_pixel (/* input [15:0] */),
    .write_format (/* input [1:0] */),
    .write_lane_mask (/* input [11:0] */),
    .write_context_tag (/* input [31:0] */),
    .write_destination_tag (/* input [31:0] */),
    .write_value (/* input [383:0] */),
    .write_error (/* input [11:0] */),
    .write_ready (/* output 1 */),
    .drain_target (/* input [1:0] */),
    .drain_lease (/* input [63:0] */),
    .drain_job (/* input [63:0] */),
    .drain_bank_corr (/* input [31:0] */),
    .drain_descriptor_tag (/* input [31:0] */),
    .drain_valid (/* input 1 */),
    .drain_local_pixel (/* input [7:0] */),
    .drain_tag (/* input [31:0] */),
    .drain_ready (/* output 1 */),
    .raw_write_target (/* input [1:0] */),
    .raw_write_lease (/* input [63:0] */),
    .raw_write_job (/* input [63:0] */),
    .raw_write_bank_corr (/* input [31:0] */),
    .raw_write_descriptor_tag (/* input [31:0] */),
    .raw_write_valid (/* input 1 */),
    .raw_write_tag (/* input [31:0] */),
    .raw_write_unit (/* input [4:0] */),
    .raw_write_row (/* input [9:0] */),
    .raw_write_byte_enable (/* input [1:0] */),
    .raw_write_data (/* input [15:0] */),
    .raw_write_ready (/* output 1 */),
    .raw_read_target (/* input [1:0] */),
    .raw_read_lease (/* input [63:0] */),
    .raw_read_job (/* input [63:0] */),
    .raw_read_bank_corr (/* input [31:0] */),
    .raw_read_descriptor_tag (/* input [31:0] */),
    .raw_read_valid (/* input 1 */),
    .raw_read_tag (/* input [31:0] */),
    .raw_read_unit (/* input [4:0] */),
    .raw_read_row (/* input [9:0] */),
    .raw_read_ready (/* output 1 */),
    .rsp_ready (/* input 1 */),
    .rsp_valid (/* output 1 */),
    .rsp_is_raw (/* output 1 */),
    .rsp_target (/* output [1:0] */),
    .rsp_lease (/* output [63:0] */),
    .rsp_job (/* output [63:0] */),
    .rsp_bank_corr (/* output [31:0] */),
    .rsp_descriptor_tag (/* output [31:0] */),
    .rsp_tag (/* output [31:0] */),
    .rsp_format (/* output [1:0] */),
    .rsp_lane_mask (/* output [11:0] */),
    .rsp_local_pixel (/* output [7:0] */),
    .rsp_global_pixel (/* output [15:0] */),
    .rsp_context_tag (/* output [31:0] */),
    .rsp_destination_tag (/* output [31:0] */),
    .rsp_payload (/* output [383:0] */),
    .rsp_raw_unit (/* output [4:0] */),
    .rsp_raw_row (/* output [9:0] */),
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
    .obs_target (/* output [1:0] */),
    .obs_descriptor_tag (/* output [31:0] */),
    .obs_descriptor_available (/* output 1 */),
    .obs_expected_descriptor_tag (/* output [31:0] */),
    .obs_expected_descriptor_available (/* output 1 */),
    .candidate_ctl_ready (/* output 1 */),
    .candidate_ctl_fire (/* output 1 */),
    .candidate_write_ready (/* output 1 */),
    .candidate_drain_ready (/* output 1 */),
    .candidate_raw_write_ready (/* output 1 */),
    .candidate_raw_read_ready (/* output 1 */),
    .candidate_rsp_valid (/* output 1 */),
    .candidate_fifo_pop (/* output 1 */),
    .candidate_fifo_space (/* output 1 */),
    .candidate_pending_push (/* output 1 */),
    .candidate_write_fire (/* output 1 */),
    .candidate_read_fire (/* output 1 */),
    .candidate_write_is_raw (/* output 1 */),
    .candidate_read_is_raw (/* output 1 */),
    .candidate_write_target (/* output [1:0] */),
    .candidate_read_target (/* output [1:0] */),
    .candidate_native_a_ce (/* output [31:0] */),
    .candidate_native_a_write_enable (/* output [31:0] */),
    .candidate_native_a_row (/* output [319:0] */),
    .candidate_native_a_byte_enable (/* output [63:0] */),
    .candidate_native_a_write_data (/* output [511:0] */),
    .candidate_native_b_ce (/* output [31:0] */),
    .candidate_native_b_row (/* output [319:0] */),
    .owner_bank_phase (/* output [1:0] */),
    .owner_lease (/* output [63:0] */),
    .owner_job (/* output [63:0] */),
    .owner_corr (/* output [31:0] */),
    .owner_region_phases (/* output [15:0] */),
    .owner_descriptor_tags (/* output [127:0] */),
    .owner_typed_descriptors (/* output [669:0] */),
    .owner_written (/* output [17:0] */),
    .owner_issued (/* output [17:0] */),
    .owner_acked (/* output [17:0] */),
    .owner_read_refs (/* output [7:0] */),
    .read_credits (/* output [1:0] */),
    .empty (/* output 1 */),
    .fault (/* output 1 */),
    .diagnostic_valid (/* output 1 */),
    .diagnostic_code (/* output [7:0] */),
    .diagnostic_tag (/* output [31:0] */),
    .diagnostic_descriptor_tag (/* output [31:0] */),
    .native_b_read_data (/* input [511:0] */),
    .native_a_ce (/* output [31:0] */),
    .native_a_write_enable (/* output [31:0] */),
    .native_a_row (/* output [319:0] */),
    .native_a_byte_enable (/* output [63:0] */),
    .native_a_write_data (/* output [511:0] */),
    .native_b_ce (/* output [31:0] */),
    .native_b_row (/* output [319:0] */)
);
```

