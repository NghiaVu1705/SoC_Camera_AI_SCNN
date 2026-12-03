# HANDOFF — phiên RTL/DV 09–10/11/2026 (DeepSeek)

## Lý do dừng

Phiên dừng theo §9.5 của `reports/rtl_spec_review_20261109/DEEPSEEK_RTL_PROMPT.md`
(gần hết context), **không** phải do bottleneck kỹ thuật hay thiếu tool/license.
Không có quyết định owner-only nào bị chặn trong các phase đã làm. RTL canonical,
`configs/**`, contract, `docs/Specification.md`, các file ghim SHA: **không sửa**.

- Log ngoài repo: `/tmp/eits_dv_20261109_231604/`
- Báo cáo: `reports/rtl_dv_20261109/` (`STATE.md`, `PHASE0..4.md`, `EVIDENCE.md`, file này)
- Tài liệu module: `hardware/fpga/doc/` (50 file)
- TB: `hardware/fpga/tb/` (15 thư mục module + `run_unit_tb.sh`)

## Trạng thái phase

| Phase | Trạng thái | Bằng chứng |
|---|---|---|
| 0 Gate + baseline | **PASS** | E01–E10: inventory 40/50/60; lint 25 gốc khớp review; 4 sim baseline PASS đúng số check; 8/8 SHA pin; spec SHA `474577…aee51`; gw_sh smoke rc=0; chọn `prim_sim.v` SHA `7db6e995…f85d` |
| 1 Review sâu + tài liệu | **PASS** | `PHASE1.md`; 7 module review từng chuyển trạng thái; 50 doc cơ học |
| 2 Lá số học | **PASS** | E11–E19; 9 TB, 0 lệch oracle; biên/tràn/65 khối/tiêm lỗi tag-valid |
| 3 Guard/transport/sở hữu | **PASS** | E20–E23; shim 3 ABI, guard, shared domain (lỗi khi ARMED), scan smoke |
| 4 Kho | **PARTIAL** | E24–E26: `source_pool` PASS; `weight_bank` GG0/GG1 PASS. **Chưa làm**: `lif_state_store`, `output_store`, `spike_store` TB |
| 5 Đường nguồn | **CHƯA** | — |
| 6 Bộ điều khiển | **CHƯA** | — |
| 7 Sửa GAP RTL | **CHƯA** | — |
| 8 RTL mới (P10) | **CHƯA** | Chưa viết `SPEC_PROPOSALS.md` mục P10 |
| 9 Tích hợp smoke | **CHƯA** | — |
| 10 Tài liệu gộp | **CHƯA** | — |
| 11 Hardware flow | **CHƯA** | Chưa chạy synthesis/P&R/STA/bitstream; điều kiện vào (Phase 9 + top đầy đủ) chưa đạt |

## TB đã có và cách chạy lại

```sh
cd /Users/m1/Documents/EyeInTheSky_Next
LOG=/tmp/eits_dv_$(date +%Y%m%d_%H%M%S)
for m in eits_requant_lane eits_lif_lane eits_dot16 eits_add_vector eits_mean_vector \
         eits_mac_pe eits_compute_array eits_lif_vector eits_numeric_boundary \
         eits_rq_transaction_shim eits_global_guard eits_shared_numeric_domain \
         eits_numeric_resource_scan eits_source_pool eits_weight_bank; do
  zsh hardware/fpga/tb/run_unit_tb.sh $m $LOG/tb/$m
done
```

`weight_bank` GG=0 chạy riêng (runner chưa hỗ trợ `-P`):

```sh
OUT=/tmp/eits_dv_.../tb/eits_weight_bank_gg0
iverilog -g2012 -Wall -Wno-timescale -s tb_eits_weight_bank -Ptb_eits_weight_bank.GG=0 \
  -o $OUT/tb.vvp hardware/fpga/tb/eits_weight_bank/tb_eits_weight_bank.v \
  hardware/fpga/rtl/eits_weight_bank.v hardware/fpga/rtl/eits_weight_bank_core_guarded.v \
  /Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE/simlib/gw5a/prim_sim.v
(cd $OUT && vvp -n tb.vvp)
```

