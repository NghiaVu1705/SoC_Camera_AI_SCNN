# PHASE 3 — Guard, transport, sở hữu

| Module | TB | Kết quả | Phủ |
|---|---|---|---|
| `eits_rq_transaction_shim` (legacy GG0 + guarded screen GG1) | `hardware/fpga/tb/eits_rq_transaction_shim/` | PASS 21 check | Context/request hợp lệ, credits ≤7, FIFO ≤2, mã lỗi 1–6, guard F/K, candidate dưới K, metadata/tag/payload |
| `eits_global_guard` | `hardware/fpga/tb/eits_global_guard/` | PASS 10 check | K tổ hợp, F đăng ký, ưu tiên parent > W > O > sticky, slot thấp, gating available/reference |
| `eits_shared_numeric_domain` | `hardware/fpga/tb/eits_shared_numeric_domain/` | PASS 9 check | ACQUIRE/RELEASE, lỗi khi ARMED (drop valid), ACQUIRE khi đang OWNED, sai MAC context, guard F đóng băng, MAC pass-through 2 khối |
| `eits_numeric_resource_scan` | `hardware/fpga/tb/eits_numeric_resource_scan/` | PASS 5536 check (smoke) | Dịch vào 7933 bit, commit, capture, dịch ra 5534 bit; scan_out=0 sau khi dịch hết; 3337 bit unknown từ trạng thái reset của con (ghi nhận) |

Checkpoint **PASS** theo nghĩa A6.6/F-K/A5.4/FIFO-credits đã kiểm; xem `EVIDENCE.md` E20–E23.
Ghi nhận: scan envelope không đảm bảo payload capture xác định khi con đang reset; đây là
thuộc tính của mô hình/ trạng thái reset, không phải lỗi cơ chế dịch.
