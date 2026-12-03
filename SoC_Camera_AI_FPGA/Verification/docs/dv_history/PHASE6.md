# PHASE 6 — Bộ điều khiển (CHƯA THỰC HIỆN)

## Trạng thái: **PARTIAL** — mới có TB `eits_mean96_authority_ledger`; 6 module còn lại CHƯA.

Đã làm trong phiên này:

| Module | TB | Kết quả | Evidence |
|---|---|---|---|
| `eits_mean96_authority_ledger` | `hardware/fpga/tb/eits_mean96_authority_ledger/` | PASS 21 check: `history_unknown=1`, `contribution_valid=0`, `quarantine_mask=11` sau cold reset; packet reserve 0 → `local_W=1`, `kill_request=1`, diagnostic, `failed=1`; guard_failed/guard_kill chốt F | E40 |

Còn lại:

| Module | Cổng | Yêu cầu A5 | Ghi chú |
|---|---|---|---|
| `eits_conv_tile_controller` | 65/81 | A5.3 18 pha, profile DENSE/DW/STEM/OCR | cần dựng `cmd_config` 3312 bit hợp lệ + 285-bit plan + môi trường con (source/weight/numeric/MAC) |
| `eits_conv_parent_adapter` | 28/36 | A5.10 4 pha, PLAN chỉ DENSE | cần `setup_command` 3312 bit + `proof_record` 2549 bit khớp full identity |
| `eits_add_pair_controller` | 32/81 | A5.11 7 slot, 5 tag/cặp | cần `cmd_config` 1962 bit + source/RQ/output services |
| `eits_lif_serial_join` | 88/116 | A5.8 7 pha, 5760 retire nguyên tử, reset bất đồng bộ | cần 5 phía sub-protocol + 5760 vector; Q5 vẫn owner-only |
| `eits_mean96_service_frontend` | 46/58 | A5.12 15 pha, 432/288/96 | cần ctl/dense/mean/store + 96 kênh |
| `eits_mean96_adapter` | 39/42 | wrapper frontend | phụ thuộc frontend |
| `eits_mean96_authority_ledger` | 20/54 | A8.2 fail-closed | packet 2624 bit + nhiều opcode; có thể TB mức fail-closed trước |

## Điều kiện để tiếp tục

1. Dựng helper pack/unpack cho các record 3312/285/2549/1962 bit từ mô tả trường trong RTL
   (các dải bit đã có trong header và `cmd_config` decode).
2. Viết TB theo mô hình stub cho từng client (source/weight/numeric/MAC/output), kiểm trình tự pha
   và giá trị record, rồi mới chạy dữ liệu thật.
3. `lif_serial_join`: mô hình 5 phía + 5760 vector, hoặc tái sử dụng TB Phase 2–5 làm slave.

## Cập nhật 10/11 (phiên Opencode, sau audit): `eits_lif_serial_join` đã có TB

`eits_lif_serial_join` (7 pha, 5 phía, 5.760 retire) chuyển từ "chưa có TB" sang **PASS 11.368.440 check** (`hardware/fpga/tb/eits_lif_serial_join/`, evidence E41–E47, tài liệu `Q5_TB_CDC_RDC.md`). Phase 6 vẫn **PARTIAL, 2/7 controller có TB** (ledger mean96 + lif_serial_join); còn 5: `conv_tile_controller`, `conv_parent_adapter`, `add_pair_controller`, `mean96_service_frontend`, `mean96_adapter`. Giới hạn của TB (hằng địa chỉ chép từ RTL, mô hình băm cho số học) ghi ở `Q5_TB_CDC_RDC.md` §1.
