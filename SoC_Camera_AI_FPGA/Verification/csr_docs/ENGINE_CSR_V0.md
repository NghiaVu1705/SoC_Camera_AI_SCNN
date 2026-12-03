# Bản đồ địa chỉ và thanh ghi EITS SoC — V0 (07/11/2026)

Nguồn: Bảng 3.5 của báo cáo kỹ thuật (0x000–0x020, giữ nguyên) cộng phần mở rộng cho
**lát tính toán tự kiểm (self-test slice)**. Đây là giao diện mà RTL
(`rtl/eits_engine_top.v`), testbench (`sim/`) và firmware (`firmware/target/ae350_smoke/`)
cùng bám theo. Mọi thay đổi phải sửa đồng thời cả ba.

## 1. Bản đồ địa chỉ AE350 (đã xác nhận trên board ở gói firmware cũ)

| Vùng | Địa chỉ | Ghi chú |
|---|---|---|
| Flash XIP | `0x8000_0000` | CPU nhìn flash vật lý offset `0x60_0000`; reset vector `0x8000_0000` |
| ILM / DLM | `0xA000_0000` / `0xA020_0000` (64 KiB mỗi vùng) | `.data/.bss/stack` ở DLM |
| DDR (AHB64 `DDR_H*`) | `0x0000_0000…` | V0: bộ kết cuối trả ERROR; V1: cầu tới DDR3 |
| PLIC | `0xE400_0000` | `EXT_INT[0]` = engine IRQ |
| UART2 | `0xF030_0000` | TX = U16, RX = V16; 115200 baud ở APB 50 MHz |
| GPIO | `0xF070_0000` | |
| **EXTS (AHB32 mở rộng)** | `0xE800_0000…0xEFFF_FFFF` | slot 64 KiB: `E800` ENGINE, `E801` SYS, `E802` CAM/DDR (V1); phần còn lại → ERROR 2 chu kỳ |

Chỉ chấp nhận truy cập **32 bit, căn lề 4, NONSEQ, SINGLE**. Mọi truy cập khác, địa chỉ ngoài
slot, ghi vào thanh ghi RO → ERROR (AHB `HRESP=1` hai chu kỳ).

## 2. ENGINE — `0xE800_0000` (miền clk_neural, cửa sổ 4 KiB dùng, slot 64 KiB)

| Offset | Tên | Truy cập | Trường |
|---|---|---|---|
| 0x000 | ID | RO | `0x4549_5453` ("EITS") |
| 0x004 | CTRL | RW | [0] ENABLE · [1] SOFT_RESET (tự xoá, xoá cả lỗi dính) · [2] IRQ_EN |
| 0x008 | STATUS | RO | [0] BUSY · [1] QUIESCENT · [2] PSUM_OWNED · [3] WEIGHT_OWNED · [4] TEMPORAL_CLOSED · [5] GUARD_FAILED · [6] ENABLED · [7] DONE. Biên an toàn = [1]∧[2]∧[3]∧[4]; V0 đặt [2..4] = 1 khi rỗi |
| 0x00C | IRQ_STATUS | W1C | [0] JOB_DONE · [1] FAULT |
| 0x010 | JOB_DESC | RW | [31:5] địa chỉ descriptor trong DDR3 (V0: lưu, không dùng) |
| 0x014 | JOB_SUBMIT | WO | ghi mã job (≠0) để nộp; V0 chạy self-test theo ST_CFG |
| 0x018 | JOB_DONE_ID | RO | mã job vừa xong |
| 0x01C | FAULT_INFO | RO | [7:0] nguyên nhân · [9:8] nguồn · [12:10] khe · [14:13] loại (xem §4) |
| 0x020 | CYCLES | RO | số chu kỳ clk_neural của job vừa xong |
| 0x024 | VERSION | RO | `0x0000_0001` (V0) |
| 0x028 | CAPS | RO | [0] SELFTEST_SLICE=1 · [1] DMA_SEQ=0 · [2] FULL_GRAPH=0 · [15:8] N_PE=12 · [19:16] K_MAX=4 · [27:24] PIX_MAX=8 |
| 0x02C | CLK_INFO | RO | [15:0] tần số clk_neural (MHz: 100, 50 hoặc 25) |
| 0x030 | CYCLE_CNT | RO | bộ đếm chu kỳ clk_neural chạy tự do |
| 0x040 | ST_CFG | RW | [3:0] N_PIX−1 (0..7) · [6:4] K_BLOCKS−1 (0..3) · [8] RELU_ALL · [9] SKIP_RQ |
| 0x044 | ST_STATUS | RO | [0] done · [1] mac_err_any · [2] rq_err_any · [3] cfg_error · [15:8] pix_done |
| 0x100…0x12C | BIAS[0..11] | RW | S32, bias của làn (PE) i ở `0x100+4·i` |
| 0x140…0x16C | RQ_M[0..11] | RW | [23:0] hệ số nhân U24 |
| 0x180…0x1AC | RQ_SH[0..11] | RW | [5:0] số bit dịch (0..55; ≥56 → lỗi làn, ra 0) |
| 0x200…0x3FC | SRC | RW | 32 vector × 16 B. Vector `v = pix·4 + blk`; word `w` ở `0x200 + 16·v + 4·w`; byte `b` của word = kênh `16·blk + 4·w + b` (S8, little-endian). Vector này được phát chung cho cả 12 PE (tích chập dày). **Đọc khi BUSY → lỗi bus** (cổng đọc BSRAM thuộc bộ tuần tự; xem §5) |
| 0x400…0x6FC | WEIGHT | RW | 4 khối × 12 PE × 16 B (mỗi khối 0xC0 byte, liền kề). Word `w` của PE `p`, khối `blk` ở `0x400 + 0xC0·blk + 0x10·p + 4·w`; byte `b` = trọng số kênh vào `16·blk + 4·w + b` của kênh ra `p` (S8). Dùng chung cho mọi pixel. **Đọc khi BUSY → lỗi bus** |
| 0x800…0xBFC | RESULT | RO | pixel `p` ở `0x800 + 0x80·p`, xem dưới. Đọc được mọi lúc; pixel đang ghi chỉ hợp lệ khi `ST_STATUS.pix_done[p]=1` |

