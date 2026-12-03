# EITS V0 — firmware smoke test cho lõi cứng Andes AE350 (Tang Mega 138K Pro Dock)

Firmware bare-metal RV32IMAC tối thiểu, chạy trên lõi AE350 của GW5AST-LV138FPG676, nói chuyện với
**lát tính toán tự kiểm** (ENGINE, `0xE800_0000`) và khối **SYS** (`0xE801_0000`) theo đúng
`hardware/fpga/soc/ENGINE_CSR_V0.md`. In mọi thứ ra UART2 (115200 8N1) dưới dạng dòng ASCII bắt đầu bằng
tag để host `grep`. V0 **không** có camera/DDR (xem mục V1).

Cùng một mã nguồn cho ba ảnh: **V0** (mặc định), **V1** (`EITS_V1_CAMERA=1`, thêm camera, mục 8) và **V2**
(`EITS_V2_VID=1`, thêm khối video HDMI + DDR3 của bộ demo, mục 9). V0 và V1 không chứa một byte mã V2: hash SHA-256 của chúng
vẫn bằng danh sách git `hardware/fpga/soc/artifacts/SHA256SUMS.txt` (`make fw-images` kiểm và fail nếu lệch).

> **Chưa chạy trên board** (lúc viết không có board). Tính đúng đắn dựa trên: BSP đã chạy thật của dự án
> cũ (copy gần như nguyên), mô hình số học golden kiểm tra bit-exact với oracle Python, và mô phỏng toàn bộ
> luồng firmware trên host (mục 6). Các giả định không kiểm chứng được nằm ở mục 7 (ảnh V2: thêm ở mục 9.5).

## 1. Cấu trúc

```
bsp/    start.S  link.ld  trap.c  ae350_soc.h     BSP đã chạy thật (start.S/link.ld: code giữ nguyên)
src/    main.c           luồng smoke test + heartbeat
        uart.c/.h        UART2 ATCUART100, 115200, tìm (OSCR, DIV) tối ưu
        console.c/.h     printf nhỏ (không libc)
        eits_regs.h      MỌI thanh ghi/offset/trường của ENGINE_CSR_V0.md
        eits_engine.c/.h driver polling: nạp job, nộp, chờ (có timeout), đọc kết quả, lỗi, SOFT_RESET
        eits_golden.c/.h mô hình C thuần: ACC / RQ8 / SCALED32 / cờ (khớp RTL + oracle Python)
        eits_jobs.c/.h   bảng 35 job xác định (xorshift32) phủ các loại a..f của yêu cầu
        mem.c            memset/memcpy/memmove/memcmp dự phòng cho -nostdlib
        eits_cam.c/.h    V1: camera CAM_CSR_V1 (bring-up, chụp 1 khung, đọc BUF, gray, ASCII, PGM, bộ lọc 4x4 -> job engine);
                         chỉ có mã khi biên dịch với EITS_V1_CAMERA=1
        vid.c/.h         V2: khối video VID_CSR_V2 (VID-ID / VID-SHELL / VID-LOOP, dòng trạng thái mỗi giây, phím `v`, bản đồ LED);
                         chỉ có mã khi biên dịch với EITS_V2_VID=1
tools/  gen_vectors.py   sinh vector từ scripts/requant_scalar_reference.py (importlib) + Fraction
        check_regs.py    đọc lại ENGINE_CSR_V0.md và CAM_CSR_V1.md, so với eits_regs.h (phát hiện lệch spec)
        check_jobs.py    tính lại bảng job bằng Python, so với golden C, kiểm tra độ phủ
        mutation_check.py  gài 25 lỗi vào golden: test host phải bắt hết
        run_mock_tests.py  chạy firmware (V0 và V1) trên mô hình phần cứng với 53 tình huống
        check_size.py    kiểm tra ảnh .bin / DLM / vector reset
        cam_model.py     mô hình Python độc lập của cảnh giả, gray, thống kê, ASCII, bộ lọc, đầu ra engine
        check_cam.py     kiểm tra các hàm thuần của eits_cam.c với cam_model.py
        cam_pgm_extract.py  tách ảnh PGM ra khỏi bản ghi thô của cổng nối tiếp (EITS_CAM_DUMP=1)
tests/  host_golden_check.c  host_jobs_dump.c  host_console_check.c  host_uart_check.c  host_cam_check.c  mock_hw.c
        host_vid_check.c  hàm thuần của vid.c, bus giả lập có đồng hồ đóng băng, bản đồ thanh ghi so với VID_CSR_V2.md,
                          40+ kịch bản chạy toàn bộ firmware V2 trên mô hình VID của mock_hw.c (mục 9)
Makefile
```

## 2. Build

```
cd firmware/target/ae350_smoke
make fw          # ELF/BIN/MAP vào $(BUILD), in size; mặc định $(BUILD) = /private/tmp/eits_cc/ae350_smoke_fw/build
make host-test   # ~30 s, không cần board, in "HOST-TEST: ALL PASS"
make fw BUILD=/dir/khac HOSTDIR=/dir/khac2          # đổi nơi ghi (không bao giờ ghi vào cây repo)
make fw V=1                                         # in nguyên lệnh gcc
make fw EITS_V1_CAMERA=1 [EITS_CAM_DUMP=1]          # thêm phần camera V1 (mục 8); BUILD=... để không đè bản V0
make fw EITS_V2_VID=1                               # ảnh V2 của bộ demo HDMI + DDR3 (mục 9; tự thêm EITS_V1_CAMERA=1)
make fw-images IMAGES=/dir/images                   # ba ảnh V0 / V1 camera / V2 (eits_smoke_*.bin), cả ba so với SHA256SUMS.txt (lệch thì fail)
make fw-variants                                    # biên dịch thử V1, V1+dump, V2, các núm V2 và các cờ UART với -Werror
make clean                                          # chỉ xoá $(BUILD), $(HOSTDIR) và thư mục variants
```

