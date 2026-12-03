# Bring-up Tang Mega 138K Pro Dock — bitstream EITS SoC (07/11/2026)

**Trạng thái bằng chứng: CHƯA thử trên board.** Không có board nào cắm vào máy khi viết tài liệu này; mọi bước nạp
và log mong đợi dưới đây suy ra từ (a) quy trình đã chạy thật của dự án tiền nhiệm (nạp bitstream tại offset flash
`0x000000`, firmware tại `0x600000`, ngắt nguồn rồi cấp lại), (b) mô phỏng RTL, (c) báo cáo tổng hợp/đi dây Gowin.
Mục nào chưa kiểm được ghi `[CHƯA KIỂM]`.

## 0. Chọn bitstream

Tất cả nằm ở `hardware/fpga/soc/artifacts/` (git bỏ qua `.fs`/`.bin`; SHA-256 trong `artifacts/SHA256SUMS.txt`). Chỉ các bản **đạt timing
(0 vi phạm setup/hold)** được lưu; báo cáo từng bản ở `hardware/fpga/reports/<run>/` và dòng tương ứng trong `reports/RUN_LOG.txt`.

| Tệp | Nội dung | Dùng khi |
|---|---|---|
| `eits_soc_v0_noengine_e50.fs` (+ `.bin`) | AE350 + UART2 + GPIO + XIP + bus EXTS + SYS CSR + stub engine (chỉ ID `0x45495453` và 3 thanh ghi nháp tại `0xE800_0100/104/108`), **không có mảng tính toán**; 3 442 LUT+ALU, 0 vi phạm, exts_hclk Fmax 73,8 MHz | **bước 0**: khởi động CPU, UART, bus EXTS, SYS, LED. Stub engine chỉ trả lời `ID` (`0x000`) và ba thanh ghi nháp; mọi offset khác trả AHB ERROR. Firmware V0 đọc `ENGINE.VERSION` (`0x024`) nên **có thể làm lõi trap** (phản ứng của lõi AE350 chưa đo). `SYS.FEATURES` của ảnh này là `0001` (như V0, `rtl_bisect/eits_soc_top_noeng.v`), nên firmware V2 **không** nhận ra stub (chỉ ảnh V2A, `FEATURES` = `1110`, được nhận ra và in `ENGINE: SKIP`) và cũng đọc `ENGINE.VERSION`: nếu chỉ cần chứng minh CPU/UART/LED thì đừng chạy phần engine (firmware V0 và V2 đều có thể làm lõi trap trên ảnh này) |
| `eits_soc_v0_e50.fs` (+ `.bin`) | **V0 đầy đủ, engine 50 MHz**: thêm lát tính toán tự kiểm 12 PE × SIMD16 + 12 làn RNE; 21,2 k LUT+ALU, DSP 120/298, BSRAM 154/340; 0 vi phạm, `neural_clk` Fmax 68,6 MHz | **bước 1** (nguyên mẫu, biên lớn): firmware V0 chạy các job tự kiểm |
| `eits_soc_v0_e80.fs` (+ `.bin`) | như trên, engine 80 MHz; 0 vi phạm, Fmax 89,9 MHz | bước 2 |
| `eits_soc_v0_e100.fs` (+ `.bin`) | như trên, **engine 100 MHz** (mục tiêu sản phẩm); 0 vi phạm setup/hold, Fmax 102,2 MHz (biên +0,22 ns); **MPW xấu nhất −0,539 ns** (xung cao của `neural_clk`, thực 0,361 ns so với yêu cầu 0,900 ns; không nằm trong số đếm setup/hold, chưa phân tích: `artifacts/IMAGES.md`) | bước 3, chỉ sau khi 50 và 80 MHz chạy đúng |
| `eits_smoke_v0.bin` | firmware smoke test V0 (RV32IMAC, 18 664 B) | nạp ở flash `0x600000` |
| `eits_soc_v1_camera_e50.fs` (+ `.bin`) | **V1-lite**: V0 + OV5640 DVP (chụp khung giảm mẫu 160 × 90 RGB565 vào 2 BSRAM, cửa sổ `0xE802_xxxx`) + PLL chính 24 MHz; engine 50 MHz; 22,5 k LUT+ALU, BSRAM 170/340, **PRIMARY 8/8 (hết)**; 0 vi phạm, Fmax 88,1 MHz | bước camera (cần OV5640 cắm vào J17 hoặc PMOD, xem §7) |
| `eits_soc_v1_camera_pmod_e50.fs` (+ `.bin`) | như V1-lite ở trên nhưng **cho camera PMOD** (`EITS_CAM_PORT=pmod`, `CAM_PIN_REG=1`: một tầng thanh ghi ngay sau các chân DVP vì PCLK ở chân thường B20); engine 50 MHz; 22,5 k LUT+ALU, BSRAM 170/340, PRIMARY 8/8; **0 vi phạm setup/hold**, `neural_clk` Fmax 54,6 MHz, `cmos_pclk` Fmax 114,9 MHz (yêu cầu 84) | **ảnh dự phòng chỉ-camera + engine** (không DDR3, không HDMI) khi ảnh V2 gặp sự cố DDR3: XCLK của camera lấy từ PLL của shell DDR3 trong ảnh V2 nên khi hiệu chuẩn DDR3 lỗi camera cũng dừng. UART2 ở U16/V16 (không ra USB-C): chỉ có LED |
| `eits_smoke_v1_camera.bin` | firmware V0 + phần camera (`-DEITS_V1_CAMERA=1`, 23 364 B) | đi cùng bitstream V1 ở trên |
| `eits_soc_v2a_shell.fs` (+ `.bin`) | **V2A**: AE350 + camera OV5640 (PMOD1 + PMOD2) → Gowin Video Frame Buffer trong DDR3 → HDMI 720p60 (J11), bộ tuần tự DDR3 SHELL, khối VID (`VID_CSR_V2.md`); 13,0 k logic, BSRAM 84/340, PRIMARY 8/8; 0 vi phạm setup/hold, `clk_x1` 126 MHz, MPW dương | **ảnh chính của demo** (`DEMO_V2.md`) |
| `eits_soc_v2a_min.fs` (+ `.bin`) | như trên, bộ tuần tự MIN; `clk_x1` 112 MHz | khi SHELL không hiệu chuẩn được DDR3 (`DEMO_V2.md` mục 8) |
| `eits_soc_v2b_shell_e50.fs` / `eits_soc_v2b_shell_e80.fs` (+ `.bin`) | V2A + lát engine V0.9 (50 / 80 MHz), SHELL; 30,4 / 30,3 k logic, BSRAM 238/340, DSP 120/298; 0 vi phạm, `neural_clk` 75,5 / 81,4 MHz (80 MHz: biên mỏng) | muốn lát engine trên đường camera → HDMI |
| `eits_smoke_v2.bin` | firmware V0 + camera + khối VID (`-DEITS_V2_VID=1`, 29 316 B); chấp nhận engine 100 / 80 / 50 / 25 MHz, tự nhận ảnh không engine (stub) và ảnh không có khối VID | **dùng cho mọi bitstream có engine thật (V0 e50/e80/e100, V1) và cho ảnh V2**, bắt buộc với ảnh V2 và với bitstream 80 MHz; **không** nhận ra stub của `eits_soc_v0_noengine_e50` (ảnh đó báo `FEATURES[0]` = 1). Trên bitstream V0 có engine thật (e50/e80/e100; không có camera và khối VID) nó in `CAM: FAIL no-camera` và `VID-ID: FAIL reason=no-vid` (dòng tổng `SMOKE: FAIL (... cam=FAIL vid=FAIL)`), trên V1 (có camera, không có khối VID) in `VID-ID: FAIL reason=no-vid` (`... vid=FAIL`; `cam=` theo cảm biến), và bật LED4, dù phần engine PASS: đọc `engine=PASS windows=PASS jobs=PASS fault=PASS`, không đọc dòng tổng; đúng thiết kế (`firmware/target/ae350_smoke/tests/host_vid_check.c`) |

