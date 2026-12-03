# Sổ Tay Bring-Up Board & Chạy Demo Trực Tiếp EyeInTheSky (P10) — Tang Mega 138K Pro Dock

**Ngày lập:** 2026-12-01 (Cập nhật Gate D1 PASS `d1_21e`: **2026-12-02**)  
**Nền tảng phần cứng:** Sipeed Tang Mega 138K Pro Dock (`GW5AST-LV138FPG676AC1/I0`, Device Version `B`, package `FCPBGA676A`, SPI Flash ngoài 16 MiB `W25Q128`)  
**Phiên bản RTL & Gate D1:** **`d1_21e` (`d1_21e_west_hybrid49_p4_r2_pnr`) — GATE D1 CLOSED (`ROUTE_STA_D1: PASS`)**: `0/184,064` vi phạm setup, `0/184,064` vi phạm hold, `7/7` miền clock ĐẠT (`neural_clk=50.061 MHz`, `clk_x1=100.947 MHz`, `cmos_pclk=89.576 MHz`, `clk_pix=121.918 MHz`), `0 unrouted nets`, `PRIMARY 8/8` (đủ cả `cmos_pclk_d` và `u_ae350/n250_3`), `BSRAM=212` sau tổng hợp / `264/340` (78%) sau P&R, `CLS=79%`, `360/360` AHB64 bundle timing PASS (`+14.343 ns`), `check_pins` `8/8 + 40/40 + 55/55` PASS.  
**Trạng thái bằng chứng silicon:** **`[CHƯA KIỂM TRÊN SILICON]`** — 100% tiền-silicon (RTL/DV/FW/Gate D1 P&R/SPI Flash packaging) đã khép kín; **0% bitstream (`V0`–`P10`) và firmware của `SoC_Camera_AI` từng được cấp điện hoặc nạp lên board thật** (chờ người vận hành cấp nguồn & xác nhận `--confirm-flash`). Tài liệu này tổng hợp đầy đủ quy trình kiểm tra vật lý an toàn, kiểm chứng Gate D1 hậu P&R, đóng gói SPI Flash, nạp an toàn theo từng pha, vận hành demo và cây quyết định khắc phục sự cố.

> **QUY TẮC AN TOÀN BẮT BUỘC (`HARD_RULES.md`):**
> - Mọi thao tác nạp board, bật nguồn phần cứng thật và chạy tổng hợp/P&R đều **yêu cầu ủy quyền trực tiếp từ người vận hành**.
> - Script nạp `SoC_Camera_AI_FPGA/tools/bringup/flash_tang138k.sh` **mặc định chạy `--dry-run`** (chỉ kiểm tra tệp, kiểm chứng SHA-256/CRC-32 và in câu lệnh, **không chạm cổng USB/JTAG**). Chỉ khi người dùng thêm tường minh cờ `--confirm-flash` thì lệnh nạp mới được thực thi lên phần cứng.

---

## 0. Phạm Vi Demo Thực Tế & Kỳ Vọng Đầu Ra

Để tránh hiểu nhầm khi trình diễn trên phần cứng thật:

| Kênh quan sát | Đầu ra thực tế của ảnh P10 (`d1_21e`) | Lưu ý kỹ thuật |
|---|---|---|
| **Màn hình HDMI (`J11` — DVI A TX)** | Video **trực tiếp 1280×720 @ 59.93 Hz** (74.1667 MHz) từ camera OV5640 qua Gowin VFB (DDR3) | **Passthrough camera thuần** từ FPGA — **KHÔNG** vẽ trực tiếp chữ/box trên RTL HDMI (`eits_soc_top_p10.v:955-956`). VFB luôn được ưu tiên tuyệt đối trong `eits_p10_ddr_arb.v` nên hình HDMI mượt 60 FPS kể cả khi engine AI đang chạy. **Để có hiển thị giống hệt demo trên Mac (video thật + khung màu + ID + nhãn tiếng Việt + biển số OCR + HUD):** nối `J11` qua USB HDMI Capture Card vào Mac và chạy **`mac_p10_demo_gui.py --capture 0`**! |
| **Console & GUI trực quan trên Mac qua USB-C UART2 (`BL616`, 115200 8N1)** | 1) Chẩn đoán khởi động ASCII (`SYS:`, `ENG:`, `CAM:`, `VID:`, `WDT:`, `PLIC-PROBE:`) + `P10-FW: READY\0`<br>2) Luồng gói nhị phân **COBS + CRC-32 + ACK**: `status` + **`tracks` (`type=4`, `EITS_P10_DEMO_OVERLAY=1`)** mỗi khung hình (tọa độ bounding box, `track_id`, lớp xe/mũ, hộp biển số + chuỗi OCR, vận tốc, bộ đếm làn vào/ra, trạng thái đèn) + `violation` khi có vi phạm | **Bắt buộc dùng `mac_p10_demo_gui.py` (GUI trực quan) hoặc `live_p10_demo.py` (console)** sau `READY` (không dùng `screen` thuần), vì firmware yêu cầu host trả COBS ACK. Gói `tracks` được bơm bất đồng bộ song song với suy luận phần cứng nên **không làm giảm FPS AI (~4–6 FPS** @ 50 MHz); phía Mac nội suy chuyển động mượt ở **30–60 FPS**. |
| **Luật vi phạm & Trọng số** | Hỗ trợ đủ 4 luật (`no_helmet`, `red_light`, `wrong_way`, `speeding`) + OCR biển số + hiển thị trực tiếp mọi xe/đầu/biển số đang bám (`EITS_P10_DEMO_SITE=1`, `EITS_P10_DEMO_OVERLAY=1`) | Gói `tracks` xuất đầy đủ box xe (quan sát nét dày / ngoại suy nét mảnh), box đầu (xanh/đỏ theo mũ), box biển số vàng + OCR đã nhận diện và bộ đếm làn vào/ra; gói `violation` xuất sự kiện vi phạm + ticker cảnh báo đỏ. Trọng số hiện tại là bản phát triển (`CANDIDATE_UNQUALIFIED`, `B09=HOLD`, `B11=OPEN`), dành cho bring-up & demo hệ thống. |
| **LED Dock (`USR_LED.0..4`)** | 5 LED tích cực mức thấp (`J14`, `R26`, `L20`, `M25`, `N21`) qua điện trở 3.3 kΩ (~0.4 mA, **mờ theo thiết kế**) | Quan sát trong bóng râm. Xem bảng LED chi tiết ở Mục 3 và Mục 4. |

---

## 1. Danh Sách Kiểm Tra Phần Cứng Trước Khi Cấp Điện (Pre-Power Bench Checklist)

> **DỪNG LẠI!** Hoàn thành đủ **10/10** mục bên dưới **TRƯỚC KHI** cắm nguồn 12 V vào Tang Mega 138K Pro Dock. Bỏ qua bất kỳ mục nào trong số 1–6 đều có thể làm hỏng phần cứng hoặc gây treo hoàn toàn UART/reset.

- [ ] **1. Kiểm tra cực tính jack nguồn 12 V DC5521:**
  - Tài liệu dự án không ghi rõ cực tính mặc định — **đối chiếu trực tiếp ký hiệu in trên PCB Dock** (thường tâm dương `+12 V`, vỏ `GND`) và đo kiểm đầu nguồn bằng đồng hồ vạn năng (DMM) trước khi cắm. Cắm ngược cực sẽ làm hỏng mạch nguồn SY8105!
  - Dùng nguồn/pin **12 V (11–13 V)** có cầu chì 3 A (công suất ≥ 24 W). **Không** chạy engine + camera + HDMI chỉ bằng cáp USB-C.
