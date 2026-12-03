# Gói bàn giao phần mềm cho phiên HARDWARE: `hw_handoff_v1` (08/11/2026)

Sinh bởi `software/public_data/hw_handoff.py` (xem §11) từ bundle INT8 `bundle_b11_v2` (`bundle.bin` 539.968 byte, SHA-256 `208f1d9dc4cdb38a19ff0aff665d601c5fb1b302f41909dadf94baee3fbc1f42`). Mục tiêu: HARDWARE đi thẳng vào RTL mà không phải tự suy ra đồ thị, bố cục trọng số, thứ tự rút gọn hay vector kiểm.

- **Phạm vi:** `CANDIDATE_UNQUALIFIED`, `production_export: false`, B09 HOLD, B11 OPEN. Đây là bằng chứng phát triển để dựng và kiểm RTL, không phải xuất khẩu sản xuất, không phải số liệu chất lượng. Chưa có gì chạy trên board (`hardware/fpga/soc/STATUS_20261107.md:9,52`).
- **Nhãn:** [NÊU] = có trong mã hoặc tài liệu, kèm file:dòng. [SUY] = suy từ mã, chưa có câu nào nêu. [ƯL] = ước lượng, không phải số đo.
- **Nguồn phần cứng:** commit `5ae8e7086199d0ab5f756425204f4cd77f942d45`, đọc bằng `git show`. HARDWARE đang sửa `hardware/` và `firmware/`: nếu HEAD đã khác, kiểm lại các dòng trích dẫn trước khi dựa vào chúng.
- **Dữ liệu ảnh thật:** `golden/**/input.s8` là crop ảnh thật (tập internal_validation, 2 mẫu đầu mỗi mô hình, khởi động lạnh). Chỉ dùng như mảng số: không dựng lại thành ảnh, không in ra.
- **Tùy chọn build của gói này:** accumulators=có hex=có slice_jobs=có neural_mhz=50.

## 1. Đọc trước (kết luận trung thực)

1. [NÊU] Engine duy nhất trong bitstream là lát tự kiểm V0.9: 12 PE x SIMD16 + 12 làn RNE sau cửa sổ CSR ở `0xE800_0000`. Một job <= 8 pixel x <= 4 khối 16 phần tử x 12 kênh ra (<= 6.144 MAC). Chưa có DMA, bộ tuần tự đồ thị, LIF, đường tới DDR3 (`ENGINE_CSR_V0.md:37,40,45-47`; `STATUS_20261107.md:53-55`).
2. [NÊU] CPU nạp từng từ 32 bit qua cổng EXTS; mỗi truy cập engine có 4 wait state (`ENGINE_CSR_V0.md:20,121`). [ƯL] Mô hình CDC cho khoảng 12 chu kỳ AHB mỗi từ khi neural 100 MHz và 17 khi 50 MHz (16,7 và 11,8 MB/s; phía lõi AE350 chưa đo).
3. [ƯL] Hệ quả: demo tối thiểu (slice + CPU) ở neural 50 MHz chỉ đạt cận trên 0,43 (coarse) / 4,3 (plate) / 7,0 (OCR) / 16 (helmet) khung hoặc ROI mỗi giây; 76-84 % thời gian là bus. Slice không tăng tốc: một CPU 800 MHz tự chạy cả mạng sẽ nhanh hơn nếu cần ít hơn 13,4-14,1 chu kỳ mỗi MAC (phải đo bằng `mcycle`). Giá trị của slice ở giai đoạn này là kiểm bit-exact trên dữ liệu thật, không phải thông lượng.
4. [NÊU] CPU chỉ thấy DLM 64 KiB (+ ILM 64 KiB chưa dùng) và cổng DDR_H bị chặn ở mọi ảnh (ILM/DLM: `firmware/target/ae350_smoke/bsp/ae350_soc.h:29-31`; DDR_H bị chặn trong RTL: `hardware/fpga/soc/rtl/eits_soc_top.v:133-138`, `eits_soc_top_v1.v:161-166`, `eits_soc_top_v2.v:206-211`; `firmware/target/ae350_smoke/bsp/ae350_soc.h:27` và `hardware/fpga/soc/ENGINE_CSR_V0.md:14` ghi V1 là cầu DDR3, mâu thuẫn với RTL V1 và chưa được giải quyết). [ƯL từ đồ thị] Đỉnh bộ nhớ kích hoạt sống khi chạy từng node, tensor nguyên khối, không tái dùng tại chỗ, không cắt lát theo tile: coarse 1.474.560 B, plate 172.032 B, OCR 51.200 B, helmet 64.512 B; state P4 của coarse 122.880 B. Đây là cận trên của một lịch trình, không phải cận dưới; tái dùng tại chỗ hoặc cắt lát có thể làm nhỏ hơn. Với lịch này: coarse không vừa cả DLM + ILM; plate không vừa cả DLM + ILM; OCR vừa DLM nếu không còn gì khác; helmet chỉ vừa nếu dùng cả ILM.
5. Gói có: 4 layer program, trọng số theo A6.7 (ROWS192, đồng thời là thứ tự cửa sổ WEIGHT của slice), tham số 12 làn, cấu hình LIF 2944 bit, vector vàng của mọi node (kèm accumulator), mẫu job slice lấy từ dữ liệu thật và đã đối chiếu với bộ thực thi.
6. [SUY] Nội dung hàng trọng số của DW/STEM/OCR suy từ tiêu đề formatter và mô hình Python (70/70 lớp conv giải ngược khớp bit-exact với tensor hợp đồng; gói không mô phỏng formatter), chưa mô phỏng RTL. Chỉ số hàng DENSE thì được nêu rõ (`hardware/fpga/rtl/eits_weight_bank.v:19`).
7. Vector vàng từ 2 ảnh thật mỗi mô hình gần như không chạm kẹp S8 (coarse: 68 sự kiện ở 9 node conv và 85 sự kiện bão hòa ở 3 node ADD; plate/OCR/helmet: 0 / 0 / 0) và không chạm bão hòa S16 của state P4 (0 ô): chưa phủ các nhánh kẹp (§6.5).
8. Đầu vào vector vàng là S8 sau tiền xử lý từ ảnh RGB8 (`contract/coarse/meta.json#preprocessing`). Đường camera mang đi giả định OV5640 RGB565 1280×720 (`hardware/fpga/soc/CAM_CSR_V1.md:38`; chưa chạy trên board: `hardware/fpga/soc/STATUS_20261107.md:67`; thứ tự byte chưa kiểm: `hardware/fpga/soc/DEMO_V2.md:106`). Tiền xử lý chưa nằm trong RTL (`docs/Specification.md:954`), nên đầu ra trên board sẽ không trùng từng bit với vector vàng nếu tensor đầu vào khác.
9. Ước lượng ở đây chỉ gồm tích chập và phần keo CPU; chưa gồm tiền xử lý, giải mã head, NMS, tracker, CTC, và không xét bộ nhớ có đủ hay không.

