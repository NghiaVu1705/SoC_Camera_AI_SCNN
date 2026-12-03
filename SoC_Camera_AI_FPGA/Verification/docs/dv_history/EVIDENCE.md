# EVIDENCE — phiên RV (09/11/2026)

Log ngoài repo: `LOG=/tmp/eits_dv_20261109_231604` (tạo 2026-11-09 23:16:04 +07).
Mọi lệnh chạy tại `/Users/m1/Documents/EyeInTheSky_Next`. Toolchain: Verilator 5.050,
Icarus Verilog 13.0, Yosys 0.67+, GowinIDE (gw_sh, smoke rc=0). Không có: Vivado/xsim,
ModelSim, Quartus, `sby`.

| ID | Ngày giờ | Lệnh (nguyên văn) | Công cụ + version | SHA-256 input | Log | Trích output | Kết luận |
|---|---|---|---|---|---|---|---|
| E01 | 2026-11-09 23:17 | `python3 -B /tmp/eits_dv_20261109_231604/tools/rtl_inventory.py "$PWD" /tmp/eits_dv_20261109_231604/inventory` | Python 3.9 | RTL 40 file | `$LOG/logs/inventory_stdout.log`, `$LOG/inventory/` | `files 40 modules 50 textual instantiation points 60`; 13 generate; 25 gốc | PASS (khớp E02 review) |
| E02 | 2026-11-09 23:18 | `python3 -B /tmp/eits_dv_20261109_231604/tools/run_lint.py "$PWD" /tmp/eits_dv_20261109_231604` | Verilator 5.050, iverilog 13.0, Yosys 0.67+ | 40 RTL | `$LOG/logs/run_lint_stdout.log`, `$LOG/lint/` | `ALL -Wall warning codes: {'UNUSEDSIGNAL': 39, 'PINMISSING': 36, 'PINCONNECTEMPTY': 2}`; 22/25 sạch; 3 ngoại lệ đã biết | PASS (khớp E03 review) |
| E03 | 2026-11-09 23:18 | `zsh hardware/fpga/soc/sim/run_sim.sh $LOG/sim/run_sim_engine engine` | iverilog 13.0 | RTL dot16/mac_pe/requant_lane/compute_array | `$LOG/sim/run_sim_engine/`, `$LOG/logs/run_sim_engine.console.log` | `TB_ENGINE: PASS checks=13807 errors=0`; rc 0 | PASS (khớp E04) |
| E04 | 2026-11-09 23:18 | `zsh hardware/fpga/soc/sim/run_sim.sh $LOG/sim/run_sim_fw fw` | iverilog 13.0 | như trên | `$LOG/sim/run_sim_fw/`, `$LOG/logs/run_sim_fw.console.log` | `TB_ENGINE: PASS checks=27457 errors=0`; rc 0 | PASS (khớp E05) |
| E05 | 2026-11-09 23:18 | `zsh hardware/fpga/soc/sim/run_variant_sim.sh $LOG/sim/variant_requant requant` | iverilog 13.0 | requant_lane + biến thể AR4 | `$LOG/sim/variant_requant/` | `TB_REQUANT_AR4: PASS outputs=503194 ties=60280 mismatches=0`; rc 0 | PASS (khớp E06) |
| E06 | 2026-11-09 23:18 | `zsh hardware/fpga/soc/sim/run_variant_sim.sh $LOG/sim/variant_requant_ns requant_ns` | iverilog 13.0 | requant_lane + biến thể AR4_ns | `$LOG/sim/variant_requant_ns/` | `TB_REQUANT_AR4: PASS outputs=450106 ties=75714 mismatches=0`; rc 0 | PASS (khớp E07) |
| E07 | 2026-11-09 23:19 | Python SHA-256 8 file trong `configs/dev/scnn_numeric_packages_v1.json` | Python 3.9 | 8 RTL pin | `$LOG/logs/pins_verify.log` | 8/8 `MATCH` | PASS (khớp E08) |
| E08 | 2026-11-09 23:19 | `shasum -a 256 docs/Specification.md` | shasum | — | `$LOG/logs/pins_verify.log` | `47457709682b8c9fb9a1d535ddb6bb81520773e1e35a90366991b6f0c12aee51` | PASS (đúng spec sau sửa 09/11) |
| E09 | 2026-11-09 23:20 | `DYLD_LIBRARY_PATH=…/IDE/lib DYLD_FRAMEWORK_PATH=…/IDE/lib /Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE/bin/gw_sh $LOG/gowin/smoke.tcl` | gw_sh Tcl 8.6.4 | smoke.tcl | `$LOG/logs/gw_sh_smoke.log` | `EITS_GW_SH_SMOKE tcl=8.6.4`; `host=Darwin arm64`; rc 0 | PASS (khớp E21) |
| E10 | 2026-11-09 23:20 | `shasum -a 256 …/simlib/gw5a/prim_sim.v`; `grep -n -E '^\s*module (SP\|DPB)\b'` | shasum/grep | prim_sim.v | `$LOG/logs/gw_sh_smoke.log` + output phiên | SHA `7db6e9953af24f1233dbc8f58352a1673e91d01bb69656a16ae893a68089f85d`; `SP` 1094, `DPB` 2219 | PASS; chọn mô hình Q4 |

