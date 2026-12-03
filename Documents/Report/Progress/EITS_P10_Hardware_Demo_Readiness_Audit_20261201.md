# Báo cáo Kiểm toán Sẵn sàng Thực nghiệm & Demo Phần cứng (RTL + DV + Firmware + Bring-Up)

- **Ngày kiểm toán**: 2026-12-01 (`23:19 +07`)
- **Mục tiêu phần cứng**: Sipeed Tang Mega 138K Pro Dock (`GW5AST-LV138FPG676AC1/I0` rev B, Gowin EDA `V1.9.12.03`)
- **Ứng viên RTL hiện tại**: `d1_20` (đã đối chiếu 14/14 SHA-256 trong `audit/promoted_d1_20/SHA256SUMS.txt`)
- **Phương pháp**: Kiểm toán chéo độc lập 5 vai trò (`rtl-auditor`, `dv-auditor`, `fw-auditor`, `bringup-auditor`, `readiness-verifier`), chỉ đọc trên mã nguồn, constraint, log DV, nhị phân firmware và đặc tả Gowin AE350 (`MUG1029`/`ATCWDT200`).

---

## 1. Kết luận tổng thể: **CHƯA SẴN SÀNG (`NOT READY`)** cho demo phần cứng live hôm nay

| Lớp hệ thống | Mức sẵn sàng | Tóm tắt thực trạng (có bằng chứng) |
|---|---:|---|
| **RTL & Physical** | **70%** | RTL chức năng/CDC/băng thông DDR3 (`d1_20`) sạch và không có hazard mới; **nhưng Gate D1 vẫn MỞ** (`0` bitstream `d1_20` đã route+STA sạch) và **lượt P&R IDE đang chạy lại đang route nhầm netlist `d1_19` cũ**. |
| **DV & Signoff** | **65%** | Toán học 4 mô hình (`129/129`), ICD (`204/204`), DDR arbiter (`40,5M` + `443,6M`), Verilator coverage (`53/53`) rất vững; **nhưng `tb_eits_p10_eng_xing` chưa chạy trên `d1_20` (`DWR_STYLE=3`), `p10_ahb64` mới chạy 3/10 quick, `0/360` `bundle_timing`, và stub mô phỏng che hoàn toàn AE350/DDR3 PHY/OV5640/HDMI thật**. |
| **Firmware & Host Demo** | **60%** | `main_p10.c` **là ứng dụng AI 4 mô hình chạy liên tục thật** (không phải shell giả), bản đồ DDR3/CSR/AHB64 word-access chuẩn 100%; **nhưng có 3 lỗi P0 sẽ làm kẹt/treo ngay trên mạch thật** (WDT sai register map, PLIC ID `4..11` đụng ngoại vi nội bộ AE350, thiếu host client gửi COBS ACK làm kẹt UART sau 1 frame) + binary `.bin` trong repo bị cũ. |
| **Bring-Up & Demo** | **15%** | **0% lịch sử chạy trên silicon thật** (`V0`–`P10` chưa từng nạp lên Tang Mega 138K Pro Dock), chưa có script nạp flash/bundle dựng sẵn, chưa có nạp weight từ SPI Flash (phải nạp 565 KB qua UART mỗi lần bật nguồn), HDMI chưa có overlay AI. |

---

## 2. CẢNH BÁO KHẨN CẤP: Lượt Gowin IDE P&R đang chạy bị dính netlist `d1_19` cũ!