- [ ] **2. THÁO RỜI hoàn toàn màn hình LCD của Dock (`J20`):**
  - Chân `rst_n` (`K16`, tích cực mức thấp) dùng chung với `LCD.INT0`, và 5 chân `mcu_gpio[4:0]` (`K17/J18/H18/G25/J19`) nằm trên đầu nối `J20` p7–p11. Gắn LCD có thể kéo thấp `rst_n` làm chip không bao giờ thoát reset.
- [ ] **3. Đo điện áp `VCCIO` của Bank 2, Bank 4 và Bank 5 bằng DMM (= 3.3 V):**
  - Dock Rev 1.5 có cụm điện trở chọn `0 Ω` (`+3V3 / +1V8 BANK VOLTAGE SEL.`). Toàn bộ ràng buộc `eits_soc_p10.cst` giả định **Bank 2 (UART2/HDMI), Bank 4 & Bank 5 (Camera PMOD/LED/Reset) = 3.3 V**.
  - Kiểm tra đúng **3.3 V** trước khi cắm module camera OV5640 (mức 1.8 V làm sai mức logic camera, UART và TLVDS).
- [ ] **4. Công tắc `SW1` (BL616 `EN/MODE`): gạt CẢ HAI CỰC ĐÓNG / ON:**
  - Theo sơ đồ Dock Rev 1.5 (`R12/R174 = 100 kΩ` kéo xuống GND, `R46/R175 = 27 kΩ` kéo lên `+3V3` qua hai cực của `SW1`), **cả hai cực phải ĐÓNG/ON (`EN=1, MODE=1`, ≈ 2.6 V)** để chip BL616 chạy chế độ USB-JTAG + USB-UART.
  - Nếu một cực hở: máy tính không thấy cổng nối tiếp **VÀ** chân `uart2_rxd_usb` (`N16`) bị kéo thấp, làm chết hoàn toàn UART2 RX!
- [ ] **5. Nút nhấn `SW3` (BL616 `BOOT`): đảm bảo KHÔNG bị nhấn/kẹt khi cấp nguồn:**
  - Giữ `SW3` khi cấp nguồn sẽ đẩy BL616 vào chế độ bootloader (mất cầu JTAG/UART).
- [ ] **6. Đầu nối SDRAM mở rộng `J23` (chân 1/2 = `U16`/`V16`): ĐỂ TRỐNG (không gắn tải):**
  - Mặc định `UART_RX_SEL=3` nối mạch **AND** hai chân `uart2_rxd` (`V16`, J23 p2) và `uart2_rxd_usb` (`N16`, BL616). Cả hai chân đều có `PULL_MODE=UP`, nên nếu có thiết bị kéo thấp chân trên `J23` thì UART2 RX sẽ chết hoàn toàn (không nhận được lệnh `v`/`r`, không tải được bundle và không nhận được COBS ACK).
- [ ] **7. Đầu nối `PMOD0` (`J22`): ĐỂ TRỐNG:**
  - Dùng chung chân với SSPI và micro.
- [ ] **8. Cắm Camera OV5640 Sipeed PMOD DVP vào `PMOD1 (J24)` + `PMOD2 (J26)` (khi ĐÃ NGẮT ĐIỆN):**
  - Kiểm tra đúng chiều chân 1 (`p1–p2 = +3V3`, `p3–p4 = GND`) theo bảng chân đã đối chiếu 0 sai lệch với sơ đồ Dock Rev 1.5 và `eits_soc_p10.cst:88-125`:

  | Đầu nối Dock | p5 | p6 | p7 | p8 | p9 | p10 | p11 | p12 |
  |---|---|---|---|---|---|---|---|---|
  | **`J24` (PMOD1)** | `H14` (`D7`) | `H15` (`XCLK` 24MHz) | `L17` (`PWDN`) | `L18` (`HREF`) | `E25` (`RST_N`) | `D25` (`VSYNC`) | **`C24` (`SDA`)** | **`B24` (`SCL`)** |
  | **`J26` (PMOD2)** | `A17` (`D1`) | `A18` (`D2`) | `B19` (`D0`) | `A19` (`D3`) | **`B20` (`PCLK`)** | `A20` (`D4`) | `C21` (`D6`) | `B21` (`D5`) |

  - **Kiểm tra điện trở kéo lên SCCB (`B24`/`C24` — J24 p12/p11):** Dock **không** lắp sẵn điện trở kéo lên ngoài trên các đường PMOD; FPGA đang dùng `PULL_MODE=UP MEDIUM` ở 125 kHz. Chuẩn bị sẵn **2 điện trở `4.7 kΩ`** (dải `2.2–4.7 kΩ`) để câu từ `SCL (B24)` và `SDA (C24)` lên `+3V3` nếu module camera không có sẵn pull-up và báo `CAM: FAIL no-sensor` / `CFG_ERROR`.
  - **Lưu ý toàn vẹn tín hiệu:** `cmos_xclk` (`H15`, 24 MHz, `DRIVE=4`) nằm ngay cạnh `cmos_db[7]` (`H14`); `cmos_pclk` nằm trên chân thường `B20` (đi tuyến thường tới bộ đệm `PRIMARY`, cảnh báo `PR1014` là bình thường).
- [ ] **9. Cắm cáp HDMI vào cổng `J11 (DVI A TX)`:**
  - **KHÔNG** cắm nhầm vào `J12` (đó là cổng thu `DVI B RX`). Bật màn hình 720p60 và chọn đúng ngõ vào HDMI.
- [ ] **10. Trình tự cấp nguồn & ngắt nguồn an toàn:**
  - **Bật:** (a) Cắm cáp **USB-C có dữ liệu** vào cổng Debug của Dock và máy tính -> kiểm tra `ls /dev/cu.usbserial-*` (dự kiến xuất hiện 2 cổng: 1 cho JTAG, 1 cho UART) -> (b) Cắm nguồn **12 V DC5521**.
  - **Tắt:** Rút **12 V trước**, sau đó mới rút **USB-C**. **Tuyệt đối không** cắm/rút module camera khi đang có điện.

---

## 2. Xác Nhận Gate D1 (`d1_21e` ĐÃ PASS) & Gói SPI Flash 16 MiB Sẵn Sàng Nạp

> **Trạng thái Gate D1 (2026-12-02): ĐÃ ĐÓNG 100% TRÊN `SoC_Camera_AI_FPGA/impl/` (`d1_21e_west_hybrid49_p4_r2_pnr`).**  
> Bitstream nén (`5,251,468 B`), tệp `.fs`, firmware mở rộng live track-overlay (`48,536 B`, `EITS_P10_DEMO_OVERLAY=1`), và 2 bundle AI đã được đóng gói sẵn thành gói chìa-khoá-trao-tay tại **`SoC_Camera_AI_FPGA/firmware/flash_pkg_p10_d1_21e/`** *(bản lưu trữ lịch sử Gate-D1 gốc giữ nguyên bất biến tại `Documents/Report/Progress/evidence_20261201_000217_d1_closure.9mXAcc/bringup_kit/d1_21e_flash_pkg/`)*. Nếu chạy lại Gowin IDE sau này, giữ đúng cấu hình `Place_Option=4`, `Route_Option=2`, `Replicate_Resources=0`, `Clock_Route_Order=1`, `Convert_SDP32_36_to_SDP16_18=true` và `src/constraints/eits_soc_p10.cst` (West Hybrid-49).

