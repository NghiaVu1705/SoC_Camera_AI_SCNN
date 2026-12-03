# FW_STATUS — EyeInTheSky SoC Camera AI (AE350 firmware)

Phiên FW, mode Chip-Design. Chỉ sở hữu `SoC_Camera_AI_FPGA/firmware/` và
`SoC_Camera_AI_FPGA/worklogs/FW_STATUS.md`. Không sửa RTL/DV/Documents/weights.
Mọi kết quả dưới đây đến từ lệnh chạy thật; log nằm ngoài iCloud trong
`/private/tmp/eits_cc/`.

## Phase 0 — Baseline (2026-11-10) — PASS

| Task | Lệnh / log | Kết quả |
|---|---|---|
| F0-03 | `make host-test` → `/private/tmp/eits_cc/fw_frame_hosttest_final.log` | `HOST-TEST: ALL PASS`; 1324 VID check, 53 mock case, 25/25 mutant killed, register 157 item; P10/CR/AI/IO/frame thêm 1.870 check |
| F0-04 | `make fw` → `/private/tmp/eits_cc/fw_final_v0.log` | V0 `.bin` 18 664 B; `SIZE: PASS` |
| F0-04 | `make fw-images` → `/private/tmp/eits_cc/fw_cr_images_final.log` | V0 18 664 B, V1 23 364 B, V2 29 316 B; V2 sha256 `c4b21dbf…b4843af` khớp `firmware/SHA256SUMS.txt` |
| F5-01 | `make host-vid` → `/private/tmp/eits_cc/fw_final4_hostvid.log` | `VID-TESTS: PASS (1324 checks, 0 failed)` |
| — | `riscv64-elf-gcc --version` | GCC 16.1.0, `rv32imac/ilp32`; Python 3.9.6; GNU make 3.81 |

Hạ tầng build đã sửa để chạy được với path iCloud có khoảng trắng:
`Makefile` tạo symlink `/private/tmp/eits_cc/ae350_smoke_ws`, quote mọi path
thật, trỏ CSR docs về `Verification/csr_docs/` và oracle về
`Verification/oracle/requant_scalar_reference.py` (hai cây cũ không còn).
`tools/mutation_check.py` nhận `--oracle`; `tools/check_size.py` tính thêm
section `.ilm` cho profile P10.

## Phase 1 — Hạ tầng P10 — PASS