- RTL `d1_20` được cập nhật lúc **`21:36:53–55`** (`eits_p10_ddr_arb.v:408` `.BRAM_DATA(0)`, `eits_p10_eng_xing.v:218` `DWR_STYLE=3`, `SoC_Camera_AI_FPGA_process_config.json` `Place_Option="1"`).
- Tuy nhiên, tệp netlist tổng hợp `SoC_Camera_AI_FPGA/impl/gwsynthesis/eits_soc_top_p10.vg` và `eits_soc_top_p10_syn_rsc.xml` vẫn mang dấu giờ **`17:26:27–32`** với **`T_Bsram="226(0)"`** (chứa nguyên `g_bram_dm` `SDPX9B` và `g_bram.g_ram4g` của **`d1_19`**, tức `292/340` BSRAM vật lý!).
- Tiến trình `PID 28971 ./gw_ide` (bắt đầu `22:26:23`, kẹt Routing Phase 1 từ `22:41:44`) đang route **bản `d1_19` cũ** chứ không phải `d1_20` (`212` syn / `264` phys BSRAM).
- **Hành động ngay**: Bấm **Stop** trong Gowin IDE → bấm **Re-run Synthesize** trước (xác nhận `BSRAM = 212` trong báo cáo synthesis) → rồi mới chạy **Place & Route** (`Place_Option = 1`).

---

## 3. Danh sách 6 điểm nghẽn P0 (Bắt buộc xử lý trước khi demo trên board)

### P0-1. Chưa đóng Gate D1 & 360 đường CDC `bundle_timing` trên `d1_20`
- `d1_13`: `0` unrouted nhưng **432 endpoint setup FAIL** (`neural_clk` `-0,557 ns`, `clk_x1` `-0,553 ns`, `cmos_pclk` `-0,050 ns`).
- `d1_16..d1_19`: `66–185` unrouted (`d1_19` rơi `cmos_pclk_d` khỏi `PRIMARY` về `7/8`).
- `d1_20`: chưa hoàn tất Synthesize + P&R; `bundle_timing` (360 cặp FF `ddr_hclk -> clk_x1` vốn bị `set_clock_groups -asynchronous` trong `eits_soc_p10.sdc:43` che khuất khỏi STA) vẫn `PHYSICAL SIGNOFF OPEN` (`0/360` đo trên `d1_20`).

### P0-2. Firmware Watchdog ghi sai bản đồ thanh ghi IP (`eits_p10_wdt.h:21-27`, `eits_p10_wdt.c:30-32`, `main_p10.c:166`)
- `riscv_ae350_soc.ipc:38` bật Andes **ATCWDT200** tại `0xF050_0000` (`0x00 IdRev RO`, `0x10 Ctrl`, `0x14 Restart=0xCAFE`, `0x18 WrEn=0x5AA5`).
- `eits_p10_wdt.c` lại ghi offset kiểu Synopsys `DW_apb_wdt` (`0x00 CR`, `0x04 TORR`, `0x0C CRR=0x76`). Trên silicon thật, lệnh ở `main_p10.c:166` có nguy cơ gây **store-access TRAP treo cứng trước khi in `P10-FW: READY`**, hoặc để WDT mất tác dụng.

### P0-3. Firmware bật sai PLIC ID `4..11` — đụng thẳng ngoại vi nội bộ AE350 (`eits_irq.c:87-92`, `main_p10.c:167`, `eits_p10_regs_irqx.v:5`)
- Theo đặc tả Gowin `RiscV_AE350_SOC` (`MUG1029` `ae350.h`), PLIC ID `4..11` **không phải** dãy liên tiếp cho `EXT_INT[0..7]` — các ID `5..10` là ngoại vi nội bộ (`5=SPI2`, `6=I2C`, `7=GPIO`, `8=UART1`, `9=UART2`, `10=DMAC`; `GP0=4`, `GP1=11`, `GP6=16`, `GP9=19`, `GP10=20`) vốn đang bật trong `riscv_ae350_soc.ipc`.
- Bật ID `4..11` + `mstatus.MIE` có nguy cơ gây **bão ngắt level-IRQ không xóa được** khi UART2/GPIO/I2C/DMAC kích hoạt, trong khi `EXT_INT` thật không vào `app_irq()`.
- **Điểm thuận lợi lớn**: Vòng lặp chính trong `eits_p10_app.c:674-741` **đã có sẵn cơ chế polling** (`EITS_ENG_STATUS`, `PRE_DONE`, `CAMR`), nên chỉ cần đặt `cfg.enable_irq = 0` & bỏ `eits_irq_global_enable()` là chạy bring-up an toàn ngày đầu, rồi dùng `IRQX_FORCE` (`0x344`) dò đúng PLIC ID thật trên board.

