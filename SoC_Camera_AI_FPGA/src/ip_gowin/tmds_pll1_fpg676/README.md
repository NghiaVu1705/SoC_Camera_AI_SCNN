# PLL TMDS đơn (một PLL) cho ảnh V2 — 50 MHz → 370,833 / 74,167 MHz

Phiên bản: **0.1**, sinh ngày **07/11/2026** bằng luồng Tcl không giao diện (headless) của GowinIDE **1.9.12.03**, IP `clock_plladv`
(PLL_ADV 1.0), part `GW5AST-LV138FPG676AC1/I0`, device version **B**, package FCPBGA676A.
Trạng thái bằng chứng: sinh được, đúng thuộc tính, tính lại tần số khớp, mô phỏng bằng model hành vi của Gowin khớp; **từ 07–08/11/2026 còn có**: đặt chỗ/đi dây (P&R) và STA của Gowin
với PLL này trong các ảnh V2 (`../../../soc/RESULTS_V2.md`: 0 vi phạm setup/hold; PLL 4/12 trong bảng tài nguyên; 0 vi phạm đạt được SAU các ngoại lệ `set_false_path` (3 câu lệnh) của `V2_FLOW.md` §4.4: ngoại lệ `clk_pix` → `clk_tmds_5x` (recovery của OSER10, tới −4,3 ns) nằm giữa hai đầu ra của chính PLL này; các ngoại lệ do người dựng ảnh quyết định, hãng chưa xác nhận); **chưa có**: mọi phép đo trên board (không có board nào gắn vào máy).

Module công khai `EITS_TMDS_PLL1` (instance trong top V2 là `u_tmds_pll`, giữ phẳng, không có tiền tố `u_vid`):

| Port | Hướng | Ý nghĩa |
|---|---|---|
| `clkin` | vào | 50 MHz (oscillator P16) |
| `init_clk` | vào | 50 MHz cho bộ `PLL_INIT` (generic `CLK_PERIOD = 20` ns cố định, nối cùng `clk`) |
| `reset` | vào | mức cao, vào `I_RST` của `PLL_INIT` (giữ PLL ở reset, `lock` = 0) |
| `clkout0` | ra | 370,8333 MHz = xung nối tiếp TMDS (5x), vào `I_serial_clk` của DVI TX |
| `clkout1` | ra | 74,1667 MHz = xung điểm ảnh, vào `vga_timing` và DVI TX `I_rgb_clk` |
| `lock` | ra | `O_LOCK` của `PLL_INIT` (chỉ lên mức cao sau khi chuỗi khởi tạo ICP/LPF xong); wrapper này **không** có luật 2 ms của cascade, nên top dùng `eits_lock_qual` |

Phân cấp vật lý cho CST/SDC: `u_tmds_pll/u_pll/PLL_inst` (wrapper `EITS_TMDS_PLL1` → `EITS_TMDS_PLL1_MOD u_pll` → primitive `PLL PLL_inst`).

## Thông số (tính chính xác từ generic trong `eits_tmds_pll1_mod.v`)

| Đại lượng | Giá trị | Giới hạn |
|---|---|---|
| Fin | 50 MHz | CLKIN 19..800 MHz [UG306-1.0.7E §2.3] |
| IDIV / FBDIV / MDIV | 1 / 2 / 11 + 1/8 = 11,125 | IDIV, FBDIV 1..64; MDIV 2..128 bước 1/8 [UG306 §5.1] |
| PFD = Fin / IDIV | 50 MHz | 19..81,25 MHz [DS1239 Bảng 3-18, trích từ `../tmds_pll_60hz_fpg676/README.md`; chưa đọc lại datasheet] |
| VCO = PFD × FBDIV × MDIV | 1112,5 MHz | 650..1300 MHz (138K) [UG306 §2.3] |
| ODIV0 / ODIV1 | 3 / 15 | |
| `clkout0` = VCO / 3 | 370,8333 MHz (= 50 × 89 / 12) | |
| `clkout1` = VCO / 15 | 74,1667 MHz (= 50 × 89 / 60) | tỉ lệ 5:1 chính xác |
| Khung hình 1650 × 750 | 59,9327 Hz | −0,0123 % so với chế độ 59,94 Hz, −0,112 % so với 60 Hz |
| Tốc độ mỗi lane TMDS | 741,67 Mb/s | tài liệu DVI TX khuyến nghị 800 Mb/s; dự án tiền nhiệm đã chấp nhận 742,5 |
| `MULTI_FAC` của `PLL_INIT` | 22 = FBDIV 2 × MDIV nguyên 11 | do generator phát ra, **không sửa**; ngưỡng trong `pll_init.v` là > 34 / > 16 / còn lại, 22 rơi vào dải giữa (như PLL chính 24 MHz, `MULTI_FAC` 24) |

