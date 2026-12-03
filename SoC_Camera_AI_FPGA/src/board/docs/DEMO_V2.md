# Demo V2 — camera PMOD DVP → DDR3 → HDMI, CPU AE350 (hướng dẫn mang đi, 07/11/2026)

**Trạng thái bằng chứng: CHƯA thử trên board.** Không có board nào cắm vào máy khi viết tài liệu này. Mọi nhận định "chạy được" ở đây là của
mô phỏng RTL, lint, tổng hợp, đi dây (P&R) và phân tích thời gian tĩnh (STA) của Gowin; mục nào chỉ board mới trả lời được ghi `[CHƯA KIỂM]`.
Bảng ảnh, số liệu và băm SHA-256 nằm ở `artifacts/SHA256SUMS.txt`, `RESULTS_V2.md` và `BRINGUP.md` §0.

## 0. Tóm tắt một trang

| Việc | Làm gì |
|---|---|
| Phần cứng | Tang Mega 138K Pro Dock (SOM + Dock), camera **Sipeed PMOD DVP (OV5640)** cắm vào **PMOD1 (J24) + PMOD2 (J26)** của Dock, **một** màn hình HDMI (720p60) cắm vào **J11 (DVI A TX)**, cáp USB-C (JTAG + UART qua BL616) và nguồn 12 V |
| Ảnh chính để nạp | **`eits_soc_v2a_shell`** (camera → HDMI, không engine, bộ tuần tự DDR3 SHELL) và firmware `eits_smoke_v2.bin` |
| Ảnh có thêm lát engine | `eits_soc_v2b_shell_e50` (engine 50 MHz: biên của xung engine lớn) hoặc `eits_soc_v2b_shell_e80` (80 MHz, biên mỏng); cả hai ảnh V2B đóng timing chỉ với một số tuỳ chọn P&R (`clk_x1` 102,6 / 101,4 MHz so với 100); cùng đường camera → HDMI, thêm lát tính toán tự kiểm và bộ lọc 4 × 4 trên ảnh chụp |
| Ảnh dự phòng | `eits_soc_v2a_min` (cùng V2A, bộ tuần tự MIN: dùng khi SHELL không hiệu chuẩn được DDR3, mục 8); `eits_soc_v1_camera_pmod_e50` (chỉ camera + engine, không DDR3/HDMI, UART2 chỉ ra U16/V16 trên J23, không ra USB-C: **bước 0** thu hình cần USB-UART 3,3 V ở J23, hoặc firmware `eits_smoke_v1_camera.bin` và LED4, mục 9) |
| Thấy gì trên màn hình | thanh màu ngay sau khi PLL TMDS khoá (không phụ thuộc DDR3) → ~0,3 s nhiễu PRBS lúc firmware tự kiểm DDR3 → **hình camera trực tiếp** |
| Thấy gì trên UART (115200 8N1, cổng BL616) | banner, `VID-ID`, `VID-SHELL`, `VID-LOOP`, `VID-RESULT`, `SMOKE: PASS`, rồi mỗi giây một dòng `VID: ...` |
| Phím UART | `v` chuyển nguồn hình BARS → PRBS → CAMERA → AUTO; `r` chạy lại toàn bộ tự kiểm |

## 1. Demo cho thấy gì và không cho thấy gì

**Cho thấy** (khi mọi thứ chạy đúng):
- camera OV5640 1280 × 720 RGB565 → cầu line-bridge → Gowin **Video Frame Buffer** (bộ đệm 3 khung trong DDR3) → HDMI 720p60: hình camera chạy trực tiếp
  (camera 30 khung/s, VFB lặp khung để ra 59,93 Hz);
- DDR3 được hiệu chuẩn bởi bộ tuần tự (SHELL của dự án tiền nhiệm hoặc MIN mới), tự kiểm bằng **vòng PRBS có CRC** (ghi nhiễu giả ngẫu nhiên qua VFB/DDR3, so CRC vào/ra);
- CPU RISC-V AE350 chạy firmware, in trạng thái, đổi nguồn hình bằng phím, điều khiển LED;
- (ảnh V2B) lát engine 12 PE × SIMD16 chạy các job tự kiểm và bộ lọc 4 × 4 trên ảnh chụp của camera, so với mô hình vàng viết bằng C.

