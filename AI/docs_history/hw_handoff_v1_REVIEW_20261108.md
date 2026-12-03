# Kiểm tra gói `hw_handoff_v1` (08/11/2026)

Tệp ghi chú đặt cạnh gói, không thuộc gói (gói có manifest kín; thêm tệp vào trong sẽ làm `verify` báo lỗi).

## Nhận dạng

- Gói: `int8_20261107/hw_handoff_v1/`, 598 tệp, 81.535.224 byte [ĐO]. `manifest.json` sha256 `b92935d3ec59eefa51e24101acad955ba9dfb1bb0a57deb7790ce89d97babe3c` (theo báo cáo lượt sửa).
- Nguồn: `bundle_b11_v2` (bundle.bin 539.968 B, sha256 `208f1d9d…`), ảnh chụp phần cứng tại commit `5ae8e708` (README trích dẫn theo commit này; cây làm việc của phiên HARDWARE có sửa đổi chưa commit, không được trích).
- Công cụ: `software/public_data/hw_handoff.py` + `tests/public_data/test_hw_handoff.py` (chưa commit).
- Ai làm: 3 tác tử đọc + thiết kế + viết chạy `claude-sonnet-5-5`; 2 tác tử kiểm + 1 tác tử sửa chạy `claude-haiku-5-5` (chủ dự án yêu cầu 08/11 vì hạn mức tuần). Workflow `wf_ead7ad8c-59b`.

## Bằng chứng [ĐO]

- `PYTHONPATH=. .venv/bin/python -B -m software.public_data.hw_handoff verify --package <hw_handoff_v1> --bundle <bundle_b11_v2>` → `verify OK (deep, with bundle)`, exit 0 (chạy lại bởi phiên điều phối sau lượt sửa).
- `PYTHONPATH=. .venv/bin/python -B -m unittest tests.public_data.test_hw_handoff` → 66 test OK (chạy lại bởi phiên điều phối).
- Lượt sửa báo: `unittest discover -s tests/public_data -t .` → 626 test OK; dựng lại cho ra cùng byte; 0/402 tệp golden, trọng số và contract đổi so với lượt đầu; ước lượng không đổi.

### Tác tử kiểm: tóm tắt

The hardware handoff package is numerically consistent with the INT8 bundle and the reference executor. Checks (a) to (e), plus the slice-job, memory and coverage extras, produced zero numeric mismatches. Three low-severity documentation or metadata inconsistencies were found, and none of them changes a golden, weight or job value.

### Tác tử kiểm: tóm tắt

The package's numbers reproduce exactly, verify passes deep and shallow, the unit tests pass on both the .venv interpreter and Python 3.9.6, and nearly all hardware citations hold at HEAD. Nothing in the README claims that the engine or the board already runs a model. The problems are wording, omissions and evidence slips: a 'minimum' that is really an upper bound for one schedule, a DW limit that is per tile, 'đã chạy' for a Python replay, the 100 MHz MPW violation left out of Q13, and a firmware pseudo-code that never enables the engine and never handles FAULT. Three hardware details have no open question (fault protocol, S1 spike layout, raw-head drain), and several executes_on reasons cite the wrong evidence. The code has a few latent issues: an LIF guard looser than the RTL, per-node gather excess, a hard-coded flag, and per-step overflow. Fixes belong in software/public_data/hw_handoff.py because README_HANDOFF_VI.md is generated and verify re-renders it, so hand edits fail. Rebuild into a new directory and leave hw_handoff_v1 unchanged.

## Đã sửa ở lượt sửa (16 vấn đề)

