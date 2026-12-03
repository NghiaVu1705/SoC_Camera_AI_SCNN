# SoC_Camera_AI — Documents

Bộ tài liệu kỹ thuật của gói `SoC_Camera_AI`. **Bản hiện hành đã được đồng bộ 23/11/2026** (dựa trên đặc tả đóng băng `20261111` v2.4, đối chiếu với mã trong `../SoC_Camera_AI_FPGA/`, kết quả synthesis/P&R trong `src/rtl_p10/syn/` & `impl_p10/`, và kết quả kiểm chứng cuối tại `Verification/results/run_20261122_final/`). Bản 10/11/2026 được giữ nguyên làm lịch sử.

## Bản hiện hành (đồng bộ 23/11/2026)

| Tài liệu | PDF | Nguồn LaTeX | Nội dung |
|---|---|---|---|
| Đặc tả kỹ thuật v2.4 (67 trang) | `Specification/EITS_Specification_20261111.pdf` | `Specification/EITS_Specification_20261111.tex` | Đặc tả tự chứa của gói: yêu cầu, kiến trúc, hợp đồng số; **ICD P10 mức bit (Phụ lục D, gồm bố cục pool nguồn D.12)**; sổ change request CR-P0-01..15 và quyết định D1–D5 đã phê chuẩn (§3.5); yêu cầu thực thi node R-EX-01..11 (§6.5); đặc tả tích hợp top SoC P10 T-01..12 và ngân sách cộng dồn (§7.4); mô hình chu kỳ và lưu lượng DDR (§9.1.1); bảng 84 node (Phụ lục E); 24 module P10 (Phụ lục F) |
| Kế hoạch RTL v1.10 (121 việc: **114 xong / 7 trống**) | `Plan/RTL/EITS_RTL_Plan_20261111.pdf` | `Plan/RTL/EITS_RTL_Plan_20261111.tex` | Đồng bộ 23/11/2026 (Giai đoạn 2 Pha 4/5): OOC cuối `syn/20261122_ooc_final/` **50.758 logic / 34.640 FF / 137 BSRAM / 67,196 MHz**, `p10_variants.sha256` 55/55; whole-chip `stage2_r4` đạt 0 unrouted nets nhưng trượt STA (`P12-10`, `P11-09`, `P11-10`, `P8-10b` mở); `P6-06b` (mean96), `P11-11` (board), `P13-10` (D4) |
| Kế hoạch kiểm chứng v1.10 (156 dòng: **148 xong / 8 trống**) | `Plan/Verification/EITS_Verification_Plan_20261111.pdf` | `Plan/Verification/EITS_Verification_Plan_20261111.tex` | Đồng bộ 23/11/2026 (Giai đoạn 2 Pha 5): đóng thêm `V0-12`, `VI-11`, `VI-13`, `VM-07b`, `VD-05`, `VD-06`, `VW-01/02/04/05`; `check_icd.py` 204/204; `p10cov` **92/92 (64 covered, 28 waiver, 0 open)**; Verilator coverage **line 91,13% / ctrl_toggle 81,74% / 51 user_bins**; `formal` 9/9; `mem_style_lint.py` fail=0 |
| Kế hoạch Firmware v1.4 (50 việc: **47 xong / 3 trống**) | `Plan/Firmware/EITS_Firmware_Plan_20261111.pdf` | `Plan/Firmware/EITS_Firmware_Plan_20261111.tex` | Đồng bộ 23/11/2026: đóng `F5-03b` (`run_p10_fw_trace.sh`: 1.319 check, `crc32=OK`), hoàn tất F6 & F7 (ICD 204/204); ảnh `eits_ae350_p10.bin` 37.264 B (56,7% cửa sổ 64 KiB, SIZE PASS); còn 3 việc (SD/Ethernet D4, 2 việc board/soak) |
| Báo cáo tiến độ 11/11/2026 | — | `Report/Progress/EITS_Progress_Report_20261111.md` | Ảnh chụp tiến độ lịch sử đợt đối chiếu 11/11/2026 (giữ nguyên làm mốc) & bằng chứng `evidence_20261111/` |

## Trạng thái một dòng (23/11/2026)