Cờ biên dịch: `-march=rv32imac_zicsr -mabi=ilp32 -mcmodel=medany -Os -ffreestanding -nostdlib
-fno-builtin -ffunction-sections -fdata-sections`, link `bsp/link.ld` (+ `-lgcc`, multilib
`rv32imac/ilp32` của `riscv64-elf-gcc` 16.1). Biến tuỳ chọn: `EITS_UART_UCLK_HZ`, `EITS_UART_FORCE_OSC`,
`EITS_UART_FORCE_DIV`, `EITS_V1_CAMERA=1`, `EITS_CAM_DUMP=1`, `EITS_CAM_CFG_TIMEOUT_MS`, `EITS_V2_VID=1`,
`EITS_VID_SHELL_TIMEOUT_MS`, `EITS_VID_LOOP_FRAMES`, `WERROR=-Werror`.

Kích thước (`.text+.rodata` / `.bss` / DLM còn cho stack; cửa sổ flash 64 KB trong `link.ld`, ASSERT stack ≥ 8 KB):
* V0 (mặc định): 18 664 B (28 %) / 3 552 B / 61 984 B; `.bin` = 18 664 B.
* V1 (`EITS_V1_CAMERA=1`): 23 364 B (36 %) / 17 956 B (ảnh gray 14 400 B) / 47 568 B.
* V1 + `EITS_CAM_DUMP=1`: 23 564 B / 17 956 B / 47 568 B.
* V2 (`EITS_V2_VID=1`): 29 316 B (44,7 %) / 17 972 B / 47 552 B; `.data` = 0 (không dùng vòng chép `.data` của `start.S`, như V0 / V1).

## 3. Nạp board và đọc log

1. Bitstream mới (clock profile AHB/APB 50 MHz, EXTS có ENGINE + SYS): `exFlash Erase,Program <bitstream>.fs` tại
   flash `0x000000`.
2. Firmware: `exFlash C Bin Erase,Program,Verify eits_ae350_smoke.bin` tại flash `0x600000`
   (CPU thấy ở `0x8000_0000`, XIP, reset vector `0x8000_0000`).
3. Cấp nguồn lại (power-cycle). Mở UART2 (TX = U16, RX = V16) `115200 8N1`, ví dụ
   `screen /dev/tty.usbserial-XXXX 115200`. Dòng kết thúc `\r\n` (host: `strip()`).
4. Mở terminal muộn hơn firmware: gõ `r` để chạy lại toàn bộ test; tóm tắt tự lặp mỗi 10 s
   (`SMOKE-AGAIN`).

Đọc kết quả: `grep -E '^(RESULT|FAULT-TEST|SMOKE|SYS-TEST|ENGINE-ID|WINDOWS|MISMATCH|TRAP)'`.
`SMOKE: PASS` = SYS + ENGINE-ID + WINDOWS + RESULT + FAULT-TEST đều PASS. Dòng `NOTE:` = lệch nhỏ so với ngữ nghĩa
suy ra từ spec (không tính là FAIL, đếm ở `notes=`). `CLK-MEAS` là chỉ thị (OK/WARN, không ảnh hưởng PASS).
LED (SYS.LED, bật ghi đè): bit0 = heartbeat 1 Hz, bit1 = SYS pass, bit2 = jobs pass, bit3 = fault test pass,
bit4 = có FAIL. Exception đồng bộ (vd. EXTS trả ERROR): `TRAP: mcause=… mepc=… mtval=…` lặp mỗi giây
(mcause 5 = load fault, 7 = store fault).

## 4. UART 115200 ở APB 50 MHz (tính toán)

`baud = UCLK / (OSC × DIV)`, OSC = OSCR[4:0] ∈ 8..31 (driver cũ: OSCR ghi thẳng tỉ số oversample, thứ tự ghi
OSCR → LCR(DLAB) → DLL/DLM → LCR(8N1) → FCR(0x07) giữ nguyên).
`OSC×DIV = 50 000 000 / 115 200 = 434,03`; `434 = 2·7·31` ⇒ **OSCR = 14, DIV = 31** (DLL = 31, DLM = 0), (31, 14) cho cùng tích.
`baud = 50e6 / 434 = 115 207,4 Hz` ⇒ **sai số +0,0064 % (+64 ppm)**. Phương án lân cận: 435 (OSC 29 × 15) −0,22 %,
432 (OSC 16 × 27) +0,47 %. `uart_pick_divisor()` tìm vét cạn và test host chứng minh nó tối ưu cho 40 cặp (UCLK, baud).
Log in dòng `UART: uclk=50000000 baud=115200 osc=14 div=31 actual=115207 err_ppm=64`.
Nếu log ra rác ở lần đầu: thử `make EITS_UART_UCLK_HZ=100000000` (UART thực ra chạy 100 MHz) hoặc
`make EITS_UART_FORCE_OSC=16 EITS_UART_FORCE_DIV=27` (nếu ghi OSCR bị bỏ qua).

## 5. Log kỳ vọng (mẫu — số `cycles` ở đây là của mô hình host, không phải đo thật)