### P0-4. Thiếu host client gửi COBS ACK → UART2 kẹt cứng sau đúng 1 sự kiện (`eits_p10_app.c:422-470`)
- Sau `P10-FW: READY\0`, `app_uart_service()` gửi gói COBS nhị phân và **chặn phát tiếp sau 1 gói để chờ host gửi COBS ACK** (lặp lại mỗi 50 ms cho đến khi đầy 15 MiB spool).
- Repo hiện chỉ có `tools/decode_p10_events.py` đọc file offline — **chưa có script serial live vừa nhận vừa trả ACK + hiển thị kết quả AI**.

### P0-5. Lỗ hổng DV trực tiếp trên phần sửa của `d1_20` & 0% lịch sử silicon
- `tb_eits_p10_eng_xing.v` (test CDC/drain/Gray-pointer cho `eits_p10_eng_xing.v:218` `DWR_STYLE=3` vừa đổi trong `d1_20`) **chưa chạy trên `d1_20` hoặc `d1_19`**.
- `run_p10_ahb64.sh` mới chạy `3/10` biến thể `--quick` trên `d1_20` (chưa chạy đủ 10 biến thể pha/drift sau khi đổi `eits_p10_ddr_arb.v:408` `.BRAM_DATA(0)`).
- **0% bitstream (`V0`–`P10`) và 0% firmware từng chạy thật trên Tang Mega 138K Pro Dock** (AE350 XIP `@ 0x600000`, DDR3 PHY calib, OV5640 PMOD SCCB/PCLK `B20`, HDMI TLVDS đều chỉ qua stub mô phỏng).

### P0-6. Đóng gói boot/weight, bẫy UART2 RX AND-gate & binary firmware cũ
- **Không có nạp weight từ SPI Flash**: `main_p10.c:113` chặn vô hạn chờ nạp **`565.168 B`** (`program.bundle` `454.448 B` + `records.bundle` `110.720 B`) qua UART2 `115.200 baud` ở **mọi lần bật nguồn** (~60–90 s + 2 lần SHA-256 trên DDR chưa cache; `--end-timeout-ms 15000` dễ timeout). *(Ghi chú: tổng bitstream nén ~`5,04 MiB` + FW `44,6 KiB` + bundles `565 KiB` = **`~5,62 MiB / 16 MiB` SPI Flash**, dư >10 MiB nếu bổ sung Flash loader sau này).*
- **Bẫy cổng AND trên UART2 RX (`eits_soc_top_p10.v:177-178`, `eits_soc_p10.cst:365-381`)**: Mặc định `UART_RX_SEL=3` AND `uart2_rxd` (`V16`, J23) với `uart2_rxd_usb` (`N16`, BL616 USB-C). Chỉ cần một trong hai chân kéo thấp (SW1 mở, giữ SW3, hoặc cắm tải J23) là UART2 RX chết hoàn toàn → P10 treo mãi ở bước boot.
- **File nhị phân trong cây live bị cũ**: `SoC_Camera_AI_FPGA/firmware/bin/eits_ae350_p10.bin` là bản **17/11 (`37.264 B`, SHA `a7e70935...`)** trong khi bản mới biên dịch ngày 01/12 là `evidence_20261201.../fw/eits_ae350_p10.bin` (**`44.612 B`**, SHA `f899415f...`). Chưa có `program.bundle`/`records.bundle` dựng sẵn trong cây (cần chạy `gen_p10_bundle.sh --no-golden`).

---

## 4. Rủi ro P1 & Giới hạn kỳ vọng của bản Demo phần cứng đầu tiên

