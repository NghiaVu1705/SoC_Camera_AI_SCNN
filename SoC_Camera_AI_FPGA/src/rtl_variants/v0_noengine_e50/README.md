# `eits_soc_v0_noengine_e50`: ba nguồn của ảnh không có trong lịch sử git (08/11/2026)

Ba tệp `.v` ở đây là **bản sao từng byte** (lệnh `cp`; SHA-256 ở `SHA256SUMS.txt`, kiểm bằng `shasum -a 256 -c SHA256SUMS.txt` trong thư mục này) của ba tệp trong `src/` của lần chạy Gowin `soc_bisE2_no_engine_20261107T043254Z`
(thư mục chạy ngoài repo, `/Users/m1/eits_hw_runs/`; đã xóa ngày 08/11/2026, văn bản của nó còn trong kho ngoài repo, `artifacts/IMAGES.md` mục 5), lần chạy đã sinh bitstream đã lưu `hardware/fpga/soc/artifacts/eits_soc_v0_noengine_e50.fs` / `.bin`. Trước khi thư mục này được thêm (commit `5ae8e708`), không commit nào của repo chứa mã của chúng (đối tượng git của cả ba không có trong cơ sở dữ liệu
đối tượng, kể cả các nhánh `claude/*`): `hardware/fpga/soc/rtl/eits_clk_rst.v`, `eits_neural_pll.v`, `eits_neural_pll_mod.v` (từ commit `a5849aa4`, không đổi đến `a5ddeec2`) là bản **5 đầu ra** khác mã. Thư mục này chỉ để dựng lại đúng ảnh đó và **không** nằm trong
build V0/V1/V2 (`run_soc.sh` không đọc thư mục con của `rtl_variants/`; ba module cùng tên với module trong `rtl/`).

> **Trạng thái bằng chứng (08/11/2026).** Ảnh chưa từng chạy trên board (`BRINGUP.md`). Bên dưới: nguồn gốc từng tệp của `src/` gốc và một lần **chạy khô** (không `gw_sh`) của chính `flow/run_custom.sh` cắt trước dòng `cd $RUN`: bộ `src/` sinh ra có 15 tệp, 14 trùng từng byte
> với `src/` của lần chạy gốc và 1 chỉ khác một dòng chú thích (`eits_soc_top_noeng.v`, mục 3). Chưa dựng lại bằng Gowin; bitstream của một lần dựng lại không được khẳng định.

## 1. Ảnh này là gì

AE350 + UART2 + GPIO + XIP + bus EXTS + SYS CSR + **stub engine** (`rtl_bisect/eits_engine_stub.v`: chỉ thanh ghi `ID` và ba thanh ghi nháp), **không có mảng tính toán**; `neural_clk` = CLKOUT1 (50 MHz) của PLL neural; top `eits_soc_top_noeng`. Đây là ảnh "bước 0" của `BRINGUP.md`
(khởi động CPU, UART, bus EXTS, SYS, LED). Không có profile của `run_soc.sh` cho ảnh này: nó được dựng bằng `flow/run_custom.sh` với danh sách tệp ghi tay (`run.env` gốc: `TAG=bisE2_no_engine`, `ENGINE_MHZ=50`, `STEPS=all`, `TOP=eits_soc_top_noeng`), rồi P&R chạy lại một lần
bằng `flow/rerun_pnr.sh`. P&R của ảnh đã lưu: `place_option 3`, `route_option 2`, `replicate_resources` tắt, `route_maxfan 23`, `global_freq 50.000` (`cmd.do`); GowinIDE 1.9.12.03; setup / hold 0 / 0;
`neural_clk` Fmax 183,5 MHz (ràng buộc 50), `exts_hclk` 73,8 MHz; MPW xấu nhất +5,041 ns. SHA-256 của ảnh: `.fs` `edf604d1768a75026aaabd8edef4aec8f03afce9673134ac8a42e0a3c313d840`, `.bin` `9c8d3601a50920c2c0112437c8cb588ebc06f352a6d266e57ee502820db7fd55`.

## 2. Ba tệp