```
EITS-SMOKE V0
FW: ae350_smoke V0 jobs=35 cpu=800MHz ahb_apb=50MHz polling=1 dcache=off
UART: uclk=50000000 baud=115200 osc=14 div=31 actual=115207 err_ppm=64
SYS: ID=0x53595331 BUILD=… CLK_INFO=0x00320064 STATUS=0x00000003 FEATURES=0x00000001
SCRATCH: PASS pairs=74 errors=0 (0/FFFFFFFF/A5A5A5A5/5A5A5A5A + walking 1 + walking 0)
LED: PASS walk=8 steps saved=0x… restored=0x… errors=0
SYS-TEST: PASS
ENGINE: ID=0x45495453 VERSION=0x00000001 CAPS=0x08040c01 CLK_INFO=0x00000064 (100MHz) STATUS0=0x…
ENGINE-ID: PASS
CLK-MEAS: OK cpu=800MHz (expect 800) neural=100MHz (CLK_INFO 100) window=100002 ticks of 50 MHz
WINDOWS: PASS errors=0 (BIAS, RQ_M, RQ_SH, SRC, WEIGHT, ST_CFG read-back)
JOB 1: PASS cycles=… macs=6144 rate=…MMAC/s name=a_rand_k4n8_s0 k=4 n=8
 … (35 dòng JOB)
RESULT: PASS (jobs=35, lanes=1596)
PERF: total_macs=73920 total_cycles=… clk_neural=100MHz effective=…MMAC/s peak=19200MMAC/s (192 MAC/cycle)
FAULT: injected ST_CFG=0x00000057 (K_BLOCKS-1=5) -> rc=0 FAULT_INFO=0x00001503 cause=0x03 … STATUS=… IRQ_STATUS=0x00000002
FAULT-TEST: PASS
SMOKE: PASS (sys=PASS engine=PASS windows=PASS jobs=PASS fault=PASS)
HB 1
```

Khi lệch: `MISMATCH job=3 pix=2 lane=5 field=ACC hw=0x… exp=0x…` (8 dòng đầu, các trường ACC, RQ8, SC32,
MACERR, RQERR, S32ERR, FLAGA_RSVD, FLAGB_RSVD, RSVD_xx), `JOB n: FAIL timeout|fault …`, `RESULT: FAIL (…)`.
Sau 3 lỗi engine liên tiếp bảng job dừng (`RESULT: ABORT`) để không xả log; mỗi lỗi có `SOFT_RESET` phục hồi.

Các loại job (`eits_jobs.c`): (a) K=4 N=8 ngẫu nhiên, bias ±2^20, M ngẫu nhiên U24, SH 0..55, ReLU tắt;
(b) K=1 N=1 ReLU; (c) K=2 N=5 SKIP_RQ (+ SKIP_RQ với SH>55); (d) toàn −128 với bias lớn, SH = 0 và 55, M = 0 và
0xFFFFFF, biên S8 / S32, hoà RNE dựng chính xác (acc·M = lẻ·2^(SH−1)) và gần-hoà ±1; (e) tràn S32 (một khối và
tuần tự 4 khối, hai dấu, tràn trung gian giữ cờ dính); (f) SH>55 trên nhiều làn. Mỗi làn của mỗi pixel (ACC, RQ8,
SCALED32, cờ MAC/RQ/S32 và các bit/word dành riêng) được so với golden.

## 6. Kiểm thử phía host (đã chạy, `make host-test`)

| Bước | Nội dung | Kết quả |
|---|---|---|
| `host-regs` | `check_regs.py`: offset, cửa sổ, công thức địa chỉ, vị trí từng trường, mã lỗi, CAPS trong `ENGINE_CSR_V0.md` và `CAM_CSR_V1.md` ↔ `eits_regs.h` | 157 mục khớp (115 ENGINE/SYS + 42 CAM) |
| `host-golden` | `gen_vectors.py` + `host_golden_check` (ASan+UBSan): RQ8 từ `requant_s8` (oracle dự án), SCALED32 bằng Fraction, ACC/mac_error từng bước | 286 069 vector R + 60 000 vector D, 0 lỗi |
| `host-mutation` | 25 lỗi cố ý trong golden (làm tròn, kẹp, cờ, bước tràn, stride…) | 25/25 bị bắt |
| `host-jobs` | bảng job của firmware: golden C so với Python độc lập + 22 luật phủ (111 hoà RNE đúng, 42 làn mac_error…) | 35 job, 1596 làn khớp |
| `host-console` | `con_printf` so với `snprintf` | 22 259 định dạng |
| `host-uart` | tối ưu của (OSC, DIV), chuỗi ghi thanh ghi init, TX có chặn thời gian | PASS |
| `host-cam` | `check_cam.py`: gray của cả 65 536 từ RGB565, thang ký tự, thống kê / ASCII / luồng PGM của ảnh thử, 12 bộ lọc, 8 cửa sổ | PASS |
| `host-mock` | toàn bộ `main.c` (V0, V1, V1+dump) chạy trên mô hình ENGINE/SYS/UART2/CAM viết riêng theo spec (số học 128-bit) | 53 tình huống (34 V0 + 19 V1) |
| `host-vid` | `host_vid_check`: hàm thuần của `vid.c`, driver trên bus giả lập có `mcycle` đóng băng, `eits_regs.h` ↔ hằng viết tay ↔ `VID_CSR_V2.md`, và toàn bộ firmware V2 trên mô hình VID của `mock_hw.c` | 1 324 kiểm: 507 hàm thuần, 33 bus giả lập, 234 bản đồ / markdown, 550 luồng firmware trong 41 kịch bản |

`host-mock` kiểm: baseline PASS với 0 truy cập bus bất hợp lệ (không lệch/ngoài slot/ghi RO/đọc WO) và chỉ
đọc pixel < N_PIX; 14 kiểu làm hỏng RESULT (từng trường, bit dành riêng, đổi chỗ pixel) → đúng job FAIL +
`MISMATCH` đúng vị trí; treo / lỗi giả / sai `JOB_DONE_ID` → FAIL gọn + phục hồi, không treo vòng lặp; ngữ nghĩa
phần cứng thay thế vẫn PASS (SOFT_RESET xoá luôn ENABLE, không xoá IRQ_STATUS, DONE dính, W1C trễ, PLL khoá muộn,
clk_neural 25/50 MHz); gõ `r` chạy lại.