| Task | Nội dung | Bằng chứng | Kết quả |
|---|---|---|---|
| F1-03 | DDR workspace 159 600 B | `make host-p10`; `eits_p10_mem.c` | `P10-TEST: PASS (217 checks)`; workspace 11 region, header 256 B, tổng đúng 159 600 B; target đặt `.ddr_workspace` tại `0x1044_0000` |
| F1-04 | Linker DDR/ILM, uncached, tensor A/B 2×1 MiB | `make fw-p10` → `/private/tmp/eits_cc/fw_frame_p10_final.log` | `eits_ae350_p10.bin` 2 540 B; `.ilm` 112 B (trap handler copy); `.ddr_workspace` NOLOAD; SIZE PASS; map đủ tensor A/B/weight/output/LIF/CPU/camera/event |
| F2-05 | PLIC 4..11 + WDT; ISR/main; polling fallback | `make host-p10` | PLIC priority/enable/threshold/claim/complete, handler 4/5/8, unhandled 20, `eits_irq_poll()` với MIE=0; WDT expire + FAULT 0x04; ring/mailbox |
| F2-06 | DMA descriptor 64-bit, 5 client, AHB64 | `make host-p10` | Bit layout `0x7F2F123410000000`; len theo beat 256-bit; 8 credit/client; 8 submit + credit exhausted; done/error/reap; 5 client enum |
| F2-08 | Traffic GPIO/ACK | `make host-p10` | GREEN_NS→YELLOW_NS→ALL_RED_NS→GREEN_EW→YELLOW_EW→ALL_RED_EW→GREEN_NS; ACK 200 ms timeout → FAULT all-red; stale all-red; 0 conflict |
| F4-02 | Event spool 16 MiB, header 32 B, COBS+CRC-32/UDP/SD, ACK | `make host-p10` | Header 32 B/CRC-16; CRC-32 known vector; COBS roundtrip; UDP 8 B; SD length+CRC; spool write/read/ack/wrap/overflow; spool region 0x3000_0000 16 MiB |
| F4-01 | Watchdog/fault | `make host-p10` | WDT one-shot, FAULT_WATCHDOG 0x04 ghi `EitsFaultRecord`; soft WDT hook; hardware ATCWDT100 để trống có chủ đích (chưa có register map freeze) |
| F4-03 | Ring/mailbox | `make host-p10` | frame 32 B ×4, job 64 B ×8, event 64 B ×64; push/full/drop/pop/peek; mailbox init/post/take |
| CR-P0-01 | APB host-load driver | `make host-hostload`; RTL TB tạm `/private/tmp/eits_cc/tb_p10_apb_hostload.v` | 84 descriptor + 84 param = **168 entry**; `written_count=168`; readback 168/168; index 84 bị chặn (`error=1`, driver báo index 84); flush partial drop sạch; auto-increment; **188 checks**. Khớp RTL `INTERFACE.md` CR-P0-01: `HOST_STAT.WRITTEN_COUNT[17:10]`, error bit 9, không có error-index phần cứng. RTL APB TB: `stat=0x0002a0d3` (index 83, is_param 1, busy 0, error 0, written 168) và `APB-HOSTLOAD: PASS (13 checks)` (`/private/tmp/eits_cc/fw_p10_apb_hostload.log`). |
| F2-07 | SD/Ethernet host contract | `make host-io` | SD record `len|packet|CRC` pad 512 B, spool ACK sau callback; UDP 8 B + event 32 B; ACK event; lỗi callback giữ spool; 34 checks. Board/IP BLOCKED. |
| F3-01 | Descriptor/param/weight compiler | `make host-program` | 84 node, 84 descriptor, 84 param, 2 040 weight row, params_g12 59 184 B, LIF 368 B; bundle 454 448 B |
| F3-02 | Loader verify SHA/offset/CRC | `make host-program`, `make host-mock-ai` | `P10-CHECK: PASS (975 checks)`; `PROGRAM-TEST: PASS (36 checks)`; bundle SHA section, descriptor CRC-8, model boundary, offset, staging; corruption/truncation rejected |

### Kết quả số của Phase 1

- Bundle: 454 448 B; header 512 B; section: descriptor 1 344 B, param 1 344 B,
  weights 391 680 B, params_g12 59 184 B, LIF 368 B.
- Model: coarse 47 node / 1 018 row; helmet 13 / 180; plate 12 / 149;
  OCR 12 / 693. Tổng 84 node / 2 040 row.
- P10 image: 2 540 B, `.text` 2 428 B, `.ilm` 112 B, `.data` 0, `.bss` 180 B
  (DLM); `.ddr_workspace` NOLOAD. Bản đóng gói: `firmware/bin/eits_ae350_p10.bin`
  (2 540 B, SHA-256 `cd232a16…338f1d`) + `.map` 96 481 B.
- Manifest `firmware/SHA256SUMS.txt`: 129 entry, `shasum -a 256 -c` **0 mismatch**
  (`/private/tmp/eits_cc/fw_frame_manifest_final.log`), gồm 3 file sửa và toàn bộ
  src/tests/tools P10 mới + ảnh P10.

## F5-03 mock top — PASS (host)

`tests/mock_p10_top.c` + `tests/host_p10_frame.c` mô phỏng P10 top:
CSR 0x000..0x08C, host-load CR-P0-01, sequencer 84 node, weight/params/LIF
load, output ring/head record 32 B, PLIC 4/5, FAULT 0x03/0x04, WATCHDOG 4096.
Dùng **bundle thật** 84 descriptor + 84 parameter + 2.040 weight row.

- `make host-p10-frame` → `P10-FRAME: PASS (224 checks; 84 nodes, 2040 weight rows, 5 heads)`
  (`/private/tmp/eits_cc/fw_frame_hosttest_final.log`)
- Luồng: host-load 168 entry → JOB_SUBMIT → PLIC 4 → 84-bit scoreboard done →
  head record 32 B/wire CRC → decode vehicle node 39 + rider node 46 → tracker
  → red-light rule → event/spool ACK.
- Fault: inject 0x03 → PLIC 5; corrupt descriptor CRC → FAULT 0x03.
- Checkpoint: `FW_F5_03_MOCK_PASS`. Đây là mock, **không** phải
  `FW_F5_03_RTL_PASS`.

