# Định dạng bundle INT8 `EITSB11` (07/11/2026) — cho firmware AE350 và bộ nạp bộ nhớ

Mã nguồn: `software/public_data/int8_bundle.py` (ghi/đọc/kiểm, bộ thực thi số nguyên), `software/public_data/quant_public.py`
(`bundle`, `verify`). Phạm vi: `CANDIDATE_UNQUALIFIED`, `production_export: false`, B09 HOLD, B11 OPEN.

## Tệp

| Tệp | Nội dung |
|---|---|
| `bundle.bin` | toàn bộ graph, tensor và metadata (little-endian), là bản để nạp |
| `bundle.hex` | cùng các byte đó, mỗi dòng một word 32 bit little-endian, 8 chữ số hex thường (`$readmemh`: dòng i = byte 4i…4i+3, byte 4i ở bit thấp) |
| `manifest.json` | bảng section, SHA-256 của từng section và từng tệp, phạm vi, gate |
| `golden_index.json`, `*.input.s8`, `*.<head>.s32`, `*.p4_state.s16` | vector vàng: đầu vào S8 CHW và head S32 / state S16 do bộ thực thi đọc từ chính bundle (mỗi khung khởi động lạnh) |

## `bundle.bin`

```
offset 0    header 64 B : "EITSB11\0" | u32 version=1 | u32 header_bytes=64 | u32 section_count | u32 table_offset=64
                          | u32 table_bytes | u32 total_bytes | 0 ... (đến byte 63)
offset 64   bảng section, 80 B mỗi mục: name[32] (ASCII, đệm 0) | u32 offset | u32 nbytes | u32 kind (0 JSON, 1 tensor)
                          | u32 align=64 | sha256[32] của byte section
            các section, mỗi section bắt đầu ở bội số 64, phần đệm là byte 0
```

Mỗi model khoá `K` có bốn section:

| Section | Nội dung |
|---|---|
| `K/graph.json` | JSON chuẩn tắc (khóa sắp xếp, không khoảng trắng, ASCII) của graph dev; SHA-256 của section = digest graph đã đăng ký |
| `K/index.json` | danh sách tensor: `name`, `layer`, `field`, `op`, `dtype`, `shape`, `offset` (trong `params.bin`), `nbytes`, `sha256` |
| `K/params.bin` | tensor theo thứ tự lớp của graph, trường xếp theo tên, mỗi tensor căn 16 B |
| `K/meta.json` | `scales` (giá trị thực của một mã cho từng tensor; head S32: một bước accumulator, theo kênh nếu `head_policy` = `per_channel`), `decode` (stride, ý nghĩa kênh, quy tắc giải mã, mã hoá box), `preprocessing`, `lane_masks` (12 lane), `provenance` (SHA trọng số FP32 nguồn, SHA state QAT, hiệu chuẩn, fine-tune) |

Kiểu tensor (hợp đồng Specification B1.2/B2.3): `weights` i1 OIHW, K theo (cin, kh, kw); `bias` <i4; `multipliers` <u4 (U24);
`shifts` u1 (0…55); ADD: `left/right_multipliers` <u4, `left/right_shifts` u1; LIF: `thresholds` <i2 (1…32767),
`current_multipliers` <u4, `current_shifts` u1. Head thô S32, zero point 0.

## Giải mã trên CPU

- Coarse (`perception_coarse_dev_a95`): giá trị thực kênh c = acc × unit[c]; objectness qua sigmoid ≥ ngưỡng do caller
  chọn, đỉnh 3×3, NMS IoU 0,5 theo loại; tâm = (col + dx)·stride, (row + dy)·stride; kích thước (mã hoá log, Hướng B)
  = stride·exp(clamp(v, −4, 6)). Stride 8 (lưới 48×80) cho xe, 4 (96×160) cho rider/head.
- Plate: ô arg-max objectness; góc k = (8·col + 4 + 8·dx_k, 8·row + 4 + 8·dy_k) trong khung 192×128, thứ tự TL TR BR BL.
- OCR, helmet: argmax trên S32 thô (một đơn vị chung cho cả head), hoà → chỉ số thấp nhất; OCR greedy CTC, blank 35.

## Kiểm

`python -B -m software.public_data.quant_public verify --bundle <dir> --model K=<qat dir> ... --built <public built>`:
đọc lại và kiểm mọi hash, tensor khớp bản export QAT, QAT float64 == bộ thực thi trên tensor của bundle (mọi node,
accumulator, head; coarse thêm chuỗi P4 nóng), vector vàng tái lập, `IntegerGraphModel` chính thức cho graph v1 (khi gate
đóng), kiểm điểm theo oracle `scripts/*_reference.py`.

Chưa có: bố cục bộ nhớ gốc của RTL (gói lane, BSRAM/DDR, thứ tự beat), lịch tile, driver nạp; phần cứng PARKED.

## Bổ sung tối 07/11 (sau audit, commit `fc0ddfdb`)

- Bố cục byte không đổi: bộ ghi mới dựng lại đúng `bundle_b11_v1` khi được đưa cùng meta.
- `meta.json` trong `bundle.bin` nay chỉ chứa nội dung (scale, metadata giải mã, preprocessing, hash của state nguồn và state QAT, luật hiệu chuẩn, `scales_source`). Thời gian, đường dẫn và định danh mã chuyển sang `manifest.json`. Bộ ghi từ chối khoá dành riêng, khoá thời gian và giá trị là đường dẫn tuyệt đối; danh sách này là best effort, xem `int8_bundle.is_host_path`.
- Bộ đọc chặt hơn: tên phải là ASCII in được, kết thúc bằng NUL và không trùng; `kind` cố định theo phần; thứ tự section và khoảng đệm phải chuẩn; JSON ở dạng chuẩn; chỉ mục tensor phải đủ, đúng thứ tự, đúng dtype, căn 16 B, đệm bằng 0; manifest được đối chiếu với các byte. Mọi vi phạm báo `BundleError`. Bộ đọc không áp guard meta của bộ ghi, nên v1 vẫn đọc được.
- Mô tả đầy đủ nằm trong docstring của `software/public_data/int8_bundle.py`. Bundle hiện hành là `bundle_b11_v2/`.