| Tệp | byte | SHA-256 | khác bản trong `hardware/fpga/soc/rtl/` |
|---|---|---|---|
| `eits_clk_rst.v` | 4 880 | `b3ae84ebf39837db39a27b070e2a8cf251915ca0c9ccf87f94b0d1ffba50eb01` | bản `rtl/` có năm đầu ra neural (`neu_c0` … `neu_c4`, chọn thêm 80 và 66.67 MHz); bản này chỉ `neu_c0` … `neu_c2` (100 / 50 / 25 MHz) |
| `eits_neural_pll.v` | 1 112 | `039b457a12cf61f0fae60a235bb37559077b46eb58b06546fdc1a257fb03c9a6` | bản `rtl/` có thêm cổng `clkout3`, `clkout4` |
| `eits_neural_pll_mod.v` | 6 571 | `69244db8c3b059088404b2a3168100b18bc8e5fd63795aa0fe6b51a2654eaf9b` | bản `rtl/`: `ODIV3_SEL = 10`, `ODIV4_SEL = 12`, `CLKOUT3_EN` = `CLKOUT4_EN` = `"TRUE"` (80 và 66.67 MHz); bản này: `ODIV3_SEL` = `ODIV4_SEL` = 8, `CLKOUT3_EN` = `CLKOUT4_EN` = `"FALSE"` |

PLL neural của bản này có VCO = 800 MHz và ba đầu ra CLKOUT0 / 1 / 2 = VCO/8, /16, /32 = 100 / 50 / 25 MHz. Hai tham số `ODIV3_SEL`, `ODIV4_SEL` và hai cờ `CLKOUT3_EN`, `CLKOUT4_EN` là cấu hình của primitive PLL nên bản 5 đầu ra không thay thế được ở đây
(netlist của primitive khác). Ba tệp giống hệt (SHA-256) bản trong `EITS-hardware-archive-20261108/hw_runs_text.tar.xz`, đọc trực tiếp từ kho nén.

## 3. Mười lăm tệp `src/` của lần chạy gốc và nguồn từng tệp

Danh sách tệp của `src/` (ghi trong `prj/soc/soc.gprj`, đúng 13 tệp `.v` + CST + SDC; project tổng hợp chỉ nhận 13 tệp `.v`):

| # | Tệp | byte | SHA-256 (12 ký tự đầu; hàng 10 và 11: đủ 64 ký tự) | nguồn |
|---|---|---|---|---|
| 1 | `eits_ae350_pll_800_50_50.v` | 1 022 | `c8dd9a3f3bf1` | `hardware/fpga/ip/gowin/ae350_pll_800_50_50_fpg676/` (giống hệt ở `a5849aa4` và `a5ddeec2`) |
| 2 | `eits_ae350_pll_800_50_50_mod.v` | 6 100 | `f2c56a9ba2fb` | `hardware/fpga/ip/gowin/ae350_pll_800_50_50_fpg676/` (giống hệt ở `a5849aa4` và `a5ddeec2`) |
| 3 | `eits_apb_cdc.v` | 4 731 | `d9472c521cc2` | `hardware/fpga/soc/rtl/` (giống hệt ở `a5849aa4` và `a5ddeec2`) |
| 4 | `eits_clk_rst.v` | 4 880 | `b3ae84ebf398` | **thư mục này** |
| 5 | `eits_ddr_h_term.v` | 1 290 | `c9ae76decb30` | `hardware/fpga/soc/rtl/` (giống hệt ở `a5849aa4` và `a5ddeec2`) |
| 6 | `eits_engine_stub.v` | 1 514 | `ce93de3a4782` | `hardware/fpga/soc/rtl_bisect/` (giống hệt ở `a5849aa4` và `a5ddeec2`) |
| 7 | `eits_exts_ahb_slave.v` | 9 107 | `f6dd22315dbc` | **chỉ `a5849aa4`**: `hardware/fpga/soc/rtl/eits_exts_ahb_slave.v` lúc đó (chưa có cổng VID); bản `a5ddeec2` khác mã |
| 8 | `eits_neural_pll.v` | 1 112 | `039b457a12cf` | **thư mục này** |
| 9 | `eits_neural_pll_mod.v` | 6 571 | `69244db8c3b0` | **thư mục này** |
| 10 | `eits_soc.cst` | 3 030 | `b83917b52781684f0a63bd7143b2894fc0488a732849d91d174a64f846370422` | `a5849aa4:hardware/fpga/soc/constraints/eits_soc_v0.cst` (giống hệt; `a5ddeec2` khác một dòng chú thích) và `hardware/fpga/reports/soc_E2_ae350_bus_stubengine_PASS_20261107/eits_soc.cst` |
| 11 | `eits_soc.sdc` | 2 354 | `df7f7ac7c2ada7576fe6ba4b12144fe203f7e3df59d85fb50e72bcdb579911f3` | mẫu V0 (`constraints/eits_soc_v0.sdc.tmpl`) bung ở 50 MHz: giống hệt `eits_soc.sdc` của lần chạy `soc_v0o_e50_ns_20261107T062753Z` và `hardware/fpga/reports/soc_E2_ae350_bus_stubengine_PASS_20261107/eits_soc.sdc` |
| 12 | `eits_soc_top_noeng.v` | 9 958 | `afef0cd76ca5` | `a5849aa4:hardware/fpga/soc/rtl_bisect/eits_soc_top_noeng.v` **trừ một dòng chú thích** (dòng 13; mã giống; bản `a5ddeec2` thêm tie-off VID nên không dùng) |
| 13 | `eits_sys_csr.v` | 2 915 | `e40f44cef8cf` | `hardware/fpga/soc/rtl/` (giống hệt ở `a5849aa4` và `a5ddeec2`) |
| 14 | `pll_init.v` | 6 449 | `3ef05a1ba921` | `hardware/fpga/ip/gowin/` (giống hệt ở `a5849aa4` và `a5ddeec2`) |
| 15 | `riscv_ae350_soc.v` | 3 042 005 | `f01cbfa438a2` | `hardware/fpga/ip/gowin/ae350_soc_product_fpg676/` (giống hệt ở `a5849aa4` và `a5ddeec2`; 3 042 005 B) |

