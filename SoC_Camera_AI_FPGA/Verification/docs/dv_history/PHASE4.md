# PHASE 4 — Kho (một phần)

## Đã làm

| Module | TB | Kết quả | Evidence |
|---|---|---|---|
| `eits_source_pool` | `hardware/fpga/tb/eits_source_pool/` | PASS 9 check: 2 arena, ghi/đọc 1 chu kỳ, byte-enable 01/10/00, mode-known=0 vô hiệu | E24 |
| `eits_weight_bank_core_guarded` | `hardware/fpga/tb/eits_weight_bank/` | PASS GG=1 58 check / GG=0 57 check: LOAD 1 hàng x 48 từ, COMPUTE, READ, RELEASE; lỗi 2/4/5; ABORT; guard F | E25, E26 |

Mô hình primitive: `gw5a/prim_sim.v` (pin SHA `7db6e995…f85d`), cần một instance
`GSR GSR (.GSRI(1'b1))` trong TB vì mô hình tham chiếu `GSR.GSRO`.

## Chưa làm (chuyển HANDOFF)

- `eits_lif_state_store(_guarded)`: TB BEGIN cold/warm, 5760 vector, COMMIT, lỗi 1..5, GG0/GG1.
- `eits_output_store(_core)`: TB BANK_BIND/TILE_CLAIM/FILL/SEAL/DRAIN/RETIRE/RELEASE,
  typed/raw, chứng nhận RETIRE.
- `eits_spike_store(_core)`: TB CLAIM/FILL 3840 từ/SEAL/DRAIN/RETIRE/RELEASE, ánh xạ từ/bit.

## Ghi nhận kỹ thuật

- `prim_sim.v` yêu cầu `GSR.GSRO=1` để `pcea/pceb` hoạt động; nếu không, mọi CE bị chặn và
  mọi đọc trả 0 (đã gặp và sửa trong TB source_pool).
- Không sửa RTL ở phase này.

## Phase 4b — ba kho còn lại (10/11/2026)

| Module | TB | Kết quả | Evidence |
|---|---|---|---|
| `eits_lif_state_store` (legacy) + `eits_lif_state_store_guarded` GG=0/1 | `hardware/fpga/tb/eits_lif_state_store/` | PASS GG=0 230 869 check / GG=1 230 897 check / LEGACY 230 869 check: BEGIN cold/warm, 5760 vector × 3 frame, COMMIT, lỗi 1–5, ABORT/INVALIDATE, bad read/update, freeze F/K | E27, E28, E29 |
| `eits_output_store` 32×DPB GG=0/1 | `hardware/fpga/tb/eits_output_store/` | PASS GG=0 454 check / GG=1 468 check: 8 lệnh, 4 vùng, typed format 0/1, raw BE 01/10/11, RETIRE, mã lỗi 1–12 (gồm collision 12), credits ≤ 3 | E30, E31 |
| `eits_spike_store` 4×DPB GG=0/1 | `hardware/fpga/tb/eits_spike_store/` | PASS GG=0 55 803 check / GG=1 55 810 check: 5760 spike, 3840 từ flush/drain, ánh xạ `word=60·c+(p>>4)`, RETIRE 7680 B, mã lỗi 1–10 (9/10 bằng force có chủ đích), freeze F/K | E32, E33 |

Ghi chú:
- 9 (collision) và 10 (invariant) của spike store không có đường kích hoạt từ giao diện công khai
  (flush chỉ ở FILL, drain chỉ ở DRAIN); TB dùng `force` trên net/reg nội bộ để kiểm bộ phát hiện,
  ghi rõ đây là kiểm đường chẩn đoán, không phải kịch bản hợp lệ.
- Mọi lỗi dữ liệu đều làm `ready` công khai = 0 tại chu kỳ lỗi (RTL chặn hiệu ứng), trong khi
  validator vẫn chốt `sticky` + mã chẩn đoán; TB kiểm đúng hành vi này.
- Không sửa RTL ở Phase 4b. Runner được bổ sung closure 3 module + `TB_PDEFS` (chỉ tooling).