## Quy ước

Mỗi kiểm một dòng. Cột "Kết luận" chỉ PASS/FAIL/BLOCKED kèm lý do. Không suy diễn PASS lịch sử
thành PASS hiện tại; mọi PASS dưới đây là lệnh chạy trong phiên này. Log ngoài repo.

## Phase 2 — TB đơn vị lá số học (09/11/2026)

| ID | Ngày giờ | Lệnh (nguyên văn) | Công cụ + version | SHA-256 input | Log | Trích output | Kết luận |
|---|---|---|---|---|---|---|---|
| E11 | 2026-11-09 23:31 | `zsh hardware/fpga/tb/run_unit_tb.sh eits_requant_lane $LOG/tb/eits_requant_lane` | iverilog 13.0 | RTL requant + `scripts/requant_scalar_reference.py` | `$LOG/tb/eits_requant_lane/{run.log,gen.log}` | `TB_REQUANT: PASS checks=24031 errors=0` | PASS |
| E12 | 2026-11-09 23:31 | `zsh hardware/fpga/tb/run_unit_tb.sh eits_lif_lane $LOG/tb/eits_lif_lane` | iverilog 13.0 | RTL lif_lane + `scripts/lif_scalar_reference.py` | `$LOG/tb/eits_lif_lane/` | `TB_LIF: PASS checks=24121 errors=0` | PASS |
| E13 | 2026-11-09 23:31 | `zsh hardware/fpga/tb/run_unit_tb.sh eits_dot16 $LOG/tb/eits_dot16` | iverilog 13.0 | RTL dot16 | `$LOG/tb/eits_dot16/` | `TB_DOT16: PASS checks=5010 errors=0` (latency 5, stall) | PASS |
| E14 | 2026-11-09 23:31 | `zsh hardware/fpga/tb/run_unit_tb.sh eits_add_vector $LOG/tb/eits_add_vector` | iverilog 13.0 | RTL add_vector | `$LOG/tb/eits_add_vector/` | `TB_ADD: PASS checks=6006 errors=0` | PASS |
| E15 | 2026-11-09 23:31 | `zsh hardware/fpga/tb/run_unit_tb.sh eits_mean_vector $LOG/tb/eits_mean_vector` | iverilog 13.0 | RTL mean_vector | `$LOG/tb/eits_mean_vector/` | `TB_MEAN: PASS checks=134 errors=0` (codes 1..5, guards, credits) | PASS |
| E16 | 2026-11-09 23:34 | `zsh hardware/fpga/tb/run_unit_tb.sh eits_mac_pe $LOG/tb/eits_mac_pe` | iverilog 13.0 | RTL mac_pe + dot16 | `$LOG/tb/eits_mac_pe/` | `TB_MAC: PASS checks=48 errors=0` (2/7/65 blocks, overflow, sequence, tag) | PASS |
| E17 | 2026-11-09 23:34 | `zsh hardware/fpga/tb/run_unit_tb.sh eits_compute_array $LOG/tb/eits_compute_array` | iverilog 13.0 | RTL compute_array + mac_pe + dot16 + requant_lane | `$LOG/tb/eits_compute_array/` | `TB_ARRAY: PASS checks=3 errors=0` (12 MAC + 12 RQ lanes + forced coherence fault) | PASS |
| E18 | 2026-11-09 23:34 | `zsh hardware/fpga/tb/run_unit_tb.sh eits_lif_vector $LOG/tb/eits_lif_vector` | iverilog 13.0 | RTL lif_vector + lif_lane | `$LOG/tb/eits_lif_vector/` | `TB_LIFV: PASS checks=1201 errors=0` (+ forced tag mismatch) | PASS |
| E19 | 2026-11-09 23:34 | `zsh hardware/fpga/tb/run_unit_tb.sh eits_numeric_boundary $LOG/tb/eits_numeric_boundary` | iverilog 13.0 | RTL numeric_boundary + 4 leaves | `$LOG/tb/eits_numeric_boundary/` | `TB_NB: PASS checks=19 errors=0` | PASS |

