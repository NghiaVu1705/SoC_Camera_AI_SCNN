# DV_STATUS — P10 verification session

Owner: DV phiên Chip-Design. Phạm vi sở hữu: `Verification/**` + file này.
Không sửa `src/**`, `firmware/**`, `impl/**`, `Documents/**`, lịch sử
`Verification/docs/dv_history/**`, các `Verification/results/run_*` cũ.
Không chạy synthesis/P&R/bitstream/flash.

## Phase 0 — Baseline (2026-11-10) — DONE

| Việc | Lệnh | Kết quả | Bằng chứng |
|---|---|---|---|
| Unit regression | `EITS_DV_OUT=/tmp/eits_dv_phase0_unit bin/eits_dv unit` | **31/31 PASS, 0 fail, 23.617.558 check** | `results/run_20261110_184147_unit/unit/unit_summary.txt` |
| Coverage module (closure) | `EITS_DV_OUT=/tmp/eits_dv_phase0_cov bin/eits_dv coverage` | 50 module, **39 phủ (C=25, G=14), 11 chưa phủ**; danh sách 11 trùng kế hoạch | `results/run_20261110_184239_coverage/unit/module_coverage.txt` |
| Pin SHA | `EITS_DV_OUT=/tmp/eits_dv_phase0_pins bin/eits_dv pins` | 8/8 MATCH, 40/40 canonical MATCH, `prim_sim.v` MATCH | `results/run_20261110_184233_pins/pins/pins.txt` |
| Lint | `EITS_DV_OUT=/tmp/eits_dv_phase0_lint bin/eits_dv lint` | Verilator sạch 22/25, Yosys rc0 25/25, `check` 0 vấn đề | `results/run_20261110_184233_lint/lint/` |
| Toolchain | `which iverilog vvp verilator yosys python3 cc make` | iverilog 13.0, Verilator 5.050, Yosys 0.67+post, Python 3.9, cc, make | log phiên |

Bảng 50 module baseline: xem `VERIFICATION_STATUS.md` §2 và
`results/run_20261110_184239_coverage/unit/module_coverage.txt`.

## Phase 1 — TB độc lập — DONE (với các giới hạn ghi ở §1.3)

### 1.1 Kết quả chạy cuối

| Lệnh | Kết quả | Bằng chứng |
|---|---|---|
| `EITS_DV_OUT=/tmp/eits_dv_final2_unit bin/eits_dv unit` | **46/46 PASS, 0 fail, 23.763.846 check** (+146.288 so baseline) | `results/run_20261110_190947_unit/unit/unit_summary.txt` |
| `EITS_DV_OUT=/tmp/eits_dv_final_cov bin/eits_dv coverage` | **50/50 module phủ (C=36, G=14), uncovered=0** | `results/run_20261110_190407_coverage/unit/module_coverage.txt` |
| `EITS_DV_OUT=/tmp/eits_dv_final_pins bin/eits_dv pins` | 8/8 + 40/40 + prim_sim MATCH | `results/run_20261110_190407_pins/` |
| `EITS_DV_OUT=/tmp/eits_dv_final_lint bin/eits_dv lint` | Verilator sạch 22/25, Yosys 25/25 rc0, 0 `check` | `results/run_20261110_190420_lint/` |
| `EITS_DV_OUT=/tmp/eits_dv_final_pack bin/eits_dv packing` | **743 check, 0 lỗi**: ROWS192/PARAM_G12/LIF_CFG2944 bit-exact, SHA manifest từng lớp | `results/run_20261110_190407_packing/packing/packing.txt` |
| `EITS_DV_OUT=/tmp/eits_dv_final_pre bin/eits_dv preproc` | **21 check, 0 lỗi** reference self-test | `results/run_20261110_190408_preproc/preproc/preproc.txt` |
| `EITS_DV_OUT=/tmp/eits_dv_final_var2 bin/eits_dv variants` | Verilator rc0 (3 warning mỗi biến thể là giới hạn NS đã biết), Yosys rc0 | `results/run_20261110_190418_variants/` |
| `EITS_DV_OUT=/tmp/eits_dv_final_tblint bin/eits_dv tblint` | **13/13 TB P10 lint 0 error** (Verilator --timing; warning nhiều ở TB sinh tự động, không có error) | `results/run_20261110_190930_tblint/` |

### 1.2 TB mới và số check