**Không cho thấy** (chưa làm, xem `STATUS_20261107.md` mục 4):
- suy luận AI trên khung hình trong DDR3: engine đầy đủ (bộ tuần tự đồ thị, DMA, kho trọng số/nguồn/đầu ra, LIF) chưa được ghép; CPU không có đường tới DDR3;
- MIPI, Ethernet, thẻ SD, camera J17 trong ảnh V2 (J17 có trong cấu hình build nhưng chưa dựng ảnh);
- bất kỳ kiểm chứng trên silicon nào.

## 2. Mang theo

1. Dock + SOM Tang Mega 138K Pro; **không gắn màn LCD của Dock**: chân reset K16 dùng chung với `LCD.INT0` và 5 chân `mcu_gpio` là chân đầu nối LCD (sơ đồ Dock Rev 1.5).
2. Camera Sipeed PMOD DVP (OV5640). Cắm **khi chưa cấp điện**; module dùng toàn bộ **PMOD1 (J24) và PMOD2 (J26)** (16 tín hiệu: D0–D7, PCLK, XCLK, HSYNC, VSYNC, PWDN, RST, SCL, SDA), không còn chân PMOD trống. **PMOD0 (J22) để trống**: nó dùng chung chân với SSPI và micro.
3. Màn hình HDMI hỗ trợ 1280 × 720 @ 60 Hz (hầu hết màn hình/TV) và cáp HDMI. Pixel clock thực 74,1667 MHz (59,93 Hz), lệch 0,01 % so với 59,94 Hz chuẩn.
4. Cáp USB-C **có dữ liệu** vào cổng debug của Dock; máy tính có Gowin Programmer (đi kèm GowinIDE.app) hoặc `openFPGALoader` 1.1.1, và `screen`. (Tuỳ chọn, chỉ cho bước 0 ở mục 9: bộ USB-UART 3,3 V và dây nối chung GND để kẹp vào J23 chân 1/2 đọc log của ảnh V1 PMOD.)
5. Nguồn 12 V DC5521: **kiểm tra cực của jack trước khi cắm** (xem `BRINGUP.md` §2); khi demo ở nơi không có laptop thì nạp bitstream vào flash (mục 4.2).
6. Công tắc **SW1** của Dock (bộ chọn EN/MODE của BL616; sơ đồ Rev 1.5: R12/R174 100 kΩ nối thường trực xuống GND, R46/R175 27 kΩ nối lên +3V3 qua cực SW1 nên chỉ có tác dụng khi cực đóng): cực **hở** cho mức 0 (hàng 0 "Disable BL616" của bảng trong sơ đồ); phải để **cả hai cực đóng (ON)** mới được EN 1, MODE 1 (≈ 2,6 V; "BL616 làm thiết bị"); sai thì máy không thấy cổng nối tiếp. **SW3 là nút BOOT của BL616**: **không** giữ nút này khi cấp điện (BL616 vào bootloader và không còn là cầu JTAG/UART). `[vị trí ON/OFF in trên SW1 và giá trị lắp thực tế chưa kiểm trên board]`

## 2b. Kiểm trước khi cấp điện (một lần, người cầm Dock)

1. **Điện áp bank I/O.** Mọi chân của bank 2 (UART2, HDMI), bank 3, bank 4 và bank 5 (camera PMOD, LED, nút) được khai báo 3,3 V. Trên Dock các bank 2/4/5 được cấp qua các tuỳ chọn điện trở 0 Ω +3V3/+1V8 (mục "BANK VOLTAGE SEL." của sơ đồ Rev 1.5; mặc định 3,3 V). Xác nhận mặc định trên board (hoặc đo VCCO bằng đồng hồ) **trước khi cắm camera**: 1,8 V làm UART, camera và mức TLVDS sai. `[CHƯA KIỂM: số lắp thực tế không thấy được trong bản trích văn bản của sơ đồ]`
2. **Đúng linh kiện.** Bitstream dành cho `GW5AST-LV138FPG676A`, device version B (SOM Tang Mega 138K Pro, **không** phải PG484). Khi quét JTAG, thiết bị phải thuộc họ GW5AST-138; thấy khác thì dừng.
3. **Không gắn màn LCD của Dock** (K16 dùng chung với `LCD.INT0`).
4. Camera cắm đúng chiều chân 1 vào J24 + J26 (bảng ở mục 3), HDMI vào J11.
5. Giữ nguyên các nhảy/tuỳ chọn mặc định của Dock; chỉ bật nguồn sau khi 1–4 đúng.

## 3. Nối dây