## Phase 2 — AI runtime — PASS (host)

| Task | Nội dung | Bằng chứng | Kết quả |
|---|---|---|---|
| F3-03 | Job queue/scheduler, timeout/fault/priority | `make host-ai`, `make host-mock-ai` | priority pick, one running, complete, retire, timeout FAULT 0x04, fill 8/drop; frame→job→event ring với mailbox |
| F3-04 | Decode/NMS head S32 | `make host-ai` | 3×3 peak, sigmoid/threshold, box log decode Q16, top-k, NMS IoU 0.5; box geometry 8×8 centre 8,8; threshold/top-k/NMS/visibility |
| F3-05 | Tracker/association | `make host-ai`, `make host-mock-ai` | ID không trôi qua 2 frame, velocity, retire sau 3 miss, ID không tái dùng; link vehicle-rider-head-plate; snapshot cuối frame |
| F3-06 | Event/plate/lane/speed/4 vi phạm | `make host-ai` | red light, wrong way, no helmet, speeding; speed 10 km/h; lane in/out; event 32 B header + payload 16 B, plate ID 44, debounce 1 s |
| F5-02 | Host mock AI runtime | `make host-mock-ai` | `MOCK-AI: PASS (32 checks)`; load bundle thật, stage, scheduler, decode, tracker, red-light event, spool ACK |

Ghi chú golden: `src/model/golden_manifest.json` trỏ tới 74 MB golden
(`golden/...`) không có trong repo (README model §1). Vì vậy F3-04/F5-02 dùng
fixture HOST tổng hợp (synthetic S32 head) + bundle/model thật; **không** tuyên
bố độ chính xác model/B11. Khi có golden ngoài repo, chỉ cần thay payload fixture,
không đổi API decode.

## Phase 3 — RTL integration P10 — MOCK PASS / REAL TOP BLOCKED

`worklogs/RTL_STATUS.md` hiện: Phase 3 (P8-06/07/08) DONE có waiver ADD_GEN;
CR-P0-01 host-load DONE; Phase 4 P8-04 preprocess NOT STARTED; Phase 5 top
PARTIAL (chỉ `eits_engine_top_full` skeleton; `eits_soc_top_p10` chưa có);
Phase 6 P&R BLOCKED. **Chưa có `TOP_READY`** nên F5-03 real-top (1 frame
end-to-end trên `eits_soc_top_p10`) chưa chạy được; F5-03 **mock** đã PASS
(224 checks, mục trên). Không sửa RTL.

Đã kiểm ABI firmware ↔ `src/rtl_p10/INTERFACE.md`:
`make host-abi` → `P10-ABI: PASS (93 checks, 0 failed)`; checker có thêm
CR-P0-01 0x080..0x08C và đã thấy CR-P0-01 trong INTERFACE.md (written_count
[17:10]).

Đã đẩy **bundle 84 descriptor/84 param thật** qua host-load port của
`eits_p10_csr` + `eits_p10_prog_store` + `eits_p10_crc8_120` (RTL thật, TB tạm
`/private/tmp/eits_cc/tb_p10_prog_integration.v`):

```
cd src/rtl_p10
iverilog -g2012 -Wall -Wno-timescale -s tb -o /tmp/.../tb_p10_prog.vvp \
  /private/tmp/eits_cc/tb_p10_prog_integration.v eits_p10_csr.v \
  eits_p10_prog_store.v eits_p10_crc8_120.v
vvp -n /tmp/.../tb_p10_prog.vvp
```

Kết quả (`/private/tmp/eits_cc/fw_p10_prog_integration.log`):
`P10-PROG-INTEGRATION: PASS (12 checks, 0 errors); disp_node=0 c=12 h=192
w=320 k=2 tiles=480 fault=0; score_done[0]=1`. Nghĩa là CRC-8, 128-bit
descriptor, param table và trường `disp_*` của firmware khớp RTL; đây là kiểm
một node, **không** thay thế F5-03 (full top/frame).

### Mismatch ABI đã phát hiện và sửa (firmware side)

