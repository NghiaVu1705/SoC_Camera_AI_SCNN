# VID — khối video V2 (DDR3 + VFB + HDMI + camera), slot `0xE803_0000` (07/11/2026)

Slot `0xE803_0000` (64 KiB) của EXTS, miền AHB 50 MHz (`exts_hclk`). Truy cập 32 bit, căn lề 4. Bổ sung cho
`ENGINE_CSR_V0.md` và `CAM_CSR_V1.md`. Chỉ có trong bitstream **V2A** (`HAS_ENGINE=0`) và **V2B** (`HAS_ENGINE=1`):
`SYS.FEATURES[1]` (DDR3) và `[3]` (HDMI) cùng bằng 1. Bitstream V0 / V1 trả AHB ERROR ở **mọi** truy cập vào slot này
(lõi trap, `bsp/trap.c` dừng), nên firmware quyết định theo `SYS.FEATURES`, không bao giờ dò mù.

> **Trạng thái bằng chứng: chưa có board.** Bảng thanh ghi ở §1 là bản sao hợp đồng giữa RTL và firmware (thiết kế gốc `BRIEF.md` §4 và `ARCH_fast.md` §7.1 của
> vòng thiết kế 07/11/2026, **không nằm trong repo**: bản nháp ở thư mục tạm của phiên làm việc (đã xoá 08/11/2026), nay đã lưu ngoài repo trong kho `~/Documents/EITS-hardware-archive-20261108/`, `v2scratch_text.tar.xz`, thành viên `v2scratch/v2/BRIEF.md` và `v2scratch/ipwf/ARCH_fast.md` (tiền tố `v2scratch/` thay cho thư mục tạm cũ, nên `ipwf/ARCH_fast.md` ở §3 là `v2scratch/ipwf/ARCH_fast.md`); các chỗ trích `BRIEF §…`/`ARCH_fast §…` trong tệp này chưa kiểm được từ repo (đọc được ở kho; chưa đối chiếu từng chỗ). Mục §3 mô tả **cách firmware dùng** các thanh ghi đó; nó được kiểm
> bằng mô hình phần cứng viết riêng ở phía host (`firmware/target/ae350_smoke/tests/mock_hw.c`), không phải bằng RTL thật và không phải bằng board.
> Những gì firmware **giả định** về RTL nằm ở §6: mô phỏng RTL đã xác nhận chúng (`tb_vid_csr`, `tb_soc_top_v2`), IP hãng thật và board thì chưa.

## 1. Thanh ghi

| Offset | Tên | Truy cập | Trường |
|---|---|---|---|
| 0x000 | ID | RO | `0x5649_4431` ("VID1") |
| 0x004 | CAPS | RO | [0] ENGINE (1 = có engine thật, V2B; 0 = stub, V2A) · [1] SEQ_MIN (1 = bộ tuần tự MIN, 0 = SHELL) · [2] PERF (có bộ giám sát hiệu năng) · [3] CASCADE (PLL TMDS cascade) |
| 0x008 | CTRL | RW | [1:0] SRC_MODE (0 AUTO, 1 BARS, 2 PRBS, 3 CAMERA) · [2] LOOP_EN · [3] CLR (ghi 1 = xung xoá STICKY và các bộ đếm, đọc 0; CLR là biến cải nên hai lần ghi liên tiếp lúc `dma_clk` hoặc `video_clk` đang chết triệt tiêu nhau khi clock quay lại; T_LOCK, T_CALIB và SHELL_DIAG không bị xoá) · [4] MON_EN; giá trị reset `0x0000_0010` (SRC_MODE = AUTO, LOOP_EN = 0, MON_EN = 1) |
| 0x00C | STATUS | RO | [0] RAW_LOCK (khoá PLL DDR thô) · [1] QUAL_LOCK (khoá đã lọc 2 ms) · [2] FRESH_CALIB · [3] SHELL_RUN · [7:4] SHELL_STATE · [8] TMDS_LOCK_Q · [9] DVI_RELEASED (bản sao điều kiện phía pixel của bộ bọc DVI, `V2_ARCH.md` mục 7: nói bộ bọc đã nhả reset, không nói TMDS đang ra) · [10] CAM_CFG_DONE · [11] CAM_PCLK_ALIVE · [13:12] ACTIVE_SRC (0 BARS, 1 PRBS, 2 CAMERA) |
| 0x010 | STICKY | RO | xoá bằng CTRL.CLR: [0] VIN_FIFO_FULL · [1] VOUT_FIFO_EMPTY (hai bit này chỉ thu khi đang RUN và sau khung đầu) · [2] LINE_BAD (cầu camera) · [3] OVERFLOW (cầu camera) · [4] SHELL_CAUSE (sự kiện: cạnh lên của cause ≠ 0; SHELL_DIAG giữ nguyên nhân đầu tiên nên CLR không đặt lại bit này tới lần có nguyên nhân mới, tức một lần mỗi lần cấp điện) · [5] LEFT_RUN (rời RUN sau khi đã RUN) · [6] LOOP_MISMATCH · [7] RAW_UI (vi phạm giao thức raw-UI) · [8] DDR_RST (`ddr_rst` lên sau khi nhả) · [9] PLL_STOP (`pll_stop` xuống thấp sau RUN) |
| 0x014 | SHELL_DIAG | RO | [11:8] CAUSE · [7:0] DETAIL |
| 0x018 | T_LOCK | RO | số xung 50 MHz từ `por_ok` đến khoá đã lọc (0 cho tới khi sự kiện xảy ra, rồi giữ giá trị lần đầu, bão hoà; CLR không xoá) |
| 0x01C | T_CALIB | RO | số xung 50 MHz từ `por_ok` đến `fresh_calib` (như T_LOCK) |
| 0x020 | VIN_FRAMES | RO | [15:0] FRAMES (số khung tại đầu vào VFB) |
| 0x024 | VOUT_FRAMES | RO | [15:0] FRAMES (số khung tại đầu ra VFB) |
| 0x028 | CRC_IN | RO | CRC-32 của khung gần nhất tại đầu vào VFB |
| 0x02C | CRC_OUT | RO | CRC-32 của khung gần nhất tại đầu ra VFB |
| 0x030 | LOOP_CNT | RO | [15:0] MATCHES · [31:16] MISMATCHES (4 khung đầu sau RUN bị bỏ qua) |
| 0x040…0x07C | PERF | RO | 16 từ của bộ giám sát, bố cục do RTL chốt (`V2_ARCH.md` §7 "VID PERF map"): 0x040 SKEW_LEAD, 0x044 SKEW_COINC, 0x048 SKEW_LAG, 0x04C SKEW_OTHER (số cặp ghi lệnh/dữ liệu theo độ lệch), 0x050 LAT_MIN (0xFFFF = chưa có mẫu), 0x054 LAT_MAX, 0x058 LAT_SUM, 0x05C LAT_CNT (độ trễ đọc, nhịp `dma_clk`), 0x060 WIN_RD, 0x064 WIN_WR (lệnh đọc/ghi trong cửa sổ 2^26 chu kỳ = 0,671 s gần nhất), 0x068 WIN_CNT, 0x06C MON_FLAGS (6 bit thấp), 0x070 MON_OBS (3 bit thấp), 0x074 VIN_WORDS (24 bit thấp), 0x078 VOUT_WORDS (24 bit thấp), 0x07C WIN_LOG2 (=26); firmware vẫn in 16 từ thô |

Offset chưa định nghĩa **bên trong slot** đọc 0, không lỗi bus; ghi vào thanh ghi RO bị bỏ qua, không lỗi bus. Truy
cập sang slot khác vẫn bị `eits_exts_ahb_slave` trả AHB ERROR hai chu kỳ. Giá trị nhiều bit đi từ `video_clk` /
`dma_clk` sang miền AHB qua `eits_vid_snap` (bắt tay toggle + 2-FF), cờ một bit qua 2-FF: mỗi thanh ghi tự nhất quán,
nhưng hai thanh ghi đọc liền nhau không nhất thiết lấy từ cùng một thời điểm.

## 2. Bảng mã

`SHELL_STATE` (bộ tuần tự SHELL của dự án tiền nhiệm `[FILE PRED/src/memory/eits_ddr_reset_ctrl.v:50-59]`; bộ MIN dùng một tập con, RUN = 7):

<!-- table:shell_state -->
| Mã | Tên | Ý nghĩa |
|---|---|---|
| 0 | SYSTEM_HOLD | giữ reset hệ thống |
| 1 | PLL_RESET_HOLD | giữ reset PLL |
| 2 | PLL_LOCK_WAIT | chờ khoá PLL (100 000 mẫu liên tiếp = 2 ms) |
| 3 | CORE_RESET_HOLD | giữ reset lõi DDR3 |
| 4 | CORE_RELEASE_WAIT | đã nhả lõi, chờ `ddr_resetn` |
| 5 | CALIB_WAIT | chờ hiệu chuẩn DDR3 |
| 6 | COMMON_RELEASE | nhả reset chung |
| 7 | RUN | chạy |
| 8 | CORE_RESTART_HOLD | khởi động lại lõi |
| 9 | PLL_RESTART_HOLD | khởi động lại PLL |

`SHELL_DIAG.CAUSE` (`[FILE PRED/src/memory/eits_ddr_reset_ctrl.v:61-73]`; bộ MIN dùng 2, 3, 5, 7 và 10: ILLEGAL_STATE chỉ khi FSM rơi vào mã trạng thái bất hợp lệ, `[FILE rtl/vid/seq_min/eits_ddr3_exact_shell.v:133,216-217]`):

<!-- table:cause -->
| Mã | Tên | Ý nghĩa |
|---|---|---|
| 0 | NONE | không có |
| 1 | MANUAL_RESTART | khởi động lại thủ công |
| 2 | PLL_LOCK_TIMEOUT | PLL không khoá kịp |
| 3 | PLL_LOSS | mất khoá PLL |
| 4 | DDR_START_TIMEOUT | lõi DDR3 không khởi động kịp |
| 5 | CALIB_TIMEOUT | hiệu chuẩn không xong kịp |
| 6 | GENERATED_DDR_RST | `ddr_rst` lên sau khi nhả |
| 7 | CALIB_LOSS | mất hiệu chuẩn |
| 8 | ADAPTER_FAULT | lỗi bộ chuyển (không dùng ở V2) |
| 9 | FABRIC_WATCHDOG | watchdog (không dùng ở V2) |
| 10 | ILLEGAL_STATE | trạng thái bất hợp lệ |
| 11 | MEMORY_CLOCK_STOP | `pll_stop` xuống thấp sau RUN |
| 12 | DDR_HEARTBEAT_TIMEOUT | mất nhịp tim DDR3 |

Firmware chỉ dùng các tên này để **in**; quyết định PASS/FAIL luôn dựa vào bit `SHELL_RUN`, không dựa vào số trạng thái.

## 3. Ngữ nghĩa phía firmware (`firmware/target/ae350_smoke/src/vid.c`)

**Truy cập.** Chỉ có `CTRL` được ghi, luôn đọc–sửa–ghi và không bao giờ giữ lại bit CLR từ lần đọc (CLR đọc 0). Mọi chờ
đều có chặn (bộ đếm ms **và** `mcycle`), nên khối chết không thể làm treo firmware.

**Thứ tự khởi động quan sát được.** `RAW_LOCK` → `QUAL_LOCK` (quy tắc 2 ms) → `SHELL_STATE` đi qua 2…6 → `FRESH_CALIB` và
`SHELL_RUN` (state 7). Đường HDMI độc lập với DDR3: `TMDS_LOCK_Q` rồi `DVI_RELEASED` chỉ phụ thuộc PLL TMDS.
`CAM_CFG_DONE` / `CAM_PCLK_ALIVE` là hai đầu ra `cam_cfg_done` / `cam_pclk_alive` của `eits_cam_sub`: `CAM_CFG_DONE` = `CAM.STATUS` bit 0 và không có bit 1 (đã đi hết bảng SCCB **và** mọi byte được ACK; sau một lần SCCB không ACK thì `CAM.STATUS` bit 0 và bit 1 đều 1 nhưng `VID.STATUS` bit 10 đọc 0), `CAM_PCLK_ALIVE` = `CAM.STATUS` bit 8.

**Chọn nguồn.** `SRC_MODE`: 0 AUTO, 1 BARS (thẳng ra DVI, chạy được khi DDR3 chết), 2 PRBS qua VFB, 3 CAMERA qua VFB.
AUTO: `!SHELL_RUN` → BARS; `SHELL_RUN` và `CAM_CFG_DONE` và `CAM_PCLK_ALIVE` → CAMERA; còn lại → PRBS. Bộ chọn được lấy
mẫu **một lần mỗi khung** (cạnh lên `vs`), nên `ACTIVE_SRC` đổi sau tối đa một khung (16,7 ms) và trong đường VFB
(triple buffer) còn vài khung của nguồn cũ chưa ra hết. Vì vậy firmware đợi `ACTIVE_SRC` khớp, rồi đợi thêm
`EITS_VID_SETTLE_FRAMES` = 6 khung ra khỏi VFB **trước khi** bật bộ so sánh và bắt đầu cửa sổ đo.

**Chính sách STICKY của firmware** (không phải của phần cứng): bit `[7:0]` là **lỗi** (`EITS_VID_STICKY_ERR_MASK` =
`0x0FF`); bit `[9:8]` (`DDR_RST`, `PLL_STOP`) là **phép đo hành vi của vendor** mà bộ tuần tự SHELL giả định không xảy ra
(chúng giải thích một lần SHELL khởi động lại giả, `ipwf/ARCH_fast.md` §4.2(d)): firmware chỉ in `NOTE`, không tính là lỗi.

**Bộ đếm khung.** `VIN_FRAMES` / `VOUT_FRAMES` rộng 16 bit; firmware chỉ dùng hiệu modulo 2^16 nên không phụ thuộc việc
CLR có xoá chúng hay không. Cửa sổ đo đếm theo `VOUT_FRAMES` (59,93 Hz: 8 khung = 134 ms). Xung CLR đi sang miền video / DDR
và bộ đếm quay về miền AHB qua bắt tay `eits_vid_snap`, nên ngay sau khi ghi CLR các thanh ghi còn đọc ra giá trị **cũ**
trong cỡ micro-giây: firmware đợi `EITS_VID_CLR_SETTLE_MS` = 2 ms rồi mới lấy mốc đếm khung (mốc cũ + bộ đếm đã xoá cho hiệu
modulo ≈ 65 000 khung và kết thúc cửa sổ ngay).

**Phán quyết.**

| Dòng | PASS khi | Lý do FAIL (`reason=`) |
|---|---|---|
| `VID-ID` | `ID` = `0x5649_4431` **và** `CAPS.ENGINE` = `SYS.FEATURES[0]` (cùng sinh từ tham số `HAS_ENGINE`) | `no-vid` (FEATURES không có DDR3/HDMI; slot không bị chạm), `bad-id`, `caps-mismatch` |
| `VID-SHELL` | `STATUS.SHELL_RUN` lên trong `EITS_VID_SHELL_TIMEOUT_MS` (3000 ms) | `shell-timeout`: in `state`, `cause`, `detail`, `raw_lock`, `qual_lock`, `fresh_calib`, `tmds`, `dvi` để biết khởi động DDR3 dừng ở đâu |
| `VID-LOOP` | PRBS qua VFB: sau thời gian ổn định, `LOOP_EN` + `CLR` trong **một** lần ghi, đếm 8 khung; `MATCHES` > 0, `MISMATCHES` = 0, không bit lỗi nào của STICKY, `VIN` có tiến, `CRC_IN` = `CRC_OUT` (mọi khung PRBS giống hệt nhau); sau đó `SRC_MODE` = AUTO, `LOOP_EN` = 0 | `no-tmds`, `shell-not-run`, `no-switch`, `no-frames`, `mismatches`, `sticky-error`, `no-matches`, `no-input-frames`, `crc-differ` |
| `VID-RESULT` | cả ba PASS; bước không chạy được vì bước trước FAIL in `SKIP` và tính là lỗi | — |
| `VID-SRC` (phím `v`) | BARS: `ACTIVE_SRC` = BARS và `TMDS_LOCK_Q` và `DVI_RELEASED`; PRBS: như `VID-LOOP`, giữ nguyên chế độ; CAMERA: camera sống, `ACTIVE_SRC` = CAMERA, khung tiến, không bit lỗi; AUTO: nguồn hardware chọn = nguồn quy tắc AUTO dự đoán từ `STATUS` | `no-tmds`, `shell-not-run`, `cam-not-alive`, `no-switch`, `wrong-source`, … |

PRBS và CAMERA bị **từ chối** (chế độ không đổi, hình giữ nguyên) khi đường VFB không thể chạy (`shell-not-run`) hoặc
camera chết (`cam-not-alive`): một nguồn chết sẽ làm đen màn hình demo.

**Dòng trạng thái mỗi giây** (sau `HB n`):
`VID: id=… caps=… status=… sticky=… vin=… vout=… crcin=… crcout=… loop=<matches>/<mismatches> tlock=… tcalib=… shell=<tên> src=<nguồn> mode=<SRC_MODE>`.
`tlock` / `tcalib` in số xung 50 MHz (1 ms = 50 000). `VID-PERF: when=<lúc nào> 040=… … 07c=…` in 16 từ thô của cửa sổ PERF
(chỉ khi `CAPS.PERF`) ba lần: `when=pre-clear` ngay trước cửa sổ đo của `VID-LOOP` (lịch sử từ lúc RUN: bộ giám sát xoá **mọi**
thống kê khi `CLR`, nên số liệu đặc trưng của vendor, độ lệch ghi, độ trễ đọc, hiệu suất lệnh, phải đọc trước khi chính bài tự kiểm
xoá nó), `when=post-window` sau cửa sổ (chỉ gồm lưu lượng PRBS của cửa sổ, cửa sổ hiệu suất 0,67 s còn chưa xong) và `when=live` mỗi 10 s.

## 4. SYS, LED và hai ảnh V2

| Bitstream | `SYS.FEATURES` | `VID.CAPS[0]` | Slot ENGINE |
|---|---|---|---|
| V0 | `0001` | — (không có slot VID) | engine thật |
| V0 noengine (`rtl_bisect`) | `0001` (`rtl_bisect/eits_soc_top_noeng.v` nối `.FEATURES(4'b0001)`, như V0) | — | **stub**; vì bit 0 = 1 nên firmware V2 **không** nhận ra stub (`vid_has_engine()` trả 1) và đọc `ENGINE.VERSION` → AHB ERROR → lõi có thể trap (phản ứng của lõi AE350 chưa đo): không dùng `eits_smoke_v2.bin` trên ảnh này |
| V1 | `0101` | — | engine thật |
| **V2A** (`HAS_ENGINE=0`) | `1110` | 0 | **stub** |
| **V2B** (`HAS_ENGINE=1`, `ENGINE_MHZ=80` hoặc `50`) | `1111` | 1 | engine thật |

* `SYS.STATUS[2]` = `VID.STATUS.SHELL_RUN`, `SYS.STATUS[3]` = `CAM_PCLK_ALIVE` (firmware ghi `NOTE` nếu `[2]` lệch `SHELL_RUN`).
* **Stub engine (V2A) là bẫy trap.** `rtl_bisect/eits_engine_stub.v` chỉ có `ID` (`0x000`) và ba thanh ghi nháp
  (`0x100/0x104/0x108`); mọi offset khác trả `PSLVERR` → AHB ERROR → lõi trap và dừng. Firmware V2 chỉ chạm slot ENGINE khi
  `SYS.FEATURES[0]` = 1 **và** (nếu có slot VID) `VID.CAPS[0]` = 1; ngược lại in `ENGINE: SKIP` và bỏ cả phần engine của
  `CAM-ENGINE`; tóm tắt in `engine=SKIP windows=SKIP jobs=SKIP fault=SKIP`.
* **Xung engine 80 MHz (V2B, ảnh `e80`; ảnh `e50` báo 50).** `SYS.CLK_INFO[15:0]` = 80 (hoặc 50). Ảnh V2 chấp nhận 100 / 80 / 50 / 25 MHz; firmware V0 / V1
  (ảnh `eits_smoke_v0.bin`, `eits_smoke_v1_camera.bin`, giữ nguyên từng byte) chỉ chấp nhận 100 / 50 / 25 nên sẽ in
  `SYS: FAIL CLK_INFO[15:0] (neural MHz) not 100/50/25` trên bitstream 80 MHz (`eits_soc_v0_e80`) dù phần cứng đúng.
* **LED** (`SYS.LED`, bật ghi đè, cập nhật mỗi giây; cùng nghĩa với LED chẩn đoán của phần cứng, BRIEF §3.8, cộng nhịp
  tim của firmware): bit0 firmware còn sống (đổi mỗi giây) · bit1 DDR3 shell RUN · bit2 HDMI lên (`TMDS_LOCK_Q` và
  `DVI_RELEASED`) · bit3 camera lên (`CAM_CFG_DONE` và `CAM_PCLK_ALIVE`) · bit4 lỗi (bit lỗi của STICKY hoặc một phán
  quyết FAIL). Trên bitstream không có khối VID, firmware V2 giữ bản đồ LED của V0.

## 5. Log mẫu (số của mô hình host, không phải đo thật)

```
FW: ae350_smoke V0 jobs=35 cpu=800MHz ahb_apb=50MHz polling=1 dcache=off camera=v1-lite cam_dump=0 cam_cfg_timeout_ms=3000 vid=v2 vid_shell_timeout_ms=3000 vid_loop_frames=8
 … (phần V0: SYS, ENGINE, JOB, FAULT; phần V1: CAM …)
VID-ID: PASS id=0x56494431 (VID1) caps=0x00000005 engine=1 seq=SHELL perf=1 cascade=0 ctrl=0x00000010 sys_features=0x0000000f
VID-SHELL: PASS state=RUN(7) cause=NONE(0) detail=0x00 waited_ms=0 raw_lock=1 qual_lock=1 fresh_calib=1 tmds=1 dvi=1 tlock=250000(5.00ms) tcalib=9950000(199.00ms) status=0x00002f7f sticky=0x00000000
VID: id=0x56494431 caps=0x00000005 status=0x00002f7f sticky=0x00000000 vin=16 vout=31 crcin=0x29779b10 crcout=0x8f40215f loop=0/0 tlock=250000 tcalib=9950000 shell=RUN src=CAMERA mode=AUTO
VID-PERF: when=pre-clear 040=0x00c0ffe0 044=0x00c0ffe1 … 07c=0x00c0ffef
VID-LOOP: PASS vin=+8 vout=+8 matches=8 mismatches=0 sticky=0x00000000 (before clear 0x00000000) crcin=0x5eed1234 crcout=0x5eed1234 (src restored to AUTO, loop_en off)
VID-PERF: when=post-window 040=0x00000000 044=0x00000000 … 07c=0x00000000
VID-RESULT: PASS (id=PASS shell=PASS loop=PASS)
SMOKE: PASS (sys=PASS engine=PASS windows=PASS jobs=PASS fault=PASS cam=PASS vid=PASS)
HB 1
VID: id=0x56494431 caps=0x00000005 status=0x00001f7f sticky=0x00000000 vin=8 vout=8 crcin=0x5eed1234 crcout=0x5eed1234 loop=8/0 tlock=250000 tcalib=9950000 shell=RUN src=PRBS mode=AUTO
```

Ảnh V2A (không engine) thay các dòng engine bằng:

```
ENGINE: SKIP no-engine SYS.FEATURES=0x0000000e (V2A bitstream: the engine slot is a stub that answers AHB ERROR, it is not touched)
CLK-MEAS: OK cpu=799MHz (expect 800) neural=n/a (no engine) window=100002 ticks of 50 MHz
CAM-ENGINE: SKIP no-engine (V2A bitstream)
CAM-RESULT: PASS (bringup=PASS capture=PASS sum=PASS engine=N/A)
SMOKE: PASS (sys=PASS engine=SKIP windows=SKIP jobs=SKIP fault=SKIP cam=PASS vid=PASS)
```

Các số trong mẫu (tcalib 199 ms, crc, số khung) là của mô hình host; `HB 1` còn in `src=PRBS` vì bộ chọn nguồn chỉ được lấy mẫu mỗi
khung: dòng sau đó đã chuyển sang `src=CAMERA` (AUTO).

Phím `v` trên UART2 (mỗi lần bấm một bước): `VID-SRC: PASS mode=BARS(1) active=BARS …` → `PRBS(2)` → `CAMERA(3)` → `AUTO(0)` → lại BARS.
Phím `r` chạy lại toàn bộ (đặt lại chu trình `v` về BARS).

## 6. Điều firmware giả định mà RTL phải xác nhận

| # | Giả định của firmware | Nếu RTL khác |
|---|---|---|
| 1 | `CTRL.CLR` xoá `STICKY` và các bộ đếm (`VIN`, `VOUT`, `LOOP_CNT`); có xoá CRC hay không không quan trọng. Các khối RTL đã có làm đúng như vậy: `eits_vid_ddr_mon` xoá cờ, obs và **mọi** thống kê khi `clr`, `eits_vid_crc` xoá `crc_last` và `frame_cnt` `[FILE rtl/vid/eits_vid_ddr_mon.v:20, rtl/vid/eits_vid_crc.v:11]`; `eits_vid_csr.v` cũng làm đúng như vậy, trừ `T_LOCK`, `T_CALIB`, `SHELL_DIAG` (CLR không xoá chúng) | cửa sổ đo vẫn đúng nhờ hiệu modulo 2^16, nhưng `STICKY` cũ sẽ làm `VID-LOOP` FAIL `sticky-error` |
| 2 | Ở PRBS và CAMERA, `VIN_FRAMES` tăng (59,93 Hz / tốc độ camera) và `VOUT_FRAMES` tăng khi đường VFB chạy | `no-frames` / `no-input-frames` |
| 3 | Bộ so sánh chỉ đếm khi `LOOP_EN` = 1 và so `CRC_IN` với `CRC_OUT`; "4 khung đầu sau RUN bỏ qua" không làm `MATCHES` = 0 trong 8 khung | `no-matches` |
| 4 | `ACTIVE_SRC` phản ánh bộ chọn **đã lấy mẫu** (đổi sau tối đa một khung) | `no-switch` |
| 5 | `LOOP_EN` bật cùng `CLR` trong một lần ghi thì cửa sổ bắt đầu sạch | `mismatches` giả ở khung đầu |
| 6 | Mọi khung PRBS giống hệt nhau nên `CRC_IN` = `CRC_OUT` ở mọi thời điểm ổn định (đúng với `eits_vid_pat`: LFSR nạp lại seed mỗi khung `[FILE rtl/vid/eits_vid_pat.v:28-30]`) | `crc-differ` |
| 7 | `T_LOCK` / `T_CALIB` chỉ để in; đọc 0 cho tới khi sự kiện xảy ra, rồi giữ giá trị của lần đầu (bão hoà, CLR không xoá) | firmware không suy luận từ chúng |
| 8 | Bố cục `PERF` (0x040…0x07C): **RTL đã chốt** (xem hàng PERF ở §1 và `V2_ARCH.md` §7); firmware vẫn in 16 từ thô `VID-PERF: 040=… … 07c=…` nên đọc theo bảng đó | (tuỳ chọn) cho `vid_print_perf()` giải mã tên trường |
| 9 | `STICKY[9:8]` là phép đo hành vi vendor, không phải lỗi dữ liệu | nếu RTL dùng chúng như lỗi, đổi `EITS_VID_STICKY_ERR_MASK` |
| 10 | `SHELL_STATE` dùng mã của §2 (bộ MIN: tập con, RUN = 7) | tên in sai nhưng PASS/FAIL không đổi |
| 11 | Slot CAM không đổi (thanh ghi chân camera thêm +1 chu kỳ PCLK vô hình với các bộ đếm, BRIEF §3.11) | — |
| 12 | **Mọi lần đọc VID kết thúc mà không phụ thuộc `video_clk` / `dma_clk` / `ddr_hclk` còn sống** (giá trị đã chốt ở miền AHB, đọc không chờ bắt tay) | PLL TMDS không khoá ⇒ `eits_exts_ahb_slave` hết giờ (TIMEOUT 1024 chu kỳ) ⇒ **AHB ERROR ⇒ lõi trap và dừng** ngay ở lần đọc `VID.CAPS` / `VID.ID` đầu tiên, mất cả log chẩn đoán |

Các mục ở đây đã được kiểm trong mô phỏng RTL (`tb_vid_csr`, `tb_soc_top_v2`; `V2_ARCH.md` §9, `RESULTS_V2.md` §2) với các mô hình thay thế của IP hãng do dự án tự viết; chưa mục nào được kiểm
với IP hãng thật hoặc trên board: `[UNKNOWN]` cho tới lần chạy board đầu tiên.

## 7. Kiểm thử phía host

`make host-test` (trong `firmware/target/ae350_smoke`) chạy thêm `host-vid`: `tests/host_vid_check.c` kiểm (a) các hàm thuần
của `vid.c` (giải mã, tên, quy tắc AUTO, bản đồ LED, hai hàm phán quyết) so với biểu thức viết lại độc lập, (b) bản đồ
thanh ghi của `eits_regs.h` so với các hằng viết tay và so với **chính tệp này** (offset, vị trí từng trường, bảng mã §2,
giá trị ID, reset), (c) toàn bộ luồng firmware chạy trên mô hình VID của `tests/mock_hw.c` trong nhiều kịch bản (ảnh V2B và
V2A, DDR3 muộn / chết, vòng lặp hỏng, bit lỗi, camera chết, bitstream không có khối VID, phím `v`, chạy lại). Kết quả lần chạy
cuối: 1 324 kiểm (507 hàm thuần, 33 bus giả lập, 234 bản đồ / markdown, 550 luồng firmware trong 41 kịch bản), 0 lỗi; 53 tình
huống V0 / V1 cũ của `host-mock` không đổi.
Mô hình VID là cách người viết firmware hiểu hợp đồng §1 + §6, **không** thay cho testbench RTL.