1. Snapshot constant moved from a5ddeec2 to 5ae8e708 (the HEAD this pass read). Reason: the MPW -0,539 ns lines that Q13 cites (RESULTS_V0.md:66, BRINGUP.md:18) exist only from 5ae8e708 (git diff a5ddeec2 HEAD shows both changed); every other cited RTL, firmware and doc file is byte-identical at a5ddeec2 and HEAD. Not in the verifier's list. manifest.json and layer programs now declare 5ae8e708.
2. Problem 3 (Q13): kept the verifier's text but narrowed the 50 MHz claim. RESULTS_V2.md:29 shows a thin margin only at 80 MHz; the 50 MHz variant that slips is place_option 4. Also cited BRINGUP.md:18 next to RESULTS_V0.md:66.
3. Problem 5 (DW row and reason text): cites :326 (tail), :315 (tile) and :310-313 (channels <= 128 and plane <= 61440, which apply to every conv profile) instead of "kích thước lớp không bị giới hạn" alone. E13 extended to 263-266,287-294,310-346,549,603-605 as requested.
4. Problem 11 (V1 DDR_H terminator): cited as eits_soc_top_v1.v:161-166 (comment on 161, instance on 162-166), not 161-165.
5. Problem 15 (S32 flag): derived as width > S32_BITS (32), not > 31. signed_bits(b) = bit_length(b)+1, so a bound that can exceed S32 needs 33 bits; "> 31" would also flag bounds that still fit. Value stays 0 for all four models.
6. Problem 14 (gather excess): computed per job in slice_plan (gather_excess_s), matching the README's per-job formula, instead of rewording the method. Excess is 0.0 for all four models at default constants, so no printed number moved. New test checks the per-job sum against brute force with a slow CPU gather.
7. Problem 10 (section 9): job counts now use placeholders %%coarse.jobs%% / %%plate.jobs%% / %%ocr.jobs%% / %%helmet.jobs%% (same values 39.540 / 3.984 / 1.900 / 1.206), not typed numbers. Slot-factor sentence says the ideal cycles are NOT multiplied by 1.25-1.37.
8. Problem 9 (camera): did not write "chưa có cảm biến thật": STATUS_20261107.md:67 lists what has not run on the board and does not say no sensor exists. Wording: "chưa chạy trên board" with that citation. Added contract/coarse/meta.json#preprocessing (key verified in the package copy).
9. Problems 7 and 8 (fault protocol): CTRL.ENABLE is written inside the job loop before JOB_SUBMIT (a harmless repeat; the comment says firmware writes it once at init, eits_engine.c:39). Added return OK; / fault: / return ERR; so the gotos are well-formed. Section 7.2 mentions ENABLE; a paragraph after the block covers FAULT, F_TIMEOUT (4096 cycles), F_CFG and recovery, pointing to Q23. The trace WAIT comment in all 148 traces now says to stop on FAULT and use a loop cap.
10. Problem 2: the convention is documented in section 4 and in a new entry of notes in all four layer programs (OUTPUT_RETENTION_NOTE). Verified in code: last_use = len(nodes) for graph outputs; peak and arena use it.
11. Problem 1: a full map is generated (warm_differs, used by build and verify), not renamed. Section 6.2 lists every changed tensor in execution order.
12. Extra evidence edits (not separately listed): EVIDENCE['E09'] and README E09 row now include eits_soc_top_v1.v:161-166; section 1 item 4 cites the V1 terminator and the ILM/DLM and ENGINE_CSR_V0.md:14 disagreement; section 7.8 formula tagged [SUY] with ENGINE_CSR_V0.md:120.
13. Tests: 4 new tests (gather excess per job; S32 flag derived; README corrected claims; real-bundle job counts and warm-chain text) and extended tests (warm-chain full map; LIF pack/unpack refusal at threshold 32768 and 0, shift 56, and legal edges 32767/55; notes contain the retention note).

## CHƯA sửa (9 vấn đề mức thấp, bị bộ lọc của workflow bỏ qua; không đổi số liệu nào)

Bộ lọc chỉ chuyển cho lượt sửa các vấn đề không phải mức thấp hoặc có nhắc README/claim/unpack/golden/mismatch. Chín vấn đề dưới đây chưa được sửa trong code hay README; phiên HARDWARE nên đọc trước khi dựa vào các đoạn liên quan.

### 1. [low] `Documents/EITS-train-public-20261101/int8_20261107/hw_handoff_v1/README_HANDOFF_VI.md`

**Vấn đề:** Section 7.9 pseudo-code writes RQ_M and RQ_SH interleaved per lane (0x140+4i, then 0x180+4i). Every generated trace writes the twelve RQ_M words first, then the twelve RQ_SH words (for example slice_jobs/coarse/000_stem.first.c0.csr.txt). The two orders are functionally equivalent because the windows are independent, but the replay description does not match the traces.