Checkpoint Phase 2: **PASS** — 0 lệch oracle; biên S32/U24, shift 0..63, tràn, 65 khối, tiêm lỗi tag/valid (force) đã phủ.

## Phase 3 — Guard, transport, sở hữu (09/11/2026)

| ID | Ngày giờ | Lệnh (nguyên văn) | Công cụ + version | SHA-256 input | Log | Trích output | Kết luận |
|---|---|---|---|---|---|---|---|
| E20 | 2026-11-09 23:47 | `zsh hardware/fpga/tb/run_unit_tb.sh eits_rq_transaction_shim $LOG/tb/eits_rq_transaction_shim` | iverilog 13.0 | RTL shim legacy + guarded screen + guard | `$LOG/tb/eits_rq_transaction_shim/` | `TB_SHIM: PASS checks=21 errors=0` (context/request, credits ≤7, FIFO, codes 1–6, GG0/GG1, candidate under K) | PASS |
| E21 | 2026-11-09 23:50 | `zsh hardware/fpga/tb/run_unit_tb.sh eits_global_guard $LOG/tb/eits_global_guard` | iverilog 13.0 | RTL global_guard | `$LOG/tb/eits_global_guard/` | `TB_GUARD: PASS checks=10 errors=0` (parent>W>O>sticky, low slot, K combinational, F registered, gating) | PASS |
| E22 | 2026-11-09 23:58 | `zsh hardware/fpga/tb/run_unit_tb.sh eits_shared_numeric_domain $LOG/tb/eits_shared_numeric_domain` | iverilog 13.0 | RTL shared_numeric_domain + array + shim | `$LOG/tb/eits_shared_numeric_domain/` | `TB_SND: PASS checks=9 errors=0` (ACQUIRE/RELEASE, armed-drop fault, acquire-while-owned, wrong MAC ctx, guard F freeze, MAC pass-through) | PASS |
| E23 | 2026-11-10 00:02 | `zsh hardware/fpga/tb/run_unit_tb.sh eits_numeric_resource_scan $LOG/tb/eits_numeric_resource_scan` | iverilog 13.0 | RTL scan + full numeric child | `$LOG/tb/eits_numeric_resource_scan/` | `TB_SCAN: PASS checks=5536 errors=0`; captured ones=0, unknowns=3337/5534 (child reset-state payload/status); scan_out=0 after full shift | PASS (smoke; unknowns ghi nhận) |

Checkpoint Phase 3: **PASS** — A6.6, ma trận F/K, A5.4 kể cả lỗi khi ARMED, FIFO ≤ 2/credits ≤ 7 đã kiểm.

## Phase 4 — Kho (một phần, 10/11/2026)

| ID | Ngày giờ | Lệnh (nguyên văn) | Công cụ + version | SHA-256 input | Log | Trích output | Kết luận |
|---|---|---|---|---|---|---|---|
| E24 | 2026-11-10 00:07 | `zsh hardware/fpga/tb/run_unit_tb.sh eits_source_pool $LOG/tb/eits_source_pool` | iverilog 13.0 + `gw5a/prim_sim.v` SHA `7db6e995…f85d` | RTL source_pool | `$LOG/tb/eits_source_pool/` | `TB_POOL: PASS checks=9 errors=0` (2 arena, byte-enable, mode disable) | PASS |
| E25 | 2026-11-10 00:13 | `zsh hardware/fpga/tb/run_unit_tb.sh eits_weight_bank $LOG/tb/eits_weight_bank` | iverilog 13.0 + prim_sim.v | RTL weight_bank_core_guarded GG=1 | `$LOG/tb/eits_weight_bank/` | `TB_WB: PASS checks=58 errors=0 (GG=1)` (LOAD 48 words, COMPUTE, READ, RELEASE, errors 2/4/5, ABORT, guard F) | PASS |
| E26 | 2026-11-10 00:14 | `iverilog -g2012 -Wall -s tb_eits_weight_bank -Ptb_eits_weight_bank.GG=0 … && vvp -n tb.vvp` | iverilog 13.0 + prim_sim.v | RTL weight_bank_core_guarded GG=0 | `$LOG/tb/eits_weight_bank_gg0/` | `TB_WB: PASS checks=57 errors=0 (GG=0)` | PASS |

