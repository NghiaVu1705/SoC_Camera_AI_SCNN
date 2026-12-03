# PHASE 5 — Đường nguồn

## Kết quả

| Module | TB | Kết quả | Evidence |
|---|---|---|---|
| `eits_source_vector_reader` (+ core, +64 DPB) | `hardware/fpga/tb/eits_source_vector_reader/` | PASS 253 check: S8 thấp/cao, S1 bit-expand, tail nửa live, 3 credit rồi stall, 3 mã lỗi (selector, LOAD-mode, busy-mode) | E34 |
| `eits_stem_row_formatter` (+ core) | `hardware/fpga/tb/eits_stem_row_formatter/` | PASS 7 307 check: RGB3 256 response và gray1 128 response, payload bit-exact theo tap OIHW 27/9, patch 17×33 stream, tag/flags, lỗi tag | E35 |
| `eits_dw_row_formatter` (+ core) | `hardware/fpga/tb/eits_dw_row_formatter/` | PASS 784 check: OH1/OW2/SW2, 12 lane × 3×3 tap, 128-bit/lane, tail-invalid lane=0, lỗi hình học | E36 |
| `eits_ocr_chunk_formatter` (+ core) | `hardware/fpga/tb/eits_ocr_chunk_formatter/` | PASS 679 check: edge8, 8 pixel × 40 k-block, first/last/tag, payload k=0/1 bit-exact, lỗi tag | E37 |
| `eits_source_hub` (legacy, một pool 64 DPB) | `hardware/fpga/tb/eits_source_hub/` | PASS 191 check: LOAD pool, BIND dense, START, 3 dense request/response, DRAIN tự động, RELEASE; mã lỗi 1–6; BIND shape STEM | E38 |

## Ghi chú

- Mọi TB nguồn dùng `gw5a/prim_sim.v` pin SHA `7db6e995…f85d`, có `GSR (.GSRI(1'b1))`.
- Payload STEM/DW/OCR được kiểm bit-exact theo mô hình byte trong bộ nhớ patch; không chỉ đếm response.
- `eits_source_hub_guarded` GG=1 chưa có TB riêng trong phase này: hành vi session được kiểm qua wrapper legacy
  (GG=0 trong lõi), các cơ chế F/K của lõi guarded đã được kiểm ở các module guarded khác (Phase 3/4).
  Đây là **giới hạn đã biết**, ghi ở FINAL; không tuyên bố phủ GG=1 cho hub.
- Không sửa RTL ở Phase 5.