1. **Descriptor CRC-8 bit order.** Firmware generator/loader ban đầu tính CRC
   theo thứ tự byte tăng dần `raw[1..15]`; RTL `eits_p10_crc8_120` xử lý
   **MSB-first trên bits 127:8** (byte 15 → byte 1). Đã sửa
   `gen_p10_program.py`, `check_p10_program.py`, `eits_program.c`.
   Bằng chứng RTL: iverilog `tb_crc_desc.v` với descriptor node 0 cho
   `RTL-CRC: crc=2f`, khớp byte checksum 0x2f của bundle.
2. **OWNER_STATUS bit layout.** Header firmware placeholder dùng bit 0/1 owner,
   bit 16 quiescent, bit 17 param_valid. RTL §2.4 dùng [0] engine, [1] dma,
   [2] cpu, [3] quiescent, [4] param_valid, [5] weight_valid, [6] output_pending,
   [7] busy_any, [8] fault_any, [15:9] epoch, [23:16] tag. Đã sửa
   `eits_p10.h`.
3. **SCOREBOARD2/IRQ_STATUS mở rộng.** Đã thêm đúng encoding RTL
   (done[83:64] [19:0], busy_count [27:20], busy_any 28, fault_any 29;
   IRQ_STATUS bits 0..7 = PLIC 4..11).

### Integration gap cần RTL xử lý trước F5-03

CR-P0-01 RTL đã **DONE**: APB host-load 0x080..0x08C hoạt động, TB RTL
269 checks + TB APB firmware 13 checks PASS, nên gap nạp descriptor/param đã
đóng. F5-03 vẫn BLOCKED vì: `eits_soc_top_p10` chưa tồn tại; `eits_engine_top_full`
mới là skeleton Phase 2, chưa nối source hub/weight bank/shared numeric domain/
output store/LIF state-spike/controllers/DMA; chưa có đường nạp
weights/params_g12/LIF vào weight bank; chưa có `TOP_READY`/`P8-10_READY`.
Đây là blocker F5-03, không phải lỗi firmware.

## Phase 4 — Board/soak — BLOCKED

F5-04/F5-05 cần authorize flash/board/soak riêng. Không nạp board, không
synthesis/P&R, không sửa bitstream.

## Bảng task

| Task | Trạng thái | Bằng chứng |
|---|---|---|
| F1-03 | PASS | host-p10 217 checks; `.ddr_workspace` 159 600 B |
| F1-04 | PASS | `make fw-p10`: 2 540 B, `.ilm` 112 B, SIZE PASS |
| F2-05 | PASS | PLIC/WDT/polling test |
| F2-06 | PASS | DMA bit layout/credit/5-client |
| F2-07 | PASS host / BLOCKED board | SD/UDP 34 checks; board/IP chưa có |
| CR-P0-01 | PASS | host-load 188 checks; 168 entry; khớp RTL CR-P0-01 |
| F2-08 | PASS | traffic FSM/ACK/stale |
| F3-01 | PASS | bundle 84 node / 2 040 row |
| F3-02 | PASS | loader 975 + 36 checks |
| F3-03 | PASS | scheduler + ring integration |
| F3-04 | PASS | decode/NMS host golden |
| F3-05 | PASS | tracker/association |
| F3-06 | PASS | 4 vi phạm/lane/speed/plate/event |
| F4-01 | PASS | WDT/fault |
| F4-02 | PASS | spool/COBS/CRC/UDP/SD/ACK |
| F4-03 | PASS | ring/mailbox |
| F5-02 | PASS | mock AI 32 checks |
| F5-03 | MOCK PASS / RTL BLOCKED | mock 224 checks; real top chưa `TOP_READY`, `eits_soc_top_p10` + đường weights/params/LIF chưa có |
| F5-04 | BLOCKED | cần authorize board/flash |
| F5-05 | BLOCKED | cần authorize soak |

## Checkpoint

`FW_PHASE1_PASS`, `FW_PHASE2_PASS`, `FW_CR_P0_01_PASS`,
`FW_ABI_CHECK_PASS`, `FW_P10_BUILD_PASS`, `FW_MANIFEST_CLEAN`,
`FW_F5_03_MOCK_PASS`, `FW_F5_03_BLOCKED_NO_TOP_READY`.

Tổng task: 30. **27 PASS host + F5-03 mock PASS + 2 board BLOCKED
(F5-04/05)**; ở mức không bị board chặn là **28/30** PASS (F5-03 chỉ là mock,
real-top vẫn chờ `TOP_READY`).

