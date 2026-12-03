# Config_IP_Core_Gowin — thông số IP Core Gowin đang dùng

Tổng hợp cấu hình các IP Core Gowin dùng trong ảnh SoC V2B (và các IP thay thế
không dùng), từ các tệp `.ipc`/`.mod` trong `hardware/fpga/ip/gowin/`.

- **Part:** `GW5AST-LV138FPG676AC1/I0`, device version **B**, package FCPBGA676A
- **Target device ID:** `gw5ast138b-007`
- **Tool:** GowinIDE/GowinSynthesis **1.9.12.03**
- **Nguồn:** `hardware/fpga/ip/gowin/` (repo `EyeInTheSky_Next`)
- **Ngày tổng hợp:** 10/11/2026
- **Bản đầy đủ:** `ip_config_full.md`, `ip_config.csv`, `ip_config.json`

> Đây là **thông số cấu hình**, không phải kết quả đo. Các trường mã hoá (`DQ_WIDTH=3`,
> `ROW_ADDR=3`, …) giữ nguyên giá trị `.ipc`; muốn giải nghĩa đầy đủ phải dùng Gowin IP
> Generator/UG của hãng. Các giá trị PLL dưới đây được tính lại từ `defparam` trong
> `*_mod.v` (không suy đoán).

## 1. Danh mục IP

| IP (file) | Module | Instance trong V2 | Loại | Dùng V2B | Nguồn |
|---|---|---|---|---:|---|
| `riscv_ae350_soc` | `RiscV_AE350_SOC_Top` | `u_ae350` | `riscv_ae350_soc` | CÓ | `ae350_soc_product_fpg676/riscv_ae350_soc.ipc` |
| `eits_ae350_pll_800_50_50` | `EITS_AE350_PLL_800_50_50` | `u_clk_rst/u_pll_ae350` | `clock_plladv` | CÓ | `ae350_pll_800_50_50_fpg676/` |
| `gowin_pll_400M` | `Gowin_PLL` | `u_eits_ddr3_shell/u_main_pll` | `clock_plladv` | CÓ | `main_pll_24_40_400_fpg676/` |
| `eits_tmds_pll1` | `EITS_TMDS_PLL1` | `u_tmds_pll` | `clock_plladv` | CÓ | `tmds_pll1_fpg676/` |
| `eits_neural_pll` | `EITS_NEURAL_PLL` | `u_clk_rst/u_pll_neural` | `clock_plladv` (hand-derived) | CÓ | `hardware/fpga/soc/rtl/eits_neural_pll*.v` |
| `eits_ddr3_hynix_400m` | `EITS_DDR3_HYNIX_400M` | `u_eits_ddr3_shell/u_ddr3_exact` | `ddr3` | CÓ | `ddr3_hynix_400m_fpg676/` |
| `eits_vfb_rgb565_triple_720p` | `EITS_VFB_RGB565_TRIPLE_720P` | `u_vfb_rgb565` | `video_frame_buffer` | CÓ | `vfb_rgb565_triple_720p_fpg676/` |
| `eits_dvi_tx_720p60` | `EITS_DVI_TX_720P60` | `u_dvi_tx0` | `dvi_tx` | CÓ | `dvi_tx_720p60_fpg676/` |
| `eits_camera_line_sdp` | `EITS_CAMERA_LINE_SDP` | `u_camera_vfb_line_bridge/u_line_mem` | `sdp` | CÓ | `camera_line_sdp_4096x16_fpg676/` |
| `TMDS_PLL_60HZ` | `TMDS_PLL` | — | `clock_plladv` | KHÔNG (dự phòng cascade) | `tmds_pll_60hz_fpg676/` |
| `TMDS_PREF_100` | `TMDS_PREF_100` | — | `clock_plladv` | KHÔNG | `tmds_pll_60hz_fpg676/` |

## 2. PLL — thông số tính từ `defparam`

### 2.1 `EITS_AE350_PLL_800_50_50`