### 2.1. Bước 1 — Kiểm tra tự động Gate D1 trên `impl/` sống (`verify_d1_signoff.sh --mode live`)

Chạy đúng **1 lệnh** từ thư mục gốc workspace `SoC_Camera_AI/` để xác nhận lại `impl/` trước khi nạp:

```bash
./SoC_Camera_AI_FPGA/tools/bringup/verify_d1_signoff.sh \
  --mode live \
  --out-dir Documents/Report/Progress/evidence_20261201_000217_d1_closure.9mXAcc/bringup_kit/d1_21e_signoff_live_out
```

Lệnh này không gọi công cụ Gowin mà kiểm tra đồng thời 4 điều kiện bắt buộc (đã xác nhận **`OVERALL : GATE_D1_SIGNOFF: PASS`, `rc=0`** trên `d1_21e` tại `bringup_kit/d1_21e_verify_d1_signoff_live.log`):
- **(a) Tổng hợp & nguồn `d1_21e`:** `impl/gwsynthesis/eits_soc_top_p10_syn_rsc.xml` có `T_Bsram="212(0)"` (tự động từ chối `226` của `d1_19` cũ!), `u_dq` = `0` BSRAM (`.BRAM_DATA(0)`), `u_dwr` = `2` BSRAM + `g_folded.u_ram` (`DWR_STYLE=3`), không còn `g_bram_dm` trong `.vg`, khớp SHA-256 `8/8` tệp cốt lõi `d1_21e` (gồm `eits_soc_p10.cst` và `p10_variants.sha256`), và timestamp `.vg`/`.rpt.txt`/`.tr`/`.vo`/`.sdf` mới hơn toàn bộ RTL sống.
- **(b) Báo cáo P&R (`eits_soc_top_p10.rpt.txt` + log):** `0 unrouted nets`, thiết bị `GW5AST-LV138FPG676AC1/I0` rev `B`, **`PRIMARY 8/8`** có đủ **CẢ `cmos_pclk_d` LẪN `u_ae350/n250_3`**, `BSRAM = 264/340 (78%)` (từ chối `292/340`), và bitstream nén `.bin = 5,251,468 B ≤ 6 MiB`.
- **(c) Timing Gate D1 (`Verification/analysis/check_p10_route.py`):** **`ROUTE_STA_D1: PASS`** (`0/184,064` setup, `0/184,064` hold, `clk=105.808 MHz`, `ddr_hclk=74.775 MHz`, `cmos_pclk=89.576 MHz`, `neural_clk=50.061 MHz`, `mem_clk=2240.143 MHz`, `clk_x1=100.947 MHz`, `clk_pix=121.918 MHz`).
- **(d) Timing gói yêu cầu AHB64 (`measure_bundle.py`):** **360/360** đường `ddr_hclk -> clk_x1` PASS (`vo_verified=360`, `sdf_clock_control_and_setup=360`, biên **`+14.343 ns`**) *(ghi chú trung thực: `bundle_summary.json` vẫn giữ nhãn `PHYSICAL SIGNOFF OPEN` về biến thiên corner/jitter chỉ xác nhận được trên silicon)*.

Chỉ nạp P10 khi lệnh trên in **`OVERALL : GATE_D1_SIGNOFF: PASS`** (mã thoát `0`).

### 2.2. Bảng SHA-256 Gate D1 PASS (`d1_21e`) & Bản đồ Phân vùng SPI Flash 16 MiB (`W25Q128` ↔ AE350 XIP)

Cả `pack_p10_flash.py` và firmware `eits_ae350_p10.bin` dùng chung bản đồ phân vùng căn lề khối xóa **64 KiB (`0x10000`)** dưới đây (tổng tải `5,865,172 B` / ảnh hợp nhất `7,995,392 B` ≤ 8 MiB / 16 MiB, dư 8 MiB trống `0xFF`):

| # | Phân vùng / Thành phần | Offset SPI / Vị trí | Kích thước (Giới hạn) | XIP AE350 | SHA-256 đã xác thực (Gate D1 PASS `d1_21e` + FW Overlay, 2026-12-02) |
|---:|---|---|---:|---|---|
| — | Netlist tổng hợp (`.vg`) | `impl/gwsynthesis/eits_soc_top_p10.vg` | `T_Bsram=212(0)` | — | `06a73b0638391871d7855ce2dadf9a588e0f83f68e01badddd1ae52766eb8b56` |
| — | Ràng buộc vật lý (`.cst`) | `src/constraints/eits_soc_p10.cst` (West Hybrid-49) | `49 BSRAM pins` | — | `d19565b5358fc0349ba835d759e87bf842d5c5bba98beb4c331b4733a634a194` |
| — | Bảng chốt RTL P10 | `Verification/pins/p10_variants.sha256` | `55/55 MATCH` | — | `16f162a3ef411fdd91a00cb4e97f86e8608a108ac47e17e48226d3ed33cd4145` |
| 0 | `bitstream` (`.fs`) | `impl/pnr/eits_soc_top_p10.fs` (`0x000000` op 54 / SRAM) | `42,049,124 B` | — | `ec7465ccdf771434172d4dbd6435c1b99ce0850160e55a07d4399679597ec67d` |
| 0 | `bitstream` (`.bin`) | SPI `0x000000` (`partitions/00_bitstream_0x000000.bin`) | `5,251,468 B` (`≤ 6 MiB`) | — | `65cdaf92aba94fb6a7e6151b457aa39df4590a12d787c28fe4a16d6df3c46b56` |
| 1 | `firmware` (Phase B, `DEMO_OVERLAY=1`) | SPI `0x600000` (`firmware/bin/eits_ae350_p10.bin`) | `48,536 B` (`≤ 64 KiB`, `73.8%`) | `0x8000_0000` | `3539b91fc4b03c9744b65bf8ea98191dd5cdc1a0418afb52195daef2764d3d1a` |
| — | *(dự trữ)* | SPI `0x610000..0x6FFFFF` | `960 KiB` | — | Đệm xóa `0xFF` |
| 2 | `program_bundle` (`P10B`) | SPI `0x700000` (`firmware/bundles/program.bundle`) | `454,448 B` (`≤ 512 KiB`) | `0x8010_0000` | `e6b0a9797c0fad9fed7eedbf565252871d90f5e468c3fe2e5aefd67ae34de13b` |
| 3 | `records_bundle` (`P10R`) | SPI `0x780000` (`firmware/bundles/records.bundle`) | `110,720 B` (`≤ 512 KiB`) | `0x8018_0000` | `c999f54a8845130c859ef1a520d8c2dbe240f3fe0534043a6cf6fd612d83ebee` |
| ★ | Ảnh SPI Flash hợp nhất | `flash_pkg_p10_d1_21e/eits_p10_spi_flash_merged.bin` | `7,995,392 B` (`≤ 16 MiB`) | — | `e04bdbb06e79d97a6b335d6105128cf27b0839badcfa8c7b01973a1b2b1c0cb5` |

*(Phase A V2B giữ nguyên bất biến: `src/board/eits_soc.bin` `5,209,290 B` `438b78f4...` / `.fs` `6bf75951...` @ `0x000000` + `src/board/eits_smoke_v2.bin` `29,316 B` `c4b21dbf...` @ `0x600000`.)*

