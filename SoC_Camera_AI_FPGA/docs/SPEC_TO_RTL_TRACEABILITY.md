# Spec v2.4 <-> RTL Traceability Matrix (`P10-03`)

Source Specification: `Documents/Specification/EITS_Specification_20261111.tex` (Spec v2.4)
Canonical RTL Directory: `SoC_Camera_AI_FPGA/src/rtl_canonical/` (40 files, 50 documented modules, SHA-pinned 40/40)
P10 Variant & SoC RTL Directory: `SoC_Camera_AI_FPGA/src/rtl_p10/` (74 files; 55 tracked in `p10_variants.sha256`)

## 1. Specification Section to RTL Block Mapping

| Spec v2.4 Section | Requirement Scope | Canonical / P10 RTL Modules | Verification Reference |
|---|---|---|---|
| §1–§2 Goals & Gates | G1..G3 acceptance criteria, GW5AST-138 board & clock budget (`50 MHz` neural, `100 MHz` DMA, `74.25 MHz` pixel) | `eits_soc_top_p10.v`, `eits_p10_engine_island.v`, `eits_soc_p10.sdc`, `eits_soc_p10.cst` | `run_p10_top_elab.sh`, `eits_dv pincheck`, `build_p10_soc.tcl` |
| §3–§4 Architecture & Graphs | 4 neural graphs (`HELMET`, `PLATE`, `OCR`, `COARSE`), BSRAM budget `<= 340`, 128-bit descriptor, CRC-8 | `eits_p10_csr.v`, `eits_p10_prog_store.v`, `eits_p10_crc8_120.v`, `eits_p10_sequencer.v`, `eits_engine_top_full.v` | `tb_eits_p10_csr`, `tb_p10_job`, `tb_p10_abi`, `check_icd.py` |
| §5.1–§5.4 Neural Datapath & Numeric | 12 SIMD16 MAC PEs, 12 RNE lanes, INT8/INT32 exactness, Global Guard F/K/W/O | `eits_compute_array.v`, `eits_mac_pe.v`, `eits_dot16.v`, `eits_requant_lane.v`, `eits_numeric_boundary.v`, `eits_shared_numeric_domain.v`, `eits_global_guard.v` (+ `eits_p10_*` variants) | `run_variant_equiv_lane.sh`, `run_ca_equiv_tb.sh`, `run_engine_golden_tb.sh` |
| §5.5–§5.9 Storage, Hub & Formatters | Source pool (`SP/DPB`), output store (`DPB/SDPB`), weight bank, DW/Stem/OCR formatters, CONV tile/parent | `eits_source_hub*.v`, `eits_source_pool*.v`, `eits_source_vector_reader*.v`, `eits_dw_row_formatter*.v`, `eits_stem_row_formatter*.v`, `eits_ocr_chunk_formatter*.v`, `eits_conv_tile_controller.v`, `eits_conv_parent_adapter.v`, `eits_output_store*.v`, `eits_weight_bank*.v` | `run_conv_tc_full_tb.sh` (`P6-01b`), `tb_p10_*_equiv.v`, `run_source_loader_tb.sh` |
| §5.8–§5.9 ADD, MEAN, LIF | Elementwise ADD (`12`-lane RNE), UP2X, MEAN36/MEAN2, LIF serial join, state/spike stores | `eits_add_pair_controller.v`, `eits_add_vector.v`, `eits_mean_vector.v`, `eits_mean96_*.v`, `eits_lif_serial_join*.v`, `eits_lif_state_store*.v`, `eits_spike_store*.v`, `eits_p10_nonconv_exec.v`, `eits_p10_lif_exec.v` | `run_nonconv_exec_tb.sh`, `run_lif_exec_tb.sh` |
| §6 Engine Execution Datapath | 84-node record loader, weight loader, source loader, node exec, tensor writer, head writer v2 | `eits_p10_record_loader.v`, `eits_p10_weight_loader.v`, `eits_p10_source_loader*.v`, `eits_p10_node_exec.v`, `eits_p10_tensor_writer.v`, `eits_p10_head_writer.v` | `run_engine_smoke.sh`, `run_node_exec_tb.sh`, `run_source_loader_tb.sh` |
| §7 SoC Top & Integration (T-01..T-11) | DDR3 arbiter & hub, engine DDR mux, AHB64 bridge, APB decode, camera ring, preprocess, CDC/reset, traffic | `eits_p10_ddr_arb.v`, `eits_p10_ddr_subsys.v`, `eits_p10_ddr_hub.v`, `eits_p10_ddr_mux.v`, `eits_p10_ahb64_bridge*.v`, `eits_p10_apb_dec.v`, `eits_p10_camring.v`, `eits_p10_preprocess.v`, `eits_p10_eng_xing.v`, `eits_p10_traffic.v` | `run_p10_ddr.sh`, `run_ddr_mux_tb.sh`, `run_p10_preproc.sh`, `run_p10_cam720p_top.sh`, `run_v2_sim.sh` |
| §8–§9 Program Bundle & Latency | Bundle format, HOST-RTL ABI, per-node & per-model cycle budgets | `gen_p10_program.py`, `gen_p10_records.py`, `eits_engine_top_full.v` | `run_p10_ddr_replay.sh`, `P9-05` latency report |
| App. D..F Registers & Map | ENGINE `0xE800_0000`, CAM `0xE802_0000`, VID `0xE803_0000`, DDR workspace, PLIC 4..11 | `eits_p10_csr.v`, `eits_p10_regs_*.v`, `eits_p10_apb_dec.v`, `eits_p10.h` | `check_icd.py` (`204/204`), `make host-abi` (`93/93`), `tb_p10_abi.v` |