| Module | TB | Check | Trạng thái |
|---|---|---:|---|
| `eits_conv_tile_controller` | `unit/eits_conv_tile_controller/` | 5 | **SMOKE**: reset, lỗi cmd→code 1, lỗi plan→code 4, F/K gating. **Chưa** 18 pha/4 profile/RQ 0..7 |
| `eits_conv_parent_adapter` | `unit/eits_conv_parent_adapter/` | 5 | **SMOKE**: reset, proof-only→code 1, release→code 6, F/K gating. **Chưa** 4 pha/PROOF 2549 bit/T·K≤1024 |
| `eits_add_pair_controller` | `unit/...` (smoke) + `p10/tb_p10_add_pair` | **2.715** | **FULL (p10)**: 1962-bit config, 128 pair, 7 slot×780 bit, 2 source half + 2 RQ/pair, 128 write, clamp/tag/pixel/done, 0 fault. Unit smoke 5 check giữ làm admission test. |
| `eits_mean96_service_frontend` | `unit/eits_mean96_service_frontend/` | **1.259** | **FULL**: 8 nhóm×36 pixel, 432 dense, 288 mean-in, 8 mean-out, 96 store, publish/done/release/result, Result record khớp từng trường; 3 lỗi Begin/Cert |
| `eits_mean96_adapter` | `unit/eits_mean96_adapter/` | 117 | **PARTIAL**: 5/10 stage (BEGIN..MEAN) + lỗi authority code 4 + lỗi pool code 3; STORE..RESULT cần mô hình hub-native (xem §1.3) |
| `eits_lif_serial_join_guarded_screen` | `unit/.../` | 37.236 | Pass-through screen↔child, mọi output mỗi chu kỳ, F/K/F+K/recovery |
| `eits_lif_state_store_guarded_screen` | `unit/.../` | 16.692 | như trên |
| `eits_output_store_guarded_screen` | `unit/.../` | 27.927 | như trên |
| `eits_source_hub_guarded_screen` | `unit/.../` | 20.865 | như trên (hết 36 PINMISSING ở mức biên dịch TB) |
| `eits_spike_store_guarded_screen` | `unit/.../` | 19.581 | như trên |
| `eits_weight_bank_guarded_screen` | `unit/.../` | 22.149 | như trên |
| `eits_dot16_ns` STALLS=0/1 | `unit/eits_dot16_ns/` | 195 / 6 | **Bit-exact** với mô hình 16 tích; STALLS=1 là **giới hạn đã biết** (bỏ out_ready, không giữ kết quả) |
| `eits_requant_ar4_ns` STALLS=0/1 | `unit/eits_requant_ar4_ns/` | 241 / 5 | **Bit-exact** RNE 0..55/56..63, ReLU, S32 overflow; STALLS=1 giới hạn đã biết |

Tổng 11 module từng trống nay có TB. Coverage closure 50/50 (C=36, G=14);
đây là **module coverage theo closure**, không phải line/toggle coverage.

### 1.3 Giới hạn phải nói thẳng

1. **2 controller lớn còn smoke**: `conv_tile_controller` (18 pha, 4 profile,
   RQ 0..7) và `conv_parent_adapter` (4 pha, PROOF 2549 bit, T·K≤1024) **chưa
   có** luồng hợp lệ đầy đủ. `add_pair_controller` **đã full 2.715 check**
   (`p10/tb_p10_add_pair`, 128 pair, 7 slot, 2 source + 2 RQ/pair).
   TB smoke hiện chứng minh reset, mã lỗi admission, F/K gating. Lý do phần còn
   lại: cần COMMAND/PROOF đầy đủ; tự bịa vector sẽ không độc lập.
2. **mean96_adapter dừng ở stage MEAN**. Đường STORE/PUBLICATION/DONE/RELEASE/
   RESULT cần mô hình `hub_raw_native`/`hub_actual_native` của source hub thật;
   TB chỉ có mô hình đơn giản và RTL báo `previous_bad` khi store. Đây là phụ
   thuộc tích hợp (Phase 4), không phải lỗi RTL đã chứng minh.
3. **6 screen TB là pass-through equivalence** (screen vs direct child), không
   lặp lại kiểm ngữ nghĩa của module nền; ngữ nghĩa nền do TB_LIFJOIN/TB_LIF/
   TB_OST/TB_SPK/TB_HUB/TB_WB đã có.
4. **Biến thể `_ns` STALLS=1** là giới hạn đã biết: biến thể bỏ `out_ready`,
   không giữ kết quả khi bị chặn; TB khẳng định đúng hành vi mất dữ liệu này và
   không dùng cho G1.
5. **Preprocess**: chưa có RTL; `oracle/preprocess_ref.py` chỉ là mô hình tham
   chiếu (Q0.8, RNE một lần, pad 128, gray, homography Q16.16) + self-test 21
   check. Hình học letterbox coarse (gốc crop/scale) nằm ngoài văn bản đặc tả đã
   đóng băng và không có contract meta trong project → **chưa thể bit-exact RTL
   signoff**.
6. **Golden `hw_handoff_v1` không có** (chỉ `golden_manifest.json`). P9-03/VI-09
   **BLOCKED**; không tạo golden từ RTL.
7. `soc` (V2 quick/camera/video) không chạy lại trong Phase 1; số liệu cũ giữ
   nguyên trong `results/run_20261110_162111_all/`.

### 1.4 Script/tool đã thêm

- `bin/eits_dv`: thêm `packing`, `preproc`, `variants`; `unit` nay 46 lượt;
  `coverage` chấp nhận uncovered=0; `all` gồm packing/preproc.
- `unit/run_unit_tb.sh`: thêm closure cho 2 biến thể, 6 screen, 5 controller.
- `analysis/gen_screen_tb.py`, `analysis/gen_controller_smoke_tb.py`: sinh TB
  có kiểm, ghi lại để tái tạo.
- `analysis/lint_p10_tbs.sh` (lệnh `tblint`): Verilator `--timing` cho 13 TB P10.
- `oracle/check_packing.py`, `oracle/preprocess_ref.py`: kiểm bit-exact gói
  trọng số và mô hình preprocess.

## Phase 2 — ABI/DMA/IRQ (P8-01_READY, P8-03_READY) — DONE một phần

