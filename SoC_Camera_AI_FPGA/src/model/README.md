# src/model — model assets (weights at project root)

Bản sao từ gói bàn giao `hw_handoff_v1` của dự án (nguồn ngoài repo:
`~/Documents/EITS-train-public-20261101/int8_20261107/hw_handoff_v1/`). **Trọng số nằm ở
`SoC_Camera_AI_FPGA/weights/`** (cùng cấp với `src/`, `impl/`); thư mục này giữ layer
program, slice job, contract và manifest.

## 1. Trạng thái — đọc trước

- **Đã có model:** 4 model INT8 (coarse, helmet, plate, ocr) với trọng số, tham số
  requant, cấu hình LIF, layer program, contract, slice job CSR và manifest.
- **Chưa chạy AI end-to-end trên board:** bitstream hiện tại (`../board/eits_soc.fs`)
  là V2B 50 MHz, chỉ có **một lát engine V0.9**; chưa có top engine đầy đủ
  (graph sequencer, CSR/descriptor, scheduler, DMA, preprocess, output drain) và
  firmware AI. `../board/eits_smoke_v2.bin` là firmware **smoke test**, không phải
  firmware chạy model.
- **Chất lượng:** manifest ghi `scope = CANDIDATE_UNQUALIFIED`,
  `production_export = false`, `B09 = HOLD`, `B11 = OPEN`. Đây là trọng số dev để
  dựng/kiểm RTL, không phải bản production và chưa được đo chất lượng trên board.
- **Bản quyền/upload:** không upload media/annotation; các tệp ở đây là trọng số và
  metadata kỹ thuật.

## 2. Nội dung

| Thư mục/tệp | Số tệp | Kích thước | Vai trò |
|---|---:|---:|---|
| `../weights/` | 23 | 2,4 MB | trọng số ROWS192, `params_g12`, `lif_cfg2944`, manifest (ở gốc dự án) |
| `layer_programs/` | 4 | 476 KB | `layer_program_{coarse,helmet,plate,ocr}.json` — graph + `executes_on` |
| `slice_jobs/` | 149 | 2,1 MB | 148 chuỗi CSR tự chứa + manifest, cho lát engine V0.9 |
| `contract/` | 16 | 556 KB | bản sao byte-exact các section của `bundle.bin` (graph/index/meta/params) |
| `manifest.json` | 1 | 128 KB | manifest tổng của gói handoff |
| `README_HANDOFF_VI.md` | 1 | 40 KB | hướng dẫn gốc của gói handoff |
| `golden_manifest.json` | 1 | 140 KB | chỉ mục golden; dữ liệu golden đầy đủ (74 MB) ở nguồn ngoài repo |

Nguồn bundle: `bundle_b11_v2`, `bundle.bin` 539.968 B, SHA-256
`208f1d9dc4cdb38a19ff0aff665d601c5fb1b302f41909dadf94baee3fbc1f42`.

## 3. Định dạng dùng trực tiếp với RTL

- `../weights/<model>.rows192.bin` — hàng 192 B, đúng bố cục `eits_weight_bank` (A6.7).
- `../weights/<model>.rows192.hex32` — LEGACY32, dùng `$readmemh` cho cửa sổ weight.
- `../weights/<model>.rows192.hex256` — BULK256 (beat 256 bit).
- `../weights/<model>.params_g12.bin/.hex32` — bias S32, M U24, shift U6 theo nhóm 12 làn.
- `../weights/coarse.lif_cfg2944.bin/.hex2944` — cấu hình 2944 bit cho
  `eits_lif_serial_join` (`cfg_values`).
- `../weights/weights_manifest.json` — offset/byte/SHA-256 từng lớp, ánh xạ ngược ra tensor.

## 4. Dùng trong mô phỏng

```verilog
// ví dụ: nạp weight bank bằng LEGACY32
reg [31:0] wimg [0:195456/4-1];
initial $readmemh("../weights/coarse.rows192.hex32", wimg);
```

- Với `eits_weight_bank`: dùng `.hex32` (LEGACY32) hoặc `.hex256` (BULK256); offset
  từng lớp lấy từ `weights_manifest.json`.
- Với `eits_lif_serial_join`: nạp `coarse.lif_cfg2944.hex2944` vào `cfg_values`.
- Với `slice_jobs/`: mỗi tệp là chuỗi `W <offset> <value>`, `WAIT`, `E <offset> <value>`
  để lái CSR `0xE800_0000`; đây là cách chạy một node trên lát engine V0.9 nếu có
  firmware/driver phù hợp.

## 5. Còn thiếu để chạy AI trên board

1. **RTL top P10:** CSR/descriptor, graph sequencer đọc layer program, scheduler,
   DMA/capture/preprocess, output drain, tích hợp đầy đủ kho + LIF.
2. **Firmware AI:** driver nạp layer program/weights, cấp job, chờ DONE/FAULT, đọc
   head, decode/NMS/tracker; hiện chỉ có `eits_smoke_v2.bin` (self-test).
3. **Chất lượng/B11:** model dev chưa qualified; B11 OPEN.
4. **Board:** chưa flash/board bring-up/soak; cần chỉ thị riêng.

Vì vậy: **model đã có trong dự án**, nhưng để "chạy được AI" cần thêm RTL/firmware ở
trên. Không có model thì không thể làm; nay model đã sẵn sàng cho bước đó.