- **Không có HDMI Overlay**: HDMI xuất video camera 720p thô (OV5640 720p30 → VFB triple-buffer 720p59.93); kết quả nhận diện/vi phạm/biển số OCR chỉ xuất qua UART2 COBS.
- **3/4 luật vi phạm bị tắt mặc định**: `EITS_P10_SITE_CONFIG` chưa khai báo (`lanes=NULL`) → `red_light`, `wrong_way`, `speeding` không bao giờ kích hoạt (chỉ `no_helmet` có thể bắn), và biển số OCR chỉ gửi kèm sự kiện vi phạm (xe đi đúng luật chỉ có `det_count` trong gói `status`).
- **Trọng số AI hiện là bản phát triển chưa qualify**: `weights/README.md` gắn nhãn `CANDIDATE_UNQUALIFIED` (`production_export=false`, `B09=HOLD`, `B11=OPEN`).
- **Tốc độ thực tế**: 2-lane `FOLD_RQ=1` @ 50 MHz mất `130,1 ms` coarse + `14,7 ms` chuỗi 1 xe (~6,9 FPS thuần engine → **~4–6 FPS** end-to-end).
- **Bẫy phần cứng trên Dock Rev 1.5**:
  - `cmos_pclk` ở chân thường `B20` (`PR1014`, bắt buộc giữ `PRIMARY 8/8`); `cmos_scl/sda` (`B24/C24`) không có điện trở kéo lên ngoài trên Dock (có thể cần thêm 2,2–4,7 kΩ lên 3V3); đo đồng hồ xác nhận jumper Bank 2/4/5 = **3,3 V** trước khi cắm OV5640.
  - **Không cắm màn hình LCD của Dock** (trùng `rst_n` `K16` và `mcu_gpio[4:0]` trên J20).
  - Xác nhận đúng cực nguồn **12 V DC5521** (chỉ USB-C không đủ dòng).
  - `eits_soc_p10.sdc` chưa có input/output delay cho SPI Flash XIP (`u_ae350/n250_3` bắt buộc giữ slot `PRIMARY`); `u_pll_ae350`/`u_pll_neural` chưa có bộ lọc lock 2 ms như TMDS/DDR3 PLL; `SoC_Camera_AI_FPGA.gprj` biên dịch `seq_min` nhưng top để `SEQ_MIN=0`.
  - Các lỗi nhỏ đã xác nhận là **lỗi TB/script, không phải lỗi RTL**: `hub_tbs` `H7a` (lệch 1 chu kỳ do VFB skid mới so với `ddr_subsys` cũ), `eng_smoke` regex `LINT_P10_ENGINE`.

---

## 5. Những nền tảng ĐÃ CHẮC CHẮN & ĐƯỢC CHỨNG MINH HÔM NAY

- **Hợp đồng RTL ↔ Firmware sạch 100%**: 0 chồng lấn trên cả 10 vùng DDR3 (`0x0000_0000..0x30FF_FFFF`, khóa bởi `addr[31:30]==0`), 0 lệch địa chỉ APB/EXTS (`check_icd` `204/204 PASS`).
- **Rủi ro ẩn AHB64 đã được kiểm chứng an toàn**: Dù `eits_p10_ahb64_bridge_rc.v` trả lỗi AHB với truy cập byte/halfword và gộp ghi `0x30F0_0000`, toàn bộ firmware (`eits_p10_mem.h`, `mem.c`, `eits_spool.c`, `eits_p10_boot.c`, `eits_p10_headasm.c`, `eits_decode.c`, `eits_p10_roi.c`) đều truy cập chuẩn 32-bit word và flush `wc_words` đầy đủ.
- **Toán học 4 mô hình, thứ tự pixel & băng thông DDR3 vững**:
  - `FULL84` golden replay **`129/129` dumps OK** (compute RTL giống hệt giữa `d1_19` và `d1_20`).
  - Thứ tự byte RGB565 khớp bit-exact từ OV5640 → `cmos_8_16bit` → HDMI & `cam_ring_writer` → `preprocess`.
  - Băng thông DDR3 trung bình VFB + CamRing chỉ `221,2 MB/s` (`6,9%` băng thông thô 3,2 GB/s), VFB ưu tiên tuyệt đối (`40,5M` + `443,6M` checks PASS trên `d1_20`).
  - Toàn bộ các sửa đổi timing/folding của `d1_19`/`d1_20` đã kiểm toán từng dòng không có hazard; Verilator coverage `53/53` PASS (`line=90,90%`, `branch=89,00%`, `ctrl_toggle=82,04%`); firmware biên dịch `-Werror` sạch ở `44.612 B` (68,1% XIP 64 KiB, còn trống `29.680 B` stack DLM).