| Thông số | Giá trị |
|---|---|
| Fin | 50 MHz |
| IDIV / FBDIV / MDIV | 1 / 1 / 16 |
| VCO | 800 MHz |
| CLKOUT0 | 50 MHz (ODIV0 = 16) — `ae_ddr_clk` |
| CLKOUT1 | 800 MHz (ODIV1 = 1) — `ae_core_clk` |
| CLKOUT2 | 50 MHz (ODIV2 = 16) — `ae_ahb_clk` |
| Output enable | CLKOUT0/1/2 = TRUE; 3..6 = FALSE |
| `PLL_INIT` | `CLK_PERIOD=20`, `MULTI_FAC=16` |
| Nguồn | `eits_ae350_pll_800_50_50_mod.v` |

### 2.2 `Gowin_PLL` (main PLL DDR3/camera)

| Thông số | Giá trị |
|---|---|
| Fin | 50 MHz |
| IDIV / FBDIV / MDIV | 1 / 1 / 24 |
| VCO | 1200 MHz |
| CLKOUT0 | 24 MHz (ODIV0 = 50) — `cam_xclk` |
| CLKOUT1 | 40 MHz (ODIV1 = 30) |
| CLKOUT2 | 400 MHz (ODIV2 = 3) — `mem_clk` |
| Output enable | CLKOUT0/1/2 = TRUE; 3..6 = FALSE |
| `PLL_INIT` | `CLK_PERIOD=20`, `MULTI_FAC=24` |
| Nguồn | `gowin_pll_400M_mod.v` |

### 2.3 `EITS_TMDS_PLL1`

| Thông số | Giá trị |
|---|---|
| Fin | 50 MHz |
| IDIV / FBDIV / MDIV | 1 / 2 / 11 + 1/8 = 11,125 |
| PFD / VCO | 50 MHz / 1112,5 MHz |
| CLKOUT0 | 370,8333 MHz (ODIV0 = 3) — TMDS serial 5× |
| CLKOUT1 | 74,1667 MHz (ODIV1 = 15) — pixel clock |
| Output enable | CLKOUT0/1 = TRUE; 2..6 = FALSE |
| `PLL_INIT` | `CLK_PERIOD=20`, `MULTI_FAC=22` |
| Khung hình | 1650 × 750 @ 59,9327 Hz |
| Nguồn | `eits_tmds_pll1_mod.v`, `tmds_pll1_50_to_371_74.props` |

### 2.4 `EITS_NEURAL_PLL` (hand-derived)

| Thông số | Giá trị |
|---|---|
| Fin | 50 MHz |
| IDIV / FBDIV / MDIV | 1 / 1 / 16 |
| VCO | 800 MHz |
| CLKOUT0..4 | 100 / 50 / 25 / 80 / 66,667 MHz (ODIV 8/16/32/10/12) |
| Output enable | CLKOUT0..4 = TRUE |
| `PLL_INIT` | `CLK_PERIOD=20`, `MULTI_FAC=16` |
| Ghi chú | Sinh tay từ wrapper Gowin PLL; không có `.ipc` trong repo |

### 2.5 PLL không dùng trong V2B

| IP | Fin | Cấu hình | Output |
|---|---|---|---|
| `TMDS_PLL_60HZ` | 100 MHz | IDIV5 / FBDIV1 / MDIV37,125; VCO 742,5 MHz | 371,25 / 74,25 MHz (dự phòng cascade) |
| `TMDS_PREF_100` | 50 MHz | IDIV1 / FBDIV1 / MDIV16; VCO 800 MHz | 100 MHz |

## 3. `RiscV_AE350_SOC_Top` — cấu hình

| Nhóm | Giá trị |
|---|---|
| Memory subsystem | `EMBEDDED_MEMORY_SUBSYSTEM=true`; customized data memory true; instruction false |
| DDR3 | `ENABLE_DDR3=false`; `defaultDDR3Setttings=true`; `customizedDDR3Setttings=false` |
| DMAC | `ENABLE_DMAC=true` |
| Extended AHB slave / master | slave true; master false |
| Extended APB slave | false |
| ITCM / DTCM | false / false |
| PLIC / RTC / WDT | true / true / true |
| GPIO / I2C | true / true (I2C IO ports false) |
| SPI / SPI flash | SPI false; SPI flash true; `SpiFlashInstructionMemory=true` |
| UART1 / UART2 | false / true |
| PIT / SMU | false / false |
| PWM channels 0..3 | false |
| XIP | `FlashRegisterRWMode=false`; `sharedDdr3RWMode=false` |
| `createin_path` | `/Users/m1/Documents/1/ICDC/EyeInTheSky/Hardware/FPGA/ip/gowin/ae350_soc_product_fpg676` (provenance) |

