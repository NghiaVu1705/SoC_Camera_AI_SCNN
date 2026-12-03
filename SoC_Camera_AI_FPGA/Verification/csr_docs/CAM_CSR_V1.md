# CAM — camera DVP front-end V1-lite (07/11/2026)

Slot `0xE802_0000` (64 KiB) của EXTS, miền AHB 50 MHz (`exts_hclk`). Truy cập 32 bit, căn lề 4.
Bổ sung cho `ENGINE_CSR_V0.md`. V1-lite **không dùng DDR3**: một khung hình được chụp giảm mẫu vào
BSRAM (160 × 90 điểm RGB565 từ cảm biến OV5640 1280 × 720, lấy mỗi điểm thứ 8 theo cả hai chiều)
và CPU đọc lại qua cửa sổ thanh ghi. Đường DMA vào DDR3 là việc của V1b.

## Thanh ghi

| Offset | Tên | Truy cập | Trường |
|---|---|---|---|
| 0x0000 | ID | RO | `0x4341_4D31` ("CAM1") |
| 0x0004 | CTRL | RW | [0] CAM_EN (1 = chạy chuỗi cấp nguồn + cấu hình OV5640; mặc định 1) · [1] ARM (ghi 1: chụp một khung ở VSYNC kế tiếp, tự xoá) · [2] RESTART (ghi 1: chạy lại chuỗi cấp nguồn/cấu hình, tự xoá) |
| 0x0008 | STATUS | RO | [0] CFG_DONE · [1] CFG_ERROR (SCCB không ACK) · [3:2] POWER_STATE (0 PWDN, 1 RESET, 2 SETTLE, 3 RUN) · [8] PCLK_ALIVE · [9] VSYNC_SEEN · [16] CAP_BUSY · [17] CAP_DONE (giữ đến lần ARM sau) |
| 0x000C | FRAME_CNT | RO | số cạnh lên VSYNC đã thấy (chạy tự do, 32 bit) |
| 0x0010 | MEAS | RO | [15:0] số điểm ảnh lớn nhất đo được trên một dòng của khung vừa chụp · [31:16] số dòng của khung vừa chụp |
| 0x0014 | CAP_SUM | RO | tổng 32 bit của mọi từ RGB565 đã ghi vào bộ đệm của khung vừa chụp |
| 0x0018 | CAP_DIM | RO | [15:0] = 160 (rộng) · [31:16] = 90 (cao) |
| 0x001C | PCLK_KHZ | RO | tần số PCLK đo bằng cách đếm cạnh trong cửa sổ 1 ms của clock AHB, đơn vị kHz (0 nếu không có PCLK) |
| 0x0020 | CAP_COUNT | RO | số điểm đã ghi vào bộ đệm của khung vừa chụp (14 400 khi đủ khung 1280 × 720) |
| 0x1000…0x8FFC | BUF | RO | cửa sổ bộ đệm: từ 32 bit thứ `k` ở `0x1000 + 4·k`, `k` = 0…7199; bit [15:0] = điểm số `2k`, bit [31:16] = điểm số `2k+1`; chỉ số điểm = `hàng·160 + cột`; điểm RGB565 = {R[4:0], G[5:0], B[4:0]} theo thứ tự byte của OV5640 (byte cao trước) |

Ngữ nghĩa chụp: ARM chỉ có hiệu lực khi không BUSY; khung được chụp từ cạnh lên VSYNC kế tiếp tới cạnh
lên VSYNC sau đó (đúng một khung). `CAP_DONE` xoá khi ARM. Đọc BUF khi CAP_BUSY=1 trả về dữ liệu chưa
ổn định (không lỗi bus). Offset ngoài bảng → AHB ERROR.

## Chân (hai biến thể `CAM_PORT`)

| Tín hiệu | J17 (cổng DVP chuyên dụng, FPC 24 chân) | PMOD (Sipeed PMOD DVP) |
|---|---|---|
| cmos_db[7:0] | B17, C18, D18, E20, E21, B22, A22, D21 (D7…D0) | H14, C21, B21, A20, A19, A18, A17, B19 (D7…D0) |
| cmos_pclk / xclk | D20 / C17 | B20 / H15 |
| cmos_vsync / href | G17 / E16 | D25 / L18 |
| cmos_rst_n / pwdn | F17 / D16 | E25 / L17 |
| cmos_scl / sda | K25 / K26 (qua TWI mux, `i2c_sel` = 3'b101: N19, P19, P26) | B24 / C24 |

Nguồn của bảng: báo cáo kỹ thuật Bảng 4.3 (J17) và `138K_PRO_DOCK.cst` của dự án tiền nhiệm
(PMOD là cách đấu dây thật đã chạy ở 07/2026). Cảm biến giả định OV5640, RGB565, 1280 × 720,
bảng cấu hình `lut_ov5640_rgb565_1280_720.v` của dự án tiền nhiệm (đã chạy trên cùng board với PMOD DVP).