Bố cục RESULT của một pixel (offset trong khối 0x80 byte):

| +Offset | Nội dung |
|---|---|
| +0x00…+0x2C | ACC[0..11] — tổng tích luỹ S32 của làn i (đã cộng bias), `+4·i` |
| +0x30…+0x38 | RQ8 — 12 giá trị S8 đóng gói little-endian: word `j` chứa làn `4j…4j+3` (làn `4j` ở byte 0) |
| +0x3C | (dành riêng, đọc 0) |
| +0x40…+0x6C | SCALED32[0..11] — kết quả RNE không kẹp S8 của làn i, `+4·i` |
| +0x70 | FLAGS_A — [11:0] mac_error (tràn S32 / sai chuỗi khối) mỗi làn · [27:16] rq_error (shift>55) mỗi làn |
| +0x74 | FLAGS_B — [11:0] scaled32_error mỗi làn |
| +0x78, +0x7C | dành riêng, đọc 0 |

Ngữ nghĩa số học (khớp `scripts/requant_scalar_reference.py` và `eits_requant_lane.v`):
`ACC = bias + Σ_k Σ_{i<16} src[k][i]·w[p][k][i]` (S32; tràn ⇒ cờ mac_error, giá trị quay vòng);
`RQ8 = clamp(RNE(ACC·M / 2^SH), lo, 127)` với `lo = 0` nếu RELU_ALL, ngược lại −128;
`SCALED32 = RNE(ACC·M / 2^SH)` nếu vừa S32, ngược lại 0 + cờ scaled32_error; SH>55 ⇒ RQ8 = 0, SCALED32 = 0, cờ lỗi.
Khi SKIP_RQ=1 các trường RQ8/SCALED32/FLAGS_B/rq_error đọc 0.

Job tự kiểm: ghi cấu hình + dữ liệu, ghi `JOB_SUBMIT` (mã ≠ 0), đợi `STATUS.DONE` hoặc IRQ,
đọc RESULT, ghi 1 vào `IRQ_STATUS[0]` để xoá. `SOFT_RESET` đặt lại mảng tính (mất bias đã nạp; mỗi
job tự nạp lại bias nên không ảnh hưởng).

## 3. SYS — `0xE801_0000` (miền AHB 50 MHz)

| Offset | Tên | Truy cập | Trường |
|---|---|---|---|
| 0x00 | ID | RO | `0x5359_5331` ("SYS1") |
| 0x04 | BUILD | RO | số hiệu bản build (ngày yyyymmdd dạng thập phân) |
| 0x08 | CLK_INFO | RO | [15:0] MHz clk_neural · [31:16] MHz AHB/APB (50) |
| 0x0C | STATUS | RO | [0] PLL AE350 lock · [1] PLL neural lock · [2] DDR calib (V1) · [3] camera sống (V1) |
| 0x10 | SCRATCH0 | RW | 32 bit, tự do |
| 0x14 | SCRATCH1 | RW | 32 bit, đọc lại = giá trị ghi |
| 0x18 | LED | RW | [4:0] giá trị LED · [8] cho phép ghi đè LED chẩn đoán |
| 0x1C | UPTIME | RO | bộ đếm 32 bit tại 50 MHz chạy tự do |
| 0x20 | FEATURES | RO | [0] engine slice · [1] DDR3 · [2] camera · [3] HDMI |

## 4. FAULT_INFO (ENGINE)

| [7:0] nguyên nhân | Ý nghĩa |
|---|---|
| 0x00 | không lỗi |
| 0x01 | MAC array coherence fault (khe 0) |
| 0x02 | RQ array coherence fault (khe 1) |
| 0x03 | cấu hình sai: N_PIX/K ngoài khoảng, hoặc nộp job khi `ENABLE=0` (khe 5) |
| 0x04 | quá thời gian (không tiến triển trong 4096 chu kỳ) |
| 0x05 | nộp job khi đang BUSY |