Phase 4 checkpoint: **PARTIAL** — source_pool và weight_bank đã PASS ở GG=0/GG=1; TB cho
`lif_state_store`, `output_store`, `spike_store` chưa viết (xem HANDOFF).

## Phase 4b — ba kho còn lại (10/11/2026)

| ID | Ngày giờ | Lệnh (nguyên văn) | Công cụ + version | SHA-256 input | Log | Trích output | Kết luận |
|---|---|---|---|---|---|---|---|
| E27 | 2026-11-10 07:52 | `zsh hardware/fpga/tb/run_unit_tb.sh eits_lif_state_store $LOG/tb/eits_lif_state_store` | iverilog 13.0 + `gw5a/prim_sim.v` SHA `7db6e995…f85d` | RTL `eits_lif_state_store.v` `07b20216…793b`; TB `e09cc958…f44d` | `$LOG/tb/eits_lif_state_store/` | `TB_LIF: PASS checks=230869 errors=0 (GG=0 LEGACY=0)` | PASS |
| E28 | 2026-11-10 07:52 | `TB_PDEFS="-Ptb_eits_lif_state_store.GG=1" zsh hardware/fpga/tb/run_unit_tb.sh eits_lif_state_store $LOG/tb/eits_lif_state_store_gg1` | iverilog 13.0 + prim_sim.v | như E27 | `$LOG/tb/eits_lif_state_store_gg1/` | `TB_LIF: PASS checks=230897 errors=0 (GG=1 LEGACY=0)` | PASS |
| E29 | 2026-11-10 07:52 | `TB_PDEFS="-Ptb_eits_lif_state_store.LEGACY=1" zsh hardware/fpga/tb/run_unit_tb.sh eits_lif_state_store $LOG/tb/eits_lif_state_store_legacy` | iverilog 13.0 + prim_sim.v | như E27 | `$LOG/tb/eits_lif_state_store_legacy/` | `TB_LIF: PASS checks=230869 errors=0 (GG=0 LEGACY=1)` | PASS |
| E30 | 2026-11-10 07:52 | `zsh hardware/fpga/tb/run_unit_tb.sh eits_output_store $LOG/tb/eits_output_store` | iverilog 13.0 + prim_sim.v | RTL wrapper `5d1589ad…e6d5`, core `4d13c24f…9bfc`; TB `9277f1c2…01b1` | `$LOG/tb/eits_output_store/` | `TB_OST: PASS checks=454 errors=0 (GG=0)` | PASS |
| E31 | 2026-11-10 07:52 | `TB_PDEFS="-Ptb_eits_output_store.GG=1" zsh hardware/fpga/tb/run_unit_tb.sh eits_output_store $LOG/tb/eits_output_store_gg1` | iverilog 13.0 + prim_sim.v | như E30 | `$LOG/tb/eits_output_store_gg1/` | `TB_OST: PASS checks=468 errors=0 (GG=1)` | PASS |
| E32 | 2026-11-10 07:52 | `zsh hardware/fpga/tb/run_unit_tb.sh eits_spike_store $LOG/tb/eits_spike_store` | iverilog 13.0 + prim_sim.v | RTL wrapper `f77d7cb8…5aef`, core `fd7fe67f…8b68`; TB `096f8005…1d3f` | `$LOG/tb/eits_spike_store/` | `TB_SPK: PASS checks=55803 errors=0 (GG=0)` | PASS |
| E33 | 2026-11-10 07:52 | `TB_PDEFS="-Ptb_eits_spike_store.GG=1" zsh hardware/fpga/tb/run_unit_tb.sh eits_spike_store $LOG/tb/eits_spike_store_gg1` | iverilog 13.0 + prim_sim.v | như E32 | `$LOG/tb/eits_spike_store_gg1/` | `TB_SPK: PASS checks=55810 errors=0 (GG=1)` | PASS |

Phase 4 checkpoint: **PASS** — 5 kho (source_pool, weight_bank, lif_state_store, output_store, spike_store)
đã PASS ở GG=0/GG=1 (legacy wrapper kiểm riêng cho lif).

## Phase 5 — Đường nguồn (10/11/2026)