RTL báo `P8-01_READY` + `P8-03_READY` lúc 18:5x; DV viết TB độc lập trong
`Verification/p10/` (không dùng TB của RTL agent trong `src/rtl_p10/tb/`).

| TB | Lệnh | Kết quả | Bằng chứng |
|---|---|---|---|
| `tb_p10_abi` | `bin/eits_dv p10` | **517 check, 0 lỗi** (gồm APB host-load CR-P0-01) | `results/run_20261110_194250_p10/` |
| `tb_p10_ddr` | `bin/eits_dv p10` | **200.632 check, 0 lỗi, 100.001 cycle** | như trên |
| `tb_p10_drain` | `bin/eits_dv p10` | **72 check, 0 lỗi** | như trên |
| `tb_p10_seq` | `bin/eits_dv p10` | **14 check, 0 lỗi** | như trên |
| `tb_p10_add_gen` | `bin/eits_dv p10` | **134 check, 0 lỗi** (CR-P0-03 r2) | như trên |
| `tb_p10_up2x` | `bin/eits_dv p10` | **326 check, 0 lỗi** | như trên |
| `tb_p10_mean6` | `bin/eits_dv p10` | **132 check, 0 lỗi** | như trên |
| `tb_p10_mean2` | `bin/eits_dv p10` | **6.604 check, 0 lỗi** | như trên |
| `tb_p10_traffic` | `bin/eits_dv p10` | **149 check, 0 lỗi** | như trên |
| `tb_p10_event` | `bin/eits_dv p10` | **299 check, 0 lỗi** | như trên |
| `tb_p10_add_pair` | `bin/eits_dv p10` | **2.715 check, 0 lỗi**: full 128 pair, 7 slot, 3 nguồn, 2 RQ/pair | `results/run_20261110_200124_p10/` |
| lint 11 TB | `bin/eits_dv p10lint` | **0 error** (Verilator --timing) | `results/run_20261110_200138_p10lint/` |
| P10 module map | `bin/eits_dv p10cov` | **17/18 covered + 1 waiver (top), preprocess absent** | `results/run_20261110_194328_p10cov/` |

Nội dung ABI đã kiểm:
- ID/VERSION/CAPS/CLK, PROG_COUNT/PARAM_COUNT reset 84 và clamp 1..84,
  PROG_BASE/PARAM_BASE readback, WATCHDOG 4096, IRQ_MASK 0xFF.
- CRC-8 engine với 4 vector và mô hình bit-serial độc lập (poly 0x07, init 0xFF).
- 84×16 B parameter table: 83 mục chưa `param_all_valid`, 84 mục thì
  `OWNER_STATUS.PARAM_VALID=1`.
- Descriptor: K−1 field 0/1/31/63 → K=1/2/32/64; node/layer/op/profile/flags/
  arena/C/H/W/G/tile/param_idx/parameter words; scoreboard done; cur_node.
- CRC sai → FAULT 0x03, source=2, type=0, slot=0; C=0 → 0x02; không tiến triển
  → watchdog 0x04; PLIC source 5/10, W1C, mask.
- DMA: len theo beat 256 bit, 32 B alignment, 32-bit addr, `next_idx` chaining,
  unaligned/zero-len error; AHB64 64/32-bit uncached, byte/halfword/misaligned
  ERROR, 32-bit address window.
- 100.001 cycle mixed load: display reads + DMA reads + CPU 64-bit accesses
  đồng thời; credit DMA ≤8 mỗi chu kỳ, credit trả về 8, display/DMA/CPU đều
  tiến triển, dữ liệu byte-mask khớp bộ nhớ.

**Chưa làm / giới hạn Phase 2:**
- Chưa quét riêng tải 50/75/95%: stress chạy ở mức bão hoà (3 client đồng thời),
  không phải 3 điểm tải rời. Cần thêm 3 cấu hình để khớp VM-02.
- Chưa kiểm memory map/tensor A/B/cửa sổ 64 KiB ở mức RTL P10 (chưa có module
  preprocess/DMA-to-tensor trong `rtl_p10`); packing chỉ kiểm weight.
- Chưa kiểm event header 32 B/COBS+CRC-32/UDP/SD (P8-08 có RTL `traffic`/`spool`
  nhưng DV độc lập chưa viết; RTL agent có TB riêng).
- Chưa kiểm BULK256/LEGACY32 ở mức P10; `packing` chỉ kiểm định dạng tệp.

## Phase 3 — Output/sequencer (P8-02_READY) — DONE một phần

- `tb_p10_drain` (72 check): head 32 B đúng magic/version/model/frame/node/
  dtype/flags/C/H/W/byte_len/payload addr; payload ≤6144 B, bội 32 B; CRC-32
  Ethernet reflected tính độc lập bitwise; payload ghi trước head; ring
  8192 B, ACK/free_bytes; backpressure `wr_ready` 2/3; overflow/oversize/
  zero-length → fault 0x08; phục hồi sau reset.
- `tb_p10_seq` (14 check): LOAD→LOADED→COMPUTE (dispatch bị giữ khi
  `weight_valid=0`), `wload_layer/row_base/rows/param_idx` đúng, JOB_DONE bị
  giữ khi `output_retired=0`, done IRQ sau khi retire, `wload_error` → fault 0x09.
- **Chưa làm**: 1 slice job end-to-end (cần top đầy đủ), output drain nối
  sequencer trong top, credit/fault/reset/watchdog cấp job.

