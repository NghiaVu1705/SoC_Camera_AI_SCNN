# PLL TMDS exact part — cascade 50 → 100 → 371,25 / 74,25 MHz

Phiên bản: **0.3-engineering**, 29/09/2026. Trạng thái: **đã tích hợp hai profile
vendor-generated hợp lệ và đúng clock đích; integrated P&R/site/routing,
setup/hold và qualification board còn mở**. Clock contract không giảm tần số.

Public module `TMDS_PLL` giữ nguyên năm port và thứ tự
`clkin, init_clk, clkout0, clkout1, lock`; input/initialization clock vẫn 50 MHz.
Hai PLL TMDS độc lập với main/DDR PLL và reset epoch của DDR. Profile/startup
amendment: `Hardware/FPGA/docs/EITS_TOP_CLOCK_RESET_IRQ_CONTRACT.md`,
**PLL-TMDS-CASCADE-01**.

## Profile đang active

GowinIDE **1.9.12.03**, PLL_ADV **1.0**, exact
`GW5AST-LV138FPG676AC1/I0`, device **GW5AST-138**, revision **B**,
`gw5ast138b-007`, package FCPBGA676A đã generate cả hai profile trong
`Hardware/FPGA/impl/tmds_pll_cascade/`.

| Profile | Fin | IDIV / FBDIV / MDIV | PFD / VCO | ODIV | Output |
|---|---:|---|---|---|---|
| `TMDS_PREF_100` | 50 MHz | 1 / 1 / 16 | 50 / 800 MHz | 8 | 100 MHz nội bộ |
| Video `TMDS_PLL_MOD` | 100 MHz | 5 / 1 / 37,125 | 20 / 742,5 MHz | 2 / 10 | **371,25 / 74,25 MHz**, 5:1 |