`host-vid` (mục 9) dùng cùng `mock_hw.c` biên dịch với `-DEITS_V2_VID=1 -DEITS_V1_CAMERA=1`; 53 tình huống ở trên chạy
nguyên trạng và vẫn PASS (đầu ra của các tệp thực thi V0 / V1 không đổi một dòng).
Ghi chú: lúc bắt đầu `ENGINE_CSR_V0.md` ghi cửa sổ WEIGHT là `0x400…0x6BC` trong khi công thức/kích thước cho
`0x6FC`; chủ tài liệu đã sửa thành `0x6FC` (firmware theo công thức; `check_regs.py` giữ cho chúng không lệch lại).

## 7. Giả định KHÔNG kiểm chứng được (không có board)

* **UCLK của UART = APB = 50 MHz** và ý nghĩa OSCR (= tỉ số oversample) là suy luận từ driver cũ (chính driver cũ
  ghi "chưa đo trên board"); lối thoát ở mục 4.
* Lõi 800 MHz cho `mcycle` (timeout, heartbeat): có đo chéo với `SYS.UPTIME` (dòng `CLK-MEAS`) nhưng chưa thấy số thật.
  Mọi vòng chờ đều có chặn số vòng, nên nếu `mcycle` bị đóng băng thì heartbeat chỉ chậm đi chứ không treo.
* Ngữ nghĩa ngoài văn bản spec, firmware cố tình chịu được hoặc chỉ ghi `NOTE`: DONE dính hay xung, `IRQ_STATUS[0]`
  có luôn được set không, SOFT_RESET có xoá `ENABLE`/`IRQ_STATUS` không, độ trễ W1C, ý nghĩa `ST_STATUS`
  (any-flags, `pix_done` là đếm hay mặt nạ).
* Kỳ vọng RQ8/SCALED32 của làn tràn S32 tính từ ACC đã quay vòng (spec §2); `FLAGS_B.scaled32_error` **cũng** được set
  khi SH>55 (đúng `eits_requant_lane.v`: `error[3] || !fits`); với SKIP_RQ=1 kể cả SH>55 thì `rq_error` = 0; bit
  chưa định nghĩa của FLAGS_A/FLAGS_B và các word `+0x3C/+0x78/+0x7C` đọc 0. Nếu RTL khác, log sẽ chỉ rõ trường lệch.
* `FAULT_INFO` cấu hình sai: chỉ ép `[7:0] == 0x03`, `GUARD_FAILED`, `IRQ_STATUS[1]` (các trường nguồn/khe/loại chỉ in).
* Phản ứng của lõi Andes với AHB ERROR (ngoại lệ chính xác hay không chính xác) — `trap.c` chỉ in và dừng.
* Camera (V1): mô hình host dựng từ `CAM_CSR_V1.md`, `eits_cam_*.v` và `tb_cam.v`, KHÔNG phải cảm biến thật: chưa biết
  thời gian thật của chuỗi nguồn + SCCB trên board (chờ tối đa 3 s), tần số khung thật (chờ chụp tối đa 2 s), PCLK thật
  (~84 MHz), thứ tự màu / lật ảnh của module OV5640, hệ số của bộ lọc có hợp ảnh thật không (chọn theo kinh nghiệm,
  đầu ra không bão hoà ở biên độ ±40 mức xám trong mô hình), và việc job engine mã `0x90` chạy được ngay sau lỗi cũ.

## 8. V1: camera front-end (`EITS_V1_CAMERA=1`)

Cần bitstream có CAM (`eits_soc_top_v1`, `CAM_CSR_V1.md`): slot `0xE802_0000`, `SYS.FEATURES[2]` = camera có mặt,
`SYS.STATUS[3]` = PCLK sống. Với bitstream V0 firmware V1 in `CAM: FAIL no-camera` và **không chạm** slot CAM
(bitstream V0 trả ERROR). Build: `make fw EITS_V1_CAMERA=1` (thêm `EITS_CAM_DUMP=1` để gửi ảnh PGM). Không có cờ thì
firmware y hệt V0 (không có mã camera, `cam_accesses=0` trong test host).

Phần camera chạy SAU toàn bộ test V0 (35 job + fault test, giữ nguyên) và gồm:
1. **Bring-up**: đọc `CAM.ID` (`0x43414D31`), thăm dò `STATUS` mỗi 1 ms tối đa 3 s cho `CFG_DONE` (bit0) không kèm
   `CFG_ERROR` (bit1) và `PCLK_ALIVE` (bit8); in trạng thái nguồn, `pclk_khz`, `frame_cnt`. Cảm biến không lên →
   `CAM: FAIL no-sensor reason=cfg_error|cfg_timeout|no_pclk ...`, bỏ qua các bước sau, **không treo**.
2. **Chụp một khung**: ghi `CTRL = 0x3` (CAM_EN|ARM trong CÙNG một lần ghi; ARM đơn lẻ sẽ xoá CAM_EN), kiểm tra
   `CAP_BUSY` ngay sau đó (ARM bị bỏ qua / `CAP_DONE` cũ không bị nhầm là khung mới), chờ `CAP_DONE` (bit17) tối đa 2 s,
   đọc `MEAS`, `CAP_COUNT`, `CAP_SUM`, `CAP_DIM` (kỳ vọng 1280×720, 14 400 điểm, 160×90).
3. **Đọc bộ đệm**: 7200 từ `BUF`, tính lại tổng 32 bit và so với `CAP_SUM` (`CAM-SUM`), đổi RGB565 → gray 8 bit
   (`(77R+150G+29B+128)>>8` trên kênh đã mở rộng lên 8 bit, số nguyên), in min / max / mean và bản xem trước ASCII
   40×22 (thang `" .:-=+*#%@"`, tối → sáng). `EITS_CAM_DUMP=1`: sau dòng `@@EITS-CAM-PGM-BEGIN@@ w=160 h=90 bytes=14400`
   gửi `P5\n160 90\n255\n` + 14 400 byte gray thô rồi `@@EITS-CAM-PGM-END@@`.