### Phase 2/3 bổ sung — CR-P0-01/03 và P8-06/07/08 (10/11/2026)

- **CR-P0-01 APB host-load (DONE RTL):** `tb_p10_abi` giờ nạp **84 descriptor +
  84 param** qua `HOST_IDX/HOST_DATA` (4 word/128 bit), đọc lại qua store,
  kiểm CRC từng descriptor, auto_inc wrap 83→0, `HOST_STAT` written_count=168,
  lỗi index 84, flush partial, host soft reset. Tổng **517 check**.
- **CR-P0-03 RQ r2 (DONE RTL):** `eits_p10_add_gen` dùng
  `eits_p10_requant_lane_r2` (latency 6, same numeric); TB ADD_GEN **134 check**
  phủ C=24/48/128 (2/4/11 beat), mask 0x0FF nhóm cuối, clamp ±128/127, shift
  56/63, backpressure.
- **P8-06/07/08 TB độc lập:** UP2X 326; mean6×6 132 (96 kênh/36 mẫu);
  mean2 6.604 (128 kênh/2 mẫu, mask nhóm cuối); traffic 149 (hai pha, xung đột,
  ACK timeout/stale/all-red/fault_clear); event spool 299 (header 32 B, CRC16,
  payload, commit/seq, ack/wrap/overflow 0x08).
- **P10 module coverage:** 18 module hiện có, **17 covered (D/G) + 1 waiver**
  (`eits_engine_top_full` — chờ TOP_READY), `eits_p10_preprocess` **absent**
  (CR-P0-02 PENDING) → P8-04/B/VI-09 vẫn BLOCKED.
- **ADD_PAIR FULL (PASS):** `tb_p10_add_pair` dùng config 1962 bit hợp lệ
  (C=32, 24×40, plane 960, 128 pair, mask 0xFFF, refs 0x7F, tag base 0x1000),
  chạy 7 slot × 780 bit, 2 source half + 2 RQ/pair, 256 source req/rsp,
  256 RQ req/rsp, 128 write. Kiểm từng write value (clamp S8), tag, local/
  global pixel, lease/job/corr/descriptor/context/destination, `pairs_used≤7`,
  done_pairs/useful_bytes=128/1536, 0 fault. **2.715 check, 0 lỗi.**
- **Còn lại:** `conv_tile_controller` và `conv_parent_adapter` vẫn smoke 5
  check; `mean96_adapter` vẫn 5/10 stage (cần hub-native thật); `tb_p10_abi`
  dùng host window APB nhưng job path vẫn dùng descriptor nội bộ (không có
  DMA host path đầy đủ).

## Phase 4–5 — BLOCKED

RTL hiện có `P8-01/02/03_READY`, P8-06/07/08 RTL+TB (RTL agent), P8-04
preprocess **NOT STARTED**, top `eits_engine_top_full` mới là skeleton 1-slice,
`eits_soc_top_p10` chưa có, **không có `TOP_READY`**. Golden `hw_handoff_v1`
không có. Vì vậy VI-07..VI-10, 4 graph, golden từng node, G1/G2/G3 và signoff
vẫn **BLOCKED**; không chạy synthesis/P&R/bitstream.

## Phase 2–5 — trạng thái tổng hợp

| Phase | Điều kiện vào | Trạng thái |
|---|---|---|
| 2 ABI/DMA/IRQ/memory | `src/rtl_p10/` + `P8-01_READY`/`P8-03_READY` | **DONE một phần** — xem §Phase 2 |
| 3 Output/sequencer | `P8-02_READY` | **DONE một phần** — drain + sequencer PASS; 1-slice end-to-end chưa |
| 4 Top integration (VI-07..VI-10) | `TOP_READY` | **BLOCKED** — RTL mới báo P8-02/06/07/08, **chưa có TOP_READY**; golden cũng thiếu |
| 5 Signoff | Phase 2–4 xong | **BLOCKED** |

Kiểm tra: `ls src/rtl_p10` → tồn tại (19 file RTL + `tb/` + `syn/`); `worklogs/RTL_STATUS.md`
17.2 KB, có `P8-01_READY`, `P8-03_READY`, `P8-02_READY`, P8-06/07/08 DONE; **không có `TOP_READY`**.
`grep -n TOP_READY worklogs/RTL_STATUS.md` chỉ thấy câu "before TOP_READY".

## Issue RTL

Chưa có lỗi RTL mới được chứng minh trong Phase 0–3. Ba lỗi ban đầu của TB P10
(034 width `make_desc`, thiếu một nhịp chờ AHB, mô hình `wload_error` tự xoá)
đều là lỗi TB, đã sửa trong `Verification/p10/`; không sửa RTL. Các cảnh báo lint đã biết
vẫn tái hiện (`mean96_adapter` 8, `mean96_authority_ledger` 33,
`source_hub_guarded_screen` 36 PINMISSING). Không sửa RTL.

## Checkpoint

- CP-0 (baseline): DONE — 31/31 PASS, 23.617.558 check; 11 module trống.
- CP-1 (Phase 1): DONE với giới hạn §1.3 — 46/46 PASS, 23.763.846 check;
  50/50 module có TB; packing 743 check; preprocess reference 21 check.