**Lưu ý firmware cũ:** `eits_smoke_v0.bin` và `eits_smoke_v1_camera.bin` chỉ chấp nhận xung engine 100 / 50 / 25 MHz, nên trên bitstream **80 MHz** chúng in `SYS: FAIL CLK_INFO ... not 100/50/25` dù phần cứng đúng; `eits_smoke_v2.bin` không có hạn chế này.

Thứ tự khuyến nghị: noengine → e50 → e80 → e100 (rồi V1 camera). Nếu một bước lỗi, quay về bước trước và đối chiếu log UART với §4. Mọi bitstream này
**chưa từng chạy trên board** (STA và mô phỏng thôi).
Số chu kỳ job mẫu mong đợi (N = 8 pixel, K = 4 khối): `CYCLES = 548` tại mọi nhịp (đếm theo chu kỳ `clk_neural`); firmware in tốc độ MMAC/s
của **lát tự kiểm** (gồm ghi tuần tự kết quả), không phải thông lượng engine.

## 1. Chuẩn bị

1. Board Sipeed Tang Mega 138K Pro Dock (SOM + Dock). Cáp USB-C vào cổng debug của Dock: JTAG + UART qua chip **BL616** (sơ đồ Dock Rev 1.5; firmware của Sipeed giả lập một FT2232 `0403:6010`, nên openFPGALoader dùng cáp `ft2232`; `[CHƯA KIỂM]` với board này). Công tắc **SW1** của Dock (bộ chọn EN/MODE của BL616; sơ đồ Rev 1.5: R12/R174 100 kΩ nối thường trực xuống GND, R46/R175 27 kΩ lên +3V3 qua cực SW1) phải để **cả hai cực đóng (ON)** = EN 1, MODE 1 ("BL616 làm thiết bị" theo bảng của sơ đồ; cực hở cho mức 0 = "Disable BL616"), nếu không máy không thấy cổng nối tiếp `[vị trí ON/OFF in trên công tắc chưa kiểm trên board]`; **SW3 là nút BOOT của BL616**, không giữ nó lúc cấp điện.
2. Máy tính có Gowin Programmer (đi kèm GowinIDE.app) hoặc `openFPGALoader` ≥ 1.1.1 (đã cài ở `/opt/homebrew/bin`; board id có sẵn trong danh sách của nó là `tangmega138k`, cáp `ft2232`; board "Pro" chưa có id riêng).
3. Terminal nối tiếp: `screen /dev/cu.usbserial-XXXX 115200` (8N1, không điều khiển luồng). Tên thiết bị xem bằng `ls /dev/cu.*` sau khi cắm USB.
4. Camera (V1 và V2): V1 dùng OV5640 ở cổng DVP J17 (FPC 24 chân) hoặc PMOD DVP; ảnh V2 chỉ dùng module PMOD DVP cắm vào PMOD1 (J24) + PMOD2 (J26) (xem `DEMO_V2.md` mục 2 và 3; J17 chưa dựng ảnh V2); chưa cắm camera với V0.