**Cách sửa đề xuất:** Change section 7.9 to the trace order (RQ_M block, then RQ_SH block), or state that the order of configuration writes is free.

### 2. [low] `Documents/EyeInTheSky_Next/software/public_data/hw_handoff.py`

**Vấn đề:** Three hardware details the packing or mapping depends on have no question in section 10. (a) The spike input of p4_spike_proj (DENSE_S1) needs a repack [SUY] (status native_needs_repack), but the minimal path feeds 0/1 bytes. (b) The coarse raw head (921 600 B per frame, above the 64 KiB output store, Specification.md:245) has no drain-protocol question; section 8 only says 'xả theo tile'. (c) Q17 asks about S32 overflow only, not FLAGS_A bits 27:16 (SH > 55, rq_error) or FLAGS_B (ENGINE_CSR_V0.md:57-58).

**Cách sửa đề xuất:** Replace Q17 (line 2607) with: '17. Q17 Chính sách cờ lỗi: S32 tràn (FLAGS_A[11:0]; RTL quấn vòng và bật cờ theo từng khối, bộ thực thi Python từ chối) và SH > 55 (FLAGS_A[27:16], FLAGS_B). Firmware xử lý cờ thế nào: bỏ khung, bỏ job, hay chỉ ghi nhận?' Add: '24. Q24 Nguồn S1 của phép chiếu spike 1x1 (`p4_spike_proj`, DENSE_S1): spike đóng gói theo bit (kho spike) hay byte 0/1 (đường slice dùng byte)? Cần bố cục nào cho engine đầy đủ?' and '25. Q25 Đầu ra S32 thô của head coarse (921 600 B/khung, vượt kho 64 KiB): xả theo tile xuống đâu, theo thứ tự nào, và ai nhận?'

### 3. [low] `Documents/EyeInTheSky_Next/software/public_data/hw_handoff.py`

**Vấn đề:** The section 4 table (generated by _full_engine_text, lines 2117-2134) prints '36 native (35 conv + LIF; 1 conv S1 cần chuyển bit [SUY])'. The 36 is native (35, which includes LIF) plus native_needs_repack (1). JSON status counts are native 35, native_needs_repack 1, outside_schema 8, no_rtl 3. 'native' here means the frozen block covers the profile, not that it is integrated (the section 8 header says so; section 4 does not).

**Cách sửa đề xuất:** Code: in _full_engine_text print counts['native'] (LIF included) and report native_needs_repack separately, so coarse reads '35 native (34 conv + LIF), 1 native_needs_repack (conv S1, cần chuyển bit [SUY]), 8 ADD ngoài schema, 3 upsample không RTL'. Template section 4 (near line 2388), add: 'native nghĩa là khối đóng băng khớp profile; chưa ghép vào engine (xem mục 8).'

### 4. [low] `Documents/EyeInTheSky_Next/software/public_data/hw_handoff.py`

**Vấn đề:** Generated layer-program reasons cite the wrong evidence. (a) '(no accumulate-in port, E05)' (line 1115): E05 is ENGINE_CSR_V0.md:37,40 (N and K limits) and says nothing about accumulate-in; the source is eits_mac_pe.v:75 (no partial-sum input port; ports at lines 10-27). (b) 'the slice has no ADD / LIF / upsample / mean path' cites E20, host arithmetic (lines 1136-1141); the capability facts are ENGINE_CSR_V0.md:37 (CAPS DMA_SEQ=0, FULL_GRAPH=0) and STATUS_20261107.md:53-55. (c) The MEAN2 reason cites E19, the mean96 header (lines 1193-1196); the MEAN2 block is eits_mean_vector.v:50,98. (d) 'drained per tile (E21)' (line 1162): E21 covers store sizes only (Specification.md:230-238); the raw-head row is Specification.md:245.

