# PHASE 1 — Review sâu + tài liệu module

## Review từng chuyển trạng thái 7 module còn thiếu

| Module | Mã hóa / chuyển trạng thái | Đối chiếu spec | Kết luận |
|---|---|---|---|
| `eits_output_store_core` | BANK 4 trạng thái `:170-171`, REGION 12 trạng thái `:172-174`, lệnh 0..7 `:176-178`; BANK_BIND→BIND_WAIT `:971`, reply→ACTIVE `:1002`; TILE_CLAIM→CLAIM_WAIT→FILL; SEAL→SEAL_WAIT `:984`, reply→DRAIN `:1003`; RETIRE chỉ nhận ở WAIT_DDR `:388`, chứng nhận `backend_done/backend_error/useful_bytes` `:389-390`, accept→RETIRED `:987`; RELEASE→RELEASE_WAIT→FREE `:1005-1012` | A5.2, A6.8 | Khớp; không thấy lệch |
| `eits_conv_tile_controller` | 18 pha `:176-182`, profile DENSE/DW/STEM/OCR `:183`; chuỗi chuyển `:923-955`; RQ≤7 `:756-761` | A5.3 | Khớp |
| `eits_conv_parent_adapter` | 4 pha `:86`; arm→ARMED `:721`, command→ACTIVE `:723`, done→RETENTION `:748`, release→EMPTY `:750`; PLAN chỉ DENSE `:726-731`; T·K≤1024 `:470` | A5.10 | Khớp |
| `eits_add_pair_controller` | 5 pha `:126-127`; chuyển `:778-822`; 7 slot ring 3 bit `:143-147`; RQ kind A=1/B=2 `:445,551` | A5.11 | Khớp |
| `eits_mean96_service_frontend` | 15 pha `:181-185`; chuyển `:558-603`; bảng nhóm `:250-258`, double-sample `:261` | A5.12 | Khớp bảng nhóm |
| `eits_mean96_adapter` | 10 stage S_BEGIN..S_RESULT `:96-98`; chuyển theo reply type 0..3 `:790-834` | A5.12, review F-12 | Khớp |
| `eits_mean96_authority_ledger` | 9 pha `:89-91` + 8 pha đầu `:92-94`; chuyển `:1165-1302`; fail-closed: `history_q<=1` chỉ ở cold reset `:1049`, `history_unknown=history_q` `:523`, `quarantine_mask=history_q?2'b11:quarantine_q` `:524`, `contribution_valid` `:493-494` ⇒ luôn 0 | A8.2, R2/Q6 | Khớp; xác nhận fail-closed |

Không thấy lệch số học hay mã hóa trạng thái. Các nuance đã ghi trong `REVIEW.md` (P02–P12)
vẫn chờ test; phase này không sửa RTL.

## Tài liệu module

Sinh 50 tài liệu `hardware/fpga/doc/<module>.md` từ khai báo RTL (cổng/tham số nguyên văn)
theo `ModuleDocContract` §1–§11; phần chức năng lấy từ header RTL, phần FSM liệt kê
localparam trích từ mã. Script sinh: `/tmp/eits_dv_20261109_231604/tools/gen_docs.py`.
Đây là tài liệu cơ học có kiểm chứng cổng; phần "review từng chuyển trạng thái" ở bảng trên
bổ sung cho 7 module lớn. Không ghi đè tài liệu lịch sử (thư mục `doc/` trước đó trống).

## Kết luận

Checkpoint Phase 1 **PASS**: không sửa RTL; mọi lệch (nếu có) nêu `file:line`; tài liệu 50 module
đã hiện diện.