## Campaign P10 — 2026-11-11 11:00 (phiên C1)

Căn cứ: Spec v2.4, Firmware Plan v1.2, `AGENT_PROMPT_P10.md`. Bản sao gói trước khi sửa:
`/tmp/eits_p10_backup/20261111_110037/`.

| Việc (ID plan) | Lệnh | Kết quả | Đường dẫn bằng chứng |
|---|---|---|---|
| Chặng 0: môi trường — firmware host | `Verification/bin/eits_dv fw` (chạy `make host-test` trong gốc scratch) | rc 0, `HOST-TEST: ALL PASS` | `Verification/results/run_20261111_110545_fw/` |

## Campaign P10 — 2026-11-11 20:40 (phiên C1, mục 2: kết quả sóng firmware B3 và quyết định)

Các dòng dưới đây là báo cáo của lane (FW2, FW3 và người kiểm độc lập), coordinator chưa chạy lại chính thức bằng `eits_dv fwp10`/`fwindep` (lệnh `fwindep` mới thêm vào `Verification/bin/eits_dv`); chạy chính thức sau sóng FW4 (cùng cây mã) rồi mới đóng dòng plan.

| Việc (ID plan) | Lệnh (lane) | Kết quả (báo cáo lane) | Đường dẫn bằng chứng (scratch, chưa vào gói) |
|---|---|---|---|
| F6-03 nạp bundle UART, F6-04 driver PRE, F6-05 driver camera ring, F6-06 job theo model, F7-03 giao diện đèn, F4-02 spool (khe wrap) — lane FW2, sau vòng fix | `make host-test BUILD=… HOSTDIR=… SCRATCH=…` | `HOST-TEST: ALL PASS` (13 phút 37 giây, tải cao); `FW2: ALL PASS`, `FW3: ALL PASS`; đột biến 293/293 bị giết, 0 sống; `DDR-AUDIT PASS checks=39 errors=0`; `make fw-p10` SIZE PASS 2,428 B; `make fw-images`: V0 `ebba9595…`, V1 `d0300b1c…` không đổi, V2 `c4b21dbf…` bằng hash theo dõi | `/tmp/eits_p10_c1/B3/FW2_fix/logs/host_test_final.log` |
| Kiểm độc lập FW2 (viết từ Spec Phụ lục D, không đọc mã tác giả) | `Verification/fw_p10/fw2/run_fw2_tests.sh <OUTDIR>` | 8 suite, hơn 2,59 triệu check; trước fix: boot 13 lỗi, mock 1 lỗi; sau fix `FW2V-ALL: PASS errors=0`; còn dòng mềm: camera 200 (suy đoán "khung mới bắt đầu": mô hình camera của người kiểm chưa có DONE_SEQ), pre 5 (vùng scratch plate) | `/tmp/eits_p10_c1/B3/FW2_fix/logs/indep_final.log` |
| F7-04 head record v2, F6-07 ghép mảnh, F6-11 decode ROI, F6-12a hằng decode từ contract — lane FW3, sau vòng fix | `make host-fw3`; `make host-test` (đầy đủ, không `-k`) | `FW3: ALL PASS` (HEAD 9,210, HEADASM 14,163, DECODE 332/352, ROI 1,037/1,045, GEN-DECODE 105, F6-08 42, AUDIT 44); 178/178 đột biến bị giết; `HOST-TEST: ALL PASS` (853,6 s) | `/tmp/eits_p10_c1/B3/FW3_fix/logs/host_fw3_final.log`, `host_test_run1.log` |
| Kiểm độc lập FW3 | `Verification/fw_p10/fw3/run_fw3_tests.sh <OUTDIR>` | `FW3-VERIFY: ALL PASS` 15 stage (head 125,006; headasm 182,020; decode 101,967; roi 684,631 check…); người kiểm: approve (0 blocker/major, 7 minor đã xử lý) | `/tmp/eits_p10_c1/B3/FW3_fix/logs/indep1.log` |
| F6-08 ngân sách đọc head của CPU (mô hình) | `python3 -B tools/fw3_head_budget.py --sweep` (coordinator chạy lại) | tổng mỗi khung coarse tại L=16: S1 152,9 ms, S2 94,4, S3 (cầu gom beat + lưu CHW) 83,7 (G3 100,3 ms: sát giới hạn), S4 (S2 + cầu gom beat) 33,3 = 100% chu kỳ G2 (TIGHT), G3 49,9 ms đạt, S5 (bộ lọc đỉnh phần cứng) 0,55 ms | chạy lại lúc 20:30, kết quả in trong phiên (script `firmware/target/ae350_smoke/tools/fw3_head_budget.py`) |