Lưu ý mô hình primitive: phải có `GSR GSR (.GSRI(1'b1));` trong TB, nếu không
`pcea/pceb` của DPB/SP bị chặn và mọi đọc trả 0.

## Việc kế tiếp (thứ tự đề nghị)

1. **Phase 4b**: viết TB `eits_lif_state_store(_guarded)` (BEGIN cold/warm, 5760 vector,
   COMMIT, lỗi 1..5, GG0/GG1), `eits_output_store(_core)` (8 lệnh, 4 vùng, typed/raw,
   RETIRE), `eits_spike_store(_core)` (10 pha, 3840 từ, ánh xạ bit). Dùng `prim_sim.v`.
2. **Phase 5**: reader/STEM/DW/OCR core + wrapper, `source_hub(_guarded)`; kiểm BIND/START/
   DRAIN/RELEASE và ràng buộc một pool.
3. **Phase 6**: `conv_tile_controller`, `conv_parent_adapter`, `add_pair_controller`,
   `lif_serial_join`, cụm mean96; `lif_serial_join` cần 5760 retire và lưu ý reset async
   (Q5 vẫn owner-only nếu muốn sửa RTL).
4. **Phase 7**: chỉ sửa GAP không chạm 8 file ghim SHA/interface/contract; ứng viên:
   vòng `for` ledger `eits_mean96_authority_ledger.v:641` (Yosys), `cancel_valid` hub
   (`eits_source_hub.v:700-705`), R6/R7. Kế hoạch tối thiểu + diff + test trước khi sửa.
5. **Phase 8**: viết `SPEC_PROPOSALS.md` mục P10 (CSR/descriptor/DMA/top), rồi `varch` →
   `vdesign` → `vfill` → `vtestgen` → `vtestrun`. Đây là khối lượng lớn nhất còn lại.
6. **Phase 9–11**: chỉ có nghĩa khi có top engine đầy đủ; Phase 11 cần SDC/CST cho top đó.
   G1 canonical sẽ **không** đạt nếu chỉ chạy OOC từng khối; ghi FAIL/OPEN nếu vậy.

## Quyết định đang chờ owner

- **Q5**: có sửa reset bất đồng bộ `eits_lif_serial_join` không (hiện là ràng buộc tích hợp).
- **Q6**: nguồn bằng chứng lịch sử cho ledger mean96 (hiện fail-closed).
- **O02**: promote biến thể timing `soc/rtl_variants/` vào canonical.
- **P10**: review văn bản cuối trong `FINAL.md` khi có.
- **Mô hình DPB/SP**: xác nhận điều khoản license `prim_sim.v` cho mục đích mô phỏng này
  (đã dùng cục bộ, không chép vào repo); nếu không được, cần mô hình hành vi owner duyệt.

## Ghi chú kỹ thuật đã phát hiện

- `eits_numeric_resource_scan`: capture khi con đang reset cho 3337/5534 bit unknown;
  cơ chế dịch/commit chạy đúng, nhưng không thể dùng scan-out làm payload xác định khi
  chưa có trạng thái con xác định.
- `eits_rq_transaction_shim`: credits quan sát tối đa 5 với mô hình RQ 5 tầng + FIFO 2
  (≤ 7 theo thiết kế); FIFO không vượt 2. Mã lỗi 1–6 đã kích hoạt được.
- `eits_shared_numeric_domain`: `owner_obs_W` là xung tổ hợp bị `private_run` chặn ngay sau
  khi sticky bật; check đúng là `owner_obs_local_sticky` (đã sửa TB).
- 50 doc module được sinh cơ học từ khai báo RTL; phần chức năng/FSM cần review tay thêm
  ở Phase 10 nếu muốn đạt chất lượng `vexplain` đầy đủ.

---

# CẬP NHẬT PHIÊN 2 — 10/11/2026 (07:43–09:00, DeepSeek)

## Đã hoàn tất trong phiên 2