## 2. Cấp nguồn di động (12 V DC) — để mang ra cầu

Theo báo cáo kỹ thuật (Hình 4.2, Bảng 4.2): Dock nhận **12 V** qua jack **DC5521** (hoặc khe PCIe); bộ DC-DC SY8105 hạ xuống 5 V/5 A rồi
cấp cho SOM qua đầu nối BTB; USB-C gỡ lỗi nối ORING 4 A với nguồn này (nên cáp USB không thay được nguồn 12 V khi chạy engine + camera).

1. **Kiểm tra cực của jack DC5521 trên Dock trước khi cắm** (tài liệu dự án không ghi cực; thường tâm dương nhưng phải đối chiếu ký hiệu in trên board). Cắm ngược cực có thể hỏng board.
2. Dùng bộ pin/adapter 12 V có cầu chì 3 A ở đầu ra (công suất chip theo ước lượng báo cáo chỉ ≈ 0,5–3 W; chọn dư 24 W để chịu camera, quạt, HDMI). Điện áp vào nên trong 11–13 V.
3. Thứ tự: (a) cắm cáp USB-C vào máy tính (để thấy UART từ đầu), (b) cắm nguồn 12 V, (c) quan sát LED: nếu `state_led` không sáng sau 3 s, rút nguồn và xem §6.
4. Khi chạy ngoài trời không có laptop: bitstream + firmware phải đã ở flash (§3.2); sau khi cấp nguồn board tự khởi động (không cần JTAG). Ghi UART bằng laptop cắm thêm USB-C nếu cần log.
5. Tắt: rút 12 V rồi mới rút USB; không cắm/rút camera FPC khi đang có điện.