QUYẾT ĐỊNH (Owner ủy quyền suy luận; coordinator, có hệ quả):
- DECISION-2 (F6-08): phương án A (cầu AHB64 gom beat, `eits_p10_ahb64_bridge_rc`, mặc định bật) là nền của phần cứng; phương án B (lọc đỉnh phần cứng) KHÔNG áp dụng vì cần CR mới đối với Spec D.8/CR-P0-09. Hệ quả: G2 nhiều nhất là "tight" (đường đọc head một mình chiếm 100% chu kỳ 33,33 ms), G3 đạt chỉ khi dùng sink streaming (không lưu CHW qua cửa sổ DDR, FW-9); báo cáo trung thực bằng số đo.
- DECISION-3 (F6-12b, B11): ngưỡng điểm decode = sigmoid >= 0,5 (biên quyết định BCE) và top-k 16/16/16/1 theo khối POLICY của `eits_decode_consts.h` là quyết định của dự án.
- DECISION-4 (F6-02): tiêu chí plan là `.text+.rodata` <= 64 KiB cửa sổ XIP hoặc chuyển phần nóng sang ILM; mức 50% của `check_size.py` là biên của công cụ: thêm `--limit-pct` (mặc định 50, ảnh V0/V1/V2 không đổi), ảnh P10 dùng 100 và in cả phần trăm. Lần đo trước: toàn bộ nguồn nối vào ảnh P10 = 39,688 B = 60,6% cửa sổ.
- SPEC-DELTA (từ báo cáo lane): khối CAMR as-built (DONE_SEQ 0x260, CTRL 0x264, OVF_CNT 0x268, BAD_SEQ 0x26C, STATUS[6..12]) chưa có trong Spec D.7; RTL của PRE không ép PRE_SRC/PRE_DST nằm trong vùng của chúng (firmware chặn bằng E_REGION) và không kiểm `content_w > 0` (Addendum S17.3: yêu cầu sửa RTL); điểm decode chồng quá dung lượng và dải góc homography |toạ độ| < 512 px là lựa chọn của lane vì Spec im lặng.
- WAIVER (lane FW2, còn lại): camera 200 dòng mềm (F05) và pre 5 dòng mềm (scratch plate) trong bộ kiểm độc lập, sẽ đóng khi mô hình camera có DONE_SEQ (FW4a).
- BLOCKED/chưa đo: đường UART mới kiểm trên mô hình máy chủ (ống, pty, tệp); thời gian kiểm tra `END` (≈565 KB băm hai lần) trên board chưa đo, `--end-timeout-ms 15 s` của `send_bundle.py` là ước lượng. F5-03b (bus-trace trên RTL), F5-04/F5-05 (board, soak) vẫn mở.

## Campaign P10 — 2026-11-12 (phiên C2: sóng FW4) & Đồng bộ 2026-11-17