## 2. Các tệp trong gói

| Đường dẫn | Nội dung | Dùng để |
|---|---|---|
| `manifest.json` | mọi tệp: byte, SHA-256, vai trò; danh tính bundle nguồn; tùy chọn build | kiểm hash trước khi tin một tệp (`verify`) |
| `layer_program_{coarse,plate,ocr,helmet}.json` | từng node: op, hình dạng, hình học, lượng tử hóa đúng như bộ thực thi dùng, tên tensor, MAC, `executes_on` cho hai mục tiêu; tổng kết từng mô hình | bảng điều khiển cho runtime CPU và bộ tuần tự RTL |
| `contract/<model>/{graph,index,meta}.json`, `params.bin` | bản sao đúng từng byte của 4 section trong `bundle.bin` (weights i1 OIHW, bias int32 LE, M u32, shift u8, ADD/LIF) | bản gốc dạng hợp đồng; gói tự kiểm được không cần bundle |
| `weights/<model>.rows192.{bin,hex32,hex256}` | ROWS192 (§5.1) | nạp kho trọng số (hex32 = LEGACY32, hex256 = BULK256) và ghi cửa sổ WEIGHT của slice |
| `weights/<model>.params_g12.{bin,hex32}` | PARAM_G12 (§5.2) | bias/M/shift theo nhóm 12 làn |
| `weights/coarse.lif_cfg2944.{bin,hex2944}` | LIF_CFG2944 (§5.3) | cổng `cfg_values` của `eits_lif_serial_join` |
| `weights/weights_manifest.json` | chỉ mục từng lớp, ánh xạ ngược, ghim SHA-256 | testbench mở lại tensor gốc từ tệp đóng gói |
| `golden/<model>/case00,case01/` | `input.s8`, đầu ra từng node, `acc/` (S32 trước requant), `state_out.s16` | so sánh từng tầng |
| `golden/coarse/warm_chain/frame1/` | khung nóng (case01 sau case00) | LIF và state P4 |
| `slice_jobs/` | job slice thật: chuỗi ghi CSR + kỳ vọng RESULT | chạy lại bằng firmware hoặc testbench `eits_engine_top` |

## 3. Quy ước chung

- Little-endian. Activation: CHW, C-order. Trọng số: OIHW; thứ tự rút gọn là (cin trong nhóm, kh, kw), kw đổi nhanh nhất (`software/ml/integer_ops.py`, docstring `conv2d_s32`).
- dtype (numpy): `|i1` S8 (`.s8`), `|u1` (`.u8`, spike 0/1), `<i2` S16 (`.s16`), `<i4` S32 (`.s32`).
- hex ($readmemh): mỗi dòng một khối rộng W bit; byte địa chỉ thấp nhất là byte trọng số thấp nhất, tức hai chữ số hex cuối dòng. Đây đúng là quy ước của `bundle.hex`. W = 32 (từ), 256 (beat BULK256; cũng bằng một từ UI DDR3 256 bit, `V2_ARCH.md:32` [SUY]), 2944 (LIF).
- `$readmemh` nạp tuần tự từ đầu tệp. Muốn lớp ở offset X byte: nạp cả ảnh vào mảng rồi đánh chỉ số `X/4` (hex32) hoặc `X/32` (hex256); đừng dùng đối số `start` để chọn đoạn của tệp.
- JSON: khóa sắp xếp, ASCII, indent 1, xuống dòng cuối. Không có đường dẫn tuyệt đối, không có thời gian: cùng bundle cho cùng byte.

## 4. Layer program

`layer_program_<model>.json` có: `source` (SHA bundle, offset `params.bin`), `input`, `outputs`, `state` (coarse), `tensors` (hình dạng, bit, nơi sinh, lần dùng cuối), `nodes` (theo thứ tự thực thi = thứ tự `graph.layers`), `memory` (đỉnh kích hoạt, arena tĩnh ước lượng 64 B), `summary`, `evidence`, `golden`.

Mỗi node conv có `geometry` (kernel, stride, `padding_tblr` = trên, dưới, trái, phải; `padding_read_tblr` là phần đệm thực sự được đọc: stride 2 với kích thước chẵn không đọc đệm dưới/phải; `terms`, `k_blocks16`, `out_groups12`, `out_pixels`), `quant` (bias, M/shift theo kênh: tên tensor, miền giá trị; `relu`, miền kẹp, làm tròn RNE trên độ lớn), `params` (tên tensor, dtype, hình dạng, offset trong `params.bin` và `bundle.bin`, chỉ số từ trong `bundle.hex`, SHA), `cost` (MAC, phần tử requant), `packing` (chỉ số vào ROWS192 và PARAM_G12) và `executes_on`.

`executes_on.minimal_slice_demo.unit` là `slice` hoặc `cpu`; `executes_on.full_engine.status` là `native`, `native_needs_repack`, `outside_schema`, `no_rtl`, `no_frontend` hoặc `unlinked`. Mỗi mục có `reason` và `evidence` (id tra ở §12).

Quy ước `last_use` (mục `tensors`; cùng nội dung trong `notes` của mỗi layer program): tensor đầu ra của đồ thị có `last_use` = số node, tức được giữ đến hết khung, không phải đến node tiêu thụ cuối; mọi tensor khác có `last_use` = chỉ số node tiêu thụ cuối, hoặc chỉ số node sinh ra nếu không node nào dùng. Đỉnh bộ nhớ và arena ở `memory` tính theo quy ước này.

| Mô hình | node | demo tối thiểu: slice / CPU | engine đầy đủ |
|---|---:|---|---|
| coarse (`perception_coarse_dev_a95`) | 47 | 25 / 22 (10 DW, 8 ADD, 3 upsample, 1 LIF) | 36 native (35 conv + LIF; 1 conv S1 cần chuyển bit [SUY]), 8 ADD ngoài schema, 3 upsample không RTL |
| plate (`plate_roi128x192_dev_v1`) | 12 | 7 / 5 (5 DW) | 12 native (12 conv) |
| OCR (`ocr_line32x160_dev_v1`) | 12 | 7 / 5 (4 DW, 1 mean2) | 11 native (11 conv), 1 mean2 không frontend |
| helmet (`helmet_roi96_dev_v1`) | 13 | 7 / 6 (5 DW, 1 mean 6x6) | 12 native (12 conv), 1 mean 6x6 chưa nối |

## 5. Trọng số

### 5.1 ROWS192: bố cục hàng của kho trọng số A6.7 và cửa sổ WEIGHT của slice

Với mỗi lớp conv (`conv2d`, `conv2d_spike_accumulate`) theo thứ tự lớp:

```
flat[o][t]  = W_OIHW[o].reshape(-1)[t]      t = (cin trong nhóm, kh, kw); DW: cin trong nhóm = 1, t = kh*3+kw
G = ceil(Cout/12), K = ceil(terms/16)
rows[g*K + k][pe][j] = flat[12g+pe][16k+j]    (S8); bằng 0 nếu 12g+pe >= Cout hoặc 16k+j >= terms
```

Một hàng = 12 PE x 16 byte = 192 byte, byte `pe*16 + j`. Các lớp nối liền nhau (rows x 192 luôn là bội của 64 B). Một công thức duy nhất cho DENSE, STEM, DW, OCR.

- [NÊU] Hàng kho trọng số: PE0..11 -> bank0..3 -> byte0..3 (byte thấp trước); 16 trọng số S8 mỗi PE; chỉ số hàng DENSE = nhóm_kênh_ra * ceil(flat_K/16) + K_vector; phần đệm K và kênh ra phải bằng 0; rows 1..512, words đúng 48*rows (`eits_weight_bank.v:16-26`; `docs/Specification.md:819,824`).
- [NÊU] LEGACY32: từ `w` của luồng = từ `w` của tệp `.bin` = dòng `w` của `.hex32` (hàng `w/48`, đơn vị `w%48 = pe*4+bank`). BULK256: beat `b` = từ 8b..8b+7 = dòng `b` của `.hex256`, chứa PE (2c, 2c+1) của một hàng, c = 0..5 (`eits_weight_bank.v:51-55`; chỉ có ở lõi `eits_weight_bank_core_guarded`).
- [NÊU] Cửa sổ WEIGHT của slice: khối `blk`, PE `p`, từ `w` ở `0x400 + 0xC0*blk + 0x10*p + 4*w`; byte `b` = trọng số của phần tử rút gọn `16*blk + 4*w + b` của kênh ra `p` (`ENGINE_CSR_V0.md:46`; `eits_engine_top.v:128-134,282-294`). Mỗi khối chính là một hàng ROWS192. Job (g, chunk c) nạp các hàng `g*K+4c .. g*K+4c+nb-1` liên tiếp, tức từ `[48*(g*K+4c), +48*nb)` của ảnh, ghi tuần tự vào `0x400 + 4*i`.
- [SUY] Với DW/STEM/OCR công thức flat trùng với formatter: DW byte 0..8 = tap kh*3+kw, 9..15 = 0 (`eits_dw_row_formatter.v:473-474`); STEM RGB 27 tap = 16 + 11 + 5 số 0, xám 9 + 7 số 0 (`eits_stem_row_formatter.v:17-18`); OCR k = cin*5+kw, 40 khối mỗi pixel (`eits_ocr_chunk_formatter.v:16-17`). HARDWARE cần xác nhận bằng mô phỏng (§10, Q15).

Kích thước: coarse 195.456 B (1.018 hàng, lớp lớn nhất 88 hàng), plate 28.608 B (149; 48), OCR 133.056 B (693; 440 hàng = 84.480 B < 98.304 B của kho), helmet 34.560 B (180; 48). SHA-256 ghim: coarse `bef1551bed5fc2f0c652d6badd61a29a6af0e96376df7f79d53ca6703bba1c07`, plate `15c6eb288aefe9a33201f287e0bcacc5eb64436943dc5143c521614806f65f0e`, OCR `78b3b3dfdc8163461c5a92ec4b8f514d9c769bbb0aa18e840cb6ed30ce0311c6`, helmet `741db659fbd4b630b81eb23bc2eebe2fdc31922ad541cf4c21839accc9d08e03`.

### 5.2 PARAM_G12: bias, M, shift theo nhóm 12 làn

Với mỗi lớp conv và mỗi nhóm g (0..G-1): 36 từ u32 little-endian = `bias[12]` (bù hai), `M[12]` (U24 mở rộng 0), `SH[12]` (U6 mở rộng 0); làn không hoạt động (`12g+l >= Cout`) và head thô (`requant = false`) có M = SH = 0, làn không hoạt động có bias 0. Đây đúng thứ tự cửa sổ slice (BIAS `0x100`, RQ_M `0x140`, RQ_SH `0x180`, mỗi cửa sổ 12 từ; `ENGINE_CSR_V0.md:42-44`) và thứ tự trường lệnh conv đóng băng bias / M / shift / relu (`eits_conv_tile_controller.v:549,603-605`); luật làn không hoạt động và head thô: `eits_conv_tile_controller.v:287-294`. Mỗi nhóm 144 B, mọi ranh giới lớp đều căn 16 B. `.hex32` mỗi dòng một từ. ReLU là cờ của lớp (`activation` trong layer program): slice dùng `ST_CFG.RELU_ALL`.

### 5.3 LIF_CFG2944 (chỉ coarse)

368 B = 64 kênh x 46 bit, kênh i bắt đầu ở bit 46*i: `[23:0]` current multiplier, `[29:24]` current shift, `[45:30]` ngưỡng; bit k của vector = bit k%8 của byte k/8 (`eits_lif_serial_join.v:284-290,484-498`). Ở `perception_coarse_dev_a95`: M = 1, shift = 0 mọi kênh (cấp dòng đồng nhất), ngưỡng 7..10. Cách đưa 2944 bit vào chưa được nêu (Q12).

### 5.4 CONTRACT

`contract/<model>/params.bin` giữ nguyên mọi tensor ở bố cục hợp đồng (weights `|i1` OIHW; bias `<i4`; multipliers `<u4`; shifts `|u1`; ADD left/right; LIF thresholds `<i2`), mỗi tensor căn 16 B, `index.json` cho offset. ADD không có bố cục gốc vì bộ điều khiển ADD đóng băng từ chối cả 8 ADD của coarse (§8); dùng bản hợp đồng.

### 5.5 Điều HARDWARE phải xác nhận

- (a) [SUY] Nội dung hàng DW/STEM/OCR đúng như formatter đọc (chạy formatter + bộ điều khiển với ảnh ROWS192 và so với `golden`).
- (b) Hai luồng nạp khớp tệp: LEGACY32 = `.hex32`, BULK256 = `.hex256` (đọc `eits_weight_bank_core_guarded.v`, chưa đọc lại ở đợt này).
- (c) ST_CFG/cửa sổ: cửa sổ WEIGHT/SRC/BIAS/RQ giữ nội dung qua job và qua SOFT_RESET theo RTL (`eits_engine_top.v:180-194,370-394`) nhưng `ENGINE_CSR_V0.md:68` nói SOFT_RESET làm mất bias: tài liệu cũ, hay ý đồ khác?

## 6. Vector vàng

### 6.1 Tệp