| Phase | Trạng thái | Bằng chứng |
|---|---|---|
| 4b | **PASS** | E27–E33: `lif_state_store` GG0/GG1/legacy, `output_store` GG0/GG1, `spike_store` GG0/GG1 |
| 5 | **PASS** | E34–E38: reader, STEM (bit-exact 27 tap), DW, OCR, source_hub dense session + mã lỗi 1–6 |
| 6 | **CHƯA** | Không có TB controller nào; xem `PHASE6.md` |
| 7 | **PARTIAL** | E39: sửa 2 vòng `for` `eits_mean96_authority_ledger.v` (Yosys 0 problems); R6/R7/Q5 chưa chạm |

Log phiên 2: `/tmp/eits_dv_20261110_074336/`. Báo cáo mới: `PHASE5.md`, `PHASE6.md`, `PHASE7.md`,
EVIDENCE E27–E39c. Không sửa 8 file ghim SHA (8/8 MATCH), không sửa spec/contract/config.

## Lý do dừng

Gần hết context (§9.5), **không** phải bottleneck kỹ thuật: mọi TB đã chạy PASS, Yosys/iverilog
đều rc 0. Không có quyết định owner-only mới nào bị chặn.

## Việc kế tiếp (thứ tự)

1. **Phase 6**: dựng helper pack/unpack record 3312/285/2549/1962 bit, TB stub cho 7 controller
   (xem `PHASE6.md`), gồm 5760 retire cho `lif_serial_join` (Q5 vẫn owner-only).
2. **Phase 7**: R6 `cancel_valid` hub cần owner xác nhận có phải GAP; R7 MEAN2 thuộc Phase 8.
3. **Phase 8**: P10 top engine/CSR/descriptor/DMA; chưa viết mục P10 trong `SPEC_PROPOSALS.md`.
4. **Phase 9–11**: chỉ có nghĩa sau Phase 8; Phase 10 phải điền đủ Description 50 doc trước FINAL.
   Phase 11 cần SDC/CST cho top whole-chip; G1 canonical chỉ tính whole-chip route + setup/hold @100 MHz.

## Lệnh chạy lại nhanh (Phase 4b + 5)

```sh
cd /Users/m1/Documents/EyeInTheSky_Next
LOG=/tmp/eits_dv_$(date +%Y%m%d_%H%M%S)
for m in eits_lif_state_store eits_output_store eits_spike_store \
         eits_source_vector_reader eits_stem_row_formatter eits_dw_row_formatter \
         eits_ocr_chunk_formatter eits_source_hub; do
  zsh hardware/fpga/tb/run_unit_tb.sh $m $LOG/tb/$m
done
TB_PDEFS="-Ptb_eits_lif_state_store.GG=1" zsh hardware/fpga/tb/run_unit_tb.sh eits_lif_state_store $LOG/tb/lif_gg1
TB_PDEFS="-Ptb_eits_lif_state_store.LEGACY=1" zsh hardware/fpga/tb/run_unit_tb.sh eits_lif_state_store $LOG/tb/lif_legacy
TB_PDEFS="-Ptb_eits_output_store.GG=1" zsh hardware/fpga/tb/run_unit_tb.sh eits_output_store $LOG/tb/ost_gg1
TB_PDEFS="-Ptb_eits_spike_store.GG=1" zsh hardware/fpga/tb/run_unit_tb.sh eits_spike_store $LOG/tb/spk_gg1
```

---

# CẬP NHẬT PHIÊN 3 — 10/11/2026 09:00+ (DeepSeek)

## Đã thêm trong phiên 3

- **Phase 6 PARTIAL**: TB `eits_mean96_authority_ledger` — PASS 21 check, evidence **E40**.
  Kiểm: `history_unknown=1`, `contribution_valid=0`, `quarantine_mask=11` sau cold reset;
  reserve packet 0 → `local_W=1` + `kill_request=1` + diagnostic + `failed=1`;
  `guard_failed` chặn `reserve_ready`; `guard_kill` chốt F/sticky; cold reset xóa F.
  Runner đã thêm closure `eits_mean96_authority_ledger`.