### 2.3. Bước 2 — Xác thực gói SPI Flash `d1_21e` sẵn có (hoặc đóng gói lại bằng `pack_p10_flash.py`)

**Kiểm tra gói Phase B `d1_21e` đã đóng gói sẵn (khuyến nghị chạy trước khi nạp):**
```bash
python3 -B SoC_Camera_AI_FPGA/tools/bringup/pack_p10_flash.py \
  --verify SoC_Camera_AI_FPGA/firmware/flash_pkg_p10_d1_21e
(cd SoC_Camera_AI_FPGA/firmware/flash_pkg_p10_d1_21e && shasum -a 256 -c SHA256SUMS.txt)
```

**Đóng gói Phase A (V2B Safe Smoke Baseline):**
```bash
python3 -B SoC_Camera_AI_FPGA/tools/bringup/pack_p10_flash.py \
  --mode v2b \
  --bitstream SoC_Camera_AI_FPGA/src/board/eits_soc.bin \
  --fs SoC_Camera_AI_FPGA/src/board/eits_soc.fs \
  --firmware SoC_Camera_AI_FPGA/src/board/eits_smoke_v2.bin \
  --out-dir /tmp/eits_pack_v2b
```

**Đóng gói lại Phase B (nếu rebuild `impl/` hoặc firmware trong tương lai):**
```bash
python3 -B SoC_Camera_AI_FPGA/tools/bringup/pack_p10_flash.py \
  --mode p10 \
  --bitstream SoC_Camera_AI_FPGA/impl/pnr/eits_soc_top_p10.bin \
  --fs SoC_Camera_AI_FPGA/impl/pnr/eits_soc_top_p10.fs \
  --firmware SoC_Camera_AI_FPGA/firmware/bin/eits_ae350_p10.bin \
  --program-bundle SoC_Camera_AI_FPGA/firmware/bundles/program.bundle \
  --records-bundle SoC_Camera_AI_FPGA/firmware/bundles/records.bundle \
  --out-dir SoC_Camera_AI_FPGA/firmware/flash_pkg_p10_d1_21e
```
*(Ghi chú: truyền cả `--bitstream .bin` và `--fs .fs` sẽ kiểm tra header `GW5AST-LV138FPG676AC1/I0` rev `B`, `Compress: ON`, `CRCCheck: ON`, `JTAGAsRegularIO: OFF` và đối chiếu byte-chính-xác `.fs == .bin`. Nếu muốn nạp chế độ tethered UART2 2 phân vùng, chỉ cần bỏ hai cờ `--program-bundle` và `--records-bundle`.)*

### 2.4. Bước 3 — Kiểm tra nhận diện JTAG đúng chip `GW5AST-138B` (khi đã cắm board)

Trước khi thực hiện lệnh nạp đầu tiên, xác nhận máy tính nhìn thấy đúng chip `GW5AST-138` trên chuỗi JTAG:
```bash
# Cách 1 — Gowin programmer_cli (khuyến nghị chính):
/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/Programmer/bin/programmer_cli \
  --device GW5AST-138B --cable "Gowin USB Cable(FT2CH)" --operation_index 0

# Cách 2 — openFPGALoader (dự phòng; id tangmega138k trên bản Pro [CHƯA KIỂM]):
/opt/homebrew/bin/openFPGALoader -b tangmega138k --detect
```
Nếu không thấy đúng họ `GW5AST-138` -> **DỪNG NGAY**, kiểm tra `SW1` (cả hai cực ON), `SW3` (không giữ), cáp USB-C dữ liệu và nguồn 12 V.

---

## 3. Phase A — Bring-Up An Toàn (V2B Smoke Baseline)

> **Tại sao luôn chạy Phase A trước Phase B?**  
> Ảnh V2B (`src/board/eits_soc.{fs,bin}` + `eits_smoke_v2.bin`) đã đóng timing 0 vi phạm và tách biệt hoàn toàn lớp nền (AE350 XIP `0x600000`, UART2 qua BL616 `P15/N16`, DDR3 + vòng kiểm PRBS/CRC, HDMI 720p59.93, camera OV5640 PMOD SCCB/PCLK) khỏi hệ AI P10.

### 3.1. Nạp Phase A (mặc định `--dry-run`; khuyến nghị thử `--sram-only` trước!)

1. **Xem trước lệnh nạp an toàn (`--dry-run`, không chạm phần cứng):**
   ```bash
   # Cách an toàn nhất (chỉ ghi firmware @ 0x600000 vào Flash, nạp bitstream vào SRAM để KHÔNG đè Flash 0x000000):
   ./SoC_Camera_AI_FPGA/tools/bringup/flash_tang138k.sh \
     --phase a --pack-dir /tmp/eits_pack_v2b --tool gowin --sram-only

   # Hoặc nạp cố định vào SPI Flash (ghi đè 0x000000 + 0x600000):
   ./SoC_Camera_AI_FPGA/tools/bringup/flash_tang138k.sh \
     --phase a --pack-dir /tmp/eits_pack_v2b --tool gowin
   ```
   *(Để dùng `openFPGALoader` thay Gowin CLI, đổi `--tool gowin` thành `--tool openfpgaloader`.)*

2. **Thực thi nạp lên board (CHỈ khi người vận hành đã xác nhận phần cứng sẵn sàng):** thêm cờ **`--confirm-flash`** vào cuối câu lệnh trên. Nếu nạp cố định SPI Flash (không dùng `--sram-only`), ngắt nguồn 12 V chờ 3 giây rồi cấp điện lại.

### 3.2. Mở terminal UART2 & đối chiếu kết quả Phase A

```bash
ls /dev/cu.usbserial-*
screen /dev/cu.usbserial-XXXX 115200
```
*(Thoát `screen`: nhấn `Ctrl-A`, rồi `k`, rồi `y`.)*

**Bảng trạng thái 5 LED Dock (`USR_LED.0..4`, tích cực mức thấp, mờ ~0.4 mA):**

| LED | Chân FPGA | Ý nghĩa trong Phase A (V2B Smoke) & Phase B (P10) |
|---|---|---|
| **`LED0`** | `J14` | Nhấp nháy **~1–1.5 Hz** ("nhịp tim" — PLL CPU + Neural khoá / firmware đang sống). Đứng yên = treo! |
| **`LED1`** | `R26` | Sáng = **DDR3 hiệu chuẩn xong (`RUN`)** |
| **`LED2`** | `L20` | Sáng = **HDMI lên** (PLL TMDS khoá + DVI TX đã nhả reset) |
| **`LED3`** | `M25` | Sáng = **Camera OV5640 lên** (`cfg_done=1` + `PCLK` sống) |
| **`LED4`** | `N21` | **Sáng = CÓ LỖI** (cờ dính phần cứng hoặc `SMOKE: FAIL`); **Tắt = bình thường** |