`golden/<model>/case00` và `case01` là hai ca khởi động lạnh của bundle (cùng đầu vào, cùng head với `golden_index.json`). Trong mỗi ca: `input.s8`; mỗi node một tệp `<NNN>_<node>.<s8|u8|s32>` (NNN = chỉ số node, 3 chữ số; S8 trừ spike `.u8` và head `.s32`); `acc/<NNN>_<node>.s32` cho mọi node conv (S32 gồm bias, trước requant); coarse thêm `state_out.s16` (state P4 sau khung). `golden/golden_manifest.json` ghi cho từng tệp: node, chỉ số, ca, hình dạng CHW, dtype, SHA-256, loại (`input|node_output|accumulator|state_in|state_out`).

### 6.2 Chuỗi nóng (coarse)

`warm_chain/frame1`: đầu vào = `case01/input.s8`, state cũ = `state_out.s16` của case00 (cũng chép thành `state_in.s16`), `old_state` hợp lệ. Khung 0 chính là case00. Khác với case01 lạnh: 14.028 xung (`p4_lif`) so với 5.576; 16 trong 47 tensor node đổi: `p4_lif`, `p4_spike_proj`, `p4_temporal_fuse`, `p4_merge`, `p4_to_p3`, `p4_up`, `p3_add`, `p3_refine_dw`, `p3_refine_pw`, `vehicle_head`, `p3_to_p2`, `p3_up`, `p2_add`, `p2_refine_dw`, `p2_refine_pw`, `rider_head`; state P4 đổi. Đầy đủ từng tensor, kể cả tensor không đổi: `chain.json`, khóa `differs_from_cold_case01`.

### 6.3 Dùng trong testbench

```systemverilog
reg [31:0] wimg [0:195456/4-1];                 // coarse; chỉ số lớp = offset_bytes/4 trong weights_manifest.json
initial $readmemh("weights/coarse.rows192.hex32", wimg);
reg [255:0] wbeat [0:195456/32-1];
initial $readmemh("weights/coarse.rows192.hex256", wbeat);   // beat b của lớp = wbeat[offset_bytes/32 + b]
reg [7:0] x [0:3*384*640-1]; integer fd;
initial begin fd = $fopen("golden/coarse/case00/input.s8", "rb"); void'($fread(x, fd)); $fclose(fd); end
// S32 little-endian: giá trị = {b3,b2,b1,b0}. Công cụ `hex` đổi bất kỳ tệp nhị phân sang $readmemh (§11).
```

### 6.4 Tầng RTL nào kiểm bằng tệp nào

| Tầng | Đầu vào | Kỳ vọng |
|---|---|---|
| kho trọng số LOAD/COMPUTE/READ | `weights/<m>.rows192.hex32` hoặc `.hex256` + `weights_manifest.json` | READ hàng r trả đúng 192 B của `.bin` |
| nạp nguồn DENSE/DW/STEM/OCR | tensor đầu vào của node (`input.s8` hoặc đầu ra node trước) + công thức §8 | vector 16 B của từng (pixel, khối) khớp im2col của `slice_jobs` |
| tile x OC12 (MAC + RQ) | như trên + ROWS192 + PARAM_G12 | đầu ra node `.s8`; `acc/*.s32` kiểm riêng MAC (có bias) trước requant |
| kho đầu ra typed/raw | đầu ra node theo thứ tự pixel raster của tile | head `.s32` (format 1), node S8 (format 0) |
| LIF | `p4_current` (S8) + `state_in` (khung nóng) + `lif_cfg2944` | `p4_lif` (`.u8`) và `state_out.s16` |
| toàn mạng | `input.s8` | head S32 trùng `golden_index.json` của bundle |

### 6.5 Phạm vi phủ và hạn chế

Chỉ 9 node conv của coarse có kẹp S8 (68 sự kiện trong 2 ca) và 3 node ADD bão hòa S8 (85 sự kiện); plate/OCR/helmet: 0 / 0 / 0 sự kiện kẹp. ACC quan sát tối đa 17-19 bit (cận L1 21-23 bit): cờ tràn S32 không bao giờ bật. State S16 không bão hòa (0 ô). Các biên số học (hòa tròn, tràn, SH > 55) đã được bảng 35 job firmware và testbench slice phủ, nhưng ở quy mô mạng thì chưa: cần nguồn ép biên riêng (Q18).

### 6.6 Job slice

`slice_jobs/<model>/<NNN>_<node>.<first|last>.c<chunk>.csr.txt`: mỗi node conv dày (groups = 1) có hai mẫu, `first` (nhóm pixel 0, nhóm kênh 0) và `last` (nhóm pixel cuối, nhóm kênh cuối; bỏ nếu trùng `first`), mỗi mẫu gồm mọi chunk của nó. Dòng văn bản: `W <offset 8 hex> <value 8 hex>` ghi một từ vào `0xE800_0000 + offset`; `WAIT` chờ DONE; `E <offset> <value>` kỳ vọng từ RESULT. Mỗi tệp tự đủ: bật `CTRL.ENABLE`, nạp WEIGHT, BIAS/RQ_M/RQ_SH, SRC, `ST_CFG`, `JOB_SUBMIT`, `WAIT`, 29 dòng `E` mỗi pixel (mọi từ RESULT đã được tài liệu hóa; các từ dành riêng không liệt kê), rồi xóa `IRQ_STATUS[0]`. Quy trình ghép các chunk và chỉ tiêu so sánh nằm trong `slice_jobs_manifest.json`. Bản mẫu (46 node dày, 91 mẫu, 148 tệp) được chạy lại bằng mô hình số học Python của lát (`replay_csr_text`, `slice_job_model`) và khớp 100 % với accumulator và đầu ra của bộ thực thi Python (cả split-K). Chưa chạy trên RTL hay firmware.

## 7. Ánh xạ cho demo tối thiểu (slice V0.9, firmware AE350 chạy từng lớp)

### 7.1 CSR dùng (cơ sở `0xE800_0000`)

| Offset | Tên | Ghi chú |
|---|---|---|
| `0x004` | CTRL | bit0 ENABLE; không dùng SOFT_RESET giữa các job (§7.7) |
| `0x008` | STATUS | bit0 BUSY, bit7 DONE |
| `0x00C` | IRQ_STATUS | bit0 JOB_DONE (cùng một flop với STATUS.DONE), W1C |
| `0x014` | JOB_SUBMIT | ghi mã khác 0 |
| `0x040` | ST_CFG | `[3:0]` N_PIX-1, `[6:4]` K_BLOCKS-1, `[8]` RELU_ALL, `[9]` SKIP_RQ |
| `0x100/0x140/0x180` | BIAS / RQ_M / RQ_SH | 12 từ mỗi cửa sổ |
| `0x200..0x3FC` | SRC | 32 vector x 16 B; vector `v = pix*4 + blk`; từ `w` ở `0x200 + 16v + 4w`; byte `b` = phần tử `16*blk + 4w + b`; phát chung cho cả 12 PE |
| `0x400..0x6FC` | WEIGHT | §5.1 |
| `0x800 + 0x80p` | RESULT pixel p | từ 0..11 ACC S32; 12..14 RQ8 (làn 4j..4j+3, làn thấp ở byte thấp); 16..27 SCALED32; 28 FLAGS_A; 29 FLAGS_B |