4. **Khung → engine**: 8 cửa sổ gray 4×4 liền kề (không chồng) ở dải giữa ảnh (`x = 64+4i`, `y = 43..46`, đầu vào
   S8 = gray−128) × 12 bộ lọc = 12 PE, một job K=1, N=8, so từng làn với golden (`CAM-ENGINE`), in 12 đầu ra của
   cửa sổ đầu (`CAM-OUT: pix0 ...`) và tổng 96 đầu ra.

Bộ lọc (mỗi nhân 4×4 = 16 trọng số S8, bias 0; RQ8 = kẹp(RNE(acc·M / 2^SH)); hệ số chọn sao cho mẫu khớp nhân với biên
độ ±40 mức xám cho khoảng ±100 với bộ lọc biên, còn bộ làm mờ cho đúng độ sáng trung bình − 128):

| # | tên | mẫu cơ sở (hàng r, cột c) | thang | M | SH |
|---|---|---|---|---|---|
| 0 | `sobel_x` | [1 2 2 1]ᵣ × [−1 −1 1 1]꜀ | 32 | 1 | 8 |
| 1 | `sobel_y` | [−1 −1 1 1]ᵣ × [1 2 2 1]꜀ | 32 | 1 | 8 |
| 2 | `laplacian` | [0 −1 −1 0; −1 2 2 −1; −1 2 2 −1; 0 −1 −1 0] | 32 | 5 | 10 |
| 3 | `box_blur` | toàn 1 | 64 | 1 | 10 |
| 4 | `diag_45` | r − c | 21 | 3 | 9 |
| 5 | `diag_135` | r + c − 3 | 21 | 3 | 9 |
| 6 | `prewitt_x` | [−1 −1 1 1]꜀ mọi hàng | 64 | 5 | 11 |
| 7 | `prewitt_y` | [−1 −1 1 1]ᵣ mọi cột | 64 | 5 | 11 |
| 8 | `center_surround` | 3 ở 2×2 giữa, −1 ở viền | 21 | 5 | 10 |
| 9 | `gauss_blur` | [1 2 2 1]ᵣ × [1 2 2 1]꜀ | 16 | 57 | 15 |
| 10 | `ridge_h` | [−1 1 1 −1]ᵣ mọi cột | 64 | 5 | 11 |
| 11 | `ridge_v` | [−1 1 1 −1]꜀ mọi hàng | 64 | 5 | 11 |

Log kỳ vọng của phần camera (mẫu từ mô hình host: cảnh giả có gradient, đĩa sáng, mảng nhiễu và vạch tối; các số
`frame_cnt`, `cap_ms`, `cycles` là của mô hình, không phải đo thật):

```
CAM: ID=0x43414d31 (CAM1)
CAM: state=RUN cfg_done=1 cfg_error=0 pclk_alive=1 vsync_seen=1 pclk_khz=84028 frame_cnt=16 cfg_ms=0 pclk_ms=0 waited_ms=0 sys_cam_alive=1
CAM-CAP: PASS meas=1280x720 count=14400 dim=160x90 sum=0x1b54df0f cap_ms=51 frame_cnt=18 status=0x0002030d
CAM-SUM: PASS hw=0x1b54df0f fw=0x1b54df0f (7200 words of the BUF window)
CAM-GRAY: min=0 max=255 mean=119 n=14400
CAM-ART: 40x22 preview of the 160x90 gray image, ramp [ .:-=+*#%@] dark->bright
CAM-ART 00 |          ..........:::::::::::---------|
 … (22 dòng CAM-ART nn |40 ký tự|)
CAM-FILTERS: sobel_x sobel_y laplacian box_blur diag_45 diag_135 prewitt_x prewitt_y center_surround gauss_blur ridge_h ridge_v
CAM-ENGINE: PASS cycles=50 macs=1536 rate=3072MMAC/s name=cam_filters k=1 n=8
CAM-OUT: pix0 sobel_x=88 sobel_y=-13 laplacian=-15 box_blur=-12 diag_45=-38 diag_135=49 prewitt_x=63 prewitt_y=0 center_surround=-41 gauss_blur=-23 ridge_h=0 ridge_v=-94
CAM-OUT: sum8x12=1188
CAM-RESULT: PASS (bringup=PASS capture=PASS sum=PASS engine=PASS)
SMOKE: PASS (sys=PASS engine=PASS windows=PASS jobs=PASS fault=PASS cam=PASS)
```

`SMOKE` có thêm `cam=` và chỉ PASS khi cả camera PASS (`CAM-RESULT`). Lỗi và ý nghĩa:
`CAM: FAIL no-camera` bitstream không có CAM · `bad-id` sai slot/bitstream · `no-sensor reason=cfg_error` SCCB không
được ACK (không cảm biến, sai dây J17/PMOD; cơ cấu thử lại mỗi ~1 s nên chờ 3 s) · `cfg_timeout` chuỗi nguồn kẹt (không
XCLK, `state=PWDN`) · `no_pclk` đã cấu hình nhưng không có PCLK · `arm-ignored` ARM không được nhận · `capture-timeout`
không có VSYNC · `CAM-CAP: FAIL` số điểm / kích thước khung khác 14 400 / 1280×720 · `CAM-SUM: FAIL` đường đọc BUF
không khớp `CAP_SUM` · `CAM-ENGINE: FAIL` + `MISMATCH job=1000 ...` (job 1000 = job camera).