**Trình tự UART & màn hình mong đợi trong Phase A (`[CHƯA KIỂM trên board]`):**
1. Banner `FW: ae350_smoke ...`, `SYS: ...`, `VID-ID: PASS` -> `LED0` nhấp nháy ~1 Hz.
2. Màn hình HDMI `J11` hiện **10 thanh màu** (trắng–vàng–lục lam–lục–tím–đỏ–lam–đen–trắng–vàng) -> `LED2` sáng.
3. `VID-SHELL: PASS state=RUN(7)` -> `LED1` sáng -> ~0.3 s nhiễu PRBS -> `VID-LOOP: PASS` (CRC vào = CRC ra, 0 lệch).
4. `CAM: cfg_done=1 pclk_khz≈84000`, `CAM-SUM: PASS` -> `LED3` sáng -> **màn hình HDMI chuyển sang hình camera trực tiếp**.
5. Dòng tổng **`SMOKE: PASS`**, `LED4` tắt, sau đó mỗi giây in một dòng `VID: ...`.
6. **Kiểm tra UART2 RX (bắt buộc trước khi qua Phase B!):** gõ phím **`v`** trên terminal -> phải thấy dòng `VID-SRC: PASS mode=BARS(1) ...` (chứng minh đường RX `V16 & N16` thông suốt; gõ thêm `v` tới `AUTO(0)`). Gõ **`r`** để chạy lại toàn bộ tự kiểm.

> **Tiêu chí chuyển sang Phase B:** `LED0` nhấp nháy, `LED1/2/3` sáng, `LED4` tắt, `SMOKE: PASS`, màn hình HDMI hiện hình camera rõ nét, và phím `v` có phản hồi qua UART2 RX.

---

## 4. Phase B — Chạy Demo Trực Tiếp P10 (Standalone SPI Flash HOẶC Tethered UART2)

### 4.1. Bước B1 — Nạp gói P10 (`flash_tang138k.sh --phase b`)

1. **Xem trước kế hoạch nạp (`--dry-run`) dùng trực tiếp gói Gate-D1 `d1_21e` đã đóng gói sẵn:**
   ```bash
   # Khuyến nghị cho bản chạy thử đầu tiên (giữ nguyên Flash 0x000000, nạp FW+bundles vào Flash & bitstream vào SRAM):
   ./SoC_Camera_AI_FPGA/tools/bringup/flash_tang138k.sh \
     --phase b --pack-dir SoC_Camera_AI_FPGA/firmware/flash_pkg_p10_d1_21e --tool gowin --sram-only

   # Hoặc nạp cố định đầy đủ 4 phân vùng vào SPI Flash theo đúng thứ tự an toàn BRINGUP.md §3.2
   # (0x000000 .fs TRƯỚC, sau đó 0x600000 FW, 0x700000 P10B, 0x780000 P10R):
   ./SoC_Camera_AI_FPGA/tools/bringup/flash_tang138k.sh \
     --phase b --pack-dir SoC_Camera_AI_FPGA/firmware/flash_pkg_p10_d1_21e --tool gowin

   # Tùy chọn backend dự phòng openFPGALoader:
   ./SoC_Camera_AI_FPGA/tools/bringup/flash_tang138k.sh \
     --phase b --pack-dir SoC_Camera_AI_FPGA/firmware/flash_pkg_p10_d1_21e --tool openfpgaloader
   ```
   *(Lưu ý: `--strategy merged` cũng được hỗ trợ nếu muốn nạp 1 tệp hợp nhất `eits_p10_spi_flash_merged.bin` tại `0x000000`, nhưng ghi `.bin` trực tiếp vào `0x000000` được đánh dấu `[CHƯA KIỂM trên board]` — ưu tiên `--strategy partitions` dùng `.fs` op 54 + từng phân vùng `.bin` op 56.)*

2. **Nạp thật lên board:** thêm `--confirm-flash`. Sau khi hoàn tất chế độ nạp cố định, đóng mọi cửa sổ `screen` đang mở cổng serial, sau đó **tắt 12 V -> đợi 3 giây -> mở `live_p10_demo.py` trước (hoặc ngay lúc cắm 12 V)** để không bỏ lỡ dòng chẩn đoán khởi động.

### 4.2. Bước B2 — Chạy Giao Diện Demo Trực Quan Trên Mac (`mac_p10_demo_gui.py`) hoặc Console (`live_p10_demo.py`)

Cả hai công cụ đều chạy thẳng bằng Python sẵn có trên macOS (`tkinter`, `Pillow`, `numpy`, `ffmpeg`, `termios` — **không cần `pip install`**).

#### Phương án B2-0 — Giao diện Demo Trực Quan giống bản Mac (`mac_p10_demo_gui.py`, KHUYẾN NGHỊ TRÌNH DIỄN)

`mac_p10_demo_gui.py` nhận luồng gói `tracks` (`type=4`) + `violation` + `status` qua UART2 COBS + ACK từ firmware mở rộng (`EITS_P10_DEMO_OVERLAY=1`), vẽ đúng phong cách `AI/code/public_data/demo_video.py` (khung màu theo `#track_id`, nét dày khi quan sát / nét mảnh khi ngoại suy, nội suy mượt 30–60 FPS giữa các khung AI ~5 FPS, quỹ đạo di chuyển, hộp đầu xanh/đỏ theo mũ bảo hiểm, hộp biển số vàng + OCR, vạch đếm/vùng dừng đèn đỏ, đèn giao thông, HUD tiếng Việt & bảng cảnh báo vi phạm trực tiếp):

```bash
# 1) Giống demo trên Mac 100% — Video HDMI 720p60 thật từ J11 (qua USB HDMI Capture Card) + khung AI trực tiếp:
python3 SoC_Camera_AI_FPGA/firmware/target/ae350_smoke/tools/mac_p10_demo_gui.py --list-cameras
python3 SoC_Camera_AI_FPGA/firmware/target/ae350_smoke/tools/mac_p10_demo_gui.py \
  --port /dev/cu.usbserial-XXXX \
  --capture 0 \
  --no-upload \
  --jsonl /tmp/eits_p10_demo.jsonl \
  --record /tmp/eits_p10_live_demo.mp4

# 2) Không cần USB HDMI Capture Card — chỉ cắm 1 cáp USB-C UART duy nhất (nền Canvas 1280x720 trực quan):
python3 SoC_Camera_AI_FPGA/firmware/target/ae350_smoke/tools/mac_p10_demo_gui.py \
  --port /dev/cu.usbserial-XXXX \
  --no-upload \
  --jsonl /tmp/eits_p10_demo.jsonl

# 3) Xem thử ngay giao diện trên Mac (mô phỏng trực tiếp luồng COBS từ board, chưa cần cắm phần cứng):
python3 SoC_Camera_AI_FPGA/firmware/target/ae350_smoke/tools/mac_p10_demo_gui.py --demo-sim

# 4) Tự kiểm tra headless trước khi lên board:
python3 SoC_Camera_AI_FPGA/firmware/target/ae350_smoke/tools/mac_p10_demo_gui.py --self-test
```
*(Ghi chú: bỏ `--no-upload` nếu cần nạp bundle qua UART2; thêm `--attach-live` nếu mở GUI sau khi board đã boot xong và đang stream COBS.)*

#### Phương án B2-1 — Console dòng lệnh thuần (`live_p10_demo.py`, Standalone SPI Flash Boot, < 2 giây)

Kiểm tra offline bằng `python3 SoC_Camera_AI_FPGA/firmware/target/ae350_smoke/tools/live_p10_demo.py --self-test`. Khi đã nạp đủ 4 phân vùng (`0x000000`, `0x600000`, `0x700000`, `0x780000`), firmware tự đọc `P10B` tại XIP `0x8010_0000` và `P10R` tại `0x8018_0000`, chép word 32-bit vào DDR, xác thực đầy đủ SHA-256 + bảng DESC/PARAM + CRC-32 rồi vào vòng lặp AI ngay:

```bash
python3 SoC_Camera_AI_FPGA/firmware/target/ae350_smoke/tools/live_p10_demo.py \
  --port /dev/cu.usbserial-XXXX \
  --baud 115200 \
  --no-upload \
  --ready-timeout-s 30 \
  --jsonl /tmp/eits_p10_demo.jsonl \
  --raw-capture /tmp/eits_p10_raw.bin
```
*(Nếu cắm máy tính sau khi board đã khởi động xong và đang stream COBS, thêm cờ `--attach-live` để gắn trực tiếp vào luồng sự kiện mà không chờ `P10-FW: READY\0`. Nếu muốn ép dùng thư viện chuẩn `termios` kể cả khi có `pyserial`, thêm `--prefer-termios`.)*

#### Phương án B2-2 — Tethered UART2 Bundle Upload (Dự phòng khi Flash chưa có bundle / thử trọng số mới, ~60–90 giây)

Nếu vùng Flash `0x700000`/`0x780000` trống (`0xFF`) hoặc sai chữ ký, firmware tự in thông báo và **chuyển mượt sang chế độ chờ nạp qua UART2** (`eits_p10_boot_receive`). Chạy:

```bash
python3 SoC_Camera_AI_FPGA/firmware/target/ae350_smoke/tools/live_p10_demo.py \
  --port /dev/cu.usbserial-XXXX \
  --baud 115200 \
  --program SoC_Camera_AI_FPGA/firmware/bundles/program.bundle \
  --records SoC_Camera_AI_FPGA/firmware/bundles/records.bundle \
  --end-timeout-ms 60000 \
  --timeout-ms 500 \
  --jsonl /tmp/eits_p10_demo.jsonl
```
*(Ghi chú: `--program` và `--records` đã mặc định trỏ sẵn tới `SoC_Camera_AI_FPGA/firmware/bundles/{program,records}.bundle`. Cờ `--end-timeout-ms 60000` rất quan trọng vì gói `END` cần thời gian cho CPU tính hai vòng SHA-256 trên 565 KB DDR không cache!)*

### 4.3. Bước B3 — Đầu Ra Mong Đợi Khi Demo Hoạt Động Đúng

1. **Giai đoạn chẩn đoán khởi động (trước `READY`, chế độ polling mặc định `MIE=0`, WDT `ATCWDT200 @ 0xF050_0000`):**
   - In rõ từng dòng:
     - `SYS:` (ID `0x53595331`, BUILD, CLK_INFO 50/50 MHz, STATUS, FEATURES)
     - `ENG:` (ID `0x45495453`, VERSION, CAPS)
     - `CAM:` (`cfg_done=1`, `pclk_khz≈84000`)
     - `VID:` (DDR3 `RUN`, TMDS lock, DVI released)
     - `WDT: IDREV=0x03002xxx (ATCWDT200 hw=1)` (đọc chỉ-đọc `IdRev` trước khi nạp bundle; bước kích hoạt `WrEn=0x5AA5` -> `Ctrl` / `Restart=0xCAFE` chạy ngay trước `P10-FW: READY` tại `main_p10.c:257`)
     - `PLIC-PROBE: EXT_INT[0..7]=[...] pend0=0x... pend1=0x... (irq=0)` (kết quả dò không xâm lấn qua `IRQX_FORCE 0x344` — **ghi lại dòng này cho Phase C!**)
   - Nạp & xác thực bundle:
     - Từ SPI Flash XIP (< 2 s): `P10-FW: loaded bundles from SPI flash XIP (0x80100000 454448 B + 0x80180000 110720 B)`
     - Hoặc qua UART2 (~60–90 s): `P10-FW: waiting for the bundles on UART2 (454448 + 110720 B)`
   - Tiếp theo: `P10-FW: bundle staged, engine up` -> **`P10-FW: READY`** (`\0`).
2. **Màn hình HDMI `J11`:** hình camera 720p59.93 sáng rõ, mượt, không đen hoặc nhảy nhiễu.
3. **5 LED Dock:** `LED0` nhấp nháy ~1.5 Hz, `LED1` (DDR3) sáng, `LED2` (HDMI) sáng, `LED3` (Camera) sáng, `LED4` (lỗi) **tắt**.
4. **Console `live_p10_demo.py`:**
   - Liên tục xuất sự kiện `status` ở tốc độ **~4–6 FPS** (`frame_seq` tăng đều, `det_count`, `faults=0`, bộ đếm `ACK` tăng liên tục không bị kẹt sau frame 1).
   - Khi có người đi xe máy không đội mũ hoặc vi phạm vạch dừng / ngược chiều / quá tốc độ trong làn demo: xuất sự kiện **`violation`** kèm loại vi phạm và chuỗi **OCR biển số**; toàn bộ sự kiện được lưu vào `--jsonl` để phân tích lại sau buổi demo.

---

## 5. Phase C — Khám Phá PLIC `EXT_INT[0..7]` qua `IRQX_FORCE (0x344)` & Chuyển Sang Sản Xuất

### 5.1. Tại sao bản Demo chạy Polling Mode (`MIE=0`) mặc định?

Trong nhân cứng Gowin `RiscV_AE350_SOC` (`MUG1029` `ae350.h`), các PLIC ID `5..10` thuộc ngoại vi nội (`5=SPI2`, `6=I2C`, `7=GPIO`, `8=UART1`, `9=UART2`, `10=DMAC`), và tệp cấu hình `riscv_ae350_soc.ipc` đang bật `I2C/GPIO/UART2/DMAC/RTC`. Vì vậy nếu firmware bật bừa ID `4..11` cùng `mstatus.MIE=1`, bất kỳ ngắt mức (level-triggered) nào từ ngoại vi nội có thể gây bão ngắt không xóa được.

Vòng lặp `eits_p10_app.c` đã thiết kế sẵn cơ chế polling sạch trên `EITS_ENG_STATUS`, `PRE_DONE`, và `CAMR`, nên build Demo mặc định đặt `cfg.enable_irq = 0` và `MIE = 0`.

### 5.2. Quy trình xác nhận 8 PLIC ID thật trên silicon (`IRQX_FORCE` = `0xE800_0344`)

1. **Thu kết quả tự động lúc khởi động Phase B:**
   - Firmware khởi động (với `MIE = 0`) tự chạy bộ dò `PLIC-PROBE`: lần lượt ghi `1 << k` (`k = 0..7`) vào thanh ghi `EITS_P10_ENGINE_BASE + EITS_P10_IRQX_FORCE` (**`0xE800_0344`**), đọc thanh ghi `PLIC_PENDING` (`0xE400_1000` cho ID `0..31` và `0xE400_1004` cho ID `32..63`), tìm đúng bit mới chuyển từ `0 -> 1`, rồi ghi `0` trả về `0xE800_0344`.
   - Sao chép nguyên văn dòng `PLIC-PROBE: EXT_INT[0..7]=[...] pend0=0x... pend1=0x... (irq=0)` từ cửa sổ console lúc khởi động (hoặc lưu toàn bộ output console bằng `| tee /tmp/eits_p10_console.log`; lưu ý `--raw-capture` chỉ ghi các khung nhị phân COBS sau `P10-FW: READY\0`).