[NÊU] `ENGINE_CSR_V0.md:25-47,49-59`; giới hạn N <= 8, K <= 4 (`:37,40`); ghi cửa sổ khi BUSY và đọc SRC/WEIGHT khi BUSY là lỗi bus (`:45-46,119`); chỉ truy cập 32 bit (`:20`). Số học: `ACC = bias + sum dot16`, `RQ8 = clamp(RNE(ACC*M/2^SH), RELU_ALL?0:-128, 127)`, SKIP_RQ làm RQ8/SCALED32/FLAGS_B bằng 0 (`:61-65`).

### 7.2 Một job

Ghi CTRL.ENABLE (0x004) trước JOB_SUBMIT đầu tiên (một lần sau reset/SOFT_RESET); ghi BIAS/RQ_M/RQ_SH (nếu đổi), SRC (`n*nb*4` từ), WEIGHT (`nb*48` từ, nếu đổi), `ST_CFG`, `JOB_SUBMIT`; chờ DONE (hoặc FAULT, xem đoạn sau §7.9); đọc RESULT; ghi 1 vào `IRQ_STATUS[0]`. Chu kỳ engine [SUY, đã khớp 548 của `ENGINE_CSR_V0.md:120`]: `4 + n*(48 + 5*nb)`, SKIP_RQ `4 + n*(40 + 5*nb)`.

### 7.3 Hợp đồng im2col (đã kiểm khớp bộ thực thi)

Pixel raster `pix = y*OW + x`; phần tử rút gọn `t = c*kh*kw + ky*kw + kx` (c trong nhóm); giá trị = `X[c][y*sh + ky - pt][x*sw + kx - pl]` nếu nằm trong ảnh, ngược lại 0; `t >= terms` thì 0. Vector (pix, khối b) = phần tử `16b..16b+15`. Nhóm 8 pixel liên tiếp theo raster; `n` = 1..8 cho nhóm cuối. Làn `l` của nhóm kênh `g` là kênh ra `12g+l`; làn thừa có bias, M, SH, trọng số bằng 0.

### 7.4 Chia job và split-K

`P = OH*OW`, `PG = ceil(P/8)`, `G = ceil(Cout/12)`, `K = ceil(terms/16)`, `chunks = ceil(K/4)`, `nb = min(4, K-4c)`; số job = `G * chunks * PG`. Chunk c dùng khối cửa sổ b = hàng `g*K + 4c + b`.

Nếu `chunks > 1` (terms > 64) hoặc lớp là head thô: mọi chunk chạy `SKIP_RQ = 1`; bias chỉ ghi ở chunk 0 (các chunk khác ghi 0); đọc ACC của các làn hoạt động + FLAGS_A (bit làn nào bật thì bỏ khung); CPU cộng S32; với lớp có requant, CPU làm RNE (§7.6) và kẹp. Không có cổng cộng-vào nên đây là cách duy nhất ở V0.9 (`eits_mac_pe.v:75`).

### 7.5 Bảng op -> đơn vị

| Node | Đơn vị | Lý do |
|---|---|---|
| conv dày (stem, 1x1, 1x5, spike_proj, head) | slice | tích vô hướng dot16 cộng bias; head thô đọc ACC |
| depthwise 3x3 | CPU | cửa sổ SRC phát chung cho cả 12 PE nên làn l không đọc được kênh của mình (`eits_engine_top.v:299-312`); mô phỏng bằng slice tốn 1 job mỗi (kênh, 8 pixel): 1/12 làn, 9/16 phần tử có ích, [ƯL] nhiều job gấp 12 lần lớp dày cùng cỡ |
| add_requant_align, recurrent_lif, nearest_upsample2x, mean 6x6, mean2 | CPU | slice không có đường tương ứng |

### 7.6 Phép tính CPU

`rne(v, sh)`: m = |v|; q = m >> sh; r = m & (2^sh - 1); nếu sh > 0 và (r > 2^(sh-1) hoặc (r == 2^(sh-1) và q lẻ)) thì q += 1; trả lại dấu (tích tối đa 55 bit: dùng 64 bit). DW: `acc = bias[c] + sum x*w` rồi `clamp(rne(acc*M[c], SH[c]), relu?0:-128, 127)`. ADD: `clamp(rne(a*Ml, Sl) + rne(b*Mr, Sr), -128, 127)`. LIF: `cur = rne(x*Mc, Sc)` (A95: đồng nhất); `v = old - (old >> 3) + cur` (dịch số học), kẹp S16; `spike = v >= thr[c]`; `mới = v - spike*thr[c]`; khởi động lạnh: old = 0, không hợp lệ. Upsample: nhân bốn mỗi mẫu. Mean 6x6: `(tổng + 18) // 36`; mean2: `(a + b + 1) // 2` (đầu vào không âm). [NÊU] `software/ml/integer_ops.py` (`_rne`, `add_aligned_s8`, `_lif`, `fixed_mean6x6`, `height_mean2`, `nearest2x_s8`); `docs/Specification.md:836-845`.

### 7.7 Vòng lặp và giả định bền cửa sổ

Weights-stationary: với mỗi (g, c): nạp WEIGHT + tham số một lần, rồi chạy mọi nhóm pixel. [NÊU theo mã] BIAS/RQ/SRC/WEIGHT/ST_CFG không có reset, nên giữ qua job và qua SOFT_RESET (`eits_engine_top.v:180-194,370-394`); chỉ khóa ghi khi BUSY. Nếu firmware gọi SOFT_RESET (ví dụ sau lỗi), phải nạp lại. Không dùng lại (nạp mọi thứ mỗi job) thì tốc độ giảm một nửa [ƯL].

### 7.8 Ví dụ: helmet `b2_pw` (1x1, 16 -> 32, 24x24, ReLU)

terms = 16, K = 1, G = 3, P = 576, PG = 72, số job = 216. Job (g=0, nhóm 0): N=8, nb=1, `ST_CFG = 0x107`; SRC: pixel p, từ w ở `0x200 + 64p + 4w` (kênh 0..15 của pixel); WEIGHT: 48 từ ở `0x400..0x4BC` = hàng 0 của lớp trong ROWS192; RQ8 của pixel p ở `0x800 + 0x80p + 0x30 + 4j`, FLAGS_A ở `+0x70`. Engine [SUY, công thức khớp một điểm 548 của `hardware/fpga/soc/ENGINE_CSR_V0.md:120`]: `4 + 8*(48+5*1) = 428` chu kỳ.

### 7.9 Mã giả firmware