**Cần nhìn gì khi thử ngoài hiện trường**
* `pclk_khz` ≈ 84 000 (chế độ 720p của OV5640), `frame_cnt` tăng giữa hai lần chạy (gõ `r`), `cfg_ms` vài chục–vài trăm ms.
* `CAM-CAP: PASS meas=1280x720 count=14400`; nếu `meas` khác (vd 1280x960) cảm biến đang ở chế độ khác bảng SCCB.
* `CAM-SUM: PASS` — nếu FAIL: chạy lại; FAIL lặp lại = lỗi đường đọc BUF / vượt miền clock.
* `CAM-GRAY` và bản xem trước ASCII: che ống kính → `mean` về gần 0 và ASCII toàn khoảng trắng; chiếu đèn → `max` = 255,
  ASCII sáng lên; đặt một vật có biên dọc ở giữa khung → `sobel_x` / `prewitt_x` / `ridge_v` ở `CAM-OUT` đổi dấu theo
  chiều biên, `box_blur` ≈ độ sáng − 128. Ảnh ASCII bị lật/ngược = thứ tự quét / lắp đặt cảm biến.
* Ảnh thật: build `EITS_CAM_DUMP=1`, thu thô cổng nối tiếp rồi tách ảnh (xem đầu `tools/cam_pgm_extract.py`):
  `stty -f /dev/tty.usbserial-XXXX 115200 raw -echo; cat /dev/tty.usbserial-XXXX > cap.bin &`, gõ `printf r > /dev/tty.usbserial-XXXX`,
  `python3 -B tools/cam_pgm_extract.py cap.bin cam.pgm`, mở `cam.pgm` bằng Preview.
* Một ảnh mỗi lần chạy, ảnh lấy mẫu mỗi điểm thứ 8 theo hai chiều (không lọc): chi tiết mịn bị răng cưa là bình thường.

V1b (DMA vào DDR3, `JOB_DESC`, DMA_SEQ/FULL_GRAPH) chưa làm; riêng `SYS.STATUS[2]` (DDR3 shell RUN) đã có ở ảnh V2: xem `VID_CSR_V2.md` §4.

## 9. V2: khối video HDMI + DDR3 (`EITS_V2_VID=1`)

Dành cho bộ demo **Tang Mega 138K Pro Dock + Sipeed PMOD DVP (OV5640) + một màn hình HDMI 1280×720p60**, với bitstream
**V2A** (`HAS_ENGINE=0`: không engine; ảnh chính của demo, `eits_soc_v2a_shell`, xem `hardware/fpga/soc/DEMO_V2.md` mục 0) hoặc **V2B**
(`HAS_ENGINE=1`: thêm lát engine ở 50 MHz `eits_soc_v2b_shell_e50` hoặc 80 MHz `eits_soc_v2b_shell_e80`; không phải ảnh chính). Khối **VID** nằm
ở slot `0xE803_0000`; hợp đồng thanh ghi giữa RTL và firmware là `hardware/fpga/soc/VID_CSR_V2.md` (firmware chỉ code theo bảng
đó; `host_vid_check` đọc lại tệp đó và so với `eits_regs.h`).

> **Chưa chạy trên board, chưa chạy với IP hãng thật (DDR3, VFB, DVI TX); chính firmware cũng chưa từng chạy trên CPU RISC-V hay với RTL.**
> Toàn bộ mục này được kiểm trên mô hình phần cứng viết ở phía host (`tests/mock_hw.c`); mô hình là cách người viết firmware hiểu hợp đồng,
> không thay cho testbench RTL. RTL của khối VID (`hardware/fpga/soc/rtl/eits_vid_csr.v`) đã được mô phỏng riêng bằng testbench đóng vai
> firmware qua AHB (`hardware/fpga/soc/sim/tb_vid_csr.v`, `tb_soc_top_v2.v`, với mô hình thay thế IP hãng do dự án viết); theo `VID_CSR_V2.md`
> §6, các giả định của firmware ở đó đã được kiểm ở mức đó, còn với IP hãng thật và trên board thì chưa.

Build và nạp:

```
make fw EITS_V2_VID=1 BUILD=/dir/v2        # tự thêm -DEITS_V1_CAMERA=1; eits_ae350_smoke.bin = ảnh V2
make fw-images IMAGES=/dir/images          # eits_smoke_v0.bin, eits_smoke_v1_camera.bin, eits_smoke_v2.bin + so SHA-256 của cả ba ảnh
```

Nạp như mục 3: bitstream V2A / V2B vào flash `0x000000` (hoặc SRAM) và `eits_smoke_v2.bin` vào flash `0x600000`. Núm:
`EITS_VID_SHELL_TIMEOUT_MS` (3000), `EITS_VID_LOOP_FRAMES` (8). Với bitstream V2 hãy dùng ảnh V2: ảnh V0 / V1 chỉ chấp nhận xung
engine 100 / 50 / 25 MHz nên in `SYS: FAIL` trên V2B (80 MHz) dù phần cứng đúng, và trên V2A (stub engine) lõi sẽ trap ngay ở lần
đọc `ENGINE.VERSION` (stub trả AHB ERROR, suy ra từ `rtl_bisect/eits_engine_stub.v`; chưa thử trên board).

### 9.1 Luồng (các phần V0 và V1 giữ nguyên, V2 chạy sau cùng)

