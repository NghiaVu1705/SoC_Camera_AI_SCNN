# PHASE 7 — Sửa GAP RTL (một phần)

## Đã sửa: vòng `for` của ledger mean96 (R3)

**File:** `hardware/fpga/rtl/eits_mean96_authority_ledger.v` (không thuộc 8 file ghim SHA).

**Vấn đề (REVIEW §5, R3):** Yosys không elaborate được dòng 641:
`for(w_j=0;w_j<10;w_j={28'd0,index4(w_j+1)})` → `ERROR: Right hand side of 3rd expression
of procedural for-loop is not constant (AST_CONCAT)!`

**Thay đổi tối thiểu (behavior-equivalent cho dải 0..9 và 0..5):**

```diff
-        for(w_j=0;w_j<10;w_j={28'd0,index4(w_j+1)}) begin
+        for(w_j=0;w_j<10;w_j=w_j+1) begin
...
-        for(w_j=0;w_j<6;w_j={28'd0,index4(w_j+1)}) begin
+        for(w_j=0;w_j<6;w_j=w_j+1) begin
```

`w_j` là `integer`; hai dạng tăng cho cùng dãy giá trị 0..9 và 0..5 (vì `index4(x)=x` với x≤10),
nên không đổi hành vi mô phỏng. Không đổi cổng, tham số, contract, gate hay interface.

## Kiểm chứng

| Kiểm | Lệnh | Kết quả | Evidence |
|---|---|---|---|
| Yosys elaborate + check | `yosys -p 'read_verilog -sv hardware/fpga/rtl/eits_mean96_authority_ledger.v; hierarchy -check; check'` | `Found and reported 0 problems`; rc 0; 75 s | E39 |
| iverilog compile | `iverilog -g2012 -Wall -Wno-timescale -tnull hardware/fpga/rtl/eits_mean96_authority_ledger.v` | rc 0, chỉ warning `@*` quen thuộc | E39 |
| Verilator lint | `verilator --lint-only -Wall --top-module eits_mean96_authority_ledger …` | 33 warning, đúng bằng baseline review §5; không thêm warning mới | E39 |
| TB bị ảnh hưởng | `zsh hardware/fpga/tb/run_unit_tb.sh eits_mean96_authority_ledger …` | PASS 21 check (fail-closed, cold reset, guard F/K); E40 | E40 |
| 8 file ghim SHA | kiểm lại `configs/dev/scnn_numeric_packages_v1.json` | 8/8 MATCH; ledger không nằm trong danh sách ghim | E39 |

## R6/R7/Q5

- R6 `cancel_valid` hub: chủ đích fail-closed; không sửa; open item. Nếu cần đường cancel → P10/Phase 8.
- R7 MEAN2: Phase 8.
- Q5: owner-only, không chạm.

## Chưa sửa (cần owner hoặc phase sau)

- R6 `cancel_valid` của hub luôn gây fault dính: chưa rõ đây là hành vi có chủ đích hay GAP;
  không sửa khi chưa có quyết định owner.
- R7 frontend MEAN2/height-mean cho OCR: cần RTL mới (Phase 8).
- Q5 reset bất đồng bộ `eits_lif_serial_join`: owner-only, không sửa.

## Correction 10/11 — Q5 approved after review

Các câu "Q5: owner-only, không chạm" (mục R6/R7/Q5) và "Q5 reset bất đồng bộ `eits_lif_serial_join`: owner-only, không sửa" (mục Chưa sửa) ở trên đúng tại thời điểm viết (file này sửa lần cuối 08:19 ngày 10/11) và được **giữ nguyên để bảo toàn lịch sử**. Chúng không còn đúng với cây repo:

- 10/11 08:30:05 `hardware/fpga/rtl/eits_lif_serial_join.v` được đổi từ `always @(posedge clk or negedge rst_n)` sang `always @(posedge clk)` (+2 dòng comment), cùng spec dòng 345 và 541 và `hardware/fpga/doc/eits_lif_serial_join.md` §5. Việc này do phiên master (không phải DeepSeek) thực hiện sau khi file này được viết. Bằng chứng backfill: `reports/rtl_spec_review_20261109/MASTER_STATUS.md`, `EVIDENCE.md` E30–E40 `[ĐO-LS]`.
- **Quyết định của Chủ dự án 10/11/2026 (sau audit `reports/audit_20261110/`): Q5 = nhánh A, giữ reset đồng bộ.** Q5 chuyển từ *owner-only* sang **APPROVED (duyệt hồi tố), chờ TB + CDC/RDC**. Lý do: (1) spec A5 đã ghi sync reset, giữ A không phải sửa spec đóng băng, còn B phải revert dòng 345/541; (2) khối thuộc một miền clock, sync reset nhất quán với toàn bộ RTL, tránh recovery/removal và dễ STA hơn; (3) Phase 6 vốn cần TB `lif_serial_join` 5760 retire, làm TB cho A tận dụng đúng việc sắp làm; (4) thay đổi chỉ ở danh sách nhạy, đầu ra đã bị `rst_n` chặn qua `private_run`/`fault`, rủi ro thấp.
- **Điều kiện đóng Q5**: (a) ghi quyết định (mục này); (b) TB `eits_lif_serial_join`: 5 phía, 5760 retire, backpressure, reset giữa giao dịch, kiểm `rst_n` đồng bộ, chạy lint/Verilator/iverilog/Yosys, evidence E41+; (c) CDC/RDC: kiểm `rst_n` dùng như logic (`fault = rst_n && effective_kill`), không có đường async, ghi waiver/constraint nếu cần; (d) nếu TB hoặc CDC fail thì fallback nhánh B (revert RTL + spec dòng 345/541 + doc §5).
- **Phase 7 vẫn PARTIAL**: phần Q5 là APPROVED chưa đóng; R6 `cancel_valid` vẫn fail-closed/open item và **không gộp vào Q5**; R7 MEAN2 thuộc Phase 8; screen hub `eits_source_hub_guarded_screen` còn 36 `PINMISSING` (audit C2d).
- Không sửa spec/RTL trong quyết định này (đã ở trạng thái sync). Ghi bởi agent theo chỉ đạo của Chủ dự án trong phiên Opencode ngày 10/11; chỉ thị nguyên văn nằm trong lịch sử phiên, không có tệp riêng.

### Closure Q5 (10/11, sau TB + CDC/RDC)

Điều kiện (b) và (c) của nhánh A đã đạt (`[ĐO]`, evidence `reports/rtl_spec_review_20261109/EVIDENCE.md` E41–E47, phân tích `Q5_TB_CDC_RDC.md`): TB `eits_lif_serial_join` PASS 11.368.440 check (GG=0 và GG=1; 4 phiên × 5.760 retire, backpressure có seed, glitch `rst_n`, reset ở IDLE và mọi pha 1–6, mã chẩn đoán 1–10, ca `candidate_ready != ready`); RTL async cũ và 19 mutant: 20/20 bị bắt, 0 sống; lint/Verilator/iverilog/Yosys sạch; CDC/RDC: 24 `$dff`, 0 `$adff`, một clock, `rst_n` không chạm CLK/async, 36 output chặn tổ hợp bằng `rst_n` (waiver + constraint trong tài liệu); hồi quy 31/31 (29 lượt cũ vẫn 880.678 check). **Q5 đóng theo nhánh A; fallback B không kích hoạt.** Phase 7 tổng thể vẫn **PARTIAL**: R6 `cancel_valid` fail-closed/open item (không gộp), R7 Phase 8, screen hub 36 `PINMISSING`.