## 4. `EITS_DDR3_HYNIX_400M`

| Thông số | Giá trị |
|---|---|
| Memory clock | 400 MHz |
| Clock ratio | 1:4 |
| User interface | Controller |
| Arbitration | `Mode4` |
| Burst mode / type | 1 / 0 |
| CAS latency | 1 |
| AXI4 interface | false |
| MC/BSRAM | true; MC_REG/SSRAM false |
| ECC | false |
| DQ width / DRAM width | 3 / 1 (mã hoá `.ipc`) |
| Row / column / rank | 3 / 0 / 1 (mã hoá `.ipc`) |
| RTT_NOM / RTT_WR | 4 / 0 |
| Output drive | 0 |
| Additive latency / CW latency | 0 / 0 |
| Write recovery | 1 |
| tCKE / tDLLK | 10 000 / 512 |
| tFAW / tRAS / tRC | 40 000 / 37 500 / 55 000 |
| tRCD / tRP / tRRD | 15 000 / 15 000 / 10 000 |
| tREFI / tRFC | 7 800 000 / 260 000 |
| tRTP / tWTR | 7 500 / 7 500 |
| Nguồn | `eits_ddr3_hynix_400m.ipc` |

## 5. `EITS_VFB_RGB565_TRIPLE_720P`

| Thông số | Giá trị |
|---|---|
| Data width | 256 bit |
| Address width | 29 |
| Image size | `0x00080000` |
| Memory type | DDR3 |
| Read/write burst | 32 / 32 |
| Read/write FIFO depth | 2048 / 2048 |
| Read/write video width | 16 / 16 |
| Three-frame buffer | true |
| Nguồn | `eits_vfb_rgb565_triple_720p.ipc` |

## 6. `EITS_DVI_TX_720P60`

| Thông số | Giá trị |
|---|---|
| TLVDS | true |
| ELVDS | false |
| Nguồn | `eits_dvi_tx_720p60.ipc` |

## 7. `EITS_CAMERA_LINE_SDP`

| Thông số | Giá trị |
|---|---|
| Depth A/B | 4096 / 4096 |
| Width A/B | 16 / 16 |
| Byte size | 0 |
| Read mode | 0 |
| Reset mode | true |
| Nguồn | `eits_camera_line_sdp.ipc` |

## 8. `PLL_INIT` — module hỗ trợ

`pll_init.v` là module hỗ trợ lock/reset của các PLL (không phải IP generator riêng).
Giá trị mặc định: `CLK_PERIOD=50`, `MULTI_FAC=30`; các wrapper ghi đè:

| Wrapper | CLK_PERIOD | MULTI_FAC |
|---|---:|---:|
| `EITS_AE350_PLL_800_50_50` | 20 | 16 |
| `Gowin_PLL` | 20 | 24 |
| `EITS_TMDS_PLL1` | 20 | 22 |
| `EITS_NEURAL_PLL` | 20 | 16 |

## 9. Ghi chú

- `ip_config_full.md` chứa **toàn bộ** khóa/giá trị `.ipc` (1.021 dòng), gồm cả các
  trường mã hoá và `createin_path`; `ip_config.csv`/`.json` dùng cho tra cứu máy.
- `TMDS_PLL_60HZ` và `TMDS_PREF_100` là phương án cascade dự phòng, **không** nằm trong
  danh sách file của ảnh V2B hiện tại.
- `EITS_NEURAL_PLL` không có `.ipc` trong repo; thông số lấy từ `defparam` trong
  `eits_neural_pll_mod.v` và comment mô tả.
- Các thông số PLL là **cấu hình**, không phải Fmax/STA; số đo sau route nằm trong
  RTL Plan Phụ lục C.