## 3. Nạp bitstream và firmware

### 3.1 Cách an toàn: bitstream vào SRAM (mất khi tắt nguồn), firmware vào flash

Cách này không đè bitstream đang nằm trong flash của board (có thể là bản demo của đội).

1. Ghi firmware vào flash tại offset `0x600000` bằng Gowin Programmer: chế độ **Embedded Flash Mode → exFlash C Bin Erase, Program, Verify**, tệp `eits_smoke_v0.bin`, địa chỉ `0x600000`. Đây đúng quy trình dự án tiền nhiệm đã chạy thật; vùng `0x000000…0x5FFFFF` (6 MiB) chứa bitstream nên không bị đụng.
2. Nạp bitstream vào SRAM: Programmer → **SRAM Program** với `eits_soc_v0_e<MHz>.fs`. CPU AE350 khởi động từ `0x80000000` (= flash `0x600000`) ngay sau khi cấu hình xong.
   Tương đương openFPGALoader (`[CHƯA KIỂM]` với board này): `openFPGALoader -b tangmega138k --detect` để dò trước, rồi `openFPGALoader -b tangmega138k -m eits_soc_v0_e50.fs`.

### 3.2 Cách cố định (khởi động lại vẫn chạy)

1. Bitstream vào flash offset `0x000000`: Programmer → Embedded Flash Mode → **exFlash Erase, Program** với `.fs` (hoặc `-f` của openFPGALoader). **Việc này ghi đè bitstream cũ trong flash**; sao lưu trước nếu cần.
2. Firmware vào `0x600000` như §3.1 bước 1.
3. Ngắt nguồn, cấp lại. Cấu hình MSPI mặc định của Dock (MODE = 100) nạp bitstream từ flash.

Lưu ý: các chân flash (H13, P18, R14, R15, P14, N14) vừa là chân cấu hình vừa là đường XIP của CPU nên dự án đặt `use_cpu_as_gpio`, `use_mspi_as_gpio`, `use_sspi_as_gpio` = 1 (đã có trong `flow/build_soc.tcl`).

## 4. Log UART mong đợi (V0)

> **Chân UART (sơ đồ Dock Rev 1.5):** cầu BL616 nối với **N16 (FPGA RX) / P15 (FPGA TX)**. Mọi ảnh V0 / V1 đặt UART2 trên **U16 / V16**, là chân `SDRAM_D0 / D1` của đầu nối SDRAM mở rộng, **không** nối tới USB-C. Với các ảnh V0 / V1 log dưới đây chỉ thấy được nếu kẹp một bộ USB-UART 3,3 V vào U16 / V16; còn lại dựa vào LED. Ảnh V2 có "UART tee" (TX ra cả U16 lẫn P15, RX = V16 AND N16) nên log hiện qua USB-C (`[CHƯA KIỂM]` trên board; P&R đã chấp nhận P15 (`PUDC_B`) / N16 (`D04`) làm I/O người dùng ở cả bốn ảnh V2 đã lưu; còn mở là hai chân dùng chung với cấu hình này có hoạt động sau khi cấu hình xong trên board hay không).

Cổng UART2, 115200 8N1. Firmware in các dòng bắt đầu bằng nhãn để dễ lọc (`grep`):