Hai tệp của `src/` khác mã ở `a5ddeec2` vì `9844da76` thêm cổng VID: `eits_exts_ahb_slave.v` (bản đã chạy là bản của `a5849aa4`, giống hệt) và `eits_soc_top_noeng.v` (bản đã chạy khác bản `a5849aa4` đúng một dòng chú thích: hậu tố của tham số `ENGINE_MHZ` ở dòng 13 là
`// 100 (product) | 50 (prototype) | 25 (fallback)` thay vì `// 100 (product) | 80 | 67 (66.67) | 50 (prototype) | 25 (fallback)`). Vì thế dựng lại phải dùng cây `a5849aa4`, không dùng cây `a5ddeec2`. Hàng 1-3, 5, 6, 13-15 trùng từng byte ở `a5849aa4` và `a5ddeec2`; hàng 10 (CST) chỉ khác `a5ddeec2` một dòng chú thích; hàng 4, 8, 9 là ba tệp của thư mục này; hàng 11 (SDC) sinh từ mẫu V0.

## 4. Dựng lại

`run_soc.sh` không dựng được ảnh này (profile v0 thêm engine và `eits_soc_top.v`; `EITS_EXTRA_FILES` với ba tệp thay thế dừng ở `duplicate source name eits_clk_rst.v`): dùng `flow/run_custom.sh` (`run_custom.sh TAG TOP MHZ CST SDC FILE...`, chép phẳng các tệp vào `src/`).
Danh sách đối số của lệnh dựng thật đã được chạy nguyên văn qua bản chạy khô dưới đây; lệnh dựng thật chưa được chạy. Chỉ `W` đổi sang thư mục tạm và `RV` sang thư mục chứa ba tệp này khi chúng chưa nằm trong `a5ddeec2`; bản chạy khô là `run_custom.sh` cắt ngay sau dòng `echo "RUN=$RUN"`, trước `cd $RUN` và `gw_sh`:

```sh
REPO=/Users/m1/Documents/EyeInTheSky_Next
RV="$REPO/hardware/fpga/soc/rtl_variants"       # rtl_variants/ của repo (chứa v0_noengine_e50/ và v1_pmod_e50/)
W=/private/tmp/eits_rebuild_noengine             # thư mục tạm rỗng, tự chọn
mkdir -p "$W" && git -C "$REPO" archive a5849aa4 hardware/fpga/soc hardware/fpga/ip hardware/fpga/rtl | tar -x -C "$W"
cd "$W"
IP=hardware/fpga/ip/gowin; R=hardware/fpga/soc/rtl; B=hardware/fpga/soc/rtl_bisect
V="$RV/v0_noengine_e50"                                     # ba tệp của thư mục này
REP="$REPO/hardware/fpga/reports/soc_E2_ae350_bus_stubengine_PASS_20261107"   # CST / SDC như đã chạy (SHA-256 ở mục 3, hàng 10 và 11)

# dựng thật (Gowin chạy; thư mục chạy mới ở /Users/m1/eits_hw_runs/)
hardware/fpga/soc/flow/run_custom.sh bisE2_no_engine eits_soc_top_noeng 50 "$REP/eits_soc.cst" "$REP/eits_soc.sdc" \
  $IP/ae350_soc_product_fpg676/riscv_ae350_soc.v \
  $IP/ae350_pll_800_50_50_fpg676/eits_ae350_pll_800_50_50.v $IP/ae350_pll_800_50_50_fpg676/eits_ae350_pll_800_50_50_mod.v \
  $IP/pll_init.v $R/eits_apb_cdc.v $R/eits_ddr_h_term.v $R/eits_sys_csr.v $R/eits_exts_ahb_slave.v \
  "$V/eits_clk_rst.v" "$V/eits_neural_pll.v" "$V/eits_neural_pll_mod.v" \
  $B/eits_engine_stub.v $B/eits_soc_top_noeng.v

# chạy khô (chỉ tạo src/ ở $W/runs/soc_bisE2_no_engine_<UTC>/src)
sed -n '1,/^echo "RUN=\$RUN"$/p' hardware/fpga/soc/flow/run_custom.sh > "$W/run_custom_dry.sh"
EITS_HW_RUNS="$W/runs" zsh "$W/run_custom_dry.sh" bisE2_no_engine eits_soc_top_noeng 50 "$REP/eits_soc.cst" "$REP/eits_soc.sdc" \
  $IP/ae350_soc_product_fpg676/riscv_ae350_soc.v \
  $IP/ae350_pll_800_50_50_fpg676/eits_ae350_pll_800_50_50.v $IP/ae350_pll_800_50_50_fpg676/eits_ae350_pll_800_50_50_mod.v \
  $IP/pll_init.v $R/eits_apb_cdc.v $R/eits_ddr_h_term.v $R/eits_sys_csr.v $R/eits_exts_ahb_slave.v \
  "$V/eits_clk_rst.v" "$V/eits_neural_pll.v" "$V/eits_neural_pll_mod.v" \
  $B/eits_engine_stub.v $B/eits_soc_top_noeng.v
```

Kết quả chạy khô: 15 tệp sinh ra, 14 trùng từng byte với `src/` của lần chạy gốc; `eits_soc_top_noeng.v` chỉ khác chú thích (một dòng, cùng số dòng 240). CST và SDC lấy từ bản đã chạy trong `hardware/fpga/reports/soc_E2_ae350_bus_stubengine_PASS_20261107/`
(SHA-256 `eits_soc.cst` `b83917b52781684f0a63bd7143b2894fc0488a732849d91d174a64f846370422`, `eits_soc.sdc` `df7f7ac7c2ada7576fe6ba4b12144fe203f7e3df59d85fb50e72bcdb579911f3`).

**Lần P&R.** Ảnh đã lưu là kết quả của lần P&R **thứ hai** trong thư mục chạy: `run.env` gốc có `gw_sh exit=0 seconds=57` (tổng hợp + P&R lần đầu) rồi `pnr exit=0 seconds=40` (`flow/rerun_pnr.sh`); `src/eits_soc.sdc` có mtime 11:37, muộn hơn các tệp khác của `src/` (11:32);
`eits_soc.bin` và `.fs` ghi lúc 11:38. SDC của lần đầu không còn. Project tổng hợp (`gwsynthesis/eits_soc.prj`) chỉ liệt kê các tệp `.v`, nên CST và SDC chỉ vào P&R: chạy `run_custom.sh` một lần với CST/SDC cuối có cùng CST, SDC và tuỳ chọn P&R (`place_option 3`,
`route_option 2`) với lần P&R thứ hai, và cùng netlist nếu GowinSynthesis tất định (chưa kiểm). Không khẳng định cùng bitstream.

## 5. Không khẳng định

Chưa dựng lại bằng Gowin (kể cả netlist: băm thân netlist của lần chạy gốc ở `hardware/fpga/soc/artifacts/IMAGES.md` mục 1.4); biến thể chỉ khác một dòng chú thích của `eits_soc_top_noeng.v` được kỳ vọng, chưa được chứng minh, tổng hợp ra cùng netlist; P&R có thể khác khi đổi phiên bản công cụ;
không có thử nghiệm board. Mô tả của ảnh trong `BRINGUP.md` §0 (3 442 LUT+ALU, 0 vi phạm, exts_hclk Fmax 73,8 MHz) khớp với báo cáo của lần chạy này (exts_hclk 73,8 MHz, setup / hold 0 / 0; kiểm trước khi thư mục chạy bị xóa).