- CP-2 (Phase 2 ABI/DMA): DONE một phần — ABI 517 (host APB), DDR 200.632/100.001 cycle.
- CP-3 (Phase 3 output/sequencer): DONE một phần — drain 72, seq 14; P8-06/07/08
  TB độc lập 134/326/132/6.604/149/299; **add_pair full 2.715**; P10 map 17/18
  + 1 waiver.
- CP-4..CP-5: BLOCKED tới khi có `TOP_READY` + golden.

## Plan counts đề xuất (đo được, không suy diễn)

| Phạm vi | Tổng | Có TB độc lập | Full | Partial/smoke | Waiver/absent |
|---|---:|---:|---:|---:|---:|
| Canonical 50 module | 50 | 50 (C=36, G=14) | 47 | 2 smoke + adapter 5/10 | 0 |
| P10 18 module hiện có | 18 | 17 (D=12, G=5) | 17 | 0 | 1 waiver (`eits_engine_top_full`) |
| P10 preprocess | 1 | 0 | 0 | 0 | 1 absent (CR-P0-02) |
| 11 module canonical từng trống | 11 | 11 | 8 (frontend + add_pair + 6 screen) | 2 smoke + adapter 5/10 | 0 |

Ghi chú: "Full" ở canonical nghĩa là TB có kiểm chức năng chính, không phải
line/toggle coverage. 6 screen là pass-through equivalence (không lặp lại ngữ
nghĩa nền); 2 controller lớn còn smoke (add_pair đã full); adapter mới 5/10 stage. Không có
line/toggle/functional coverage tool trong môi trường.

## Việc tiếp theo (khi RTL mở)

1. `rtl_p10` đã có; **add_pair đã full**; còn `conv_tile_controller` (18 pha/
   4 profile/RQ 0..7) và `conv_parent_adapter` (4 pha/PROOF 2549 bit/T·K≤1024)
   cần luồng hợp lệ đầy đủ.
2. Khi có source hub trong top: hoàn tất mean96_adapter 10/10 stage với mô hình
   native thật (hiện dừng ở MEAN, 5/10).
3. Khi có golden: chạy VI-09 từng node, 0 mismatch; nếu không có, giữ BLOCKED.
4. Phase 2: ABI/DMA/IRQ/memory; Phase 3: output/sequencer; Phase 4: VI-07..10,
   coverage line/toggle, CDC/RDC full top, SVA/formal hoặc waiver.
5. Phase 5: 50/50 TB/waiver, line ≥90%, functional 100% FSM/mã lỗi, toggle ≥80%,
   signoff 2 người.

## Campaign P10 — 2026-11-11 11:00 (phiên C1)

Căn cứ: Spec v2.4 (CR-P0-01..15, D1–D5 đã duyệt), `AGENT_PROMPT_P10.md`. Gói không phải git
repo: bản sao đầy đủ trước lần sửa đầu tiên ở `/tmp/eits_p10_backup/20261111_110037/`.

| Việc (ID plan) | Lệnh | Kết quả | Đường dẫn bằng chứng |
|---|---|---|---|
| Chặng 0: môi trường — pins | `Verification/bin/eits_dv pins` | rc 0; 8/8 + 40/40 MATCH; `prim_sim.v` MATCH | `Verification/results/run_20261111_110056_pins/` |
| Chặng 0: môi trường — TB P10 độc lập | `Verification/bin/eits_dv p10` | rc 0, `p10: PASS` | `Verification/results/run_20261111_110545_p10/` |
| Chặng 0: môi trường — firmware host | `Verification/bin/eits_dv fw` | rc 0, `HOST-TEST: ALL PASS` | `Verification/results/run_20261111_110545_fw/` |
| Chặng 0: harness canonical_flow (gốc) | `OUT_ROOT=/tmp/eits_canonical_flow .../evidence_20261111/canonical_flow/run_all.sh` | 34 dòng PASS, 7 dòng FAIL (6 ca âm có chủ đích + `MODEL=p10 SPLIT=1`), khớp `summary.txt` của bằng chứng | chỉ ở `/tmp`; sẽ đăng ký thành runner `eits_dv canonical_flow` |

## Campaign P10 — 2026-11-11 .. 2026-11-12 (phiên C1/C2/C3) & Đồng bộ 2026-11-17