1. Rút nguồn. Cắm camera vào **PMOD1 (J24) + PMOD2 (J26)**, đúng chiều chân 1 (chân 1–2 = +3V3, 3–4 = GND). Bảng chân (sơ đồ Dock Rev 1.5, đối chiếu với báo cáo P&R: 0 sai lệch):

   | Cổng | p5 | p6 | p7 | p8 | p9 | p10 | p11 | p12 |
   |---|---|---|---|---|---|---|---|---|
   | J24 (PMOD1) | H14 D7 | H15 XCLK | L17 PWDN | L18 HREF | E25 RESET | D25 VSYNC | C24 SDA | B24 SCL |
   | J26 (PMOD2) | A17 D1 | A18 D2 | B19 D0 | A19 D3 | B20 PCLK | A20 D4 | C21 D6 | B21 D5 |

   `[nguồn gốc bộ chân: khối đang dùng của 138K_PRO_DOCK.cst của dự án tiền nhiệm; bản tiền nhiệm và ảnh chụp của chủ dự án 18/07 nói nó đã chạy trên board năm 07/2026, nhưng repo này không giữ nhật ký lần chạy đó (second-hand)]`
2. Cắm HDMI vào **J11 (DVI A TX)** của Dock (không phải J12, đó là đầu vào DVI B RX) và vào màn hình; bật màn hình, chọn đúng cổng vào.
3. Cắm USB-C vào máy tính (để thấy UART từ đầu), rồi cấp 12 V.
4. `ls /dev/cu.*` trên macOS: BL616 dự kiến hiện thành hai cổng `usbserial` (một cho JTAG, một cho UART) `[CHƯA KIỂM: giả định BL616 giả lập FT2232 0403:6010, BRINGUP.md mục 1]`; chọn cổng còn lại sau khi dò JTAG thành công, hoặc thử lần lượt.
5. `screen /dev/cu.usbserial-XXXX 115200` (8N1, không điều khiển luồng).

## 4. Nạp

### 4.1 Cách an toàn: bitstream vào SRAM (mất khi tắt nguồn), firmware vào flash
Giống `BRINGUP.md` §3.1: firmware `eits_smoke_v2.bin` vào flash tại offset `0x600000` (Gowin Programmer, Embedded Flash Mode, exFlash C Bin Erase, Program, Verify),
sau đó SRAM Program với `eits_soc_v2a_shell.fs`. CPU khởi động từ `0x80000000` (= flash `0x600000`) ngay khi cấu hình xong.

### 4.2 Cách cố định (khởi động lại vẫn chạy)
Bitstream `.fs` vào flash offset `0x000000` (Gowin Programmer → Embedded Flash Mode → exFlash Erase, Program, đúng quy trình ghi trong `BRINGUP.md` §3.2 và `firmware/target/ae350_smoke/README.md`), firmware `eits_smoke_v2.bin` vào `0x600000`, ngắt nguồn rồi cấp lại. **Ghi đè bitstream cũ trong flash của board**: sao lưu trước. `[CHƯA KIỂM: nạp bitstream bằng tệp .bin vào flash offset 0x000000]`
Kích thước `.bin` của mọi ảnh V2 đều dưới 6 MiB (`0x600000`; 4,83–5,24 MB), nên ảnh không đè lên firmware; kiểm bằng `ls -l artifacts/*.bin` (mốc 6.291.456 B).

## 5. Trình tự khởi động mong đợi (mọi mục `[CHƯA KIỂM]` trên board)

| Bước | Quan sát | Nghĩa |
|---|---|---|
| B1 | Banner `FW: ae350_smoke ...`, `SYS: ...` trên UART | CPU, XIP flash, PLL, bus EXTS sống; nếu không thấy gì: xem mục 8 (UART) |
| B2 | LED0 nhấp nháy ~1 Hz; `VID-ID: PASS` | khối VID đọc được |
| B3 | Màn hình hiện thanh màu (10 thanh, trắng–vàng–lục lam–lục–tím–đỏ–lam–đen–trắng–vàng) | PLL TMDS, DVI TX, chân HDMI đúng, độc lập với DDR3 |
| B4 | `VID-SHELL: PASS state=RUN(7)`; LED1 sáng; `VID-LOOP: PASS` | DDR3 hiệu chuẩn xong, VFB ghi/đọc đúng (CRC vào = CRC ra, 0 lệch) |
| B5 | `CAM: cfg_done=1 pclk_khz≈84000`, `CAM-SUM: PASS`; LED3 sáng; màn hình chuyển sang hình camera | camera cấu hình xong, PCLK sống, đường camera → VFB → HDMI |
| B6 | Chạy 30 phút: không có cờ dính, `vin`/`vout` tăng đều, `loop=` không có lệch | độ bền |