1. **Nhận biết ảnh từ `SYS.FEATURES`** (V0 `0001`, V1 `0101`, V2A `1110`, V2B `1111`). Khối VID có mặt khi bit 1 (DDR3) và bit 3
   (HDMI) cùng bằng 1; không có thì `VID-ID: FAIL reason=no-vid` và slot **không bị chạm** (bitstream V0 / V1 trả AHB ERROR,
   lõi trap). Engine chỉ được chạm khi `FEATURES[0]` = 1 **và**, nếu có khối VID (bit 1 và bit 3), `VID.CAPS[0]` = 1; trên bitstream
   V0 / V1 (không có khối VID) chỉ cần `FEATURES[0]` = 1 và `VID.CAPS` không bị đọc. Ảnh V2 trên bitstream V0 / V1 có engine thật vẫn
   chạy các phần V0 / V1 nhưng kết thúc bằng `SMOKE: FAIL (... vid=FAIL)` (và `cam=FAIL` trên V0); ảnh `eits_soc_v0_noengine_e50` (stub
   engine nhưng báo `FEATURES[0]` = 1) thì firmware không nhận ra stub (`VID_CSR_V2.md` §4). **V2A có stub engine** (chỉ `ID` và ba thanh ghi
   nháp, mọi offset khác trả AHB ERROR), nên ở V2A firmware in `ENGINE: SKIP no-engine ...`, đo xung CPU không cần engine,
   `CAM-ENGINE: SKIP` / `CAM-RESULT: ... engine=N/A`, và tóm tắt ghi `engine=SKIP windows=SKIP jobs=SKIP fault=SKIP`
   (không tính là lỗi vì bitstream không có engine). Ảnh V2 chấp nhận xung engine 100 / 80 / 50 / 25 MHz.
2. **`VID-ID`**: `VID.ID` = `0x5649_4431` ("VID1") và `VID.CAPS.engine` = `SYS.FEATURES.engine_slice`. FAIL: `bad-id`,
   `caps-mismatch`. FAIL thì không ghi gì vào VID.
3. **`VID-SHELL`**: chờ `STATUS.SHELL_RUN` tối đa `EITS_VID_SHELL_TIMEOUT_MS` (có chặn). PASS in `tlock` / `tcalib` (số xung 50 MHz từ
   `por_ok` và đổi ra ms: thời gian hiệu chuẩn DDR3 đo được đầu tiên trên board). Quá hạn: `reason=shell-timeout state=<tên>(n)
   cause=<tên>(n) detail=0x.. raw_lock qual_lock fresh_calib tmds dvi` cho biết khởi động DDR3 dừng ở đâu (`CALIB_WAIT` +
   `CALIB_TIMEOUT` = không hiệu chuẩn được; `PLL_LOCK_WAIT` = PLL không khoá).
4. **`VID-LOOP`** (chỉ chạy khi shell RUN): PRBS qua VFB. `SRC_MODE` = PRBS (bộ so sánh còn tắt), đợi `ACTIVE_SRC` = PRBS, đợi 6 khung
   ra khỏi VFB (bộ chọn lấy mẫu mỗi khung, VFB là triple buffer), rồi `LOOP_EN` + `CLR` trong **một** lần ghi, đợi 2 ms (bộ đếm
   về miền AHB qua bắt tay), đếm 8 khung `VOUT_FRAMES`. **PASS chỉ khi** `matches` > 0, `mismatches` = 0, không bit lỗi nào của
   `STICKY[7:0]`, `VIN_FRAMES` có tiến và `CRC_IN` = `CRC_OUT` (mọi khung PRBS giống nhau). Sau đó `SRC_MODE` = AUTO và
   `LOOP_EN` = 0. `STICKY[9:8]` (`ddr_rst` / `pll_stop`) là phép đo hành vi vendor, không phải lỗi: in `NOTE:`. Lý do FAIL:
   `no-tmds`, `shell-not-run`, `no-switch`, `no-frames`, `mismatches`, `sticky-error`, `no-matches`, `no-input-frames`, `crc-differ`.
   `VID-PERF: when=pre-clear ...` được in **trước** cửa sổ (bộ giám sát DDR3 xoá mọi thống kê khi `CLR`, nên lịch sử từ lúc RUN: độ lệch
   ghi, độ trễ đọc, hiệu suất lệnh phải đọc trước khi chính bài tự kiểm xoá nó) và `when=post-window` sau cửa sổ; 16 từ thô,
   bố cục do RTL quy định, chưa giải mã.
5. **`VID-RESULT`** gộp ba bước (bước không chạy được in `SKIP` và tính là lỗi), `SMOKE:` có thêm ` vid=PASS|FAIL`.
   Sau đó nhịp tim: mỗi giây `HB n` rồi một dòng trạng thái
   `VID: id=… caps=… status=… sticky=… vin=… vout=… crcin=… crcout=… loop=<khớp>/<lệch> tlock=… tcalib=… shell=<tên> src=<nguồn> mode=<SRC_MODE>`,
   mỗi 10 giây kèm `VID-PERF: when=live`.

Mọi chờ đều có chặn (đếm ms **và** `mcycle`): tệ nhất `VID-ID` + `VID-SHELL` + `VID-LOOP` mất khoảng 6 s, không bao giờ treo.

### 9.2 Phím và LED

* **`v`** trên UART2: mỗi lần bấm một bước **BARS → PRBS → CAMERA → AUTO → BARS …** và một dòng
  `VID-SRC: PASS|FAIL mode=<tên>(n) active=<nguồn> [reason=…] …`. BARS: vạch màu thẳng ra DVI, PASS khi `ACTIVE_SRC` = BARS và
  TMDS / DVI lên (chạy được cả khi DDR3 chết). PRBS: cửa sổ loopback như `VID-LOOP`, chế độ được giữ (màn hình hiện nhiễu PRBS,
  bộ so sánh chạy). CAMERA: camera qua VFB, PASS khi camera sống, nguồn đúng, khung tiến, không bit lỗi. AUTO: nguồn phần cứng chọn
  phải khớp quy tắc (không DDR3 → BARS; DDR3 + camera sống → CAMERA; còn lại → PRBS). PRBS và CAMERA bị **từ chối** (`reason=shell-not-run`
  / `cam-not-alive`, chế độ không đổi, hình giữ nguyên) khi đường VFB không chạy được hoặc camera chết. `r` chạy lại tất cả và đặt
  chu trình `v` về BARS.