```c
for (g = 0; g < G; g++) for (c = 0; c < chunks; c++) {
  nb = MIN(4, K - 4*c);  skip = (chunks > 1) || raw;  relu_f = skip ? 0 : relu;
  w = img + (layer_off + 192*(g*K + 4*c)) / 4;
  for (i = 0; i < 48*nb; i++) wr(E + 0x400 + 4*i, w[i]);
  p = par + (par_off + 144*g) / 4;
  for (i = 0; i < 12; i++) wr(E + 0x100 + 4*i, c == 0 ? p[i] : 0);
  for (i = 0; i < 12; i++) { wr(E + 0x140 + 4*i, p[12+i]); wr(E + 0x180 + 4*i, p[24+i]); }
  for (pg = 0; pg < PG; pg++) {
    n = MIN(8, P - 8*pg);
    for (px = 0; px < n; px++) for (b = 0; b < nb; b++) for (k = 0; k < 4; k++)
      wr(E + 0x200 + 16*(4*px + b) + 4*k, pack4(im2col(8*pg + px, 16*(4*c + b) + 4*k)));
    wr(E + 0x040, (n-1) | ((nb-1) << 4) | (relu_f << 8) | (skip << 9));
    wr(E + 0x004, 1);   /* CTRL.ENABLE: firmware ghi một lần sau reset/SOFT_RESET (`firmware/target/ae350_smoke/src/eits_engine.c:39`); ghi lại là vô hại */
    wr(E + 0x014, 1);
    for (t = 0; ; t++) {                           /* đợi DONE */
      irq = rd(E + 0x00C);
      if (irq & 2) goto fault;                     /* IRQ_STATUS[1] FAULT: giữ đến SOFT_RESET */
      if (irq & 1) break;                          /* IRQ_STATUS[0] JOB_DONE */
      if (t >= LOOP_CAP) goto fault;               /* giới hạn vòng lặp, ví dụ theo mcycle (`EITS_TIMEOUT_JOB_CYCLES`, `firmware/target/ae350_smoke/src/eits_engine.h:31`) */
    }
    /* skip: ACC tại 0x800+0x80*px+4*lane; không: RQ8 tại +0x30+4*(lane/4), byte lane%4; FLAGS_A tại +0x70 */
    wr(E + 0x00C, 1);
  }
}
return OK;
fault:                                             /* FAULT_INFO 0x01C, SOFT_RESET, nạp lại job (Q23) */
return ERR;
```

Khi FAULT, job dừng mà không có DONE: STATUS[5] GUARD_FAILED và IRQ_STATUS[1] đặt, FAULT_INFO (0x01C) giữ nguyên nhân (`hardware/fpga/soc/ENGINE_CSR_V0.md:97-98`). Bộ đếm nhàn rỗi 4096 chu kỳ sinh F_TIMEOUT (`hardware/fpga/soc/rtl/eits_engine_top.v:634-635`); nộp job khi ENABLE = 0 sinh F_CFG (`hardware/fpga/soc/rtl/eits_engine_top.v:349-352,507-510`). Phục hồi: đọc FAULT_INFO, ghi CTRL[1] SOFT_RESET (tự xoá, xoá cả lỗi dính: `ENGINE_CSR_V0.md:28`), rồi nạp lại job (xem Q23).

## 8. Ánh xạ cho engine đầy đủ (RTL đóng băng, chưa ghép, chưa mô phỏng cả khối)

| Node | Profile | Trạng thái | Ghi chú |
|---|---|---|---|
| stem 3x3 s2 (Cin 3 hoặc 1) | STEM | native | tile đúng 8x16, vá 17x33, K = 2 (RGB) hoặc 1 (`eits_conv_tile_controller.v:328-331`); đầu ra stem của cả 4 đồ thị là bội của 8x16 (theo hình dạng đồ thị) |
| DW 3x3 (stride (2,1) ở OCR) | DW | native | K = 1, tail `0x01FF` (`:326`); tile <= 8 x 16 pixel (`:315`); kênh <= 128 và mặt phẳng <= 61440 pixel (`:310-313`), không giới hạn kích thước không gian khác (lớp lớn được chia tile) |
| 1x1 S8 | DENSE | native | Cin <= 128, K = ceil(Cin/16) (`:323-325`); T*K <= 1024 ở bộ chuyển PLAN dày (`eits_conv_parent_adapter.v:470`), <= 5120 ở bộ điều khiển (`:341`) |
| 1x1 trên S1 | DENSE_S1 | native + cần chuyển bit [SUY] | spike store và pool nguồn dùng hai bố cục |
| 1x5 Cin 128 (OCR) | OCR | native | K = 40; 11 nhóm x 40 = 440 hàng (`:334-337`) |
| head S32 thô | format 1 | native | coarse 921.600 B/khung vượt kho đầu ra 64 KiB: xả theo tile (`Specification.md:245`) |
| recurrent_lif 64x24x40 | `eits_lif_serial_join` | native | 5.760 vector/khung, >= 9 chu kỳ/vector (>= 51.840; `docs/Specification.md:310`) |
| add_requant_align | `eits_add_pair_controller` | ngoài schema | cần C == 32 và mặt phẳng 24x40, 48x80 hoặc 96x160 (`eits_add_pair_controller.v:269-283`); 8/8 ADD của coarse có 48/128/24 kênh |
| nearest_upsample2x | không | không RTL | 3 lớp, 506.880 B đầu ra (`git grep upsample` trong `hardware/fpga/rtl` rỗng) |
| mean 6x6 (helmet) | `eits_mean96_*` | chưa nối | đề xuất DECLARED_PROPOSAL (`eits_mean96_service_frontend.v:3`) |
| height mean2 (OCR) | `mean_vector` MEAN2 | không frontend | chỉ có khối số học |

Lệnh conv một tile x OC12: bias `[2939:2556]`, M `[3227:2940]`, shift `[3299:3228]`, relu `[3311:3300]` (lane l: `32l`, `24l`, `6l`, `l`); hàng gốc `row_base = nhóm*K`; `weight_rows = G*K <= 512`; tile <= 8x16, T <= 128 (`eits_conv_tile_controller.v:263-266,310-346,549,603-605`). Chu kỳ lý tưởng một lớp = `OH*OW*K*G`; tổng: coarse 828.960, plate 86.016, OCR 47.120, helmet 23.766 (khớp `graph_ledger`); lệnh tile x OC12: 3.182 / 348 / 264 / 145. Bố cục pool nguồn và kho đầu ra không được đóng gói ở đây (gói chỉ có ROWS192, PARAM_G12 và vector vàng); xem tiêu đề của các formatter và `eits_output_store*.v`. Còn thiếu cho demo trên board: bộ tuần tự đồ thị, lớp "parent" (lệnh 3312 bit, bằng chứng và quyền đặt chỗ), DMA vá nguồn và rút đầu ra, đường CPU -> DDR3, tiền xử lý (`STATUS_20261107.md:53-55`).

