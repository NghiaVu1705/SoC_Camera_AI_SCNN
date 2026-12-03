# PHASE 0 — Gate + baseline (09/11/2026)

Log ngoài repo: `/tmp/eits_dv_20261109_231604/` (`$LOG`). Mọi lệnh chạy tại gốc repo
`/Users/m1/Documents/EyeInTheSky_Next`.

## Đã đọc

`HARD_RULES.md` (đủ), `AGENTS.md`, `reports/rtl_spec_review_20261109/{REVIEW,SPEC_DELTA,EVIDENCE,FIXES}.md`,
`docs/Specification.md` đúng các khoảng §4 (7–30, 153–341, 343–680, 682–845, 847–1047,
1107–1121, 1194–1212, 1454–1460); không đọc từ dòng 1462. Danh sách RTL, 18 oracle
`scripts/*_reference.py`, `software/ml/integer_ops.py` (tham chiếu khi viết TB).
Không mở vùng cấm.

## Kết quả baseline (so với review 09/11)

| Mục | Lệnh (nguyên văn, rút gọn) | Output | So review | Kết luận |
|---|---|---|---|---|
| Inventory | `python3 -B $LOG/tools/rtl_inventory.py "$PWD" $LOG/inventory` | `files 40 modules 50 textual instantiation points 60`; 13 trong generate; 25 gốc | E02 trùng | PASS |
| Lint/elaboration 25 gốc | `python3 -B $LOG/tools/run_lint.py "$PWD" $LOG` | `ALL -Wall warning codes: {'UNUSEDSIGNAL': 39, 'PINMISSING': 36, 'PINCONNECTEMPTY': 2}`; 3 ngoại lệ đã biết | E03 trùng | PASS |
| Sim engine | `zsh hardware/fpga/soc/sim/run_sim.sh $LOG/sim/run_sim_engine engine` | `TB_ENGINE: PASS checks=13807 errors=0` | E04 trùng | PASS |
| Sim firmware | `... run_sim_fw fw` | `TB_ENGINE: PASS checks=27457 errors=0` | E05 trùng | PASS |
| Requant AR4 | `zsh hardware/fpga/soc/sim/run_variant_sim.sh $LOG/sim/variant_requant requant` | `TB_REQUANT_AR4: PASS outputs=503194 ties=60280 mismatches=0` | E06 trùng | PASS |
| Requant AR4_ns | `... variant_requant_ns requant_ns` | `TB_REQUANT_AR4: PASS outputs=450106 ties=75714 mismatches=0` | E07 trùng | PASS |
| 8 pin SHA | Python đọc `configs/dev/scnn_numeric_packages_v1.json`, băm file | 8/8 MATCH | E08 trùng | PASS |
| Spec SHA | `shasum -a 256 docs/Specification.md` | `47457709682b8c9fb9a1d535ddb6bb81520773e1e35a90366991b6f0c12aee51` | đúng E17 | PASS |
| Gowin smoke | `DYLD_LIBRARY_PATH=…/IDE/lib DYLD_FRAMEWORK_PATH=…/IDE/lib …/bin/gw_sh $LOG/gowin/smoke.tcl` | `EITS_GW_SH_SMOKE tcl=8.6.4`, `host=Darwin arm64`, rc 0 | E21 trùng | PASS |
| Mô hình DPB/SP | `shasum -a 256 .../simlib/gw5a/prim_sim.v`; `grep -n module SP\|DPB` | SHA `7db6e995…f85d`; `SP` dòng 1094, `DPB` dòng 2219 | E21 trùng | PASS |

## Lựa chọn Q4 (mô hình DPB/SP)

Dùng **`/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE/simlib/gw5a/prim_sim.v`**,
pin SHA-256 `7db6e9953af24f1233dbc8f58352a1673e91d01bb69656a16ae893a68089f85d`.
Header: `Copyright (C) 2014-2026 Gowin Semiconductor ... All rights reserved`, version 1.9.11.
File nằm trong bản cài GowinIDE, dùng cục bộ cho mô phỏng trong môi trường đã cài; không chép
vào repo, không phát hành lại. Nếu owner kết luận điều khoản license không cho phép mục đích này
→ chuyển sang mô hình hành vi được owner duyệt (bottleneck). Đây là lựa chọn Phase 0, sẽ ghi lại
trong mỗi evidence dùng mô hình.

## Kết luận

Checkpoint Phase 0 **PASS**. Được phép tự chuyển Phase 1.