| Việc (ID plan) | Lệnh | Kết quả | Đường dẫn bằng chứng |
|---|---|---|---|
| V0-09/VR-07: Runner độc lập cho các TB RTL (`src/rtl_p10/tb`) + Verilator lint | `Verification/p10rtl/run_rtl_p10_tbs.sh` | 48/48 TB liệt kê đầy đủ trong `tb.f`/`tb_engine.f`, `rtl_f_elaboration: COMPILE_OK` (93 file trong `rtl.f`) | `Verification/results/run_20261111_211021_rtltb/` |
| VM-11..VM-16: Các TB DV độc lập cho cụm Engine Phase 12 (`Verification/engine/`) | `Verification/engine/run_engine_dv.sh` (`ddr_mux`, `weight_loader`, `source_loader`, `source_loader_flow`, `tensor_writer`, `head_writer`, `node_exec`, `nonconv_exec`) | Tất cả 8 khối Phase 12 có TB DV độc lập viết từ contract + oracle Python (`p10_dm_ref.py`, `p10_wl_ref.py`, `p10_sl_ref.py`, `p10_tw_ref.py`, `p10_nx_ref.py`, `p10_nc_ref.py`), kèm kiểm tra đột biến (mutation) | `Verification/results/run_20261111_205543_dm_dv/`, `run_20261111_205626_wl_dv/`, `run_20261111_210111_sl_dv/`, `run_20261111_210150_tw_dv/`, `run_20261111_210557_nx_dv/`, `run_20261111_212817_nc_dv/` |
| VI-11a: Kiểm tra elaborate toàn chip `eits_soc_top_p10` không vỏ rỗng | `REQUIRE_NO_SHELLS=1 Verification/soc_sim/run_p10_top_elab.sh p10a\|p10b\|p10c` | `P10_TOP_ELAB[p10a\|p10b\|p10c]: PASS gates=7 errors=0 shells=0` | `Verification/soc_sim/run_p10_top_elab.sh` |
| VM-10b: Kiểm tự động hợp đồng giao diện 3 phía (Spec App. D ↔ RTL ↔ Firmware) | `python3 Verification/analysis/check_icd.py --root .` | **204/204 PASS (`pass=204 fail=0 blocked=0`)** sau khi đồng bộ `icd_rtl.py`/`icd_vlog.py`/`icd_checks_pkt.py` với `eits_p10_head_writer.v` (v2 head record), `eits_p10_node_exec.v`, `eits_p10_dma.v` (`q2_*`) và `eits_p10_traffic.v` | `Verification/analysis/check_icd.py` |
| P10 module coverage & Pin manifests | `python3 Verification/analysis/p10_module_coverage.py SoC_Camera_AI_FPGA` & `python3 Verification/analysis/check_pins.py SoC_Camera_AI_FPGA/src/rtl_canonical SoC_Camera_AI_FPGA/Verification/pins` | `P10COV: PASS (present=61 covered=37 waiver=24 open=0)`; `PINS PASS` (`rtl_pins_8: 8/8`, `rtl_canonical_40: 40/40`, `p10_variants: 53/53`) | `Verification/pins/p10_variants.sha256` |
| Memory style lint & Golden check | `python3 Verification/analysis/mem_style_lint.py` & `python3 Verification/analysis/check_golden.py` | `MEM_STYLE_LINT: PASS arrays=44 fail=0 warn=6 files=58`; `GOLDEN PASS files=403` | `Verification/analysis/mem_style_lint.py` |

### Các hạng mục DV còn mở để hoàn thiện dự án
1. **VI-11..VI-14 (Full-Chip SoC Simulation)**: Cần hoàn thiện TB tích hợp mức `eits_soc_top_p10` chạy camera → `eits_p10_camring` → `eits_p10_ddr_hub` → `eits_p10_preprocess` → `eits_p10_engine_island` → `OUTR` + `PLIC` + hồi quy đường video V2 qua `eits_p10_ddr_hub`.
2. **CLS/LUT reduction & Whole-chip STA/P&R (`P12-10`, `VM-09`, `VR-03..05`)** và **Verilator coverage (`V0-12`, `VW-01/02/04/05`)**.

## Campaign P10 — 2026-11-17 (Giai đoạn 1: Đóng `VM-04b`, `VM-18`, `VM-19`, `VI-08a..c`, `VI-09`, `VI-10`)