| ID | Ngày giờ | Lệnh (nguyên văn) | Công cụ + version | SHA-256 input | Log | Trích output | Kết luận |
|---|---|---|---|---|---|---|---|
| E34 | 2026-11-10 08:20 | `zsh hardware/fpga/tb/run_unit_tb.sh eits_source_vector_reader $LOG/tb/eits_source_vector_reader` | iverilog 13.0 + prim_sim.v | TB `7bfddd8a…b5d5`, RTL reader `f4eb048b…7e19` | `$LOG/tb/eits_source_vector_reader/` | `TB_RDR: PASS checks=253 errors=0` | PASS |
| E35 | 2026-11-10 08:20 | `zsh hardware/fpga/tb/run_unit_tb.sh eits_stem_row_formatter $LOG/tb/eits_stem_row_formatter` | iverilog 13.0 + prim_sim.v | RTL stem `5366e360…9742` + pool `04f8a9a0…2ac6`; TB `65bfb22d…ec1a` | `$LOG/tb/eits_stem_row_formatter/` | `TB_STEM: PASS checks=7307 errors=0` | PASS |
| E36 | 2026-11-10 08:20 | `zsh hardware/fpga/tb/run_unit_tb.sh eits_dw_row_formatter $LOG/tb/eits_dw_row_formatter` | iverilog 13.0 + prim_sim.v | RTL DW `9e1d1d85…0caf` + pool; TB `53aeccdc…af2a` | `$LOG/tb/eits_dw_row_formatter/` | `TB_DW: PASS checks=784 errors=0` | PASS |
| E37 | 2026-11-10 08:20 | `zsh hardware/fpga/tb/run_unit_tb.sh eits_ocr_chunk_formatter $LOG/tb/eits_ocr_chunk_formatter` | iverilog 13.0 + prim_sim.v | RTL OCR `1138b342…d0d4` + pool; TB `9975fe6e…b664` | `$LOG/tb/eits_ocr_chunk_formatter/` | `TB_OCR: PASS checks=679 errors=0` | PASS |
| E38 | 2026-11-10 08:20 | `zsh hardware/fpga/tb/run_unit_tb.sh eits_source_hub $LOG/tb/eits_source_hub` | iverilog 13.0 + prim_sim.v | RTL hub `3a7c0af4…8353` + pool + 4 client cores; TB `20c2bfdb…3c27` | `$LOG/tb/eits_source_hub/` | `TB_HUB: PASS checks=191 errors=0` | PASS |

Phase 5 checkpoint: **PASS** — reader/formatter cores + wrapper, BIND/START/DRAIN/RELEASE, BIND shape, một pool.

## Phase 7 — sửa GAP ledger mean96 (10/11/2026)

| ID | Ngày giờ | Lệnh (nguyên văn) | Công cụ + version | SHA-256 input | Log | Trích output | Kết luận |
|---|---|---|---|---|---|---|---|
| E39 | 2026-11-10 08:45 | `yosys -p 'read_verilog -sv hardware/fpga/rtl/eits_mean96_authority_ledger.v; hierarchy -check; check'` | Yosys 0.67+post | `eits_mean96_authority_ledger.v` sau sửa, SHA `0b34675a…4567e` | output phiên | `Found and reported 0 problems`; `End of script` | PASS |
| E39b | 2026-11-10 08:45 | `iverilog -g2012 -Wall -Wno-timescale -tnull hardware/fpga/rtl/eits_mean96_authority_ledger.v`; `verilator --lint-only -Wall --top-module eits_mean96_authority_ledger …` | iverilog 13.0, Verilator 5.050 | như trên | output phiên | iverilog rc 0; Verilator 33 warning (đúng baseline) | PASS |
| E39c | 2026-11-10 08:46 | Python SHA-256 theo `configs/dev/scnn_numeric_packages_v1.json` | Python 3.9 | 8 RTL ghim | output phiên | 8/8 `MATCH` | PASS |

## Phase 6 — ledger fail-closed (10/11/2026)

| ID | Ngày giờ | Lệnh (nguyên văn) | Công cụ + version | SHA-256 input | Log | Trích output | Kết luận |
|---|---|---|---|---|---|---|---|
| E40 | 2026-11-10 09:05 | `zsh hardware/fpga/tb/run_unit_tb.sh eits_mean96_authority_ledger $LOG/tb/eits_mean96_authority_ledger` | iverilog 13.0 | RTL ledger `0b34675a…4567e`; TB `84128d2a…9180` | `$LOG/tb/eits_mean96_authority_ledger/` | `TB_LEDGER: PASS checks=21 errors=0` | PASS |
