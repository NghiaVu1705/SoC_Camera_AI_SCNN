# weights — trọng số 4 model INT8

Bản sao từ `hw_handoff_v1/weights` (nguồn ngoài repo:
`~/Documents/EITS-train-public-20261101/int8_20261107/hw_handoff_v1/weights/`).

| Model | ROWS192 | PARAM_G12 | LIF |
|---|---|---|---|
| coarse | `coarse.rows192.{bin,hex32,hex256}` | `coarse.params_g12.{bin,hex32}` | `coarse.lif_cfg2944.{bin,hex2944}` |
| helmet | `helmet.rows192.{bin,hex32,hex256}` | `helmet.params_g12.{bin,hex32}` | — |
| plate | `plate.rows192.{bin,hex32,hex256}` | `plate.params_g12.{bin,hex32}` | — |
| ocr | `ocr.rows192.{bin,hex32,hex256}` | `ocr.params_g12.{bin,hex32}` | — |

- `*.rows192.bin` — hàng 192 B, đúng bố cục `eits_weight_bank` (A6.7).
- `*.rows192.hex32` — LEGACY32, dùng `$readmemh`.
- `*.rows192.hex256` — BULK256.
- `*.params_g12.*` — bias S32, M U24, shift U6 theo nhóm 12 làn.
- `coarse.lif_cfg2944.*` — cấu hình 2944 bit cho `eits_lif_serial_join`.
- `weights_manifest.json` — offset/byte/SHA-256 từng lớp, ánh xạ ngược.
- `SHA256SUMS.txt` — SHA-256 của 23 tệp trong thư mục này.

**Trạng thái:** `scope = CANDIDATE_UNQUALIFIED`, `production_export = false`,
`B09 = HOLD`, `B11 = OPEN`. Đây là trọng số dev INT8, không phải bản production;
chưa chạy trên board. Bitstream hiện tại chỉ có một lát engine V0.9, firmware
`eits_smoke_v2.bin` là smoke test — chưa chạy model AI end-to-end. Xem
`../src/model/README.md` §5 để biết phần còn thiếu.