| Việc (ID plan) | Lệnh | Kết quả | Đường dẫn bằng chứng |
|---|---|---|---|
| FW4 (`F6-01`, `F6-02`, `F6-09`, `F6-10`, `F6-13`, `F6-14`, `F7-07`): `main_p10.c`, `trap_p10.c`, `start_p10.S`, `link_p10.ld`, `eits_p10_boot.c`, `eits_p10_camring.c`, `eits_p10_pre.c`, `eits_p10_jobs.c`, `eits_p10_perf.c`, `eits_p10_bustrace.c`, `eits_p10_wdt.c` | `make -C firmware/target/ae350_smoke host-fw4` & `Verification/fw_p10/fw4/run_fw4_tests.sh` | `HOST-FW4: ALL PASS` (14 kịch bản E2E trên `mock_p10_soc.c`: boot UART + nạp bundle + camera ring + PRE + 4 model coarse/helmet/plate/OCR + tracker/rules/spool + đèn giao thông Q1 + lỗi/recovery + bus-trace + PERF); kiểm độc lập FW4 PASS | `firmware/target/ae350_smoke/tests/fw4.mk`, `Verification/fw_p10/fw4/` |
| Đồng bộ `eits_p10.h` với `eits_p10_regs_traf.v` (2026-11-17) | `make -C firmware/target/ae350_smoke host-abi` & `python3 Verification/analysis/check_icd.py --root .` | Bổ sung `EITS_P10_TRAF_ACK_TIMEOUT_MS` (`0x2D8`), `EITS_P10_TRAF_CTRL_ACK_LOOP_DIS` (`1u << 2`), `EITS_P10_TRAF_STATUS_REQ_VALID` (`1u << 6`), `EITS_P10_TRAF_STATUS_REQ_PHASE_SHIFT/MASK` (`[17:16]`); `P10-ABI: PASS (93 checks, 0 failed)`; `ICD: PASS (204/204)` | `firmware/target/ae350_smoke/src/eits_p10.h` |
| Biên dịch lại ảnh đích `eits_ae350_p10.bin` & đồng bộ `firmware/SHA256SUMS.txt` (2026-11-17) | `make -C firmware/target/ae350_smoke fw-p10 fw-images` & `shasum -a 256 -c firmware/SHA256SUMS.txt` | `eits_ae350_p10.bin`: **37.264 B** (`.text+.rodata=37.132 B` = 56,7% cửa sổ flash 64 KiB; `.data+.bss=34.052 B` / 64 KiB DLM; stack trống `31.472 B >= 8.192 B`; `SIZE: PASS`); V0/V1/V2 giữ nguyên bit-exact; `SHA256SUMS.txt`: **181/181 OK** | `firmware/bin/eits_ae350_p10.bin`, `firmware/SHA256SUMS.txt` |

### Các hạng mục Firmware còn mở để hoàn thiện dự án
1. **F5-03b (Replay Bus-Trace / Co-simulation trên RTL thật)**: Phát lại chuỗi giao dịch APB/AHB64 từ `eits_p10_bustrace` của `main_p10` trực tiếp lên `eits_soc_top_p10` khi RTL hoàn tất 4 model.
2. **F6-08 (Đóng ngân sách đọc Head trên RTL)**: Đo số chu kỳ thực tế của cầu `eits_p10_ahb64_bridge_rc` trên RTL simulación (hoặc bổ sung đọc burst/DMA nếu G2 30 FPS cần thêm biên).
3. **F5-04 / F5-05 (Bring-up trên board Tang Mega 138K Pro & Soak test 60 phút)**: Chờ bitstream P10 đạt timing closure và lệnh cho phép nạp board từ người dùng.

## Đồng bộ 2026-11-23 — Đóng `F5-03b` (Firmware Bus-Trace lái RTL `eits_soc_top_p10`)

- `zsh Verification/soc_sim/run_p10_fw_trace.sh` (`Verification/results/run_20261122_final/fw_trace.log`): biên dịch bộ tracer firmware P10 (`EITS_P10_BUS_TRACE=1`), sinh trace từ driver P10 + `program.bundle`, phát lại giao dịch lên RTL thật `eits_soc_top_p10` và kiểm chứng ngược `eits_head_parse`/`validate` bằng firmware C:
  - `INFO fw_trace wr=887 rd=390 cur_node=59 commits=2 head_bytes=128`
  - `TB_P10_FW_TRACE: PASS checks=1319 errors=0 wr=887 rd=390 head_bytes=128`
  - `FW-TRACE: HEAD_VERIFY_PASS records=2 bytes=128 frame=0x1234 node=59 model=1 crc32=OK`
  - `VI13_F5_03B: PASS (trace + RTL sim + firmware head CRC32 verify)`
- `cd firmware && shasum -a 256 -c SHA256SUMS.txt`: khớp toàn bộ manifest (`181/181`).
- `make -C firmware/target/ae350_smoke host-test`: phần không cần golden chạy OK, dừng ở `host-program` với `P10-CHECK: BLOCKED (4631 checks, 0 failed)` do không có thư mục `$EITS_GOLDEN` trên máy.
- Tổng kết Firmware Plan v1.4: **`47/50`** việc hoàn thành (`F5-03b` đóng); còn `3` việc mở/BLOCKED (`F2-07b` SD/Ethernet ngoài phạm vi D4, `F5-04` board bring-up, `F5-05` soak 3.600 s).