```
EITS-SMOKE V0
SYS: ID=53595331 BUILD=<yyyymmdd> CLK(ahb/neural MHz)=50/<MHz> STATUS=3
SCRATCH: PASS
ENGINE: ID=45495453 VERSION=1 CAPS=08040c01 CLK=<MHz>
JOB 1: PASS cycles=...
...
RESULT: PASS (jobs=..., lanes=...)
FAULT-TEST: PASS
HB 1
HB 2
```

`RESULT: PASS` nghĩa là mọi làn của mọi pixel (ACC, RQ8, SCALED32, cờ lỗi) khớp mô hình vàng viết bằng C; `[CHƯA KIỂM]` trên silicon.

## 5. LED (Dock USR_LED.0–4, tích cực mức thấp theo ghi chú của dự án tiền nhiệm `[CHƯA KIỂM]`; các bảng dưới đây là của ảnh V0 / V1, ảnh V2 ở cuối mục)

| LED | Ý nghĩa mặc định |
|---|---|
| 0 | nhấp nháy ≈ 1,5 Hz khi cả hai PLL (CPU 800/50/50 và engine) đã khoá — "chip còn sống" |
| 1 | engine đang chạy job |
| 2 | job xong (giữ đến khi firmware ghi 1 vào `IRQ_STATUS[0]`) |
| 3 | engine có lỗi dính (xoá bằng `SOFT_RESET`) |
| 4 | PLL CPU đã khoá |

Khi firmware smoke test chạy, nó bật ghi đè `SYS.LED` (`0xE801_0018`, bit 8) và hiển thị: LED0 = nhịp tim 1 Hz, LED1 = SYS đạt, LED2 = các job engine đạt, LED3 = bài test lỗi đạt, LED4 = **có FAIL** (sáng = lỗi). Nếu LED bị đảo (sáng khi lẽ ra tắt), đổi tham số `LED_ACTIVE_LOW` của `eits_soc_top` và build lại.

Ảnh V2 (`eits_soc_v2*`, firmware `eits_smoke_v2.bin`): LED0 nhịp tim (phần cứng: khi cả hai PLL khoá; firmware: 1 Hz), LED1 DDR3 RUN, LED2 HDMI lên (TMDS khoá + bộ bọc DVI đã nhả reset), LED3 camera lên (cấu hình xong + PCLK sống), LED4 **có lỗi** (sáng = lỗi); xem `DEMO_V2.md` mục 7.

## 6. Khắc phục sự cố

| Triệu chứng | Nguyên nhân thường gặp | Việc làm |
|---|---|---|
| Không có log UART | firmware chưa ở `0x600000`; sai cổng; PLL chưa khoá | kiểm LED 0 và 4; `ls /dev/cu.*`; nạp lại firmware (§3.1.1) |
| LED 0 không nháy | không có xung 50 MHz hoặc reset kẹt (nút K16) | thả nút reset; kiểm nguồn 12 V |
| Log dừng sau banner | truy cập EXTS lỗi (engine PLL chưa khoá) | xem `SYS.STATUS` bit 1; thử bản 25 MHz |
| `RESULT: FAIL` ở vài làn | lỗi số học thật hoặc timing | chạy lại ở 25 MHz; nếu hết lỗi → vi phạm timing; gửi log + build id |
| Engine báo `FAULT_INFO=0x03` | cấu hình sai (đúng như bài test lỗi) | `SOFT_RESET` rồi chạy lại |
| CPU đứng khi truy cập `0x0000_0000…` | V0 không có DDR3: đường dữ liệu `DDR_H` bị kết cuối bằng lỗi AHB | không dùng vùng DDR ở V0 |

## 7. V1-lite (camera) — chỉ khi đã có bitstream V1

Bitstream V1 (`EITS_PROFILE=v1`, top `eits_soc_top_v1`) đã được đi dây: `eits_soc_v1_camera_e50` (cổng J17, 0 vi phạm) và `eits_soc_v1_camera_pmod_e50` (cổng PMOD, có tầng thanh ghi chân camera `CAM_PIN_REG=1`, 0 vi phạm); chưa chạy trên board. Với camera PMOD **phải** dùng bản có tầng thanh ghi (bản không có vi phạm setup 8 endpoint, WNS −0,614 ns vì PCLK vào chân thường B20 chịu trễ clock ≈ 6 ns). Khi dùng bitstream V1:

1. Camera OV5640 cắm vào J17 (FPC 24 chân, mặc định) hoặc PMOD DVP (build với `EITS_CAM_PORT=pmod EITS_TOP_PARAMS="CAM_PIN_REG=1"`; `CAM_PIN_REG=1` là bắt buộc với PMOD, xem đoạn trên; hoặc dùng ảnh đã lưu `eits_soc_v1_camera_pmod_e50`); cắm khi chưa cấp điện.
2. Nạp như §3, firmware `eits_smoke_v1_camera.bin` tại `0x600000`.
3. Log mong đợi thêm: `CAM: id=43414d31 …`, `CAM: cfg_done=1 pclk_khz≈84000 …`, `CAM-SUM: PASS` (tổng kiểm của bộ đệm khớp thanh ghi),
   thống kê xám + bản xem trước ASCII 40 × 22, `CAM-ENGINE: PASS` (12 bộ lọc 4 × 4 chạy trên engine, so với mô hình vàng C). Không có sensor:
   `CAM: FAIL no-sensor` rồi tiếp tục phần engine (không treo).
4. Ảnh thật qua UART: build firmware với `EITS_CAM_DUMP=1`, ghi luồng nối tiếp ra tệp và dùng `firmware/target/ae350_smoke/tools/cam_pgm_extract.py`.

Giả định chưa kiểm: chân J17/PMOD (từ báo cáo Bảng 4.3 và dự án tiền nhiệm), cảm biến OV5640 + bảng cấu hình 720p RGB565, PCLK ≈ 84 MHz,
thứ tự màu/hướng ảnh. Thời gian chờ: cấu hình ≤ 3 s, một khung ≤ 2 s.

## 8. Việc tiếp theo sau bring-up V0

1. V1-lite: camera DVP vào BSRAM (`CAM_CSR_V1.md`), firmware đọc một khung, chạy qua lát engine và in kết quả; V1b: DDR3 + DMA.
2. Ghép các khối engine còn lại (nguồn, kho trọng số, kho đầu ra, bộ tuần tự đồ thị) — xem `STATUS_20261107.md` mục 4.

## 9. Ảnh V2 (camera PMOD → DDR3 → HDMI)

Hướng dẫn mang đi demo: `DEMO_V2.md` (mang gì, kiểm trước khi cấp điện, nối dây J24 + J26 + J11, nạp, trình tự mong đợi, sự cố, giới hạn); luồng build: `V2_FLOW.md`; số liệu và băm: `RESULTS_V2.md`, `artifacts/SHA256SUMS.txt`. Thứ tự thử khuyến nghị trên board:
(0) `eits_soc_v1_camera_pmod_e50` + `eits_smoke_v1_camera.bin` (hoặc `eits_smoke_v2.bin`: trên ảnh V1 này nó kết thúc bằng `SMOKE: FAIL (... vid=FAIL)` và LED4 sáng vì ảnh không có khối VID, dù engine và camera PASS, đúng thiết kế, xem hàng `eits_smoke_v2.bin` ở §0) để chứng minh camera và UART chưa liên quan tới DDR3/HDMI; (1) `eits_soc_v2a_shell`; (2) nếu SHELL không tới RUN: `eits_soc_v2a_min`; (3) khi (1) ổn: `eits_soc_v2b_shell_e50`, rồi `..._e80`.
Firmware của các ảnh V2 luôn là `eits_smoke_v2.bin` ở flash `0x600000`. Các ảnh V2 đặt UART2 ra **cả** U16/V16 lẫn P15/N16 (cặp nối BL616, tới máy tính qua USB-C); ảnh V0/V1 chỉ ra U16/V16. **Mọi ảnh V2 chưa chạy trên board.**