---

## 6. Lộ trình ngắn nhất để chạy Demo Phần cứng thật đầu tiên

1. **Ngay bây giờ — Chốt Gate D1 trên đúng `d1_20` (~35–45 phút):**
   - Stop lượt P&R `d1_19` cũ (`PID 28971`), chạy **Synthesize** lại trên `d1_20` (xác nhận `BSRAM = 212`), rồi chạy **Place & Route** (`Place_Option = 1`, `Route_Option = 2`, `Clock_Route_Order = 1`).
   - Kiểm tra `0 unrouted`, `PRIMARY 8/8` (có `cmos_pclk_d` và `u_ae350/n250_3`), `check_p10_route.py` = `ROUTE_STA_D1: PASS`, và đo `bundle_timing` đủ 360 đường.
2. **Đóng 2 lỗ hổng DV trực tiếp của `d1_20` (~15–30 phút sau khi P&R xong):**
   - Chạy `tb_eits_p10_eng_xing.v` (`WR_STYLE=1 → DWR_STYLE=3`) và đủ 10 biến thể `run_p10_ahb64.sh` trên `d1_20` (tùy chọn chạy lại `cdc_lint_p10.py` + `tb_cam.v`).
3. **Sửa 3 điểm tối thiểu ở Firmware + Host Console (~2–3 giờ, KHÔNG cần build lại RTL/bitstream):**
   - Sửa `eits_p10_wdt.c` sang đúng thanh ghi Andes `ATCWDT200` (hoặc tắt HW WDT ở vòng bring-up đầu).
   - Đặt `cfg.enable_irq = 0` & bỏ `eits_irq_global_enable()` trong `main_p10.c` (dùng vòng polling có sẵn; lên mạch thật sẽ dùng `IRQX_FORCE` dò đúng PLIC ID).
   - Viết 1 script Python ~80 dòng (`tools/live_p10_demo.py`): nạp `program.bundle` + `records.bundle` (`--end-timeout-ms 60000`), chờ `P10-FW: READY\0`, giải mã COBS live và **tự trả COBS ACK** để UART không bị treo sau 1 frame; thêm cấu hình demo 1 làn (`EITS_P10_SITE_CONFIG`) + in `SYS/CAM/VID` CSR khi boot; build lại & đồng bộ `firmware/bin/eits_ae350_p10.bin` + tạo sẵn 2 file `.bundle` bằng `gen_p10_bundle.sh --no-golden`.
4. **Bring-up phân tầng trên Tang Mega 138K Pro Dock:**
   - **Kiểm tra nguội**: cực nguồn 12 V, tháo LCD Dock, đo jumper Bank 2/4/5 = 3,3 V, bật cả 2 cực SW1 ON, thả SW3, không cắm tải J23.
   - **Pha A (V2B smoke an toàn)**: nạp `eits_soc.bin` @ `0x000000` + `eits_smoke_v2.bin` @ `0x600000` → xác nhận AE350 XIP boot, UART2, DDR3 (`LED1`), HDMI 720p (`LED2`), OV5640 PMOD (`LED3`).
   - **Pha B (Demo P10 nối laptop qua USB-C)**: nạp bitstream `d1_20` @ `0x000000` + `eits_ae350_p10.bin` đã sửa @ `0x600000` → chạy `live_p10_demo.py` nạp 565 KB (~60–90 s) → xác nhận video camera 720p live trên HDMI + sự kiện AI/OCR stream trên console ở ~4–6 FPS.
   - **Pha C (Hoàn thiện sản phẩm sau demo)**: nạp bundle từ SPI Flash `0x700000` để boot độc lập không cần laptop, dò PLIC ID thật qua `IRQX_FORCE` rồi bật lại IRQ + ATCWDT200, và hoàn thiện trọng số production (`B09`/`B11`).