Thư viện canonical 40 file / 50 module (40/40 + 8/8 PIN MATCH, `VC-02b` conv_parent 158,38M check PASS); ảnh V2B 50 MHz: 0 setup/hold, 30.381 logic, 238 BSRAM, 120 DSP; P10 có **55 file RTL chốt SHA (`p10_variants.sha256` 55/55)** (`p10cov` **92/92** — 64 covered, 28 waiver, 0 open), `check_icd.py` 3 phía **204/204 PASS**, `mem_style_lint.py` **fail=0** (`72` mảng), `run_formal_p10.sh` **9/9 PASS**, `run_verilator_coverage.sh` **line 91,13% / branch 88,54% / ctrl_toggle 81,74% / 51 user_bins PASS**, hồi quy top SoC (`VI-11`/`VM-07b` 53 check 8/8 IRQ, `VI-12` 720p, `VI-13`/`F5-03b` 1.319 check `crc32=OK`, `VI-14` V2 qua `ddr_hub`, `VD-05` RDC 4/4, `Top CDC` 116 crossings 0 fail), và `eits_nightly.sh` 14/15 cổng gồm Icarus `smoke`/`chain`/`faults` (`check_icd.py` 204/204 chạy riêng PASS, đã vá `:a`->`:A`). OOC engine cuối `syn/20261122_ooc_final/` đạt **50.758 logic / 34.640 FF / 137 BSRAM / 67,196 MHz**, whole-chip `impl_p10/20261122_stage2_r4/` đạt **0 unrouted nets** và sinh `.fs` tại `/tmp` nhưng **trượt STA sau P&R** (`neural_clk` 35,678 MHz, `clk_x1` 61,864 MHz, `cmos_pclk` 64,005 MHz, `ddr_hclk` hold -0,399 ns), `stage2_r5` còn **98 unrouted nets** (`CLS 88%`), `proof_25m` còn **417 net**; các mục `$EITS_GOLDEN` và board thật (`P11-11`, `F5-04`, `F5-05`) giữ `BLOCKED`.

Ghi chú phiên bản: Đặc tả v2.4 là v2.3 cộng phần ghi nhận phê chuẩn; số mục không đổi.
Ba kế hoạch đã được đồng bộ với v2.4 cùng ngày (ghi chú "chờ duyệt" thay bằng quyết
định; không đổi trạng thái việc nào). Báo cáo tiến độ mô tả trạng thái trước khi phê
chuẩn và vẫn ghi "Spec v2.3"; các số mục nó dẫn tới vẫn đúng.

## Biên dịch lại

Mỗi tài liệu là **một tệp .tex tự chứa**; dùng Tectonic (XeLaTeX, font hệ thống):

```sh
cd <thư mục>
tectonic -X compile EITS_*_20261111.tex --outdir .
```

Yêu cầu: macOS có font Times New Roman / Courier New; Tectonic 0.17+.

## Bản lịch sử (10/11/2026, không sửa)

Lập từ cây làm việc `EyeInTheSky_Next` (HEAD `3aafb019` + thay đổi chưa commit ngày
10/11/2026), trước khi có `src/rtl_p10/`, `Verification/p10/` và runtime firmware P10.

| Tài liệu | PDF | Ghi chú |
|---|---|---|
| Đặc tả v2.2 (35 trang) | `Specification/EITS_Specification_20261110.pdf` | P0 freeze; bảng đồ thị theo bundle R6; hợp đồng mức bit dẫn sang RTL Plan |
| Kế hoạch RTL v1.4 (38 trang, 81 việc: 51/30) | `Plan/RTL/EITS_RTL_Plan_20261110.pdf` | Phase 8 (P10) ghi 0/10 |
| Kế hoạch kiểm chứng v1.4 (20 trang, 112 dòng: 68/44) | `Plan/Verification/EITS_Verification_Plan_20261110.pdf` | 39/50 module có TB |
| Kế hoạch Firmware v1.1 (16 trang, 30 task: 11/19) | `Plan/Firmware/EITS_Firmware_Plan_20261110.pdf` | smoke test; tiêu đề PDF sai (của RTL Plan) |

## Thành phần khác

- `Schematic_board/` — schematic Sipeed Tang Mega 138K Pro Dock (Core Rev 1.10 + Dock
  Rev 1.5, 28 trang); tham chiếu chân/rail/clock, chưa xác nhận population thực.
- `Config_IP_Core_Gowin/` — tổng hợp 11 IP Gowin (9 đang dùng trong ảnh V2B: AE350,
  4 PLL, DDR3, VFB, DVI TX, camera line SDP; 2 PLL cascade dự phòng), kèm
  `ip_config_full.md` (1.021 khóa `.ipc`), `ip_config.csv`, `ip_config.json`.
- `Report/Progress/` — báo cáo tiến độ và bằng chứng của lượt đối chiếu 11/11/2026.
- `SHA256SUMS.txt` — SHA-256 của các PDF (bản 10/11 và 11/11).

## Dự án FPGA

`../SoC_Camera_AI_FPGA/` chứa: `src/rtl_canonical/` (40 file canonical, ghim SHA),
`src/rtl_p10/` (55 file RTL P10 + 47 unit TB + 1 engine TB + công cụ sinh record/vector; cộng 4 TB DV Phase 12 trong `Verification/engine/`),
`src/rtl_soc/` (top V0/V1/V2/P10, camera, video), `src/ip_gowin/`, `src/build_src/`
(bộ nguồn phẳng của ảnh V2B e50), `src/model/` + `weights/` (4 model INT8),
`firmware/`, `Verification/` (`bin/eits_dv`), `worklogs/`, `impl/` (P&R V2B),
`impl_p10/` (kết quả thử P&R P10 `20261112_1040_pnr` và `20261112_1108_pnr`).