## 9. Số liệu và ước lượng

| | coarse | plate | OCR | helmet |
|---|---:|---:|---:|---:|
| MAC (+ cộng S1 của spike_proj) | 126.082.560 (+2.949.120) | 13.129.728 | 8.107.520 | 3.403.296 |
| trọng số + bias | 182.816 + 2.469 | 25.744 + 618 | 126.560 + 932 | 30.592 + 707 |
| đỉnh kích hoạt (node) | 1.474.560 B (stem) | 172.032 (stem) | 51.200 (b2_dw) | 64.512 (stem) |
| đầu vào | 737.280 B | 73.728 | 5.120 | 27.648 |
| số job slice | 39.540 | 3.984 | 1.900 | 1.206 |
| truy cập CSR [ƯL] | 5,23 triệu | 0,526 triệu | 0,352 triệu | 0,141 triệu |
| fps cận trên, slice, neural 50 MHz [ƯL] | 0,43 | 4,3 | 7,0 | 16 |
| bus / engine / CPU [ƯL] | 76 / 16 / 9 % | 77 / 16 / 7 % | 84 / 12 / 4 % | 77 / 18 / 6 % |
| CPU tự chạy cả mạng, 5 chu kỳ/MAC [ƯL] | 0,92 | 9,9 | 17,3 | 37,0 |
| chu kỳ/MAC để slice hòa CPU [ƯL] | 13,4 | 13,6 | 13,8 | 14,1 |
| nếu bus rảnh [ƯL] | 1,76 | 19,2 | 42,8 | 68,2 |
| không dùng lại trọng số giữa job [ƯL] | 0,23 | 2,33 | 4,13 | 8,51 |
| thêm 8 chu kỳ AHB phía lõi [ƯL] | 0,31 | 3,17 | 5,02 | 11,7 |
| neural 25 / 100 MHz [ƯL] | 0,26 / 0,61 | 2,6 / 6,3 | 4,2 / 10,1 | 9,5 / 23,3 |
| engine đầy đủ, chỉ conv, lý tưởng 50 MHz (ms) [ƯL] | 16,6 | 1,72 | 0,94 | 0,48 |

Phương pháp [ƯL]: `t_truy_cập = (12|13|15|17|28 chu kỳ AHB cho neural 100|80|67|50|25 MHz + chu kỳ thêm) / 50 MHz`; mỗi job `t = (từ SRC + từ kết quả + 3 ghi điều khiển + 2 đọc thăm dò) * t_truy_cập + chu kỳ_engine/f_neural + phần gom im2col của CPU vượt thời gian engine`; trọng số và tham số nạp một lần mỗi (g, c); phần CPU: DW 5 chu kỳ/MAC + 40 chu kỳ mỗi phần tử requant, ADD 90, LIF 60, upsample 2, mean 3, gom 4 chu kỳ/byte (CPU 800 MHz); head thô không tính requant trên CPU. Mọi hằng số nằm trong đầu ra của `estimate` và có thể ghi đè. Số job là số đếm chính xác của bản đồ slice (`slice_plan`): 39.540 / 3.984 / 1.900 / 1.206. Các số "lý tưởng" của engine đầy đủ là chu kỳ tối thiểu, CHƯA nhân hệ số slot 1,25–1,37 (`Specification.md:909-912`, đồ thị v1, không tính lại); chưa gồm ADD, upsample, DMA. Ở 50 MHz có 8 stage đóng băng với Fmax dưới 50 MHz (`Specification.md:981-982`; `STATUS_20261107.md:17`), nên số 50 MHz là lạc quan.

## 10. Câu hỏi mở cho HARDWARE

1. Q1 Đường cấp dữ liệu: DMA/AHB master, hub nguồn streaming, hay giữ CSR? `JOB_DESC[31:5]` mới là sơ khai, bố cục descriptor chưa có (`docs/Specification.md:1032`).
2. Q2 Trọng số (ROWS192 0,39 MB + tham số) nằm ở đâu và đọc thế nào (flash XIP: kích thước cửa sổ, băng thông; BSP tiền nhiệm trần 2 MiB, `link.ld:4-5`)? Kích hoạt (51.200 B đến 1.474.560 B) và state P4 (122.880 B) nằm đâu khi DLM 65.536 B, ILM có ghi được như dữ liệu không, DDR_H bị chặn?
3. Q3 Chia sẻ DDR3: UI nối 1:1 với VFB, không có trọng tài (`V2_ARCH.md:51`); sẽ thêm trọng tài (VFB + engine + CPU) hay chạy mô hình từ BSRAM? Băng thông được đảm bảo chưa đo (`Specification.md:940`).
4. Q4 Hợp đồng biến thể mảng: ảnh 100/80 MHz dùng `dot16_ns`/`requant_ar4_ns` chỉ hợp lệ khi không back-pressure; engine streaming cần stall thì dùng gì?
5. Q5 Depthwise: có lộ toán hạng kích hoạt từng PE 1536 bit của mảng đóng băng không? Nếu không, 10/5/4/5 lớp DW ở CPU.
6. Q6 Rút gọn dài hơn 64 phần tử (12 lớp coarse, OCR tới 640): mở rộng K hay thêm PSUM/cộng-vào?
7. Q7 Thông lượng bộ tuần tự: II = 1, xả kết quả chồng lấn, cửa sổ đệm đôi có nằm trong phạm vi không (hiện 3,4-12,7 MAC/chu kỳ trên 192)?
8. Q8 Độ trễ truy cập phía AE350 chưa đo (core -> EXTS, ghi posted, cache 0xE8xx); đo `mcycle` quanh N lần ghi SRC rồi báo lại để hiệu chỉnh `--extra-ahb-cycles`.
9. Q9 Tốc độ CPU: chu kỳ/MAC (vòng int8 C, dữ liệu DLM, trọng số flash), chu kỳ/phần tử requant; A25 có cache/SIMD không? So với điểm hòa vốn 13,4-14,1.
10. Q10 Khối nào tạo tensor S8 CHW (letterbox, bilinear nửa điểm ảnh, làm tròn chẵn) và crop ROI từ khung 1280x720 nằm ở VFB/DDR3? Bạn có muốn vector vàng cho đường RGB565 không?
11. Q11 Vẽ hộp/chữ biển số lên HDMI: không ai ghi được DDR3 ngoài VFB; OSD ở miền video_clk hay lớp thứ hai?
12. Q12 Op ngoài conv: ADD (cần mở rộng bộ điều khiển hay CPU), upsample, mean, LIF (repack bit S1; cách đưa cấu hình 368 B).
13. Q13 Nhịp engine cho demo: PRIMARY 8/8 ở ảnh V2. Ảnh V0 100 MHz có Fmax 102,2 MHz và biên setup +0,22 ns, nhưng MPW xấu nhất −0,539 ns (xung cao của `neural_clk`) chưa được phân tích (`RESULTS_V0.md:66`; `BRINGUP.md:18`). V2B 80 MHz chỉ đóng timing với biên mỏng, và biến thể 50 MHz `place_option 4` trượt (`RESULTS_V2.md:29`). Chọn nhịp nào cho demo, và phân tích MPW −0,539 ns trước khi dùng 100 MHz?
14. Q14 Ngữ nghĩa bền cửa sổ qua SOFT_RESET (§5.5c) và sửa tài liệu.
15. Q15 Xác nhận nội dung hàng DW/STEM/OCR bằng mô phỏng formatter.
16. Q16 Xác nhận LEGACY32 = `.hex32`, BULK256 = `.hex256` trên lõi `eits_weight_bank_core_guarded`.
17. Q17 Chính sách tràn S32: RTL quấn vòng và bật cờ, bộ thực thi từ chối; firmware xử lý cờ thế nào?
18. Q18 Lấp khoảng trống phủ biên: đồng ý bổ sung bộ ép biên (ví dụ giảm shift 4 trên đầu vào vàng của từng node)?
19. Q19 Ai định nghĩa bảng chương trình nhị phân cho firmware (sinh từ layer program)?
20. Q20 Dọn dẹp: `eits_engine_top.v:11` trỏ `docs/hardware/BringUp_V0.md` không có; chốt lỗi khi nộp job lỗi che lỗi chạy; đường IRQ `EXT_INT[0]` chưa chạy; `ENGINE_CSR_V0.md:20` nói chỉ NONSEQ SINGLE nhưng RTL nhận cả SEQ/burst.
21. Q21 Khi bundle đủ chuẩn thay `bundle_b11_v2` (B09/B11), tạo lại gói bằng công cụ (xác định).
22. Q22 Giữ hay bỏ accumulator (54 MB; `--no-acc`) và cần thêm độ rộng hex nào?
23. Q23 Giao thức lỗi: sau FAULT (IRQ_STATUS[1], STATUS[5]) job không có DONE. Firmware thoát vòng chờ thế nào (F_TIMEOUT 4096 chu kỳ hay bộ đếm riêng), đọc FAULT_INFO ra sao, và sau SOFT_RESET phải nạp lại những gì (RTL giữ BIAS/RQ/SRC/WEIGHT, xem Q14)?