**Cách sửa đề xuất:** Code: line 1115 becomes '(no accumulate-in port, E27)'; the capability reasons at lines 1136-1141 use evidence [E01, E20, E23]; the MEAN2 reason at 1193-1196 uses [E19, E28]; the drain reason at 1162 uses E21 with source 'docs/Specification.md:230-238,245 (store sizes; raw head 921 600 B)'. Add to EVIDENCE (lines 101-137) and to README section 12 (EVIDENCE_ROWS_VI, lines 2299-2325): E27 'hardware/fpga/rtl/eits_mac_pe.v:75 (accumulator base = bias or internal sum; ports ctx_bias only, no partial-sum input)' (stated); E28 'hardware/fpga/rtl/eits_mean_vector.v:50,98 (KIND_MEAN2, KIND_MEAN36 arithmetic)' (stated); E29 'hardware/fpga/soc/rtl/eits_engine_top.v:507-513,620-637; hardware/fpga/soc/ENGINE_CSR_V0.md:97-98 (FAULT: sticky, job stops without DONE)' (stated). README section 7.4 should cite E27 instead of the bare eits_mac_pe.v:75.

### 5. [low] `Documents/EyeInTheSky_Next/software/public_data/hw_handoff.py`

**Vấn đề:** slice_job_model (lines 559-561) sets mac_error only when the final per-lane sum leaves S32. The RTL checks each block step (eits_mac_pe.v:75-77: base + dot_sum, overflow = total[32] != total[31]). Values agree modulo 2^32, but a transient overflow that returns in range sets the flag only in the RTL. Not triggered by the bundle (ACC <= 23 bits), so it is latent.

**Cách sửa đề xuất:** Accumulate per block in slice_job_model: add each 16-element block dot, check S32 after each add, set the mac_error bit on any overflow, and wrap after each step. Add a test with an intermediate overflow that returns in range.

### 6. [low] `Documents/EyeInTheSky_Next/software/public_data/hw_handoff.py`

**Vấn đề:** Template line 2594 (Q4): 'chỉ hợp lệ khi không back-pressure'. STATUS_20261107.md:36-37 and TIMING_20261107.md:67 say the no-stall variants are valid only for the one-pixel-in-flight slice, which is a stronger condition. The 100/80 MHz builds do use them (RESULTS_V0.md:65).

**Cách sửa đề xuất:** Replace Q4 with: '4. Q4 Hợp đồng biến thể mảng: ảnh 100/80 MHz dùng `dot16_ns`/`requant_ar4_ns`, chỉ đúng cho lát một-pixel-đang-bay (`STATUS_20261107.md:36-37`). Engine streaming (nhiều pixel đang bay) thì dùng biến thể nào?'

### 7. [low] `Documents/EyeInTheSky_Next/software/public_data/hw_handoff.py`

**Vấn đề:** [Info] Line 731 cites ENGINE_CSR_V0.md:40 for the SliceCsrModel reset value 0x037. That doc line gives fields, not a reset value. The reset is eits_engine_top.v:375-378 (stcfg_npix <= 7, stcfg_kblk <= 3), which gives 0x37.

**Cách sửa đề xuất:** Change the comment to 'reset value 0x037 (eits_engine_top.v:375-378)'.

### 8. [low] `Documents/EyeInTheSky_Next/tests/public_data/test_hw_handoff.py`

**Vấn đề:** [Info] test_sources_are_python39_compatible (lines 1257-1261) only parses the two sources with ast feature_version=(3,9); it does not prove runtime Python 3.9 compatibility. Runtime was checked separately here: the module ran under /usr/bin/python3 3.9.6 (numpy 1.26.4) with a scratch torch stub, 62 OK, and both files compile under 3.9.

**Cách sửa đề xuất:** Rename the test to test_sources_parse_with_python39_grammar, or add an optional subprocess run under a python3.9 interpreter that is skipped when none is present.

### 9. [low] `Documents/EyeInTheSky_Next/software/public_data/hw_handoff.py`

**Vấn đề:** [Info] The minimal-demo estimate charges AHB time for weight and parameter words written to the engine, but not the CPU's reads of those words from flash XIP. Weight-stationary, coarse needs about 56 500 such words per frame (48 864 for rows192, 7 632 for PARAM_G12). At an assumed 100 ns per XIP read this is about 6 ms of 2,35 s (about 0,2 %), so the effect is small, but the exclusion is not listed.

**Cách sửa đề xuất:** Add 'CPU reads of weight and parameter words from flash (XIP)' to ESTIMATE_EXCLUDED (line 160) and to the section 9 excluded list (template line 2587), or model it with an explicit [ƯL] constant.