## 6. Phím điều khiển trên UART
- `v`: mỗi lần bấm một bước, in một dòng `VID-SRC: PASS mode=BARS(1) ...` → `PRBS(2)` → `CAMERA(3)` → `AUTO(0)` → lại BARS. PRBS và CAMERA bị từ chối khi DDR3 hoặc camera chưa sống (màn hình không bị đen).
- `r`: chạy lại toàn bộ tự kiểm.

## 7. LED (Dock USR_LED.0–4, tích cực mức thấp)
Sơ đồ Dock Rev 1.5 nối mỗi LED qua điện trở 3,3 kΩ lên +3V3, nên chân FPGA kéo xuống 0 thì LED sáng (đúng với `LED_ACTIVE_LOW = 1`); mỗi LED chỉ nhận ~0,4 mA nên **mờ theo thiết kế**, nhìn ở chỗ không có nắng chói. `[độ sáng thực chưa đo]`
Khi firmware chạy, nó bật ghi đè và cập nhật mỗi giây: LED0 nhịp tim firmware · LED1 DDR3 RUN · LED2 HDMI lên · LED3 camera lên · LED4 **có lỗi** (sáng = lỗi).
Trước khi firmware chạy (hoặc nếu CPU treo) phần cứng tự hiển thị cùng nghĩa: LED0 nhịp tim khi cả hai PLL khoá, LED1 DDR3 RUN, LED2 HDMI, LED3 camera, LED4 cờ dính lỗi.
LED0 đứng yên lúc firmware đang chạy nghĩa là firmware treo.

## 8. Sự cố