## 11. Công cụ và kiểm gói

```
cd /Users/m1/Documents/EyeInTheSky_Next
PYTHONPATH=. .venv/bin/python -B -m software.public_data.hw_handoff build  --bundle <bundle_b11_v2> --out <thư mục mới>
PYTHONPATH=. .venv/bin/python -B -m software.public_data.hw_handoff verify --package <gói> [--bundle <bundle_b11_v2>]
PYTHONPATH=. .venv/bin/python -B -m software.public_data.hw_handoff hex    --in <tệp> --width-bits 256 [--offset B --nbytes B] [--out F]
PYTHONPATH=. .venv/bin/python -B -m software.public_data.hw_handoff estimate --bundle <bundle> [--neural-mhz 50] [--extra-ahb-cycles 0] [--c-mac 5]
```

`verify` đọc lại mọi hash, giải ngược ROWS192/PARAM_G12/LIF về tensor hợp đồng, chạy lại bộ thực thi từ `contract/` và so từng node, accumulator và state (cả chuỗi nóng), chạy lại mọi job slice bằng mô hình số học slice, tính lại ước lượng và kế hoạch arena. Thoát 0 khi đạt, 1 khi hỏng, 2 khi sai tham số. Gói này nặng khoảng 81 MB, 598 tệp (khoảng 27 MB nếu `--no-acc`).

## 12. Bảng nguồn

| Id | Nguồn | Nhãn |
|---|---|---|
| E01 | `hardware/fpga/soc/ENGINE_CSR_V0.md:25-47` (bản đồ CSR) | NÊU |
| E02 | `ENGINE_CSR_V0.md:45`; `rtl/eits_engine_top.v:269-281,299-312` (SRC, phát chung) | NÊU |
| E03 | `ENGINE_CSR_V0.md:46`; `eits_engine_top.v:128-134,282-294` (WEIGHT) | NÊU |
| E04 | `ENGINE_CSR_V0.md:49-65` (RESULT, số học) | NÊU |
| E05 | `ENGINE_CSR_V0.md:37,40` (N <= 8, K <= 4) | NÊU |
| E06 | `eits_engine_top.v:180-194,370-394` (cửa sổ không reset; `ENGINE_CSR_V0.md:68` nói khác) | NÊU |
| E07 | `ENGINE_CSR_V0.md:120` (548 chu kỳ N=8, K=4); công thức `4+N(48+5K)` | NÊU; ƯL |
| E08 | `ENGINE_CSR_V0.md:20,121`; 12/17 chu kỳ AHB mỗi từ | NÊU; ƯL |
| E09 | `eits_soc_top.v:133-138`; `eits_soc_top_v1.v:161-166`; `eits_soc_top_v2.v:206-211`; `V2_ARCH.md:37`; `STATUS_20261107.md:55` | NÊU |
| E10 | `firmware/target/ae350_smoke/bsp/ae350_soc.h:22-31`; `bsp/link.ld:4-5,18-23` | NÊU |
| E11 | `hardware/fpga/rtl/eits_weight_bank.v:16-26`; `docs/Specification.md:824` | NÊU |
| E12 | `eits_weight_bank.v:51-55`; `Specification.md:819` | NÊU |
| E13 | `eits_conv_tile_controller.v:263-266,287-294,310-346,549,603-605` | NÊU |
| E14 | `eits_weight_bank.v:19`; `eits_conv_tile_controller.v:263-266` | NÊU |
| E15 | `eits_dw_row_formatter.v:473-474`; `eits_stem_row_formatter.v:17-18`; `eits_ocr_chunk_formatter.v:16-17` | SUY |
| E16 | `eits_lif_serial_join.v:284-290,484-498` | NÊU |
| E17 | `eits_add_pair_controller.v:269-283` | NÊU |
| E18 | không có module upsample trong `hardware/fpga/rtl` | NÊU |
| E19 | `eits_mean96_service_frontend.v:3` | NÊU |
| E20 | `software/ml/integer_ops.py`; `Specification.md:836-845` | NÊU |
| E21 | `Specification.md:230-238` (kho) | NÊU |
| E22 | `STATUS_20261107.md:17,47`; `Specification.md:981-982` (nhịp) | NÊU |
| E23 | `STATUS_20261107.md:9,52-55,67` (chưa chạy board) | NÊU |
| E24 | `Specification.md:953-958` (chia HOST/engine/CPU) | NÊU |
| E25 | `Specification.md:909-912` (hệ số slot) | NÊU |
| E26 | `Specification.md:939-940`; `V2_ARCH.md:32,51` (DDR3) | NÊU |