Công thức: `Fpfd = Fin/IDIV`, `Fvco = Fpfd × FBDIV × MDIV`, `Fclkout = Fvco/ODIV` (hồi tiếp trong, chế độ VCO) [UG306 §5.1]. Model hành vi
của Gowin dùng đúng công thức này: `vco_period = (clkin_period × IDIV / FBDIV) / (MDIV + MDIV_FRAC/8)` [simlib/gw5a/prim_sim.v, module PLL].

## Tại sao một PLL chứ không phải cascade

Cặp chính xác 371,25 / 74,25 MHz **không** sinh được từ 50 MHz bằng một PLL (tính ở `../tmds_pll_60hz_fpg676/README.md`: PFD chỉ cho IDIV 1 hoặc 2,
VCO và tỉ lệ 5:1 chỉ cho ODIV0 = 2 hoặc 3, tích số không nguyên); dự án tiền nhiệm vì vậy dùng cascade 50 → 100 → 371,25 / 74,25 MHz (2 PLL).
Ảnh V2 chọn một PLL với sai lệch −0,112 % so với 74,25 MHz (−0,0123 % so với chế độ 59,94 Hz) vì: bớt 1 PLL, không có đường PLL → PLL chưa chứng minh,
và có thể bớt 1 mạng clock toàn cục (khảo sát ARCH_fast §0 mục 5 — như các khảo sát A6/A9, `ipgen.sh` và `ip_tcl_properties.tsv` nhắc trong tệp này, đây là tài liệu/tệp tạm của phiên 07/11, không nằm trong repo; đã lưu ngoài repo trong kho `~/Documents/EITS-hardware-archive-20261108/`, `v2scratch_text.tar.xz`: `v2scratch/ipwf/ARCH_fast.md`, `v2scratch/ipwf/A6_icdc_video_chain.md`, `v2scratch/ipwf/A9_ip_cli_probe.md`, `v2scratch/ipwf/A9_ip_cli_probe/bin/ipgen.sh`, `v2scratch/ipwf/A9_ip_cli_probe/ip_tcl_properties.tsv`; các ý này là suy luận, chưa kiểm bằng P&R). Cascade (`../tmds_pll_60hz_fpg676`, module `TMDS_PLL`) **vẫn là phương án thay thế**:
dùng khi màn hình từ chối 59,93 Hz. Nó chưa được nối vào luồng `run_soc.sh` (module đó không có port `reset`, có luật khóa 2 ms bên trong, hierarchy
SDC khác — xem `A6 §5` của khảo sát: `tmds_reference_100`, `u_tmds_pll/u_pre/...`), nên đổi sang cascade cần sửa top, SDC và danh sách tệp.

## Lệnh sinh (provenance)

Đã chạy ở thư mục scratch (`ipgen.sh`, `ip_tcl_properties.tsv` và các khảo sát A6/A9 là tệp tạm của phiên 07/11, không nằm trong repo; đã lưu ngoài repo trong kho `v2scratch_text.tar.xz`, đường dẫn ở mục "Tại sao một PLL chứ không phải cascade"; thư mục scratch cũ đã xoá 08/11/2026), kết quả sao vào đây (tệp `.mod` chỉ đổi dòng `-path` thành đường dẫn cuối cùng trong repo; mọi tệp khác nguyên văn):

```sh
# ipgen.sh = recipe headless của khảo sát A9 (ipwf/A9_ip_cli_probe/bin/ipgen.sh, gowin_cli.sh cạnh nó); strict: bất kỳ WARNING nào của vendor làm lượt chạy thất bại
bash ipgen.sh -o OUT -i clock_plladv -m EITS_TMDS_PLL1 -f eits_tmds_pll1 -P tmds_pll1_50_to_371_74.props -F -W
# kết quả: IPGEN_RESULT ok ... seconds=3 generated=1 warnings=0
```