UG306 §5.1: PFD=Fin/IDIV, VCO=PFD×FBDIV×MDIV, output=VCO/ODIV.
[DS1239-1.0.3E](https://cdn.gowinsemi.com.cn/DS1239E.pdf), Table 3-18,
trang 44–45, cho C1/I0 và C2/I1: input 19..800 MHz, PFD 19..81,25 MHz,
VCO 650..1300 MHz. Cả hai profile nằm trong các ranges này. Datasheet Table 1-1
liệt kê 12 PLL; integrated placement/routing vẫn phải chứng minh cả bốn PLL
của toàn thiết kế fit đúng site, kể cả main PLL_L[0] và AE350 PLL_R[0].

### Generated provenance và source integration

- `TMDS_PLL_60HZ.v` chứa public cascade wrapper và pre-PLL outer wrapper
  `TMDS_PREF_100` nguyên văn từ generator.
- `TMDS_PLL_60HZ_mod.v` chứa child primitive wrapper nguyên wiring/parameter
  vendor, chỉ đổi module identity `TMDS_VIDEO_742_MOD` → `TMDS_PLL_MOD`, rồi
  pre-PLL primitive wrapper `TMDS_PREF_100_MOD` nguyên văn. Hai file source
  đang active trong GPRJ hiện hữu; không thêm source entry.
- Child physical endpoint giữ `u_tmds_pll/u_pll/PLL_inst`; pre-PLL endpoint là
  `u_tmds_pll/u_pre/u_pll/PLL_inst`.
- Canonical `TMDS_PLL_60HZ.ipc` / `.mod` mô tả **child input 100 MHz** với
  canonical module/file identity. `TMDS_PREF_100.ipc` / `.mod` mô tả pre-PLL.
  Metadata được lấy từ generated candidate, chỉ sửa identity/path và expected
  frequency UI labels cho đúng output. `AdvancedMode=true` và toàn bộ active
  divider fields giữ nguyên. IPC của child không tự mô tả aggregate public
  wrapper; regeneration phải giữ cả pre-PLL và public sequencing wrapper.
- Hai `_tmp.v` hiện hữu giữ public naming/port template. Pre public template
`TMDS_PREF_100_tmp.v` được copy nguyên văn để metadata preflight resolve IPC. Shared
  `Hardware/FPGA/src/pll_init.v` byte-identical helper được generator copy và
  helper cài cùng IDE: SHA-256
  `3ef05a1ba92157d73e3c54ed9d589645508a4ae332d8bcf133a0457cc3e866c8`.

Generated source SHA-256 trước integration:

| Generated artifact | SHA-256 |
|---|---|
| Pre outer | `809c85869908d84f73d72445f6bd56ad75a10f826c1ef297a8fa9a61f9d31db7` |
| Pre primitive | `6c9eb31d6c23bc23b5b07ab3787f588d23882a535b16314156ddf2a9c7b060ce` |
| Child outer | `debaf6c55525977b0581db8152f8b654d5104aeaf059413aa1565541a9cab174` |
| Child primitive | `a06585b9111396d7a5d31f197dc1baf8abbbf290dabee48ec90fa0a105f0b19a` |

## Startup và lock

[UG306-1.0.9E](https://cdn.gowinsemi.com.cn/UG306E.pdf), Table 5-2,
trang 39–40, yêu cầu reset/restart PLL sau khi input ổn định và theo dõi LOCK
liên tục ít nhất 2 ms vì có thể glitch trong quá trình khóa. Installed tool
manual UG306-1.0.7E mô tả independent `init_clk` 1..100 MHz; bản vendor hiện
hành bổ sung yêu cầu LOCK rõ hơn.

Pre-PLL helper vendor chạy từ `init_clk=50 MHz`, `CLK_PERIOD=20`,
`MULTI_FAC=16`. Wrapper quan sát helper O_LOCK qua 2FF, đếm 100.000 cạnh liên
tục 50 MHz, giữ child `PLL_INIT.I_RST` asserted tới khi pre-PLL qualified.
Child helper giữ chính xác `CLK_PERIOD=20`, `MULTI_FAC=37`, ICP/LPF dynamic
vendor và LPFCAP=00. MULTI_FAC=37 là giá trị **generator emitted**; không sửa
thành tỷ lệ VCO/50 hoặc VCO/100. Sau child helper O_LOCK, wrapper thực hiện
2FF + 100.000 cạnh liên tục trước khi public lock lên. LOCK loss xóa
qualification bất đồng bộ; pre-PLL loss còn restart child initialization.
Qualification registers có giá trị khởi tạo cấu hình như helper vendor.
Không thêm reset port, clock-enable port hoặc phụ thuộc DDR.

## Generator và checks đã thực hiện

Tcl reproducible trong fixed `impl/`:

```sh
bash Hardware/FPGA/scripts/gowin_cli.sh Hardware/FPGA/impl/tmds_pll_cascade_gen.tcl
```

SUG1220-2.0E §3.1 Table 3-1 p5 xác nhận IP id `clock_plladv`; §3.3.3 p9 và
§4 p70 cho flow `create_ipc` → `set_property` → `generate_target`.
Lượt hoàn tất lúc 02:39:17 UTC, rc0. Runtime không nhận legacy property aliases
hoặc `generate_target ... -force` dù tài liệu có `-force`; Tcl cuối dùng các
property mà `report_property` thực sự expose và không truyền `-force`.
Warning duy nhất về profile là ignored disabled `EnableClkout1Divider`;
emitted child `CLKOUT1_EN=TRUE`, ODIV1=10, đúng output 74,25 MHz.

Static metadata check xác nhận public ABI, nguyên generated module bodies
(trừ child module identity), exact frequency fractions và PFD/VCO limits.
`iverilog -g2012 -i -s TMDS_PLL -t null` với hai source và shared helper rc0:
chỉ kiểm syntax do primitive PLL vendor unresolved trong lượt này, không phải
vendor elaboration, simulation hoặc functional DV. Whole-chip Gowin synthesis
và integrated P&R/STA phải kiểm actual clock inference, cascade routing,
PLL-site/hierarchy, initialization/reset/setup/hold; board phải xác nhận
startup, lock loss/recovery, 5:1 và 720p60.

## Bằng chứng profile một PLL trước cascade

Artifact cũ: IDIV=1, FBDIV=2, MDIV=11,125, ODIV0/1=3/15 →
VCO 1112,5 MHz, output 370,833333… / 74,166666… MHz (−0,112233%). IPC đích
cho tolerance 0,5%, nên emitted profile không sinh đúng 371,25 / 74,25 MHz.
Một PLL direct-input50 MHz không thể sinh exact pair với current ranges và
encoding FBDIV nguyên / MDIV bước1/8 / ODIV1 nguyên / ODIV0 bước1/8:
PFD range chỉ cho IDIV=1 hoặc2; VCO range và5:1 chỉ cho ODIV0=2 hoặc3;
8×VCO×IDIV/50 cho118,8/237,6/178,2/356,4, đều không nguyên. Candidate
IDIV5/PFD10 vi phạm DS1239, không được promote. Điều này chỉ kết luận về
**một PLL direct-input50 MHz**, không loại trừ cascade đã triển khai.

Hai flow `read_ipc` trước đó rc139, không generate; flow fresh `create_ipc`
ở trên đã giải quyết blocker generator và cung cấp hai profile hợp lệ.
DS1239 PDF đã đọc có SHA-256
`6930ad832b626a1f4256a759152daf056af56abea8409e055cd7ef060a93dc68`.

## Hash artifact active

| Artifact | SHA-256 |
|---|---|
| `TMDS_PLL_60HZ.ipc` | `00b271d6daceaae76000510df7a35ca39547457528de177e61e0ebae0419357b` |
| `TMDS_PLL_60HZ.mod` | `03c469a9712a86c16268d5bc8f12016dc79592061ad0ab2912f5d47550e249b0` |
| `TMDS_PLL_60HZ.v` | `aea5837435aebc63209dce1c216379b08b7bfbdcd5dd72320ef050fc4ab99bd7` |
| `TMDS_PLL_60HZ_mod.v` | `b2cc7fdbd821258667518e08f2531a64d2a4c7a3a5a7ab465374b48cd32875c5` |
| `TMDS_PLL_60HZ_mod_tmp.v` | `524505738eb57949ab0ce706fa16d987694aefdb350d3180d725abb4470f9939` |
| `TMDS_PLL_60HZ_tmp.v` | `ee224ba7c40fbf80683ed687f438b8bd6ffe613d5135d2ea816ae714505d0041` |
| `TMDS_PREF_100.ipc` | `995c4e772b441bafce27dfeff884fe005d115cacd18145b351a1f1720f0d4556` |
| `TMDS_PREF_100.mod` | `d89340fc29c290d3645f504ee0433136b620c5715ac76c3395ef4799815622ac` |

| `TMDS_PREF_100_tmp.v` | `d12956b4e1a932c5e83cab77024fc2f9cb39ec0c48cfdbf656befd64b5b2c680` |

HDL vendor là bằng chứng provenance/implementation; không phải functional DV oracle.