[9:8] nguồn = 1 (job hiện hành); [12:10] khe: 0 MAC, 1 RQ, 5 khối cha/sequencer; [14:13] loại: 0 parent, 1 W, 2 O, 3 sticky.
Lỗi đầu tiên được chốt và giữ đến `SOFT_RESET`; lỗi làm `STATUS.GUARD_FAILED=1`, `IRQ_STATUS[1]=1`,
job dừng không có `DONE`.

## 5. Triển khai của engine V0.1 – V0.6 (07/11/2026)

Bản V0 đầu tiên giữ SRC / WEIGHT / RESULT trong ~28 000 flip-flop (mạng cho phép ghi 900 sink, mạng đọc fanout 1000);
Gowin P&R không đi dây nổi (PR0004: 656 net chưa đi dây ở 50 MHz, 874 ở 100 MHz). V0.1 chuyển ba cửa sổ sang **BSRAM**
(`(* syn_ramstyle = "block_ram" *)`; không có thuộc tính này GowinSynthesis biến bộ nhớ nhỏ thành flip-flop — đã đo bằng probe):

| Cửa sổ | Tổ chức | BSRAM |
|---|---|---:|
| SRC | 4 bank × 32 từ; bank `w` giữ từ `w` của mọi vector; địa chỉ đọc `{pix, blk}` | 4 |
| WEIGHT | 48 bank × 4 từ; bank `j` giữ từ `j` (= PE·4 + w) của khối; địa chỉ đọc = khối; 48 thanh ghi ra BSRAM chính là thanh ghi toán hạng 1536 bit của mảng | 48 |
| RESULT | 1 bank 256 × 32; bộ tuần tự ghi mỗi chu kỳ một từ | 1 |

Các tầng thêm sau đó chỉ để đóng timing, không đổi bản đồ thanh ghi (chi tiết, số đo từng bước: `TIMING_20261107.md`):
V0.2 tầng thanh ghi thứ hai giữa BSRAM và mảng (`OP_PIPE`); V0.3/V0.5 đường đọc CSR nhiều tầng; V0.4 bản sao thanh ghi toán hạng
chạy tự do cho DSP requantiser; V0.5 front-end CSR chốt yêu cầu một lần; V0.6 bộ tuần tự one-hot, mảng không bị back-pressure
(`out_ready = 1`, kết quả bắt bằng thanh ghi pipeline), mọi bắt tay đi qua thanh ghi.

Hệ quả có thể thấy từ phần mềm:

- Đọc SRC hoặc WEIGHT khi `STATUS.BUSY=1` trả về `PSLVERR` (AHB ERROR); đọc khi rảnh (kể cả sau `DONE`, `FAULT`) hoạt động như trước. BIAS/RQ_M/RQ_SH vẫn là thanh ghi, đọc được mọi lúc.
- Lưu kết quả mỗi pixel mất 33 chu kỳ `clk_neural` (32 từ + 1 chu kỳ xả), và các bắt tay với mảng đi qua thanh ghi (một chu kỳ trễ mỗi lần), nên `CYCLES` của job mẫu N=8, K=4 là **548** (V0 flip-flop: 203). Tốc độ MMAC/s mà firmware in ra là tốc độ của **lát tự kiểm** (gồm cả phần ghi tuần tự kết quả), không phải thông lượng của engine đầy đủ.
- **Mọi truy cập thanh ghi/cửa sổ của engine (đọc hay ghi) có đúng bốn wait state** (`PREADY` thấp bốn chu kỳ ở pha truy cập): pha setup chỉ chốt yêu cầu vào thanh ghi cục bộ; chu kỳ giải mã chốt các thanh ghi chọn; hai chu kỳ ghép đọc (mux 48:1 của trọng số chia hai tầng); chu kỳ cuối nạp AND-OR vào `rd_q`, rồi `PRDATA = rd_q`. Ghi được commit ở chu kỳ thực thi thứ nhất. CDC (`eits_apb_cdc`) và `eits_exts_ahb_slave` đã chịu được wait state; phần mềm không thấy gì ngoài độ trễ truy cập dài thêm vài chu kỳ `clk_neural`.
- `ST_STATUS.pix_done[p]` chỉ lên 1 sau khi từ cuối của pixel đã nằm trong RAM. Từ của các pixel chưa từng được ghi đọc ra 0 (giá trị khởi tạo của RAM).
- Giao diện thanh ghi, `VERSION=1`, `CAPS` và mọi giá trị ACC/RQ8/SCALED32/FLAGS không đổi (so khớp bit với mô hình Python: `tb_engine_top`, 16 job + 35 job của firmware; 9 đột biến cố ý ở bộ tuần tự và front-end CSR: 6 bị bắt, 3 tương đương hành vi với mảng thật).