| Việc (ID plan) | Lệnh | Kết quả | Đường dẫn bằng chứng |
|---|---|---|---|
| `VM-04b`, `VM-18`: DV độc lập `eits_p10_nonconv_exec` (`ADD`, `UP2X`, `MEAN2`, `MEAN36`) | `EITS_GOLDEN=... zsh /tmp/eits_fpga_link/Verification/engine/run_nonconv_exec_tb.sh /tmp/eits_stage1_indep_nc_final --quick --lint --verilator` | **PASS**: `P10_NC_REF: PASS checks=9504 errors=0`; `Verilator lint: rc=0 (0 warn)`; `8/8 Verilator random-init seeds: TB_P10_NCVL: PASS checks=210 errors=0`; `TB_P10_NONCONV_EXEC: PASS checks=553643 errors=0` (464 jobs, 555,806 cyc) | `Verification/engine/tb_p10_nonconv_exec.v`, `Verification/oracle/p10_nc_ref.py` |
| `VM-18` author TB + 17 param variants + blackbox + lint + mutation | `EITS_GOLDEN=... zsh /tmp/eits_fpga_link/src/rtl_p10/tools/run_nonconv_exec_tb.sh /tmp/eits_stage1_auth_f2 --lint --blackbox --variants` & `nonconv_exec_mutants.py` | **PASS** TB/lint/blackbox/variants: `NONCONV-VECTORS: PASS cases=17`; `step tb: PASS checks=993382 errors=0`; `step blackbox: PASS checks=915735 errors=0`; `step variants: PASS (17 parameter settings)`; `verilator rc=0 warnings=0`. Mutation (`nonconv_exec_mutants.py`): **`killed=54/57`**, `M08`/`N12` tolerated, **`M19` (performance mutant) survived** | `src/rtl_p10/tb/tb_eits_p10_nonconv_exec.v`, `src/rtl_p10/tools/nonconv_exec_mutants.py` |
| `VM-19`: DV tích hợp LIF (`case00` cold, `warm_frame1`, `case01` cold, post-abort recovery) | `EITS_GOLDEN=... zsh /tmp/eits_fpga_link/Verification/engine/run_lif_exec_tb.sh /tmp/eits_stage1_lif_iv` & `--verilator /tmp/eits_stage1_lif_final` | **PASS** (cả `iverilog` + `prim_sim.v` và `--verilator`): `P10_LIF_REF: case00=9024, warm1=14028, case01=5576 spikes`; `TB_P10_LIF_EXEC: PASS checks=25 errors=0` | `Verification/engine/tb_p10_lif_exec.v`, `Verification/oracle/p10_lif_ref.py`, `Verification/engine/run_lif_exec_tb.sh` |
| `VI-08a..c`, `VI-09`: Full 4-model Bit-Exact Engine DV (`helmet`, `plate`, `ocr`, `coarse` cold + `warm_frame1` + `case01`) | `EITS_GOLDEN=... zsh /tmp/eits_fpga_link/Verification/engine/run_engine_golden_tb.sh /tmp/eits_stage1_gold_f2` | **PASS**: `TB_P10_ENGINE_GOLDEN: PASS jobs=9`; **`P10_ENGINE_GOLDEN: PASS jobs=9 nodes=215 bytes=19309272 errors=0`** (`helmet` 90,002 cyc, `plate` 236,911 cyc, `ocr` 180,497 cyc, `coarse` cold 3,389,231 / warm1 3,388,695 / case01 3,389,231 cyc) | `Verification/engine/tb_p10_engine_golden.v`, `Verification/engine/p10_engine_golden.py`, `Verification/engine/run_engine_golden_tb.sh` |
| `VI-10`: Engine `chain` (ADD/UP2X/MEAN36/MEAN2/LIF), `full84`, `faults` & ma trận `FAULT_INFO` `0x01..0x0B` | Verilator `sim_eng` (`/tmp/eits_stage1_eng_vl_f2/build/sim_eng`) + Icarus (`+ONLY=fault +FCASE=4`, `+ONLY=faults +SRCONLY=15`) | `chain` **PASS checks=57 errors=0** (`add=5760 up=360 m6=108 m2=320 lif=1932`, 815,416 cyc); `full84` **PASS checks=32 errors=0** (84/84 nodes, 3,278,608 cyc); `faults` **PASS checks=162 errors=0** (`NSRC=16`, gồm `cf_lif`); `FCASE=1..3,8..18` (Verilator) + `FCASE=4` (Icarus) **PASS** (`B6` cần header cached; `B7` dừng ở `u_dm` `CHECK_PROTO=1 -> 0x0B`; WP8 `head0`/`headpat` còn mở) | `src/rtl_p10/tb/tb_eits_p10_engine.v` |
| Integrity gates & Coverage (`p10cov`, `check_pins`, `check_icd`, `mem_style_lint`, `p10_top_elab`) | xem bảng RTL Plan / RTL_STATUS 2026-11-17 | `ICD 204/204 PASS`; `PINS PASS (8/8, 40/40, 55/55)`; `P10COV: PASS (63 present, 40 covered, 23 waiver, 0 open)`; `MEM_STYLE_LINT: PASS (45 arrays, 0 fail)`; `P10_TOP_ELAB[p10c]: PASS (107 real RTL, 0 shells)`; `check_asic_rtl.sh --design tier4_engine` **PASS** | `Verification/analysis/p10_module_coverage.py`, `Verification/pins/p10_variants.sha256` |

## Campaign P10 — 2026-11-22/23 (Hoàn thiện kiểm chứng cuối Pha 5)

Toàn bộ các cổng dưới đây được chạy lại trên cây RTL chốt cuối (`src/rtl_p10/` + `eits_soc_top_p10.v`), log lưu tại `Verification/results/run_20261122_final/` và `Verification/results/run_20261122_nightly/`:

| Hạng mục / ID Plan | Lệnh / Runner | Kết quả đo thực tế | Đường dẫn bằng chứng |
|---|---|---|---|
| Pins & Coverage map | `check_pins.py`; `p10_module_coverage.py` | `8/8 + 40/40 + 55/55 MATCH (PINS PASS)`; `P10COV: PASS (present=92 covered=64 waiver=28 open=0)` | `run_20261122_final/{pins_check,p10cov_check}.log` |
| ICD & Memory lint & RDC lint | `check_icd.py`; `run_p10_lint.sh`; `rst_fanout_lint.py`; `cdc_lint_p10.py` | `ICD: 204/204 PASS`; `P10_LINT: PASS (selftest=PASS mem=PASS cdc=PASS rst=PASS)`; `RST_FANOUT_LINT: PASS top=eits_soc_top_p10 nets=498 max_loads=1840 fail=0`; `CDC_LINT_P10: PASS crossings=116 fail=0 warn=0 waived=7 baseline=30` | `run_20261122_final/{check_icd,p10_lint,top_rst_lint,top_cdc_lint}.log` |
| `VI-11`, `VM-07b`: Top SoC P10 & 8 IRQ | `Verification/soc_sim/run_p10_soc_top.sh` | `TB_P10_SOC_TOP: PASS checks=53 errors=0 hw_irqs=8` (`hw_irq_sources=8/8`, `commits=1`, `head_magic=45484452`) | `run_20261122_final/soc_top.log` |
| `VI-12` (`P13-07`): Top Camera 720p | `Verification/soc_sim/run_p10_cam720p_top.sh` | `TB_P10_CAM720P_TOP: PASS checks=15 errors=0 frame_beats=57600 pre_beats=160` | `run_20261122_final/cam720p_top.log` |
| `VI-13` / `F5-03b`: Firmware lái RTL thật | `Verification/soc_sim/run_p10_fw_trace.sh` | `TB_P10_FW_TRACE: PASS checks=1319 errors=0 wr=887 rd=390 head_bytes=128`; `FW-TRACE: HEAD_VERIFY_PASS records=2 crc32=OK`; `VI13_F5_03B: PASS` | `run_20261122_final/fw_trace.log` |
| `VD-05`: Mid-transaction RDC | `Verification/soc_sim/run_p10_rdc_reset.sh` | `TB_P10_RDC_RESET: PASS checks=32 errors=0 scenarios=4/4` | `run_20261122_final/rdc_reset.log` |
| `VD-06`: Formal SVA (Yosys + Z3) | `Verification/formal/run_formal_p10.sh` | `VD06_FORMAL: PASS proofs=9 fail=0` (`ddr_h_guard`, `dp_reset`, `apb_dec`, `xfifo_s` FF/BRAM + scoreboard, `ddr_ctx_wstage` + scoreboard) | `run_20261122_final/formal.log` |
| `V0-12`, `VW-01/02/04/05`: Verilator coverage | `Verification/coverage/run_verilator_coverage.sh` | `VW02_COVERAGE: PASS line=91.13% (>=90.0%) branch=88.54% ctrl_toggle=81.74% (>=80.0%) user_bins=51/51 waived=1858` (28 kịch bản engine `smoke..full84` + SoC/DV TBs đều PASS) | `run_20261122_final/coverage/coverage_closure_report.md` |
| `VR-02`: Nightly CI + Icarus Engine | `Verification/bin/eits_nightly.sh --reuse-cov ...` | **14/15 cổng PASS**, gồm `eng_smoke` (1191s, `51/0`), `eng_chain` (3110s, `57/0`), `eng_faults` (1313s, `162/0`) trên Icarus + `prim_sim.v`; cổng `icd` trong nightly lỗi `rc=2` do `${0:a}` khi gọi qua symlink `/tmp/eits_fpga_link` (đã vá thành `${0:A}` ở `eits_nightly.sh:7`), chạy riêng `check_icd.py --root .` **204/204 PASS** | `run_20261122_nightly/nightly_summary.md` |
| Elaboration + Top Glue + Unit/Block DV | `run_p10_top_elab.sh` (`p10a/b/c` + `p10c glue`); `run_ca_equiv_tb.sh`; `run_hub_tbs.sh all`; `run_regs_tbs.sh all`; `run_p10_cam_ring_writer.sh`; `run_p10_async_fifo.sh`; `run_p10_record_loader.sh`; `run_weight_loader_tb.sh --quick`; `run_p10_preproc.sh --level full --sim verilator`; `run_p10_ddr_replay.sh` (`QUICK=1`); `run_p10_ddr.sh quick`; `run_nonconv_exec_tb.sh --no-golden --quick --lint --verilator`; `eits_dv cdc` | Tất cả PASS: `p10a/b/c` `7/7`, `glue` `16/16`; `ca_equiv` `4/4 + taglane`; `AHBRC` `684,900`, `HUB` `148,635`; `REGS` `1,692 / 87 / 1,007,887 / 12,024,789`; `cam_ring_writer` `46,905`; `async_fifo` `59,588,511`; `record_loader` `486,725`; `weight_loader` `4,465,267`; `preproc full` `4,963,222`; `ddr_replay` `19,650,714`; `DDRNAT quick` `19,902,801`; `nonconv_exec` `552,998`; `eits_dv cdc` OK (`36/36`) | `run_20261122_final/*.log` |
| `VC-06b` / `VL-05` (`mean96` tùy chọn) | `tb_eits_mean96_adapter_full.v`; `verilator --lint-only -Wall` | `TB_MEAN96_ADAPTER_FULL: PASS checks=534 errors=0 stages=10/10` (chỉ có model hub BFM; không dùng trong top); `VL-05` vẫn tái hiện `9` dòng `-Wall` ở `eits_mean96_adapter.v` và `34` dòng ở `eits_mean96_authority_ledger.v` (canonical khóa SHA) | `run_20261122_final/{vc06b_sim,vl05_adapter,vl05_ledger}.log` |
| Sai khác / `BLOCKED` giữ nguyên trung thực | `run_p10_tb.sh all`; `eits_dv golden`; `run_p10_mean_golden.sh`; `make host-test` (`host-program`) | `run_p10_tb.sh all`: 9/11 PASS, `p10_mean6` COMPILE_FAIL (`eits_p10_mean_vector.v` thiếu trong closure cũ; đã phủ qua `nonconv_exec`), `p10_traffic` FAIL 7/558 (legacy runner; `run_regs_tbs.sh` `12,024,789/0` PASS). Thiếu `$EITS_GOLDEN` $\Rightarrow$ `golden`, `mean_golden`, `host-program` và toàn bộ kiểm tra golden ngoài gói giữ nguyên **`BLOCKED`**; `VM-09`/`VR-03..05` giữ mở do whole-chip P&R/STA chưa đóng | `run_20261122_final/{p10_tb_all,golden_chk,mean_golden,fw_host_test}.log` |