2. **Đối chiếu chéo:**
   - Xác nhận đủ 8 ID hợp lệ khác `0` và **không trùng** dải ngoại vi nội `5..10`. (Theo `ae350.h` dự kiến có các ngắt `GP0=4`, `GP1=11`, `GP6=16`, `GP9=19`, `GP10=20`... — **chỉ tin giá trị đo thực từ `PLIC-PROBE` trên silicon**.)
3. **Kích hoạt lại ngắt PLIC (sau khi Demo Phase B thành công):**
   - Cập nhật bảng ánh xạ `EXT_INT[0..7]` trong `eits_irq.c` theo 8 ID đo được.
   - Biên dịch lại với `-DEITS_P10_ENABLE_PLIC_IRQ=1`, chạy lại toàn bộ bộ test host (`host-all`, `fw2`, `fw3`), sau đó chạy soak test ≥ 30 phút trên board để xác nhận không có bão ngắt hay rơi frame.
4. **Hoàn thiện triển khai hiện trường:**
   - Huấn luyện & nghiệm thu trọng số sản xuất (`B09`/`B11`).
   - Hiệu chuẩn ma trận homography `PRE_HOMO` (`0xE800_0120..0x13C`) và tọa độ làn/vạch dừng theo góc lắp đặt camera thực tế.

---

## 6. Cây Quyết Định Khắc Phục Sự Cố (Troubleshooting Decision Tree)

Tra cứu từ trên xuống theo đúng triệu chứng quan sát đầu tiên trên bàn thí nghiệm:

| # | Triệu chứng quan sát | Nguyên nhân gốc có thể | Cách kiểm tra & khắc phục chính xác |
|---|---|---|---|
| **T1** | **Không thấy cổng `/dev/cu.usbserial-*` trên macOS** (hoặc JTAG không nhận chip) | 1) Công tắc `SW1` đang hở (BL616 bị tắt)<br>2) Đang giữ nút `SW3` lúc cấp điện<br>3) Cáp USB-C chỉ sạc, không có dây dữ liệu | 1) Gạt **cả hai cực `SW1` về ĐÓNG/ON** (`EN=1, MODE=1`).<br>2) Thả `SW3`, rút nguồn 12 V và USB-C, cắm lại USB-C trước rồi mới cắm 12 V.<br>3) Thử cáp USB-C truyền dữ liệu khác và chạy `programmer_cli --device GW5AST-138B --operation_index 0`. |
| **T2** | **`LED0` KHÔNG nhấp nháy** (tắt hẳn hoặc sáng cứng) sau 3 giây cấp nguồn 12 V | 1) Nguồn 12 V chưa cấp hoặc sụt áp<br>2) Quên tháo LCD `J20` khiến `rst_n` (`K16`) bị kéo thấp<br>3) Bitstream chưa nạp hoặc `u_pll_ae350` / `u_pll_neural` không khoá | 1) Rút nguồn, đo lại jack 12 V DC5521 (11–13 V, đúng cực).<br>2) Rút hoàn toàn màn hình LCD khỏi `J20`; kiểm tra nút reset `K16` không kẹt.<br>3) Nạp lại ảnh Phase A V2B vào SRAM (`--sram-only`) để kiểm chứng nguồn & dao động 50 MHz (`P16`). |
| **T3** | **`LED0` nhấp nháy nhưng KHÔNG có một byte log UART nào** | 1) Chọn nhầm cổng `usbserial` (BL616 có 2 cổng: JTAG và UART)<br>2) Chưa nạp firmware vào `0x600000`, hoặc `u_ae350/n250_3` bị rớt khỏi `PRIMARY 8/8` làm hỏng XIP<br>3) Chân kép `P15` (`PUDC_B`, cặp vi sai với `P16` 50 MHz) bất thường trên silicon | 1) Thử cổng `/dev/cu.usbserial-*` còn lại ở `115200 8N1` (không flow control).<br>2) Kiểm tra báo cáo `verify_d1_signoff.sh`: chắc chắn `u_ae350/n250_3` nằm trong `PRIMARY 8/8`; nạp lại firmware `0x600000` (op 56 verify).<br>3) Kẹp bộ USB-UART 3.3 V ngoài vào **`J23` chân 1 (`U16` TX) / chân 2 (`V16` RX) + GND** để tách biệt lỗi `P15/N16` với lỗi boot AE350. |
| **T4** | **Log UART hiện ra bình thường, nhưng gõ phím `v`/`r` (Phase A) hoặc upload/ACK (Phase B) KHÔNG có phản hồi** | **Bẫy cổng AND trên UART2 RX (`V16 & N16`)**: một trong hai chân đang bị kéo thấp do tải trên `J23`, `SW1` sai, hoặc `N16` lỗi mức | 1) Rút mọi dây/module khỏi đầu nối **`J23`**.<br>2) Xác nhận `SW1` cả hai cực ĐÓNG/ON và `SW3` nhả.<br>3) Kiểm tra không có tiến trình `screen`/`cu` khác đang chiếm cùng `/dev/cu.usbserial-*` (`lsof /dev/cu.usbserial-*`).<br>4) Nếu `N16` lỗi trên board: build phương án dự phòng với `UART_RX_SEL=1` (chỉ `V16`) và nối USB-UART 3.3 V vào `J23`. |
| **T5** | **Log in liên tục `TRAP: mcause=... mepc=... mtval=...`** (`mcause=5` load fault, `mcause=7` store fault) | 1) Nạp nhầm firmware cũ (trước Dec 1, 37,264 B, ghi sai thanh ghi DW WDT vào `0xF050_0000`)<br>2) Truy cập DDR khi DDR3 chưa khoá hoặc truy cập byte/halfword qua cầu AHB64 | 1) Kiểm tra SHA-256 tệp `firmware/bin/eits_ae350_p10.bin` khớp `firmware/SHA256SUMS.txt` (bản mới đã sửa `ATCWDT200`).<br>2) Kiểm tra `LED1` (DDR3 RUN) và dòng `VID:`/`DDRX.STATUS`.<br>3) Tra `mepc` trong tệp `.map`/`.elf` để xác định đúng hàm gây trap. |
| **T6** | **Phase B báo XIP Flash bundle không hợp lệ / trống và lùi về chờ UART2** | 1) Chưa nạp `program.bundle` (`0x700000`) / `records.bundle` (`0x780000`)<br>2) XIP trên silicon không ánh xạ vượt 64 KiB (hoặc nạp lệch offset) | 1) Kiểm tra lại `flash_manifest.txt` và log `exFlash C Bin Verify` cho `0x700000` và `0x780000`.<br>2) Chạy ngay **Phương án B2-2 (Tethered UART2 Upload)** với `live_p10_demo.py` (không dùng `--no-upload`) để vẫn chạy được Demo ngay lập tức mà không bị chặn bởi XIP > 64 KiB! |
| **T7** | **Upload UART2 bị timeout tại gói `END`** | Hai vòng SHA-256 trên 565 KB DDR không cache mất lâu hơn timeout mặc định | Tăng `--end-timeout-ms 60000` (hoặc `90000`), đảm bảo `LED1` (DDR3 RUN) đã sáng trước khi upload. |
| **T8** | **`LED1` tắt / `VID-SHELL: FAIL` / `FAIL DDR calibration/link`** | 1) Lỗi hiệu chuẩn DDR3 trên bộ tuần tự (`SHELL` kẹt `cause 0xC/0xB` vs `MIN` kẹt `detail[2]=1` khởi động lại lặp)<br>2) Nguồn 12 V yếu / không ổn định | 1) Lưu ý cấu hình hiện tại: `SoC_Camera_AI_FPGA.gprj` biên dịch bộ tuần tự `seq_min` (MIN) dù `VID.CAPS[1]` báo SHELL.<br>2) Quay lại Phase A so sánh trực tiếp biến thể `V2A-SHELL` và `V2A-MIN` (theo `DEMO_V2.md` §8) và ghi lại `SHELL_DIAG`, `T_LOCK`, `T_CALIB`. |
| **T9** | **`LED2` tắt hoặc màn hình HDMI đen / không có tín hiệu** | 1) Cắm nhầm sang cổng `J12` (DVI B RX) thay vì `J11` (DVI A TX)<br>2) Màn hình không nhận 720p @ 59.93 Hz<br>3) PLL TMDS không khoá (PLL này không tự thử lại) | 1) Chuyển cáp sang **`J11`**.<br>2) Kiểm tra `LED2` và `VID: status` bit 8 (`TMDS_LOCK_Q`) + bit 9 (`DVI released`).<br>3) Nhấn nút reset `K16` hoặc cấp lại nguồn 12 V; nếu `LED2` vẫn tắt, thử màn hình/cáp HDMI khác. |
| **T10** | **`LED3` tắt / `CAM: FAIL no-sensor` hoặc `CFG_ERROR`** | 1) Cắm lệch hoặc ngược chiều chân 1 trên `J24/J26`<br>2) Thiếu điện trở kéo lên SCCB trên `B24 (SCL)` / `C24 (SDA)`<br>3) Bank 4/5 chưa ở 3.3 V hoặc DDR3 chưa RUN (vì `XCLK` 24 MHz lấy từ PLL của shell DDR3) | 1) Ngắt điện, kiểm tra chiều chân 1 và đối chiếu bảng chân J24/J26 ở Mục 1.<br>2) Xác nhận `LED1` (DDR3) sáng và DMM đo `VCCIO` Bank 4/5 = **3.3 V**.<br>3) **Lắp thêm 2 điện trở `4.7 kΩ`** kéo từ `B24 (J24 p12)` và `C24 (J24 p11)` lên `+3V3`. |
| **T11** | **Hình camera có nhiễu/rách/sai màu hoặc bit MSB (`D7`) lỗi** | 1) `cmos_pclk_d` rớt khỏi `PRIMARY 8/8` trong P&R<br>2) Cảm biến OV5640 xuất dữ liệu ở cạnh lên thay vì cạnh xuống (`0x4740=0x20`), ăn mất biên hold (`2.8 ns` Fast)<br>3) Xuyên nhiễu giữa `XCLK (H15)` và `D7 (H14)` hoặc cáp PMOD lỏng | 1) Kiểm tra `verify_d1_signoff.sh` xác nhận `cmos_pclk_d` nằm trên `PRIMARY`.<br>2) Cắm chặt đầu nối PMOD (giữ dây ngắn, tránh dây nối dài làm nhiễu `H15 -> H14`).<br>3) Trong Phase A bấm `v` chuyển sang `BARS` / `PRBS` để chứng minh DDR3+HDMI sạch rồi mới cô lập pha PCLK của OV5640. |
| **T12** | **Console dừng lại sau đúng 1 sự kiện đầu tiên sau `P10-FW: READY`** | Đang mở terminal thường (`screen`) thay vì `live_p10_demo.py`, nên không có gói COBS ACK gửi ngược lại cho firmware | Đóng `screen`, chạy `live_p10_demo.py --port /dev/cu.usbserial-XXXX --no-upload` (đảm bảo chỉ duy nhất 1 tiến trình mở cổng serial). |
| **T13** | **Có sự kiện `status` liên tục nhưng không thấy `violation` hay OCR biển số** | 1) Build firmware chưa bật cấu hình làn demo (`EITS_P10_DEMO_SITE=1`) nên chỉ còn luật `no_helmet`<br>2) Đối tượng chưa đi vào vùng làn/vạch dừng hoặc chưa kích hoạt vi phạm (xe tuân thủ không phát OCR) | 1) Xác nhận bản build firmware đã bật `EITS_P10_DEMO_SITE=1` (có 1 làn 720p chuẩn cho demo).<br>2) Thử kích hoạt trường hợp dễ nhất (`no_helmet` / đi qua vạch dừng trong khung hình camera) và kiểm tra `det_count > 0` trên dòng `status` và tệp `--jsonl`. |

