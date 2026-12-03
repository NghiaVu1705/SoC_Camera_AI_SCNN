# PHASE 2 — TB đơn vị lá số học

| Module | TB | Kết quả | Phủ |
|---|---|---|---|
| `eits_requant_lane` | `hardware/fpga/tb/eits_requant_lane/` | PASS 24031 check | Oracle `requant_scalar_reference.py`, 24k vector + biên, shift 0..63, S32/U24, scaled32, backpressure |
| `eits_lif_lane` | `hardware/fpga/tb/eits_lif_lane/` | PASS 24121 check | Oracle `lif_scalar_reference.py`, 24k vector + biên, ngưỡng 0/bit15, S16 clip, backpressure |
| `eits_dot16` | `hardware/fpga/tb/eits_dot16/` | PASS 5010 check | 16 tích S8, latency 5, stall, thanh thông |
| `eits_add_vector` | `hardware/fpga/tb/eits_add_vector/` | PASS 6006 check | Bảng A6.5, mask, error, saturated, stall |
| `eits_mean_vector` | `hardware/fpga/tb/eits_mean_vector/` | PASS 134 check | MEAN36/MEAN2, ví dụ A6.5, mã lỗi 1..5, guard F/K, credits, backpressure mẫu cuối |
| `eits_mac_pe` | `hardware/fpga/tb/eits_mac_pe/` | PASS 48 check | Chuỗi 1/2/7/65 khối, tràn S33, sequence, tag, ctx_ready |
| `eits_compute_array` | `hardware/fpga/tb/eits_compute_array/` | PASS 3 check (12 lane + 12 RQ) | MAC 2 khối, RQ A6.1, tiêm lỗi coherence bằng force |
| `eits_lif_vector` | `hardware/fpga/tb/eits_lif_vector/` | PASS 1201 check | 12 lane, oracle LIF, mã lỗi, tiêm lỗi tag bằng force |
| `eits_numeric_boundary` | `hardware/fpga/tb/eits_numeric_boundary/` | PASS 19 check | 4 kênh dot/PE/RQ/LIF |

Runner: `hardware/fpga/tb/run_unit_tb.sh <module> <outdir>`. Log ngoài repo.

Checkpoint **PASS**: 0 lệch oracle; biên S32/U24, shift 0..63, tràn, 65 khối, tiêm lỗi tag/valid
đã phủ. Xem `EVIDENCE.md` E11–E19.
