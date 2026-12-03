# STATE — phiên hoàn thiện RTL EyeInTheSky_Next (DeepSeek, 09/11/2026)

## Chỉ thị owner (trích nguyên văn)

> "Chủ dự án đã đồng ý ngày 09/11/2026 mở phần cứng cho phạm vi: hoàn thiện RTL engine
> + testbench + lint/sim + Gowin synthesis/P&R/STA/bitstream trên part
> GW5AST-LV138FPG676AC1/I0. Flash/board bring-up/soak vẫn cần chỉ thị riêng."

Nguồn: `HARD_RULES.md` mục "Cập nhật 09/11/2026 — phạm vi hoàn thiện RTL";
`reports/rtl_spec_review_20261109/REVIEW.md` §7. Flash/board/soak: **BLOCKED** tới chỉ thị mới.

## Trạng thái phiên

| Mục | Giá trị |
|---|---|
| Bắt đầu | 09/11/2026 23:16:04 (+07) |
| Phiên tiếp nối | 10/11/2026 07:43:36 (+07) |
| Phase hiện tại | 6 PARTIAL (1/7 TB: ledger); 7 PARTIAL; dừng theo §9.5 |
| Checkpoint Phase 0 | PASS (2026-11-09) — baseline trùng review, Gowin smoke PASS, 8/8 pin SHA |
| Thư mục log ngoài repo | phiên 1 `/tmp/eits_dv_20261109_231604/`; phiên 2 `/tmp/eits_dv_20261110_074336/` |
| Báo cáo | `reports/rtl_dv_20261109/` |
| Evidence ID mới nhất | E40 |
| Việc kế tiếp | Phase 6 (7 controller + TB), rồi Phase 8–11; xem HANDOFF.md |
| Quyết định đang chờ | không (P10 đã cho phép draft; Q5/pinned files owner-only nếu chạm). **[Cập nhật 10/11]** Q5 không còn owner-only: Chủ dự án chọn nhánh A (10/11); Q5 **ĐÃ ĐÓNG** sau TB 5760 retire + CDC/RDC (xem `PHASE7.md` Correction/Closure 10/11); pinned files vẫn owner-only |
| Mô hình DPB/SP | `gw5a/prim_sim.v` của GowinIDE, SHA-256 `7db6e9953af24f1233dbc8f58352a1673e91d01bb69656a16ae893a68089f85d`; header thư viện ghi 1.9.11, bản quyền Gowin "All rights reserved"; dùng cục bộ trong môi trường GowinIDE đã cài, không chép vào repo |

## Nhật ký phase

- Phase 1: PASS (7 module review + 50 doc). Phase 2: PASS (9 TB, 0 lệch oracle). Phase 3: PASS (4 TB).
- Phase 4 (10/11): PARTIAL — source_pool PASS, weight_bank GG0/GG1 PASS; 3 kho còn lại chưa có TB.
- Dừng theo §9.5; xem `HANDOFF.md`.
- Phase 5 (10/11): PASS — 5 TB đường nguồn; xem `PHASE5.md`, E34–E38.
- Phase 6 (10/11): PARTIAL — `eits_mean96_authority_ledger` PASS 21 check (E40); 6 controller còn lại chưa có TB. **[Cập nhật 10/11]** nay 2/7: `eits_lif_serial_join` đã có TB PASS (E41–E47); còn 5 controller.
- Phase 7 (10/11): PARTIAL — sửa 2 vòng `for` ledger mean96 (Yosys 0 problems); xem `PHASE7.md`, E39.
- Phase 4b (10/11): PASS — lif_state_store (GG0/GG1/legacy), output_store (GG0/GG1), spike_store (GG0/GG1); xem `PHASE4.md`, E27–E33.
- Q5 (10/11, sau audit): **APPROVED nhánh A và ĐÃ ĐÓNG** (TB `eits_lif_serial_join` PASS 11.368.440 check, 20/20 mutant bị bắt, CDC/RDC sạch, hồi quy 31/31; E41–E47); R6 `cancel_valid` vẫn open item, không gộp. Dòng "Phase 7 … Q5 không chạm" trong `PHASE7.md`/`HANDOFF.md` là lịch sử; xem mục Correction/CẬP NHẬT 10/11 trong hai file đó.
- Phase 0 (09/11): hoàn tất. Inventory 40/50/60 khớp; lint 25 gốc khớp E03; 4 sim baseline PASS đúng số check; 8/8 SHA pin MATCH; spec SHA `474577…aee51`; `gw_sh` smoke rc=0. Ghi `PHASE0.md`, `EVIDENCE.md` E01–E10.