`EITS_TMDS_PLL1_write_ip_tcl.tcl` là recipe do chính công cụ ghi lại (`write_ip_tcl`): `create_project` → `create_ipc` → `set_property -dict` → `generate_target`;
chạy lại bằng gw_sh với `DYLD_LIBRARY_PATH=$IDE/lib:$IDE/plugins/ide` và `DYLD_FRAMEWORK_PATH=$IDE/lib` (thiếu `plugins/ide` thì lỗi `IP0003 No IP matching clock_plladv`).
`read_ipc` bị lỗi segfault của vendor nên không dùng; tái tạo luôn đi từ `.props`.

## Các kiểm tra đã làm (07/11/2026)

1. **Tên thuộc tính**: cả 22 thuộc tính của `.props` có trong `ip_tcl_properties.tsv` (153 dòng của `clock_plladv`; tệp tạm của phiên 07/11, không nằm trong repo nên không kiểm lại được từ repo; đã lưu ngoài repo: `v2scratch/ipwf/A9_ip_cli_probe/ip_tcl_properties.tsv` trong kho `~/Documents/EITS-hardware-archive-20261108/v2scratch_text.tar.xz`); không dùng tên khóa `.ipc`.
   Tên có lỗi chính tả của vendor phải giữ nguyên: `Adcanced_Mode`.
2. **Log ipgen**: không có dòng `WARNING` nào (không thuộc tính nào bị bỏ qua), `ipgen.sh` tự đọc lại khối `report_property` và xác nhận từng giá trị yêu cầu đã được áp dụng.
   `CLKOUT0_FREQ` / `CLKOUT1_FREQ` là nhãn giao diện, bị công cụ bỏ qua ở chế độ advanced: `.ipc` giữ mặc định 400 (tiền nhiệm sửa tay hai nhãn này trong bản lưu; ở đây giữ nguyên bản công cụ để tái tạo được).
3. **Tái tạo**: sinh lại từ chính `tmds_pll1_50_to_371_74.props` cho ra 6 tệp IP và recipe giống hệt (bỏ qua dòng `Created Time` và `-path`).
4. **Tính lại bằng chương trình**: `python3 -B check_tmds_pll1.py` — 26 phép kiểm: 9 trong 22 thuộc tính của `.props` được đọc từ tệp và so với `_mod.v` / `.ipc` / `.mod` (`General_Mode`, `LOCK_EN`, `PLL_Reset` và năm cờ `*_DIV_DYN` chỉ so với giá trị cố định trong mã; năm cờ `*_DIV_STATIC` không được kiểm); PFD/VCO/CLKIN trong giới hạn; `clkout0 / clkout1 = 5`;
   khung hình; `PLL_INIT`; và dòng `create_generated_clock` của `constraints/eits_soc_v2.sdc.tmpl` (cho `u_tmds_pll` và PLL chính `u_eits_ddr3_shell/u_main_pll`)
   cho đúng tần số: `-multiply_by 89 -divide_by 12` (clk_tmds_5x), `-multiply_by 89 -divide_by 60` (clk_pix), 24/50 (cam_xclk), 24/3 (mem_clk).
   Tám đột biến thủ công (đổi MDIV_FRAC, ODIV1, FBDIV, IDIV, hệ số nhân SDC, hệ số chia SDC, chân SDC, `MULTI_FAC`) đều bị bắt (rc 1).