| Triệu chứng | Nguyên nhân thường gặp | Việc làm |
|---|---|---|
| Không có log UART | cổng sai; SW1 sai (hoặc đang giữ SW3 lúc cấp điện); firmware chưa ở `0x600000`; P15/N16 | thử cổng `usbserial` kia; SW1 cả hai cực đóng/ON (EN 1, MODE 1) và không giữ SW3; nạp lại firmware. Bitstream V2 đặt UART ra **cả** U16/V16 lẫn P15/N16 (cặp nối BL616); các ảnh V0/V1 chỉ ra U16/V16 nên **không** có log qua USB-C |
| Màn hình không hiện gì | màn hình không nhận 720p; cáp; PLL TMDS không khoá | thử cổng/cáp khác; xem `VID: status=` bit 8 (TMDS_LOCK_Q) và bit 9 (DVI released); `LED2` |
| Thanh màu có, hình camera không | DDR3 chưa RUN; camera chưa cấu hình | `VID-SHELL: FAIL ... state/cause/detail` cho biết DDR3 dừng ở đâu; `CAM: FAIL no-sensor`: cắm lại camera |
| `VID-SHELL: FAIL shell-timeout` | hiệu chuẩn DDR3 thất bại (bộ nhớ khác loại, đường nối) | nạp biến thể bộ tuần tự MIN (`...min`) để so `T_LOCK`, cause/detail; ghi lại log |
| `VID-LOOP: FAIL mismatches` | lỗi dữ liệu thật trên DDR3/VFB hoặc lệch timing | xem `crcin`/`crcout`; chạy lại; ghi log |
| Camera ngừng sau lỗi DDR3 | XCLK 24 MHz lấy từ PLL của shell DDR3 nên bị khởi động lại cùng DDR3 | dùng ảnh dự phòng V1 PMOD (không DDR3) để kiểm riêng camera |
| Hình lật/đảo màu | thứ tự byte RGB565, hướng cảm biến `[CHƯA KIỂM]` | ghi lại, sửa bảng cấu hình OV5640 ở bản sau |
| `CAM: FAIL no-sensor` / `CFG_ERROR` dù đã cắm | SCL/SDA (B24/C24 = J24 p12/p11) trên PMOD chỉ có điện trở kéo lên MEDIUM bên trong FPGA ở 125 kHz; Dock không có điện trở ngoài trên các chân PMOD và điện trở của module chưa biết, thời gian lên có thể vượt 1 µs | thêm 2,2–4,7 kΩ từ SCL và từ SDA lên 3V3 (hoặc đổi module); trước đó kiểm cắm đúng chiều, rồi thử ảnh dự phòng V1 PMOD |
| Không có hình, `LED2` tắt, `VID: status` bit 8 = 0 | PLL TMDS không bao giờ khoá: PLL này chỉ được reset bởi reset hệ thống, **không có thử lại** | nhấn nút reset (K16) hoặc cấp điện lại; vẫn tắt thì ghi lại `status` và thử màn hình/cáp khác |
| Màn hình hiện **nhiễu** thay vì hình camera (AUTO) | đây là thiết kế của chế độ AUTO: DDR3 đã RUN nhưng camera chưa sẵn sàng (cấu hình chưa xong hoặc PCLK chưa sống) nên VFB đang phát PRBS của vòng kiểm | chờ `CAM: cfg_done=1`; nếu không tới: xem hàng `CAM: FAIL` ở trên; phím `v` ép BARS |
| Hình nhảy qua lại camera / nhiễu | AUTO không có trễ giữ: PCLK chập chờn (cáp PMOD lỏng) làm `cam_ok` đổi mỗi vài khung | cắm lại camera; ép nguồn bằng phím `v` (CAMERA) khi thử |
| `VID-SHELL: FAIL` với `cause 0xC` (hoặc 0xB), trạng thái SHELL chạy 4,5,8,4 | bộ tuần tự SHELL (của tiền nhiệm, giữ nguyên) bật bộ canh nhịp tim từ CALIB_WAIT; nếu IP DDR3 dừng `memory_clk` qua `pll_stop` quá ~20 µs lúc hiệu chuẩn thì SHELL khởi động lại lõi mãi `[UNKNOWN: hành vi IP]` | nạp biến thể **MIN** (`...min`) |
| Với biến thể MIN: SHELL_DIAG `detail[2] = 1`, trạng thái nhảy 4,5,7,1… mỗi ~20 ms, camera không bao giờ cấu hình | MIN nhận `init_calib_complete` đã ở mức cao từ trước khi nhả reset lõi (không đòi thấy mức thấp, khác SHELL); nếu lõi sau đó huấn luyện lại và hạ cờ thì MIN khởi động lại vô hạn `[UNKNOWN: hành vi IP]` | nạp biến thể **SHELL** |
| UART gõ phím không có phản hồi nhưng log vẫn ra | RX của lõi là **AND** của hai chân (V16 và N16): một chân bị kéo thấp (BL616 chưa ở chế độ thiết bị, hoặc đầu nối SDRAM) giữ RX ở mức thấp | kiểm SW1/SW3 và rút thiết bị khỏi J23; hoặc dựng ảnh với `UART_RX_SEL=1` (chỉ V16) / `2` (chỉ N16), xem `V2_FLOW.md` |