* **LED** (`SYS.LED` ghi đè, làm mới mỗi giây, cùng nghĩa với LED chẩn đoán của phần cứng cộng nhịp tim của firmware):
  bit0 firmware còn sống (đổi mỗi giây) · bit1 DDR3 shell RUN · bit2 HDMI lên (`TMDS_LOCK_Q` và `DVI_RELEASED`) · bit3 camera lên
  (`CAM_CFG_DONE` và `CAM_PCLK_ALIVE`) · bit4 lỗi (bit lỗi của STICKY hoặc một phán quyết FAIL). Trên bitstream không có khối VID,
  firmware V2 giữ bản đồ LED của V0.

### 9.3 Log mẫu (số của mô hình host, không phải đo thật)

```
FW: ae350_smoke V0 jobs=35 cpu=800MHz ahb_apb=50MHz polling=1 dcache=off camera=v1-lite cam_dump=0 cam_cfg_timeout_ms=3000 vid=v2 vid_shell_timeout_ms=3000 vid_loop_frames=8
 … (phần V0 và V1 như các mục 5 và 8) …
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

DDR3 không lên (mô hình: kẹt ở `CALIB_WAIT`, nguyên nhân `CALIB_TIMEOUT`): `VID-SHELL: FAIL reason=shell-timeout state=CALIB_WAIT(5)
cause=CALIB_TIMEOUT(5) detail=0x2a waited_ms=3001 …`, `VID-LOOP: SKIP`, `VID-RESULT: FAIL (id=PASS shell=FAIL loop=SKIP)`; hình trên màn hình
vẫn là vạch màu (AUTO rơi về BARS khi shell chưa RUN), các dòng `VID:` vẫn tiếp tục mỗi giây.

### 9.4 Cần nhìn gì khi thử trên board

* `VID-ID: PASS` (nếu `reason=no-vid`: bitstream không có khối VID, tức V0 / V1; khi định chạy demo V2 thì đã nạp nhầm, còn chạy
  `eits_smoke_v2.bin` trên bitstream V0 / V1 có chủ ý theo `hardware/fpga/soc/BRINGUP.md` thì `SMOKE: FAIL (... vid=FAIL)` là bình thường;
  `caps-mismatch`: bitstream tự mâu thuẫn).
* `VID-SHELL`: `tcalib` là số đo đầu tiên của thời gian hiệu chuẩn DDR3; ghi lại cùng `state` / `cause` / `detail` nếu FAIL.
  Nếu bộ tuần tự SHELL khởi động lại giả, `NOTE: VID.STICKY observation bits` (`ddr_rst` / `pll_stop`) giải thích nguyên nhân.
* Màn hình HDMI: vạch màu nếu DDR3 chưa lên; sau đó AUTO chọn camera (hoặc nhiễu PRBS nếu camera chưa sống). `v` đổi từng nguồn.
* `VID-LOOP: PASS` là phép kiểm đường DDR3 + VFB qua cửa sổ 6 MiB (theo thiết kế nó đi qua cả 32 đường DQ, `DEMO_V2.md` mục 9; thiết kế
  gốc `ipwf/ARCH_fast.md` §0.7 là tài liệu của vòng 07/11/2026, **không nằm trong repo**); **không** phải BIST đầy đủ (địa chỉ / bank / hàng
  của 1 GiB: `ipwf/ARCH_fast.md` §12.9, cũng không nằm trong repo). Phép kiểm tương đương (PRBS qua VFB + DDR3, CRC vào = CRC ra) mới chỉ
  chạy trong mô phỏng RTL, bằng testbench qua AHB với mô hình thay thế IP hãng (`hardware/fpga/soc/sim/tb_soc_top_v2.v`, kịch bản `loop`);
  chính firmware chưa từng chạy với RTL, và chưa có IP DDR3 / VFB thật hay board.
* `VID-PERF: when=pre-clear`: ghi lại 16 từ thô (độ lệch ghi, độ trễ đọc, lệnh mỗi cửa sổ) cho người thiết kế RTL; đây là bản có
  ý nghĩa (lịch sử từ lúc RUN, đọc trước khi bài tự kiểm xoá bộ giám sát), `when=post-window` chỉ gồm lưu lượng PRBS của cửa sổ.
  Mẫu từng dòng `VID-PERF` trong log mẫu ở trên là giá trị giả của mô hình.
* Dòng `VID:` mỗi giây: `sticky` giữ 0, `vin` / `vout` tăng, `loop` không có số lệch; LED4 tắt.

### 9.5 Không kiểm chứng được

Không có board và không có IP hãng thật (DDR3 / VFB / DVI TX chỉ có mô hình viết riêng trong mô phỏng RTL), nên chưa kiểm được ở phần
cứng thật: nhịp khung thật của màn hình, thứ tự hiệu chuẩn DDR3 của IP thật, hành vi vendor của `STICKY[9:8]` và việc mọi lần đọc VID có
kết thúc khi miền xung video / DDR chết (nếu không, lần đọc đầu tiên là AHB ERROR và lõi trap). Ý nghĩa chính xác của `CLR`, bộ so sánh,
`VIN` / `VOUT` ở từng nguồn và bố cục `PERF` thì RTL của khối VID đã chốt (`VID_CSR_V2.md` §1, §6) và mô phỏng RTL với mô hình thay thế IP
hãng đã kiểm chúng; chính firmware mới chỉ chạy trên mô hình host (`tests/mock_hw.c`). Mô hình host dùng khung 59,93 Hz,
độ trễ VFB hai khung, camera 30 fps và `CLR` đến bộ đếm sau 5 µs: các con số này là lựa chọn của mô hình, không phải đo.