5. **Mô phỏng [SIM]** bằng model hành vi `PLL` của Gowin (`<IDE>/simlib/gw5a/prim_sim.v`, biên dịch với độ chính xác 1 fs): `tb_tmds_pll1.v` (có trong repo) chỉ mô phỏng module `EITS_TMDS_PLL1_MOD` (bọc primitive `PLL`; `reset` = 0, **không có** `PLL_INIT`)
   và đo `clkout0` = 2,696630 ns (370,8332 MHz), `clkout1` = 13,483146 ns (74,1667 MHz), tỉ lệ 5,000; `lock` lên sau 50,19 µs (2.509 chu kỳ CLKIN; model chờ 2.500 chu kỳ = 50 µs).
   Thời gian khóa **15,78 ms** của cả wrapper `EITS_TMDS_PLL1` (PLL + `pll_init.v`) sau khi nhả `reset` là kết quả của một lần mô phỏng scratch (wrapper + `pll_init.v`) mà các tệp không được giữ trong repo, nên chưa chạy lại được từ repo; bench `tb_wrap.v` của loại mô phỏng đó nằm ngoài repo, trong kho `~/Documents/EITS-hardware-archive-20261108/v2scratch_text.tar.xz`: `v2scratch/v2/F/pllsim/tb_wrap.v`; log đầu ra của nó không có trong kho, chưa chạy lại.
   Số này khớp với phép tính từ `pll_init.v`: 6 bước dò khóa, mỗi bước chờ 131.073 chu kỳ × 20 ns = 2,6215 ms (hằng `WAIT_TIME` ghi 2 ms nhưng bộ đếm chờ rộng 17 bit và chỉ dừng khi đếm tới toàn 1), cộng khoảng 50 µs khóa của model: 6 × 2,6215 ms + 0,05 ms ≈ 15,78 ms.
   Đây là bằng chứng về số học của model hãng, không phải về silicon; thời gian khóa thật chưa biết.
6. **Cú pháp**: wrapper là Verilog thuần + hai module vendor (`PLL`, `PLL_INIT` từ `../pll_init.v`, **một** định nghĩa duy nhất — không có bản `pll_init.v` thứ hai trong thư mục này).

## Đã trả lời bởi P&R (08/11/2026) và chưa kiểm được (cần board)

- Đã trả lời: công cụ đặt được PLL này (không ép site, không dùng khối `TMDS_SITE` của `constraints/eits_vid.cst`) ở cả bốn ảnh V2 đã lưu; `clkout0` (xung nối tiếp 370,8 MHz) được cấp **một PRIMARY (`serial_clk`, PTR3) và một HCLK (`BANK2_HCLK2`)** trong bảng "Global Clock Signals" của cả bốn ảnh (`V2_FLOW.md` §5).

Chưa kiểm được (cần board):

- Màn hình HDMI có chấp nhận 59,93 Hz và 741,7 Mb/s/lane (khuyến nghị 800) hay không.
- Thời gian khóa thật, jitter, và việc `PLL_INIT` (`MULTI_FAC` = 22) chọn ICP/LPF đúng cho VCO 1112,5 MHz trên silicon.
- Giới hạn PFD 81,25 MHz lấy từ README của tiền nhiệm trích DS1239; datasheet chưa được đọc lại.

## Tệp và SHA-256

| Tệp | SHA-256 |
|---|---|
| `tmds_pll1_50_to_371_74.props` | `fbefa9955525fd5aa3d9471d5cca6eb55d688fca3be65786348106fe640cc621` |
| `eits_tmds_pll1.ipc` | `cbccb766bd6db5b7c623bda802b9aea0880bcfbf728dddcd867fa12b1e92ab93` |
| `eits_tmds_pll1.mod` (đã đổi `-path`) | `0bcf8ed3efadde53d1f11178fa7904d415c72b6bb0809a8362fd559b61ead4e9` |
| `eits_tmds_pll1.v` (wrapper công khai + `PLL_INIT`) | `e4f45cb53d390047eae026a62880b11a871ea68493fbcb5ed84035e49474622e` |
| `eits_tmds_pll1_mod.v` (primitive `PLL`) | `b5d4ad4458b523e0c86cffb38874633775e66e838da77d995202cfcef19b07bd` |
| `eits_tmds_pll1_tmp.v` | `42edcb11e40e68cdb9ee9ed594c75fe4d7717625d52caa9370f1bb4266da5ac7` |
| `eits_tmds_pll1_mod_tmp.v` | `009d11b08fd59bba8756ea523609a68aede45afb78819b09a8df93702ae63d6c` |
| `EITS_TMDS_PLL1_write_ip_tcl.tcl` | `2eab493952dfa0127674f280c758b45ab8f79e94351f823d5d3e341297075451` |

`check_tmds_pll1.py` và `tb_tmds_pll1.v` là công cụ kiểm tra, không phải một phần của IP. HDL vendor chỉ là bằng chứng nguồn gốc/triển khai, không phải oracle chức năng.