---

## 7. Danh Mục Công Cụ & Bằng Chứng Bring-Up Kit

| Thành phần | Đường dẫn | Vai trò |
|---|---|---|
| Kiểm chứng Gate D1 hậu P&R | `SoC_Camera_AI_FPGA/tools/bringup/verify_d1_signoff.sh` | Kiểm tra (a) `BSRAM=212` + `d1_21e` provenance (`8/8` SHAs), (b) `0 unrouted` + `PRIMARY 8/8` + `BSRAM=264/340`, (c) `check_p10_route.py`, (d) `measure_bundle.py` (360 đường) |
| Đóng gói SPI Flash 16 MiB | `SoC_Camera_AI_FPGA/tools/bringup/pack_p10_flash.py` | Đóng gói tất định per-partition + merged image + CRC-32/SHA-256 manifest + `--verify` + `--self-test` |
| Gói SPI Flash P10 Gate-D1 sẵn nạp | `SoC_Camera_AI_FPGA/firmware/flash_pkg_p10_d1_21e/` | Gói chìa-khoá-trao-tay 4 phân vùng `d1_21e` + `eits_p10_spi_flash_merged.bin` + `PROVENANCE.md` + `SHA256SUMS.txt` (bản sao tại `bringup_kit/d1_21e_flash_pkg/`) |
| Trình nạp an toàn (Dry-run mặc định) | `SoC_Camera_AI_FPGA/tools/bringup/flash_tang138k.sh` | Hỗ trợ cả Gowin `programmer_cli` và `openFPGALoader` cho Phase A (V2B) & Phase B (P10); bắt buộc `--confirm-flash` mới chạm phần cứng |
| Giao diện Demo Trực Quan trên Mac (giống `demo_video.py`) | `SoC_Camera_AI_FPGA/firmware/target/ae350_smoke/tools/mac_p10_demo_gui.py` | Nhận gói `tracks` + `violation` + `status` (COBS + ACK), vẽ khung màu/ID/mũ/biển số OCR/quỹ đạo/đèn/HUD lên video USB HDMI Capture (`--capture`) hoặc Canvas (`--canvas`), hỗ trợ `--demo-sim` & `--record` |
| Console Demo trực tiếp + COBS ACK | `SoC_Camera_AI_FPGA/firmware/target/ae350_smoke/tools/live_p10_demo.py` | Upload UART2 (tùy chọn) + đọc chẩn đoán khởi động + giải mã COBS trực tiếp (`status`/`tracks`/`violation`) + gửi ACK liên tục |
| Thư mục bằng chứng Bring-Up Kit | `Documents/Report/Progress/evidence_20261201_000217_d1_closure.9mXAcc/bringup_kit/` | Lưu toàn bộ log `--self-test`, `--dry-run`, `d1_21e_verify_d1_signoff_live.log`, `d1_21e_flash_dryrun.log`, và `d1_21e_flash_pkg/` |