## 9. Giới hạn và rủi ro đã biết
- Chưa chạy trên board: DDR3 (hiệu chuẩn, toàn vẹn dữ liệu), VFB/DVI TX (IP mã hoá), chấp nhận 59,93 Hz của màn hình, thời gian camera (giá trị vào 5,0/−1,0 ns là ngân sách tạm), mức điện UART, độ sáng LED đều chưa kiểm (cực LED lấy từ sơ đồ, không phải từ phép đo).
- Timing của ảnh được xác nhận bằng STA của Gowin cho **đúng bitstream đã lưu** (setup ở mô hình chậm 0,873 V 0 °C, hold ở mô hình nhanh 0,927 V 85 °C), không đảm bảo cho bản build sau; các đường giữa nhóm clock bất đồng bộ (gồm con trỏ Gray của FIFO trong VFB) không được tính thời gian (`set_clock_groups`, `V2_FLOW.md` §4.2–4.3). Biên Fmax mỏng chỉ ở hai ảnh V2B: `dma_clk` (`clk_x1`, 100 MHz) đạt 102,6 MHz (V2B 50 MHz) và 101,4 MHz (V2B 80 MHz), `neural_clk` 81,4 MHz so với 80 MHz ở bản 80 MHz. Ở V2A `clk_x1` đạt 126,0 MHz (SHELL, ảnh chính) / 112,0 MHz (MIN); `video_clk` (`clk_pix`, 74,17 MHz) đạt 110,3–141,3 MHz ở cả bốn ảnh mang đi, không mỏng.
- Các đường điều khiển bên trong PHY DDR3 của Gowin (DLL STEP, `read_rclksel`/`hold`, `calib`) và đường nhả reset của bộ serializer DVI bị loại khỏi STA bằng `set_false_path` (xem `V2_FLOW.md` §4.4): chúng quasi-tĩnh nhưng chỉ board mới xác nhận.
- Vòng PRBS kiểm cửa sổ 6 MiB đầu của DDR3 và mọi đường dữ liệu DQ, **không** kiểm đủ không gian địa chỉ 1 GiB; ảnh này dùng để thử tại hiện trường, không phải ảnh nghiệm thu.
- **Cạnh PCLK của camera (giả định không có nhật ký nào chứng minh):** PCLK nằm trên chân thường B20 (không có chân đồng hồ trên PMOD) nên đi vào cây clock qua định tuyến thường (`PR1014` là bình thường): thời gian từ chân tới CLK của flip-flop, đo trong báo cáo STA của Gowin ở bốn ảnh mang đi, là **2,77–2,80 ns** ở mô hình trễ nhanh (Fast 0,927 V 85 °C, dùng cho hold/removal) và **5,94–6,01 ns** ở mô hình trễ chậm (Slow 0,873 V 0 °C, dùng cho setup); đó là hai góc của cùng một bản dựng, không phải khác biệt do có hay không có thanh ghi chân. Biên của tầng thanh ghi chân (ước ≈ +2 ns setup, +3 ns hold, tính từ ngân sách vào DVP tạm 5,0/−1,0 ns, không phải số của công cụ) dựa vào giả định OV5640 đổi dữ liệu ở cạnh **xuống** của PCLK (thanh ghi `0x4740` giá trị reset `0x20`; bảng SCCB không ghi nó). Nếu module phát ở cạnh lên thì độ trễ 2,8 ns (góc nhanh) ăn mất biên hold. **Bước 0 nên làm:** nạp ảnh dự phòng V1 PMOD trước. UART2 của ảnh này chỉ ra U16/V16 (J23 chân 1/2: U16 = TX của FPGA, V16 = RX; cần nối chung GND), **không** ra USB-C: để đọc `CAM-SUM` phải kẹp bộ USB-UART 3,3 V vào J23 (thêm vào mục 2). Nếu không có bộ này thì chỉ còn LED, và chỉ khi flash `0x600000` đang chứa `eits_smoke_v1_camera.bin` (LED4 sáng = có FAIL, kể cả camera); với `eits_smoke_v2.bin` trên ảnh không có khối VID thì LED4 luôn sáng (`VID-ID: FAIL reason=no-vid`) nên không dùng được. Rồi mới nạp ảnh V2 và `eits_smoke_v2.bin`.
- **XCLK 24 MHz** (H15, cạnh nhanh) nằm cạnh D7 (H14) trên cùng đầu nối; ảnh V2 đặt `DRIVE=4` cho XCLK và cho TX UART P15 để giảm xuyên nhiễu (ảnh V1 PMOD đã lưu dựng không có thuộc tính này). Nếu MSB (D7) lỗi trên board: kiểm dây/jumper trước khi nghi RTL.
- **Chân UART trên USB-C:** P15 là `PUDC_B` và là nửa của cặp chân với P16 (ngõ vào dao động 50 MHz); P&R chấp nhận P15/N16 làm I/O thường nhưng ý nghĩa `PUDC_B` lúc cấu hình trên board này chưa biết.
- **Các thanh ghi chẩn đoán (xem `VID_CSR_V2.md`):** hai lần ghi `CTRL.CLR` liên tiếp lúc `dma_clk` hoặc `video_clk` đang chết (DDR3 đang khởi động lại, TMDS mất khoá) **triệt tiêu nhau** khi clock quay lại (CLR là biến cải); `SHELL_DIAG` giữ **nguyên nhân đầu tiên** tới khi reset và `STICKY[4]` chỉ lên một lần mỗi lần cấp điện (lỗi thứ hai khác loại chỉ thấy qua `STICKY[5]`, `[8]`, `[9]`, những bit mà `CLR` xoá); `T_LOCK`, `T_CALIB`, `SHELL_DIAG` không bị `CLR` xoá.
- **Đổi nguồn hình** (phím `v`, hoặc AUTO đổi vì camera): khung quanh lúc đổi có thể dở (VFB 3 khung, vs của PRBS và của camera không đồng bộ); bộ chọn đầu vào VFB chỉ đổi khi cả hai vs đang thấp nên VFB không còn thấy xung vs cụt.
- **Reset PLL TMDS:** không có thử lại (xem bảng sự cố); chỉ nút reset hoặc cấp điện lại.