- **Phase 7**: ledger đã có TB fail-closed (yêu cầu của mục Phase 7); R6 coi là fail-closed
  có chủ đích, không sửa; R7 để Phase 8; Q5 không chạm.

## Vẫn còn (Phase 6 chưa PASS)

- `eits_conv_tile_controller` (18 pha, cmd 3312 bit)
- `eits_conv_parent_adapter` (4 pha, proof 2549 bit)
- `eits_add_pair_controller` (7 slot, config 1962 bit)
- `eits_lif_serial_join` (7 pha, 5 phía, **5760 retire**) — Q5 owner-only
- `eits_mean96_service_frontend` (15 pha, 432/288/96)
- `eits_mean96_adapter` (10 stage, reply type 0..3)

## Lý do dừng phiên 3

Gần hết context (§9.5); không phải bottleneck kỹ thuật. Không có FINAL.md, Phase 8–11
chưa làm, 3.553 port Description vẫn “—”. Phiên sau dán lại master prompt, đọc HANDOFF này
và bắt đầu bằng helper pack/unpack record + TB `eits_conv_parent_adapter` hoặc
`eits_add_pair_controller`, sau đó `lif_serial_join` 5760, `mean96*`, cuối cùng
`conv_tile_controller`.

# CẬP NHẬT 10/11 — Quyết định Q5 sau audit (không phải phiên DeepSeek)

Các dòng cũ ở trên ("Q5 vẫn owner-only", "Q5 không chạm", "Quyết định đang chờ owner: Q5") là lịch sử và được giữ nguyên; chúng đã lỗi thời so với cây repo.

- **Q5 = APPROVED, nhánh A (giữ reset đồng bộ `eits_lif_serial_join`)**, quyết định của Chủ dự án 10/11/2026, duyệt hồi tố. Chi tiết, lý do và điều kiện đóng: `PHASE7.md` mục "Correction 10/11 — Q5 approved after review" và `reports/rtl_spec_review_20261109/MASTER_STATUS.md` §5.
- Q5 **chờ TB + CDC/RDC**: TB `eits_lif_serial_join` (5 phía, 5760 retire, backpressure, reset giữa giao dịch, `rst_n` đồng bộ) + CDC/RDC đang được làm bởi phiên Opencode; evidence E41+ ở `reports/rtl_spec_review_20261109/EVIDENCE.md`. Mục "Vẫn còn (Phase 6 chưa PASS)" vẫn đúng cho tới khi TB đó PASS.
- R6 `cancel_valid` vẫn fail-closed/open item, không gộp vào Q5. Phase 7 vẫn PARTIAL.
- Hồ sơ đợt 2 (spec C3, RTL Q5): `MASTER_STATUS.md`, `EVIDENCE.md` E30–E40 `[ĐO-LS]` (backfill, không phải PASS mới), `evidence_master_20261110/`.
- Phần cứng: `HARD_RULES.md` mục "Cập nhật 09/11/2026" vẫn là phạm vi hiện hành; flash/board/soak cần chỉ thị riêng. Chưa commit (chờ bản lưu ngoài ổ đĩa).

## Closure Q5 (10/11, sau TB + CDC/RDC)

- Q5 **đóng theo nhánh A**: TB `eits_lif_serial_join` PASS (GG=0/GG=1, 11.368.440 check), 20/20 mutant bị bắt, CDC/RDC sạch, hồi quy 31/31. Chi tiết `Q5_TB_CDC_RDC.md`; evidence E41–E47; log `evidence_q5_tb_20261110/`. Fallback B không kích hoạt.
- Mục "Vẫn còn (Phase 6 chưa PASS)" ở trên: `eits_lif_serial_join` **đã có TB**; còn 5 controller (`conv_tile_controller`, `conv_parent_adapter`, `add_pair_controller`, `mean96_service_frontend`, `mean96_adapter`).
- Việc kế tiếp cho phiên sau: dùng lại khung TB (mô hình owner độc lập, bất biến mỗi chu kỳ, mutation) cho 5 controller còn lại. R6 `cancel_valid` vẫn open; Phase 7 vẫn PARTIAL.