## 2. Canonical Module Index (50 Documented Modules in `SoC_Camera_AI_FPGA/docs/`)

| Module Name | Doc File | Ports | Functional Role Summary |
|---|---|---:|---|
| `eits_add_pair_controller` | [`eits_add_pair_controller.md`](./eits_add_pair_controller.md) | 113 | C3 M1B82: finite seven-pair ADD controller, always F/K guarded. One unchanged eits_add_vector is the only instantiated numeric block. Shared... |
| `eits_add_vector` | [`eits_add_vector.md`](./eits_add_vector.md) | 17 | Paired ADD numeric boundary, C3 M1B44. The caller supplies two already joined S32 operands in common output units. This module does not perf... |
| `eits_compute_array` | [`eits_compute_array.md`](./eits_compute_array.md) | 36 | C3 staged fixed array: 12 SIMD16 MAC PEs and 12 independent RNE lanes. Lane0 occupies the least-significant packed slice. S32/S8 values are ... |
| `eits_conv_parent_adapter` | [`eits_conv_parent_adapter.md`](./eits_conv_parent_adapter.md) | 64 | M1B173 full512 two-call reference mapping trial SHA256: M1B172 dual full-proof mapping trial SHA256: C3 M1B162 metadata publication/native P... |
| `eits_conv_tile_controller` | [`eits_conv_tile_controller.md`](./eits_conv_tile_controller.md) | 146 | C3 M149: ordered overlapped CONV tile x OC12 controller, always F/K guarded. Frozen M1B145 chapter SHA256: M1B150 clarification SHA256: M1B1... |
| `eits_dot16` | [`eits_dot16.md`](./eits_dot16.md) | 13 | Sixteen independent signed INT8 products and a registered reduction tree. Five registered stages; no accumulation across kernel blocks in th... |
| `eits_dw_row_formatter` | [`eits_dw_row_formatter.md`](./eits_dw_row_formatter.md) | 30 | C3 M1B10 production candidate: independent twelve-lane DW3x3 windows. Single clock, mandatory synchronous active-low reset, binary inputs on... |
| `eits_dw_row_formatter_core` | [`eits_dw_row_formatter_core.md`](./eits_dw_row_formatter_core.md) | 39 | C3 M1B10 production candidate: independent twelve-lane DW3x3 windows. Single clock, mandatory synchronous active-low reset, binary inputs on... |
| `eits_global_guard` | [`eits_global_guard.md`](./eits_global_guard.md) | 44 | C3 M1B67: reset-only global failure latch and first-fault diagnostic. Slots are fixed: 0 hub, 1 RQ, 2 state, 3 output, 4 joins; slot0 is LSB... |
| `eits_identity_equal` | [`eits_identity_equal.md`](./eits_identity_equal.md) | 5 | C3 M1B28: finite source transport owner, ONE full64DPB source pool. Mandatory common synchronous active-low reset; defined binary inputs. No... |
| `eits_lif_lane` | [`eits_lif_lane.md`](./eits_lif_lane.md) | 17 | One channel's scalar update; map ownership/epoch/atomic commit are external. Leak3, S16 clipping before threshold comparison, then soft rese... |
| `eits_lif_serial_join` | [`eits_lif_serial_join.md`](./eits_lif_serial_join.md) | 205 | C3 M1B92 serialized LIF join, port-only. No child/RAM/numeric instance. One current96 and old192 slot; original RQ FIFO384 goes directly to ... |
| `eits_lif_serial_join_guarded_screen` | [`eits_lif_serial_join_guarded_screen.md`](./eits_lif_serial_join_guarded_screen.md) | 204 | M1B101T synthesis-only structural top; all 204 guarded ports remain live. Explicit mode1, no storage, validator, stimulus or functional exec... |
| `eits_lif_state_store` | [`eits_lif_state_store.md`](./eits_lif_state_store.md) | 38 | Canonical hardware reference; frozen for the software model and demo. C3 M1B12 candidate: one transactional 64 x 960 x S16 LIF state map. Th... |
| `eits_lif_state_store_guarded` | [`eits_lif_state_store_guarded.md`](./eits_lif_state_store_guarded.md) | 73 | Canonical hardware reference; frozen for the software model and demo. C3 M1B12 candidate: one transactional 64 x 960 x S16 LIF state map. Th... |
| `eits_lif_state_store_guarded_screen` | [`eits_lif_state_store_guarded_screen.md`](./eits_lif_state_store_guarded_screen.md) | 72 | M1B72 synthesis-only structural top: all guarded ports remain live. Explicit mode1; no storage, validator, stimulus, or functional execution... |
| `eits_lif_vector` | [`eits_lif_vector.md`](./eits_lif_vector.md) | 18 | Twelve scalar LIF lanes with one atomic numeric admission/retirement. Lane 0 is the least-significant packed slice. All lanes participate; a... |
| `eits_mac_pe` | [`eits_mac_pe.md`](./eits_mac_pe.md) | 22 | One finite SIMD16 PE. Context is loaded only while every transaction is idle. A first/last tagged block stream forms each INT32 convolution ... |
| `eits_mean96_adapter` | [`eits_mean96_adapter.md`](./eits_mean96_adapter.md) | 81 | C15B9AP: UNLINKED Mean96 adapter, no production authority publisher. docs/contracts.md [502577:532482], 29905B/164LF, SHA256 a40b193ae916b14... |
| `eits_mean96_authority_ledger` | [`eits_mean96_authority_ledger.md`](./eits_mean96_authority_ledger.md) | 74 | C15B10: unlinked LOCAL_LEDGER_ONLY metadata/reservation/custody ledger. Public contract: docs/contracts.md [532482:562983], SHA256 2f7b59f41... |
| `eits_mean96_service_frontend` | [`eits_mean96_service_frontend.md`](./eits_mean96_service_frontend.md) | 104 | C15B9 / C15B9C1: separate, UNLINKED, DECLARED_PROPOSAL frontend. Contract: docs/contracts.md [475248:488805], SHA256 83604a62179c668a7efd936... |
| `eits_mean_vector` | [`eits_mean_vector.md`](./eits_mean_vector.md) | 34 | C3 M1B60: twelve-lane positive half-up mean36/mean2 stream boundary. Lane0 occupies the least-significant slices. Tags are opaque references... |
| `eits_numeric_boundary` | [`eits_numeric_boundary.md`](./eits_numeric_boundary.md) | 55 | Staged external boundary for the production numeric helper sources. It is neither the neural graph engine nor the complete traffic SoC. The ... |
| `eits_numeric_resource_scan` | [`eits_numeric_resource_scan.md`](./eits_numeric_resource_scan.md) | 8 | C3 R19C resource-only scan envelope; eight scalar physical ports. Contract SHA256: cafa9b91c6dbb06c6a52d13552e0ae8c83cba8b426a0aaf6d61a6654a... |
| `eits_ocr_chunk_formatter` | [`eits_ocr_chunk_formatter.md`](./eits_ocr_chunk_formatter.md) | 28 | C3 M1B23 production candidate for frozen /graphs/4/layers/10 context_1x5. Mandatory synchronous active-low reset, defined binary single-cloc... |
| `eits_ocr_chunk_formatter_core` | [`eits_ocr_chunk_formatter_core.md`](./eits_ocr_chunk_formatter_core.md) | 36 | C3 M1B23 production candidate for frozen /graphs/4/layers/10 context_1x5. Mandatory synchronous active-low reset, defined binary single-cloc... |
| `eits_output_bank_identity_equal` | [`eits_output_bank_identity_equal.md`](./eits_output_bank_identity_equal.md) | 3 | C3 M1B76 native output-store boundary. Inputs must be known binary after common reset. Tags are correlations, not DDR addresses or full prov... |
| `eits_output_store` | [`eits_output_store.md`](./eits_output_store.md) | 151 | C3 M1B76 full 64-KiB output store: exactly 32 native DPB1024x16 units. Port A writes; port B reads. No behavioral RAM or INIT_RAM is present... |
| `eits_output_store_core` | [`eits_output_store_core.md`](./eits_output_store_core.md) | 159 | C3 M1B76 native output-store boundary. Inputs must be known binary after common reset. Tags are correlations, not DDR addresses or full prov... |
| `eits_output_store_guarded_screen` | [`eits_output_store_guarded_screen.md`](./eits_output_store_guarded_screen.md) | 150 | M1B86 synthesis-only structural top: all 150 guarded ports remain live. Explicit mode1; no storage, validator, stimulus or functional execut... |
| `eits_requant_lane` | [`eits_requant_lane.md`](./eits_requant_lane.md) | 17 | Signed INT32 x unsigned24, RNE shift0..55 and S8/ReLU saturation. Five registered stages. Native synthesis maps the product to MULT27X36; wh... |
| `eits_rq_transaction_shim` | [`eits_rq_transaction_shim.md`](./eits_rq_transaction_shim.md) | 55 | C3 M1B29: port-only transaction transport for the existing twelve RQ lanes. No numerical helper, DSP, memory primitive, array or RQ is insta... |
| `eits_rq_transaction_shim_guarded` | [`eits_rq_transaction_shim_guarded.md`](./eits_rq_transaction_shim_guarded.md) | 76 | C3 M1B29: port-only transaction transport for the existing twelve RQ lanes. No numerical helper, DSP, memory primitive, array or RQ is insta... |
| `eits_rq_transaction_shim_guarded_screen` | [`eits_rq_transaction_shim_guarded_screen.md`](./eits_rq_transaction_shim_guarded_screen.md) | 75 | M1B72 synthesis-only structural top: all guarded ports remain live. Explicit mode1; no storage, validator, stimulus, or functional execution... |
| `eits_shared_numeric_domain` | [`eits_shared_numeric_domain.md`](./eits_shared_numeric_domain.md) | 179 | C3 M1B131/M1B133: one shared fixed numeric domain, source-aware prototype. One unchanged array (12 SIMD16 MAC PEs + 12 RQ lanes), one guarde... |
| `eits_source_hub` | [`eits_source_hub.md`](./eits_source_hub.md) | 80 | C3 M1B28: finite source transport owner, ONE full64DPB source pool. Mandatory common synchronous active-low reset; defined binary inputs. No... |
| `eits_source_hub_guarded` | [`eits_source_hub_guarded.md`](./eits_source_hub_guarded.md) | 153 | C3 M1B28: finite source transport owner, ONE full64DPB source pool. Mandatory common synchronous active-low reset; defined binary inputs. No... |
| `eits_source_hub_guarded_screen` | [`eits_source_hub_guarded_screen.md`](./eits_source_hub_guarded_screen.md) | 116 | M1B72 synthesis-only structural top: all guarded ports remain live. Explicit mode1; no storage, validator, stimulus, or functional execution... |
| `eits_source_pool` | [`eits_source_pool.md`](./eits_source_pool.md) | 12 | C3 M1B5 primitive/port boundary only: two full 65536-byte source pools. Each pool has 32 native DPB units, each 1024 x 16 data bits (no pari... |
| `eits_source_vector_reader` | [`eits_source_vector_reader.md`](./eits_source_vector_reader.md) | 27 | C3 M1B9/M1B13: dense 1x1 / packed-S1 read transport over the unchanged full pool. This module instantiates eits_source_pool (64 DPB, two 655... |
| `eits_source_vector_reader_core` | [`eits_source_vector_reader_core.md`](./eits_source_vector_reader_core.md) | 37 | C3 M1B9/M1B13: dense 1x1 / packed-S1 read transport over the unchanged full pool. This module instantiates eits_source_pool (64 DPB, two 655... |
| `eits_spike_store` | [`eits_spike_store.md`](./eits_spike_store.md) | 106 | C3 M1B106 native wrapper: exactly four full 1024x16 DPB primitives. Core PUBLIC105 ports are passed literally; only actual native ports are ... |
| `eits_spike_store_core` | [`eits_spike_store_core.md`](./eits_spike_store_core.md) | 115 | C3 M1B106 dedicated S1 frame store, native-port-only implementation. One physical 8192-byte owner; 7680 semantic bytes and 512 reserved padd... |
| `eits_spike_store_guarded_screen` | [`eits_spike_store_guarded_screen.md`](./eits_spike_store_guarded_screen.md) | 105 | M1B117T synthesis-only structural top; all105 guarded ports live. Explicit mode1, no storage, validator, stimulus or functional execution. |
| `eits_stem_row_formatter` | [`eits_stem_row_formatter.md`](./eits_stem_row_formatter.md) | 29 | C3 M1B14 fixed stem R1 production candidate; binary single-clock inputs. Exactly OH8/OW16/SH2/SW2, materialized patch17x33 S8, RGB3 or gray1... |
| `eits_stem_row_formatter_core` | [`eits_stem_row_formatter_core.md`](./eits_stem_row_formatter_core.md) | 37 | C3 M1B14 fixed stem R1 production candidate; binary single-clock inputs. Exactly OH8/OW16/SH2/SW2, materialized patch17x33 S8, RGB3 or gray1... |
| `eits_weight_bank` | [`eits_weight_bank.md`](./eits_weight_bank.md) | 50 | C3 M1B18 finite single weight bank: 12 PE x 4 SP banks x 512 x 32. 48 native BSRAM instances are requested; placement/resource/timing unprov... |
| `eits_weight_bank_core` | [`eits_weight_bank_core.md`](./eits_weight_bank_core.md) | 59 | C3 M1B18 finite single weight bank: 12 PE x 4 SP banks x 512 x 32. 48 native BSRAM instances are requested; placement/resource/timing unprov... |
| `eits_weight_bank_core_guarded` | [`eits_weight_bank_core_guarded.md`](./eits_weight_bank_core_guarded.md) | 102 | Canonical hardware reference; frozen for the software model and demo. C3 M1B122/M1B124: one native 48-SP weight bank, legacy plus final guar... |
| `eits_weight_bank_guarded_screen` | [`eits_weight_bank_guarded_screen.md`](./eits_weight_bank_guarded_screen.md) | 101 | Structural native screen: all101 guarded ports live, no stimulus/storage. |

## 3. P10 Variant & SoC Integration Module Index (74 files in `src/rtl_p10/`)

| File | Primary Role / Header Contract |
|---|---|
| `eits_engine_top_full.v` | eits_engine_top_full - P10 full engine top (Phase 12 contract S1, WP8 integration). |
| `eits_p10_add_gen.v` | eits_p10_add_gen - P8-06 general ADD profile. |
| `eits_p10_ahb64_bridge.v` | eits_p10_ahb64_bridge - AE350 DDR_H AHB-Lite 64-bit slave -> DDR arbiter client 4, |
| `eits_p10_ahb64_bridge_rc.v` | eits_p10_ahb64_bridge_rc - read-combining AHB-Lite 64-bit slave -> DDR arbiter client 4, with the ddr_hclk (50 MHz) -> |
| `eits_p10_apb_dec.v` | eits_p10_apb_dec - ENGINE-slot APB decoder (design contract S5.1 / S5.2, WP-REGS). |
| `eits_p10_async_fifo.v` | eits_p10_async_fifo - dual-clock gray-pointer FIFO for the camera tap. |
| `eits_p10_cam_cdc_bridge.v` | eits_p10_cam_cdc_bridge - camera raw ring writer + 512x256 async FIFO. |
| `eits_p10_cam_ring_writer.v` | eits_p10_cam_ring_writer - CR-P0-02 camera raw ring writer. |
| `eits_p10_camring.v` | eits_p10_camring - camera tap -> raw-ring writer -> 512-beat async FIFO -> ring DMA (contract S6.1..S6.3, WP-CAMRING). |
| `eits_p10_cdc_sync.v` | eits_p10_cdc_sync - two-flip-flop synchronizer for single-bit level crossings. |
| `eits_p10_compute_array.v` | eits_p10_compute_array - P10 variant of eits_compute_array (RTL Plan Stage 2). |
| `eits_p10_conv_parent.v` | eits_p10_conv_parent - compact P10 parent adapter (variant of the |
| `eits_p10_conv_tile_controller.v` | C3 M149: ordered overlapped CONV tile x OC12 controller, always F/K guarded. |
| `eits_p10_crc8_120.v` | eits_p10_crc8_120 - CRC-8 (poly 0x07, init 0xFF) over a 120-bit message. |
| `eits_p10_csr.v` | eits_p10_csr - ENGINE CSR file, P10 job lifecycle, scoreboard, fault and IRQ. |
| `eits_p10_ddr_arb.v` | eits_p10_ddr_arb - 5-client DDR3 native-UI arbiter (P10, CR-P0-12 / P8-03b,d). |
| `eits_p10_ddr_ctx.v` | eits_p10_ddr_ctx - per-client request context of the DDR arbiter. |
| `eits_p10_ddr_dataq.v` | eits_p10_ddr_dataq - write-beat queue of the DDR arbiter with a beat-address CAM. |
| `eits_p10_ddr_h_guard.v` | eits_p10_ddr_h_guard - AHB-Lite window guard / default slave in front of the DDR_H CPU bridge (P10 contract S3.3, S2.7, D-07). |
| `eits_p10_ddr_hub.v` | eits_p10_ddr_hub - DDR3 native-UI hub of the P10 SoC glue (contract S3.1 item 1, S3.3, S3.6, decisions D-02, D-06, D-20). |
| `eits_p10_ddr_mux.v` | eits_p10_ddr_mux - engine-side DDR sub-bus multiplexer (Phase 12 contract S2, work package WP4). |
| `eits_p10_ddr_subsys.v` | eits_p10_ddr_subsys - P10 DDR native-UI subsystem (CR-P0-12, P8-03b/c/d/e). |
| `eits_p10_ddr_wstage.v` | eits_p10_ddr_wstage - write-data staging buffer of the DDR arbiter (DEPTH = 1 or 2 beats). |
| `eits_p10_dma.v` | eits_p10_dma - descriptor-driven engine DMA (WDMA/SDMA and ODMA), P8-03d/e. |
| `eits_p10_dot16.v` | P10 variant of eits_dot16: preserves exact cycle-by-cycle INT8xINT8 SIMD16 dot |
| `eits_p10_dp_reset.v` | eits_p10_dp_reset - datapath reset generator of the Phase 12 engine (contract S1.3, work package WP4). |
| `eits_p10_dw_row_formatter_c3.v` | P10 streaming 2-word-window variant of eits_dw_row_formatter (C4 area cut). |
| `eits_p10_eng_xing.v` | eits_p10_eng_xing - engine / preprocess <-> DDR arbiter clients 2 and 3 crossing glue (P10 WP-GLUE, contract S3.1..S3.5, S2.3..S2.6, |
| `eits_p10_event_spool.v` | eits_p10_event_spool - P8-08 event header + DDR spool ring. |
| `eits_p10_fifo.v` | eits_p10_fifo - small synchronous FIFO used by the P10 DMA streams and the |
| `eits_p10_head_writer.v` | eits_p10_head_writer - Phase 12 head-record writer (RTL Plan P12-06 / P8-05b, Spec D.8, CR-P0-09). |
| `eits_p10_lif_exec.v` | eits_p10_lif_exec.v - P12-08 LIF executor integrating canonical LIF cluster |
| `eits_p10_lif_serial_join.v` | C3 M1B92 serialized LIF join, port-only. No child/RAM/numeric instance. |
| `eits_p10_lif_state_ddr.v` | eits_p10_lif_state_ddr - DDR-backed 64 x 960 x S16 LIF state store for P10 (0 BSRAM). |
| `eits_p10_lif_vector.v` | eits_p10_lif_vector - P10 timing/area variant of eits_lif_vector (RTL Plan Stage 2). |
| `eits_p10_mac_pe.v` | P10 variant of eits_mac_pe: instantiates eits_p10_dot16 with stage-qualified |
| `eits_p10_mean2_frontend.v` | eits_p10_mean2_frontend - P8-07 128-channel height-mean2 frontend. |
| `eits_p10_mean6x6_frontend.v` | eits_p10_mean6x6_frontend - P8-07 96-channel 6x6 mean frontend. |
| `eits_p10_mean_vector.v` | P10 Stage-2 area variant of eits_mean_vector (canonical C3 M1B60). |
| `eits_p10_node_exec.v` | eits_p10_node_exec - Phase 12 node executor (RTL Plan P12-05, Verification Plan VM-16, contract S3.3 / S4). |
| `eits_p10_nonconv_exec.v` | eits_p10_nonconv_exec - P12-07 generic non-conv executor behind the S1.7 nc_* |
| `eits_p10_nonconv_ext.v` | eits_p10_nonconv_ext.v - P12-07 executor extension for ADD, UP2X, and MEAN2. |
| `eits_p10_ocr_chunk_formatter.v` | P10 thin-row-bus variant of canonical eits_ocr_chunk_formatter. |
| `eits_p10_output_drain.v` | eits_p10_output_drain - P8-05 output head record + tile payload drain. |
| `eits_p10_output_store.v` | C3 M1B76 full 64-KiB output store: exactly 32 native DPB1024x16 units. |
| `eits_p10_output_store_core.v` | C3 M1B76 native output-store boundary. Inputs must be known binary after |
| `eits_p10_preprocess.v` | eits_p10_preprocess - P8-04 streaming preprocess/ROI engine. |
| `eits_p10_prog_store.v` | eits_p10_prog_store - 84 x 128-bit descriptor store + 84 x 128-bit parameter store. |
| `eits_p10_record_loader.v` | P10 CR-P0-05 record loader. |
| `eits_p10_regs_camr.v` | eits_p10_regs_camr - CAMR camera raw ring register block, ENGINE slot 0x240..0x27F (contract S5.3, S6.2, D-09/D-27/D-29). |
| `eits_p10_regs_ddrx.v` | eits_p10_regs_ddrx - DDRX DDR-path register block, ENGINE slot 0x300..0x33F (contract S5.3, D-34, D-22, D-20). |
| `eits_p10_regs_irqx.v` | eits_p10_regs_irqx - IRQX interrupt bring-up register block, ENGINE slot 0x340..0x37F (contract S5.3, S5.5, D-10, D-11). |
| `eits_p10_regs_outr.v` | eits_p10_regs_outr - OUTR output (head) ring register block, ENGINE slot 0x280..0x2BF (contract S5.3, Spec D.8). |
| `eits_p10_regs_traf.v` | eits_p10_regs_traf - TRAF traffic-light register block, ENGINE slot 0x2C0..0x2FF (contract S5.3, CR-P0-15, D-09). |
| `eits_p10_requant_lane.v` | eits_p10_requant_lane - P10 Stage-2 area/timing variant of eits_requant_lane. |
| `eits_p10_requant_lane_r2.v` | eits_p10_requant_lane_r2 - CR-P0-03 P10 RQ variant. |
| `eits_p10_rq_transaction_shim.v` | eits_p10_rq_transaction_shim - P10 Stage-2 area/timing variant of eits_rq_transaction_shim_guarded. |
| `eits_p10_rst_rep.v` | eits_p10_rst_rep - registered dma_clk reset replica tree of the P10 SoC glue (contract S2.3, rules R-RST-1..3, D-15). |
| `eits_p10_sequencer.v` | eits_p10_sequencer - P8-02 graph sequencer wrapper. |
| `eits_p10_shared_numeric_domain.v` | C3 M1B131/M1B133: one shared fixed numeric domain, source-aware prototype. |
| `eits_p10_sim_prim.v` | eits_p10_sim_prim - simulation-only models of the two Gowin BSRAM primitives that the P10 top closure needs |
| `eits_p10_source_hub_c3.v` | C3 M1B28: finite source transport owner, ONE full64DPB source pool. |
| `eits_p10_source_loader.v` | eits_p10_source_loader - Phase 12 source loader (RTL Plan P12-04, Verification |
| `eits_p10_source_loader_slot.v` | eits_p10_source_loader_slot - one lane-bound word-stream slot of |
| `eits_p10_source_vector_reader.v` | P10 thin-row-bus variant of canonical eits_source_vector_reader. |
| `eits_p10_spike_store.v` | P10 variant of canonical eits_spike_store / eits_spike_store_core (adds ENABLE_OBS, removes syn_keep XNOR tree). |
| `eits_p10_stem_row_formatter_c3.v` | P10 streaming 2-word-window variant of eits_stem_row_formatter (C4 area cut). |
| `eits_p10_tensor_writer.v` | eits_p10_tensor_writer - Phase 12 tensor writer (RTL Plan P12-06, contract S3.4 / S3.5 / S5.5). |
| `eits_p10_traffic.v` | eits_p10_traffic - P8-08 / P8-08b two-phase traffic-light safety core (CR-P0-15, Spec Q1). |
| `eits_p10_upsample2x.v` | eits_p10_upsample2x - P8-06 nearest 2x2 upsample. |
| `eits_p10_weight_bank.v` | P10 variant of canonical eits_weight_bank / eits_weight_bank_core / eits_weight_bank_core_guarded |
| `eits_p10_weight_loader.v` | eits_p10_weight_loader - Phase 12 weight loader (RTL Plan P12-03, Verification |
| `eits_p10_xfifo_a.v` | eits_p10_xfifo_a - asynchronous (dual-clock) Gray-pointer FIFO of the engine crossing (P10 WP-GLUE, contract S3.1 item 4/5, S3.3). |
| `eits_p10_xfifo_s.v` | eits_p10_xfifo_s - synchronous first-word-fall-through FIFO of the engine crossing (P10 WP-GLUE, contract S3.1 item 4, S3.3). |
