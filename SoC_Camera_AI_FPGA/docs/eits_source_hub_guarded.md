# eits_source_hub_guarded

Source: `hardware/fpga/rtl/eits_source_hub.v` (lines 357–1205). Specification: `docs/Specification.md` §A4. Generated from the RTL declaration (ports/parameters verbatim); functional prose is the RTL header contract.

## 1. Module Overview

C3 M1B28: finite source transport owner, ONE full64DPB source pool. Mandatory common synchronous active-low reset; defined binary inputs. No response FIFO/copy stage, private reset/abort, DMA/CRC/layout proof or numeric/MAC/output completion is provided here. Trusted flags and generation are atomically published upstream and retained through RELEASE_ACK. W uses public packets/trusted flags/wrapper registers ONLY. W/O suppress physical CE/public handshakes immediately and latch a terminal fault. Current W/O NEVER drive core inputs; registered fault_q does. First-W/O hidden private acceptance/capture/pop is allowed even with physical CE0. Failed payload is invalid: no retry/release/resume, mandatory common reset.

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
| `pool_mode_known` | input | `[1:0]` | — | Indicates active source-pool allocation mode is valid and bound. |
| `pool_mode_load` | input | `[1:0]` | — | Indicates source pool is in batch load mode versus inference read mode. |
| `pool_lease_active` | input | `[1:0]` | — | Indicates an active job lease owns the storage bank. |
| `pool_loaded` | input | `[1:0]` | — | Indicates the active pool partition has completed loading. |
| `pool_generation` | input | `[127:0]` | — | Epoch/generation identifier bound to the current pool allocation. |
| `ctl_valid` | input | `1` | — | Control command/response channel: handshake valid qualifier (input). |
| `ctl_ready` | output | `1` | 0 | Control command/response channel: handshake ready backpressure indicator (output). |
| `ctl_op` | input | `[1:0]` | — | Control command/response channel: op (input (width `[1:0]`)). |
| `ctl_pool` | input | `1` | — | Control command/response channel: selected source/weight pool partition index (input). |
| `ctl_kind` | input | `[1:0]` | — | Control command/response channel: operation or tensor kind selector (input (width `[1:0]`)). |
| `ctl_lease` | input | `[63:0]` | — | Control command/response channel: job lease token used for ownership checking (input (width `[63:0]`)). |
| `ctl_job` | input | `[63:0]` | — | Control command/response channel: active job identifier (input (width `[63:0]`)). |
| `ctl_corr` | input | `[31:0]` | — | Control command/response channel: request-response correlation identifier (input (width `[31:0]`)). |
| `ctl_expected_rsp` | input | `[15:0]` | — | Control command/response channel: expected, response (input (width `[15:0]`)). |
| `ctl_base_tag` | input | `[31:0]` | — | Control command/response channel: base address or base index offset, transaction correlation tag (input (width `[31:0]`)). |
| `ctl_dw_oh` | input | `[3:0]` | — | Control command/response channel: dw, oh (input (width `[3:0]`)). |
| `ctl_dw_ow` | input | `[4:0]` | — | Control command/response channel: dw, ow (input (width `[4:0]`)). |
| `ctl_dw_sh2` | input | `1` | — | Control command/response channel: dw, sh2 (input). |
| `ctl_dw_sw2` | input | `1` | — | Control command/response channel: dw, sw2 (input). |
| `ctl_dw_tail_valid` | input | `[11:0]` | — | Control command/response channel: dw, partial-tail lane indicator for incomplete last group, handshake valid qualifier (input (width `[11:0]`)). |
| `ctl_stem_gray` | input | `1` | — | Control command/response channel: stem, gray (input). |
| `ctl_ocr_edge8` | input | `1` | — | Control command/response channel: ocr, edge8 (input). |
| `ctl_dense_packed_s1` | input | `1` | — | Control command/response channel: dense, packed, s1 (input). |
| `ctl_rsp_valid` | output | `1` | 0 | Control command/response channel: response, handshake valid qualifier (output). |
| `ctl_rsp_ready` | input | `1` | — | Control command/response channel: response, handshake ready backpressure indicator (input). |
| `ctl_rsp_type` | output | `[1:0]` | — (not assigned in reset branch) | Control command/response channel: response, command/response type code (output (width `[1:0]`)). |
| `ctl_rsp_pool` | output | `1` | — (not assigned in reset branch) | Control command/response channel: response, selected source/weight pool partition index (output). |
| `ctl_rsp_kind` | output | `[1:0]` | — (not assigned in reset branch) | Control command/response channel: response, operation or tensor kind selector (output (width `[1:0]`)). |
| `ctl_rsp_lease` | output | `[63:0]` | — (not assigned in reset branch) | Control command/response channel: response, job lease token used for ownership checking (output (width `[63:0]`)). |
| `ctl_rsp_job` | output | `[63:0]` | — (not assigned in reset branch) | Control command/response channel: response, active job identifier (output (width `[63:0]`)). |
| `ctl_rsp_corr` | output | `[31:0]` | — (not assigned in reset branch) | Control command/response channel: response, request-response correlation identifier (output (width `[31:0]`)). |
| `dense_req_valid` | input | `1` | — | Dense conv input read channel: request, handshake valid qualifier (input). |
| `dense_req_ready` | output | `1` | 0 | Dense conv input read channel: request, handshake ready backpressure indicator (output). |
| `dense_req_pool` | input | `1` | — | Dense conv input read channel: request, selected source/weight pool partition index (input). |
| `dense_req_lease` | input | `[63:0]` | — | Dense conv input read channel: request, job lease token used for ownership checking (input (width `[63:0]`)). |
| `dense_req_job` | input | `[63:0]` | — | Dense conv input read channel: request, active job identifier (input (width `[63:0]`)). |
| `dense_req_depth_a` | input | `[1:0]` | — | Dense conv input read channel: request, depth, operand/port A (input (width `[1:0]`)). |
| `dense_req_depth_b` | input | `[1:0]` | — | Dense conv input read channel: request, depth, operand/port B (input (width `[1:0]`)). |
| `dense_req_row_a` | input | `[9:0]` | — | Dense conv input read channel: request, BSRAM word address (row index), operand/port A (input (width `[9:0]`)). |
| `dense_req_row_b` | input | `[9:0]` | — | Dense conv input read channel: request, BSRAM word address (row index), operand/port B (input (width `[9:0]`)). |
| `dense_req_selector` | input | `[3:0]` | — | Dense conv input read channel: request, selector (input (width `[3:0]`)). |
| `dense_req_packed_s1` | input | `1` | — | Dense conv input read channel: request, packed, s1 (input). |
| `dense_req_tail_valid` | input | `[15:0]` | — | Dense conv input read channel: request, partial-tail lane indicator for incomplete last group, handshake valid qualifier (input (width `[15:0]`)). |
| `dense_req_tag` | input | `[31:0]` | — | Dense conv input read channel: request, transaction correlation tag (input (width `[31:0]`)). |
| `rsp_valid` | output | `1` | 0 | Unified response channel: handshake valid qualifier (output). |
| `rsp_ready` | input | `1` | — | Unified response channel: handshake ready backpressure indicator (input). |
| `rsp_kind` | output | `[1:0]` | — (not assigned in reset branch) | Unified response channel: operation or tensor kind selector (output (width `[1:0]`)). |
| `rsp_pool` | output | `1` | — (not assigned in reset branch) | Unified response channel: selected source/weight pool partition index (output). |
| `rsp_lease` | output | `[63:0]` | — (not assigned in reset branch) | Unified response channel: job lease token used for ownership checking (output (width `[63:0]`)). |
| `rsp_job` | output | `[63:0]` | — (not assigned in reset branch) | Unified response channel: active job identifier (output (width `[63:0]`)). |
| `rsp_shared` | output | `[127:0]` | — (not assigned in reset branch) | Unified response channel: shared broadcast read flag across lanes/units (output (width `[127:0]`)). |
| `rsp_dw` | output | `[1535:0]` | — (not assigned in reset branch) | Unified response channel: dw (output (width `[1535:0]`)). |
| `rsp_dense_tail_valid` | output | `[15:0]` | — (not assigned in reset branch) | Unified response channel: dense, partial-tail lane indicator for incomplete last group, handshake valid qualifier (output (width `[15:0]`)). |
| `rsp_dw_tail_valid` | output | `[11:0]` | — (not assigned in reset branch) | Unified response channel: dw, partial-tail lane indicator for incomplete last group, handshake valid qualifier (output (width `[11:0]`)). |
| `rsp_y` | output | `[3:0]` | — (not assigned in reset branch) | Unified response channel: tile spatial y index (output (width `[3:0]`)). |
| `rsp_x` | output | `[4:0]` | — (not assigned in reset branch) | Unified response channel: tile horizontal/spatial x index (output (width `[4:0]`)). |
| `rsp_k_block` | output | `[5:0]` | — (not assigned in reset branch) | Unified response channel: k, block (output (width `[5:0]`)). |
| `rsp_first` | output | `1` | — (not assigned in reset branch) | Unified response channel: asserted on the first K-reduction beat of an accumulator group (output). |
| `rsp_last` | output | `1` | — (not assigned in reset branch) | Unified response channel: asserted on the final K-reduction beat of an accumulator group (output). |
| `rsp_gray` | output | `1` | — (not assigned in reset branch) | Unified response channel: gray (output). |
| `rsp_edge8` | output | `1` | — (not assigned in reset branch) | Unified response channel: edge8 (output). |
| `rsp_tag` | output | `[31:0]` | — (not assigned in reset branch) | Unified response channel: transaction correlation tag (output (width `[31:0]`)). |
| `load_valid` | input | `1` | — | Loader write/control interface: handshake valid qualifier (input). |
| `load_ready` | output | `1` | — (not assigned in reset branch) | Loader write/control interface: handshake ready backpressure indicator (output). |
| `load_pool` | input | `1` | — | Loader write/control interface: selected source/weight pool partition index (input). |
| `load_lease` | input | `[63:0]` | — | Loader write/control interface: job lease token used for ownership checking (input (width `[63:0]`)). |
| `load_a_ce` | input | `[63:0]` | — | Loader write/control interface: operand/port A, BSRAM clock-enable (active high) (input (width `[63:0]`)). |
| `load_a_row` | input | `[639:0]` | — | Loader write/control interface: operand/port A, BSRAM word address (row index) (input (width `[639:0]`)). |
| `load_a_byte_enable` | input | `[127:0]` | — | Loader write/control interface: operand/port A, byte, enable (input (width `[127:0]`)). |
| `load_a_write_data` | input | `[1023:0]` | — | Loader write/control interface: operand/port A, write, payload data word/vector (input (width `[1023:0]`)). |
| `cancel_valid` | input | `1` | — | Cancel request valid indicator (fail-closed outside active error-cancel flow). |
| `cancel_pool` | input | `1` | — | Cancel, selected source/weight pool partition index (input). |
| `cancel_lease` | input | `[63:0]` | — | Cancel, job lease token used for ownership checking (input (width `[63:0]`)). |
| `cancel_job` | input | `[63:0]` | — | Cancel, active job identifier (input (width `[63:0]`)). |
| `fault` | output | `1` | — (not assigned in reset branch) | Sticky module fault indicator asserted upon contract, protocol, or arithmetic violation. |
| `fault_code` | output | `[3:0]` | 0 | Encoded fault identifier specifying the detected protocol or data error. |
| `raw_native_a_read_data` | output | `[1023:0]` | — (not assigned in reset branch) | Unmasked raw storage/interface signal for native, operand/port A, read, payload data word/vector (output (width `[1023:0]`)). |
| `raw_native_b_read_data` | output | `[1023:0]` | — (not assigned in reset branch) | Unmasked raw storage/interface signal for native, operand/port B, read, payload data word/vector (output (width `[1023:0]`)). |
| `guard_failed` | input | `1` | — | Registered global guard failure flag (F); stops private execution on subsequent cycles. |
| `guard_kill` | input | `1` | — | Combinational global guard kill signal (K); suppresses side effects on the current cycle. |
| `obs_W` | output | `1` | 0 | Read-only RTL observation probe for W (output). |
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
| `candidate_ctl_ready` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — ctl, handshake ready backpressure indicator (output). |
| `candidate_ctl_rsp_valid` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — ctl, response, handshake valid qualifier (output). |
| `candidate_dense_ready` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — dense, handshake ready backpressure indicator (output). |
| `candidate_rsp_valid` | output | `1` | 0 | Pre-kill raw candidate output (Spec A4.1) — response, handshake valid qualifier (output). |
| `candidate_load_ready` | output | `1` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — load, handshake ready backpressure indicator (output). |
| `candidate_native_a_ce` | output | `[63:0]` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — native, operand/port A, BSRAM clock-enable (active high) (output (width `[63:0]`)). |
| `candidate_native_b_ce` | output | `[63:0]` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — native, operand/port B, BSRAM clock-enable (active high) (output (width `[63:0]`)). |
| `candidate_native_a_row` | output | `[639:0]` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — native, operand/port A, BSRAM word address (row index) (output (width `[639:0]`)). |
| `candidate_native_b_row` | output | `[639:0]` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — native, operand/port B, BSRAM word address (row index) (output (width `[639:0]`)). |
| `candidate_native_a_byte_enable` | output | `[127:0]` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — native, operand/port A, byte, enable (output (width `[127:0]`)). |
| `candidate_native_a_write_enable` | output | `[63:0]` | — (not assigned in reset branch) | Pre-kill raw candidate output (Spec A4.1) — native, operand/port A, write, enable (output (width `[63:0]`)). |
| `owner_valid` | output | `1` | 0 | Current ownership/lease state: handshake valid qualifier (output). |
| `owner_kind` | output | `[1:0]` | — (not assigned in reset branch) | Current ownership/lease state: operation or tensor kind selector (output (width `[1:0]`)). |
| `owner_pool` | output | `1` | — (not assigned in reset branch) | Current ownership/lease state: selected source/weight pool partition index (output). |
| `owner_lease` | output | `[63:0]` | — (not assigned in reset branch) | Current ownership/lease state: job lease token used for ownership checking (output (width `[63:0]`)). |
| `owner_job` | output | `[63:0]` | — (not assigned in reset branch) | Current ownership/lease state: active job identifier (output (width `[63:0]`)). |
| `owner_corr` | output | `[31:0]` | — (not assigned in reset branch) | Current ownership/lease state: request-response correlation identifier (output (width `[31:0]`)). |
| `owner_expected` | output | `[15:0]` | — (not assigned in reset branch) | Current ownership/lease state: expected (output (width `[15:0]`)). |
| `owner_requests` | output | `[15:0]` | 16'd0 | Current ownership/lease state: requestuests (output (width `[15:0]`)). |
| `owner_responses` | output | `[15:0]` | 16'd0 | Current ownership/lease state: responses (output (width `[15:0]`)). |
| `client_fault` | output | `[3:0]` | — (not assigned in reset branch) | Client, fault (output (width `[3:0]`)). |
| `client_activity` | output | `[3:0]` | — (not assigned in reset branch) | Client, activity (output (width `[3:0]`)). |
| `client_pool_busy` | output | `[7:0]` | — (not assigned in reset branch) | Client, selected source/weight pool partition index, active execution busy status (output (width `[7:0]`)). |
| `raw_ctl_ready` | output | `1` | 0 | Unmasked raw storage/interface signal for ctl, handshake ready backpressure indicator (output). |
| `raw_ctl_rsp_valid` | output | `1` | 0 | Unmasked raw storage/interface signal for ctl, response, handshake valid qualifier (output). |
| `raw_ctl_rsp_type` | output | `[1:0]` | — (not assigned in reset branch) | Unmasked raw storage/interface signal for ctl, response, command/response type code (output (width `[1:0]`)). |
| `raw_ctl_rsp_pool` | output | `1` | — (not assigned in reset branch) | Unmasked raw storage/interface signal for ctl, response, selected source/weight pool partition index (output). |
| `raw_ctl_rsp_kind` | output | `[1:0]` | — (not assigned in reset branch) | Unmasked raw storage/interface signal for ctl, response, operation or tensor kind selector (output (width `[1:0]`)). |
| `raw_ctl_rsp_lease` | output | `[63:0]` | — (not assigned in reset branch) | Unmasked raw storage/interface signal for ctl, response, job lease token used for ownership checking (output (width `[63:0]`)). |
| `raw_ctl_rsp_job` | output | `[63:0]` | — (not assigned in reset branch) | Unmasked raw storage/interface signal for ctl, response, active job identifier (output (width `[63:0]`)). |
| `raw_ctl_rsp_corr` | output | `[31:0]` | — (not assigned in reset branch) | Unmasked raw storage/interface signal for ctl, response, request-response correlation identifier (output (width `[31:0]`)). |
| `raw_dense_ready` | output | `1` | 0 | Unmasked raw storage/interface signal for dense, handshake ready backpressure indicator (output). |
| `raw_rsp_valid` | output | `1` | 0 | Unmasked raw storage/interface signal for response, handshake valid qualifier (output). |
| `raw_rsp_kind` | output | `[1:0]` | — (not assigned in reset branch) | Unmasked raw storage/interface signal for response, operation or tensor kind selector (output (width `[1:0]`)). |
| `raw_rsp_pool` | output | `1` | — (not assigned in reset branch) | Unmasked raw storage/interface signal for response, selected source/weight pool partition index (output). |
| `raw_rsp_lease` | output | `[63:0]` | — (not assigned in reset branch) | Unmasked raw storage/interface signal for response, job lease token used for ownership checking (output (width `[63:0]`)). |
| `raw_rsp_job` | output | `[63:0]` | — (not assigned in reset branch) | Unmasked raw storage/interface signal for response, active job identifier (output (width `[63:0]`)). |
| `raw_rsp_shared` | output | `[127:0]` | — (not assigned in reset branch) | Unmasked raw storage/interface signal for response, shared broadcast read flag across lanes/units (output (width `[127:0]`)). |
| `raw_rsp_tail` | output | `[15:0]` | — (not assigned in reset branch) | Unmasked raw storage/interface signal for response, partial-tail lane indicator for incomplete last group (output (width `[15:0]`)). |
| `raw_rsp_tag` | output | `[31:0]` | — (not assigned in reset branch) | Unmasked raw storage/interface signal for response, transaction correlation tag (output (width `[31:0]`)). |
| `raw_load_ready` | output | `1` | — (not assigned in reset branch) | Unmasked raw storage/interface signal for load, handshake ready backpressure indicator (output). |
| `raw_native_a_ce` | output | `[63:0]` | — (not assigned in reset branch) | Unmasked raw storage/interface signal for native, operand/port A, BSRAM clock-enable (active high) (output (width `[63:0]`)). |
| `raw_native_a_wrea` | output | `[63:0]` | — (not assigned in reset branch) | Unmasked raw storage/interface signal for native, operand/port A, BSRAM port-A write enable (high = write, low = read) (output (width `[63:0]`)). |
| `raw_native_b_ce` | output | `[63:0]` | — (not assigned in reset branch) | Unmasked raw storage/interface signal for native, operand/port B, BSRAM clock-enable (active high) (output (width `[63:0]`)). |
| `raw_native_a_row` | output | `[639:0]` | — (not assigned in reset branch) | Unmasked raw storage/interface signal for native, operand/port A, BSRAM word address (row index) (output (width `[639:0]`)). |
| `raw_native_b_row` | output | `[639:0]` | — (not assigned in reset branch) | Unmasked raw storage/interface signal for native, operand/port B, BSRAM word address (row index) (output (width `[639:0]`)). |
| `raw_native_a_byte_enable` | output | `[127:0]` | — (not assigned in reset branch) | Unmasked raw storage/interface signal for native, operand/port A, byte, enable (output (width `[127:0]`)). |
| `raw_native_a_write_data` | output | `[1023:0]` | — (not assigned in reset branch) | Unmasked raw storage/interface signal for native, operand/port A, write, payload data word/vector (output (width `[1023:0]`)). |
| `actual_native_a_ce` | output | `[63:0]` | — (not assigned in reset branch) | Actual physical native RAM / wrapper pin for native, operand/port A, BSRAM clock-enable (active high) (output (width `[63:0]`)). |
| `actual_native_a_wrea` | output | `[63:0]` | — (not assigned in reset branch) | Actual physical native RAM / wrapper pin for native, operand/port A, BSRAM port-A write enable (high = write, low = read) (output (width `[63:0]`)). |
| `actual_native_b_ce` | output | `[63:0]` | — (not assigned in reset branch) | Actual physical native RAM / wrapper pin for native, operand/port B, BSRAM clock-enable (active high) (output (width `[63:0]`)). |
| `actual_native_a_row` | output | `[639:0]` | — (not assigned in reset branch) | Actual physical native RAM / wrapper pin for native, operand/port A, BSRAM word address (row index) (output (width `[639:0]`)). |
| `actual_native_b_row` | output | `[639:0]` | — (not assigned in reset branch) | Actual physical native RAM / wrapper pin for native, operand/port B, BSRAM word address (row index) (output (width `[639:0]`)). |
| `actual_native_a_byte_enable` | output | `[127:0]` | — (not assigned in reset branch) | Actual physical native RAM / wrapper pin for native, operand/port A, byte, enable (output (width `[127:0]`)). |
| `actual_native_a_write_data` | output | `[1023:0]` | — (not assigned in reset branch) | Actual physical native RAM / wrapper pin for native, operand/port A, write, payload data word/vector (output (width `[1023:0]`)). |
| `actual_mode_known` | output | `[1:0]` | — (not assigned in reset branch) | Actual physical native RAM / wrapper pin for operating mode selector, known/initialized status flag (output (width `[1:0]`)). |
| `actual_mode_load` | output | `[1:0]` | — (not assigned in reset branch) | Actual physical native RAM / wrapper pin for operating mode selector, load (output (width `[1:0]`)). |
| `actual_native_a_address` | output | `[895:0]` | — (not assigned in reset branch) | Actual physical native RAM / wrapper pin for native, operand/port A, native RAM word/byte address (output (width `[895:0]`)). |
| `actual_native_b_address` | output | `[895:0]` | — (not assigned in reset branch) | Actual physical native RAM / wrapper pin for native, operand/port B, native RAM word/byte address (output (width `[895:0]`)). |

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
eits_source_hub_guarded #(
    .GLOBAL_GUARD (1'b0)
) u_eits_source_hub_guarded (
    .clk (/* input 1 */),
    .rst_n (/* input 1 */),
    .pool_mode_known (/* input [1:0] */),
    .pool_mode_load (/* input [1:0] */),
    .pool_lease_active (/* input [1:0] */),
    .pool_loaded (/* input [1:0] */),
    .pool_generation (/* input [127:0] */),
    .ctl_valid (/* input 1 */),
    .ctl_ready (/* output 1 */),
    .ctl_op (/* input [1:0] */),
    .ctl_pool (/* input 1 */),
    .ctl_kind (/* input [1:0] */),
    .ctl_lease (/* input [63:0] */),
    .ctl_job (/* input [63:0] */),
    .ctl_corr (/* input [31:0] */),
    .ctl_expected_rsp (/* input [15:0] */),
    .ctl_base_tag (/* input [31:0] */),
    .ctl_dw_oh (/* input [3:0] */),
    .ctl_dw_ow (/* input [4:0] */),
    .ctl_dw_sh2 (/* input 1 */),
    .ctl_dw_sw2 (/* input 1 */),
    .ctl_dw_tail_valid (/* input [11:0] */),
    .ctl_stem_gray (/* input 1 */),
    .ctl_ocr_edge8 (/* input 1 */),
    .ctl_dense_packed_s1 (/* input 1 */),
    .ctl_rsp_valid (/* output 1 */),
    .ctl_rsp_ready (/* input 1 */),
    .ctl_rsp_type (/* output [1:0] */),
    .ctl_rsp_pool (/* output 1 */),
    .ctl_rsp_kind (/* output [1:0] */),
    .ctl_rsp_lease (/* output [63:0] */),
    .ctl_rsp_job (/* output [63:0] */),
    .ctl_rsp_corr (/* output [31:0] */),
    .dense_req_valid (/* input 1 */),
    .dense_req_ready (/* output 1 */),
    .dense_req_pool (/* input 1 */),
    .dense_req_lease (/* input [63:0] */),
    .dense_req_job (/* input [63:0] */),
    .dense_req_depth_a (/* input [1:0] */),
    .dense_req_depth_b (/* input [1:0] */),
    .dense_req_row_a (/* input [9:0] */),
    .dense_req_row_b (/* input [9:0] */),
    .dense_req_selector (/* input [3:0] */),
    .dense_req_packed_s1 (/* input 1 */),
    .dense_req_tail_valid (/* input [15:0] */),
    .dense_req_tag (/* input [31:0] */),
    .rsp_valid (/* output 1 */),
    .rsp_ready (/* input 1 */),
    .rsp_kind (/* output [1:0] */),
    .rsp_pool (/* output 1 */),
    .rsp_lease (/* output [63:0] */),
    .rsp_job (/* output [63:0] */),
    .rsp_shared (/* output [127:0] */),
    .rsp_dw (/* output [1535:0] */),
    .rsp_dense_tail_valid (/* output [15:0] */),
    .rsp_dw_tail_valid (/* output [11:0] */),
    .rsp_y (/* output [3:0] */),
    .rsp_x (/* output [4:0] */),
    .rsp_k_block (/* output [5:0] */),
    .rsp_first (/* output 1 */),
    .rsp_last (/* output 1 */),
    .rsp_gray (/* output 1 */),
    .rsp_edge8 (/* output 1 */),
    .rsp_tag (/* output [31:0] */),
    .load_valid (/* input 1 */),
    .load_ready (/* output 1 */),
    .load_pool (/* input 1 */),
    .load_lease (/* input [63:0] */),
    .load_a_ce (/* input [63:0] */),
    .load_a_row (/* input [639:0] */),
    .load_a_byte_enable (/* input [127:0] */),
    .load_a_write_data (/* input [1023:0] */),
    .cancel_valid (/* input 1 */),
    .cancel_pool (/* input 1 */),
    .cancel_lease (/* input [63:0] */),
    .cancel_job (/* input [63:0] */),
    .fault (/* output 1 */),
    .fault_code (/* output [3:0] */),
    .raw_native_a_read_data (/* output [1023:0] */),
    .raw_native_b_read_data (/* output [1023:0] */),
    .guard_failed (/* input 1 */),
    .guard_kill (/* input 1 */),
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
    .candidate_ctl_ready (/* output 1 */),
    .candidate_ctl_rsp_valid (/* output 1 */),
    .candidate_dense_ready (/* output 1 */),
    .candidate_rsp_valid (/* output 1 */),
    .candidate_load_ready (/* output 1 */),
    .candidate_native_a_ce (/* output [63:0] */),
    .candidate_native_b_ce (/* output [63:0] */),
    .candidate_native_a_row (/* output [639:0] */),
    .candidate_native_b_row (/* output [639:0] */),
    .candidate_native_a_byte_enable (/* output [127:0] */),
    .candidate_native_a_write_enable (/* output [63:0] */),
    .owner_valid (/* output 1 */),
    .owner_kind (/* output [1:0] */),
    .owner_pool (/* output 1 */),
    .owner_lease (/* output [63:0] */),
    .owner_job (/* output [63:0] */),
    .owner_corr (/* output [31:0] */),
    .owner_expected (/* output [15:0] */),
    .owner_requests (/* output [15:0] */),
    .owner_responses (/* output [15:0] */),
    .client_fault (/* output [3:0] */),
    .client_activity (/* output [3:0] */),
    .client_pool_busy (/* output [7:0] */),
    .raw_ctl_ready (/* output 1 */),
    .raw_ctl_rsp_valid (/* output 1 */),
    .raw_ctl_rsp_type (/* output [1:0] */),
    .raw_ctl_rsp_pool (/* output 1 */),
    .raw_ctl_rsp_kind (/* output [1:0] */),
    .raw_ctl_rsp_lease (/* output [63:0] */),
    .raw_ctl_rsp_job (/* output [63:0] */),
    .raw_ctl_rsp_corr (/* output [31:0] */),
    .raw_dense_ready (/* output 1 */),
    .raw_rsp_valid (/* output 1 */),
    .raw_rsp_kind (/* output [1:0] */),
    .raw_rsp_pool (/* output 1 */),
    .raw_rsp_lease (/* output [63:0] */),
    .raw_rsp_job (/* output [63:0] */),
    .raw_rsp_shared (/* output [127:0] */),
    .raw_rsp_tail (/* output [15:0] */),
    .raw_rsp_tag (/* output [31:0] */),
    .raw_load_ready (/* output 1 */),
    .raw_native_a_ce (/* output [63:0] */),
    .raw_native_a_wrea (/* output [63:0] */),
    .raw_native_b_ce (/* output [63:0] */),
    .raw_native_a_row (/* output [639:0] */),
    .raw_native_b_row (/* output [639:0] */),
    .raw_native_a_byte_enable (/* output [127:0] */),
    .raw_native_a_write_data (/* output [1023:0] */),
    .actual_native_a_ce (/* output [63:0] */),
    .actual_native_a_wrea (/* output [63:0] */),
    .actual_native_b_ce (/* output [63:0] */),
    .actual_native_a_row (/* output [639:0] */),
    .actual_native_b_row (/* output [639:0] */),
    .actual_native_a_byte_enable (/* output [127:0] */),
    .actual_native_a_write_data (/* output [1023:0] */),
    .actual_mode_known (/* output [1:0] */),
    .actual_mode_load (/* output [1:0] */),
    .actual_native_a_address (/* output [895:0] */),
    .actual_native_b_address (/* output [895:0] */)
);
```

