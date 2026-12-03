# BUILD_REPORT — SoC_Camera_AI_FPGA (EyeInTheSky V2B, 10/11/2026)

## 1. Mục tiêu

Dựng lại ảnh SoC V2B bằng GowinIDE (synthesis + place & route + bitstream) từ cây RTL
hiện hành của repo `EyeInTheSky_Next`, trong dự án Gowin đặt tại thư mục iCloud này.
Đây là build **V2B, engine slice V0.9 ở 50 MHz**, không phải G1 (G1 yêu cầu whole-chip
100 MHz cho RTL canonical đầy đủ).

## 2. Cấu hình

| Mục | Giá trị |
|---|---|
| Thiết bị | `GW5AST-LV138FPG676AC1/I0`, device version B |
| Board đích | Sipeed Tang Mega 138K Pro Dock |
| Top | `eits_soc_top_v2` |
| Profile | V2B: `HAS_ENGINE=1`, `SEQ_MIN=0`, DDR3 SHELL, camera PMOD |
| Engine clock | 50 MHz |
| Biến thể timing | `eits_dot16_ns.v`, `eits_requant_lane_ar4_ns.v` (recipe V2B e50) |
| P&R | `place_option 2`, `route_option 0`; timing-driven; hold correction |
| Tool | GowinIDE 1.9.12.03, `gw_sh` |
| Ngày | 10/11/2026, ~15:16–15:20 (+07) |
| Log | `logs/gw_sh_20261110T081600Z.log` |

## 3. Nguồn

- `src/build_src/`: 56 tệp Verilog + `eits_soc.cst` + `eits_soc.sdc` (bộ phẳng do
  `hardware/fpga/soc/flow/run_soc.sh` tạo ở chế độ dry-run, top đã vá
  `HAS_ENGINE=1`, `SEQ_MIN=0`, `ENGINE_MHZ=50`, `BUILD_ID=20261110`).
- `src/rtl_canonical/`: 40 tệp RTL canonical (lưu trữ đầy đủ).
- `src/rtl_soc/`: 43 tệp RTL tích hợp SoC (gồm camera, video, `seq_shell`; `seq_min`
  ở `src/rtl_soc/vid/seq_min` và không được biên dịch trong ảnh này).
- `src/ip_gowin/`: 29 tệp IP Gowin.
- `src/constraints/`: toàn bộ CST/SDC nguồn + bản mở rộng dùng cho build.
- `src/MANIFEST_SHA256.txt`: SHA-256 của 196 tệp nguồn/constraint.

## 4. Lệnh build

```sh
GOWIN=/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE
cd "/Users/m1/Library/Mobile Documents/com~apple~CloudDocs/Documents/SoC_Camera_AI/SoC_Camera_AI_FPGA"
DYLD_LIBRARY_PATH=$GOWIN/lib DYLD_FRAMEWORK_PATH=$GOWIN/lib \
  QT_QPA_PLATFORM=offscreen "$GOWIN/bin/gw_sh" build_v2b_e50.tcl
```

Script: `build_v2b_e50.tcl`. Project: `SoC_Camera_AI_FPGA.gprj`. Output: `impl/pnr/`.

## 5. Kết quả

| Hạng mục | Giá trị | Nguồn |
|---|---|---|
| Kết quả | `gw_sh` hoàn tất; 0 lỗi trong log; synthesis + P&R + bitstream được tạo | `logs/gw_sh_20261110T081600Z.log` |
| Logic | 30 381 / 138 240 (22%) — 24 618 LUT, 5 763 ALU | `impl/pnr/eits_soc.rpt.txt` |
| Thanh ghi | 25 714 / 139 140 (19%); 1 logic latch | như trên |
| BSRAM | 238 / 340 (70%) | như trên |
| DSP | 120 / 298 (41%) | như trên |
| PLL | 4 / 12 (34%) | như trên |
| Clock | PRIMARY 8/8, LW 8/8; `u_ae350/n250_3` trên PRIMARY | như trên |
| Setup / hold | 0 / 0 endpoint vi phạm (114 012 path, 94 353 endpoint) | `impl/pnr/eits_soc.tr` |
| MPW xấu nhất | +1,264 ns (yêu cầu 0,900 ns) | `impl/pnr/eits_soc.tr` |
| Fmax | `clk` 84,399; `exts_hclk` 70,833; `neural_clk` 65,155; `clk_x1` 107,147; `clk_pix` 102,622; `cmos_pclk` 91,089 MHz | `impl/pnr/eits_soc.tr` |
| Công suất (ước lượng) | 1 000,986 mW (quiescent 97,250; dynamic 903,736) | `impl/pnr/eits_soc.power.html` |
| Bitstream | `eits_soc.fs` 41 710 935 B; `eits_soc.bin` 5 209 290 B | `impl/pnr/` |
| SHA-256 | `.fs` `6bf75951cb7f034aa25776604c9f1f65c7c9e7a434ea4ebc47dc89510d39121a`; `.bin` `438b78f4a49cba90e086954878d306946956ca83f8d074b6df4a465bc2bbaf70` | `logs/BITSTREAM_SHA256.txt` |

## 6. Diễn giải

- Build chứng minh toolchain Gowin, license, file set, CST/SDC và luồng P&R hoạt động
  trên thiết bị đích.
- 0 setup/hold và MPW dương là kết quả của **ảnh V2B 50 MHz** với một lát engine V0.9,
  không phải whole-chip 100 MHz. Không được dùng để tuyên bố G1.
- Chưa có board: chưa nạp, chưa hiệu chuẩn DDR3 thật, chưa kiểm camera/HDMI thật,
  chưa soak. Flash/board/soak cần chỉ thị riêng.
- `clk_x1` 107,1 MHz và `clk_pix` 102,6 MHz là Fmax sau route; `neural_clk` 65,2 MHz
  so với ràng buộc 50 MHz. Biên này phụ thuộc place/route option; không suy rộng cho
  top engine đầy đủ.

## 7. Tái lập

1. Tạo lại bộ nguồn phẳng từ repo (hoặc dùng `src/build_src` đã lưu).
2. Chạy lệnh ở mục 4.
3. So SHA bitstream; nếu khác, ghi lại tool version, option và thời điểm — P&R có thể
   không tất định tuyệt đối.
