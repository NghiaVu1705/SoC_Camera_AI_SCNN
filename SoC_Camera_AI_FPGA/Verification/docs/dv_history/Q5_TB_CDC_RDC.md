# Q5 — TB `eits_lif_serial_join` + CDC/RDC (10/11/2026)

Quyết định: Q5 = nhánh A (giữ reset đồng bộ), xem `PHASE7.md` Correction 10/11 và `reports/rtl_spec_review_20261109/MASTER_STATUS.md` §5. Tài liệu này là bằng chứng cho điều kiện (b) TB và (c) CDC/RDC. Mọi số dưới đây là **[ĐO]** chạy thật ngày 10/11; evidence E41–E47 ở `reports/rtl_spec_review_20261109/EVIDENCE.md`; log và mutant ở `evidence_q5_tb_20261110/` (`MANIFEST_SHA256.txt`).

**Kết luận: TB PASS, 20/20 mutant bị bắt, CDC/RDC sạch; không phát hiện lỗi nào của Q5. Fallback nhánh B không được kích hoạt. Q5 đóng theo nhánh A.** Phase 7 tổng thể vẫn PARTIAL (R6 `cancel_valid` fail-closed/open item, không gộp; R7 Phase 8; R4 screen hub 36 `PINMISSING`).

## 1. TB (`hardware/fpga/tb/eits_lif_serial_join/tb_eits_lif_serial_join.v`, 870 dòng)

Chạy: `zsh hardware/fpga/tb/run_unit_tb.sh eits_lif_serial_join <LOG>` (GG=0) và `TB_PDEFS='-Ptb_eits_lif_serial_join.GG=1' …` (GG=1). In `TB_LIFJOIN: PASS checks=11368440 errors=0` (cả hai); tự quyết PASS/FAIL, watchdog 12 ms (run thật kết thúc ở 3,0 ms), dừng sớm sau 200 lỗi, `$fatal` khi lỗi, seed cố định (LFSR `32'h1BADCAFE`), không dùng plusarg. Thời gian ~33 s/lần.

| Hạng mục | Chi tiết |
|---|---|
| 5 phía | hub (dense request/response), state store (read, old-state, update), RQ shim (request/response, credits), LIF lane (in/out), spike store (sink); cộng parent: cfg/session/done, reservation, receipts owner/publication |
| Độc lập | số đếm gửi cho DUT (`hub_owner_requests/responses`, `state_owner_completed`, `state_owner_phase`, `rq_credits_used`) do TB tự đếm từ handshake, không đọc từ output DUT; FSM bóng (`exp_phase`) dựng từ sự kiện handshake và so với `owner_phase` mỗi chu kỳ |
| 4 phiên × 5.760 retire | S1 warm, 25% backpressure, 12 glitch `rst_n`; S2 cold, không stall, cfg biên (shift 55, threshold 1/32767, multiplier 0/0xFFFFFF), cửa sổ `j` kết thúc đúng `0xFFFFFFFF`; S3 warm, 40% stall, reset khi đứng ở `DONE`; S4 warm, 10% stall, chạy đủ sau mọi reset. Mỗi phiên kiểm: 5.760 spike ack, 5.760 state-update ack, 960 retire/nhóm × 6 nhóm; tổng retire 23.110 (= 4×5.760 + 70 vector của các ca dở dang) |
| Backpressure | stall ngẫu nhiên theo seed ở mọi kênh; `state_update` và `spike` được rút độc lập (kiểm tính nguyên tử); phản hồi đến sau độ trễ ngẫu nhiên; lần stall đo được hreq 6.392, leg 11.258, lif-in 6.411, retire 16.388 |
| Glitch `rst_n` | 12 xung thấp chỉ nằm giữa hai cạnh clock (negedge+2…+4 ns), rải ở các pha 1–5 (histogram 1/3/1/4/3). Assert: (a) **cả 36 output phụ thuộc tổ hợp vào `rst_n` (214 bit) bằng 0 ngay khi `rst_n` thấp**; (b) state/control/payload **không đổi** (chưa có cạnh clock); (c) cả 36 output **khôi phục đúng giá trị cũ** sau khi nhả; (d) phiên vẫn chạy tiếp đủ 5.760 retire. Danh sách 36 cổng do `cdc_rdc_check.py` lấy từ netlist Yosys rồi tự đối chiếu với danh sách trong TB (36/36, không thiếu, không thừa) |
| Reset giữa giao dịch | reset bật giữa hai cạnh clock và giữ qua ≥1 cạnh, ở IDLE và ở từng pha 1–5 (đỗ DUT bằng `hold_*`, kiểm đúng pha) và pha 6 DONE (`reset_phase_hist(0..6)` = 6/1/3/1/4/5/1). Assert: trước cạnh clock trạng thái chưa đổi; sau cạnh: phase/count/group/pixel/j/t/cfg_valid/cờ/sticky/diagnostic = 0, `empty=1`; **payload setup/current/old-state không bị xóa**; sau reset phiên bị từ chối cho tới khi gửi lại cfg và không phải lỗi |
| Mã chẩn đoán | 1 cfg (4 biến thể: shift 56, threshold 0, threshold 32768, registry invalid), 2 session (lease lệch; `j`+5759 tràn 32 bit), 3 (promise break `candidate_ready != ready` → `atomic_mismatch`; và receipt corr đổi giữa phiên), 4 (tag hub sai, kiểm cả `diagnostic_tag/expected`), 5 (group old-state sai), 6 (metadata RQ sai), 7 (lỗi lane RQ), 8 (`lif_coherence_fault`), 9 (tag LIF sai), 10 (lỗi lane LIF). Mỗi ca: fault phát hiện, sticky, đóng băng mọi đầu ra, không retire thêm, reset hồi phục. 15 ca fault, đủ mã 1–10 |
| Lane bị che | lỗi RQ/LIF ở lane bị mask (nhóm 5, lane 4–11) được đưa vào mọi vector nhóm 5 và phải bị bỏ qua (`state_update_error = spike_error = 0`) |
| Guard | GG=0: `guard_failed/guard_kill` bị bỏ qua; GG=1: gây fault, không đặt sticky, nhả thì khôi phục |
| Số lượng | scoreboard 2.982.552 check + bất biến 8.385.888 check trên 298.780 chu kỳ |

### Giới hạn (nêu thẳng)
1. **Hằng địa chỉ word (A/B base, selector, raw tail mask, gather byte) chép từ bảng RTL**: chỉ kiểm tính nhất quán, **không phải oracle độc lập**. Oracle Python (`lif_current_map_reference.py`) chỉ cho toán học theo bản đồ, không có ánh xạ địa chỉ; spec A5.8 chỉ cho base kênh, mask nhóm 5 và layout cấu hình 46 bit, và các phần này TB kiểm độc lập.
2. **Số học RQ và LIF dùng mô hình băm tất định**: TB chỉ kiểm phần ghép và truyền nguyên (đúng lane, đúng mask, đúng tag, đúng thứ tự). Số học đã có TB riêng (`TB_REQUANT` 24.031 check, `TB_LIF` 24.121 check).
3. Các phía là mô hình hành vi, không phải RTL thật của store/shim/lane; không có tích hợp cấp top (Phase 8).
4. Đây là kiểm chứng mô phỏng và cấu trúc, không phải signoff, không có STA.

## 2. Mutation (RTL async cũ + 19 mutant): 20/20 bị bắt, 0 sống

Mỗi mutant = bản sao RTL đã sửa, chạy lại cùng TB; patch ở `evidence_q5_tb_20261110/mutants/*.patch`, tóm tắt `SUMMARY.txt`. FAIL nghĩa là `vvp_rc=1` và dòng `TB_LIFJOIN: FAIL`.

| Mutant | Thay đổi | Bị bắt bởi (lỗi đầu tiên) |
|---|---|---|
| **M0** RTL async nguyên bản (`git show HEAD`) | `always @(posedge clk or negedge rst_n)` | **glitch**: "phase/count unchanged without a clock edge (sync reset)" |
| **M14** RTL hiện tại với danh sách nhạy trả về async | như M0 | cùng ca glitch |
| M0 với glitch tắt | như M0, TB không có glitch | vẫn FAIL (19 lỗi): "reset: control state unchanged until the clock edge (synchronous)" |
| M1 | mask nhóm 5 = `01f` | "rreq lane mask" |
| M2 | `t_q` đứng yên | bất biến `owner_t`, fault |
| M3 | `lif_out_ready` bỏ `spike_candidate_ready` | "lif_out_ready needs both candidate readies" |
| M4 / M4b | reset không xóa `sticky_q` (M4b có giá trị khởi tạo 0) | M4: power-up (X); **M4b: "reset: sticky and diagnostics cleared"** |
| M5 | pixel quay vòng ở 958 | bất biến fault |
| M6 | retire bỏ điều kiện đồng thuận | **chỉ** ca cố ý `candidate_ready != ready`: "fault case: no retire of the faulty vector" |
| M7 | old-state đuôi không về 0 | "old-state payload (tail canonical zero)" |
| M8 | reset xóa `setup_q` | "reset: setup/current/old-state payloads NOT erased" |
| M9 / M9b | reset không xóa `lif_admitted_q` (M9b init 0) | M9 power-up (X); **M9b "reset: busy/empty"** |
| M10 | `state_update_error` không mask | "state update error (masked lanes ignored)" |
| M11 | nhóm 1 dùng triple lệch | "rreq mult lane" |
| M12 | selector dùng bit 1 | "hreq selector" |
| M13 | kỳ vọng `rq_credits_used` sai | bất biến fault |
| M15 / M16 / M17 | reset không xóa `count_q` / `diagnostic_code_q` / `reserved_q` (init 0) | các kiểm tra reset giữa giao dịch tương ứng |

Không có mutant sống. M4 và M9 chỉ bị bắt nhờ giá trị X khi bật nguồn nên không được tính là bằng chứng; M4b, M9b, M15–M17 (có giá trị khởi tạo) mới chứng minh các ca reset tự bắt được lỗi.

## 3. Lint / elaborate

| Công cụ | Lệnh | Kết quả |
|---|---|---|
| iverilog | `iverilog -g2012 -Wall -Wno-timescale -s tb_eits_lif_serial_join` (TB + DUT) | rc 0, 0 cảnh báo |
| Verilator DUT | `verilator --lint-only -Wall --top-module eits_lif_serial_join` | rc 0, 0 cảnh báo |
| Verilator TB | `verilator --lint-only --timing -Wall -Wno-fatal` (TB + DUT) | rc 0; 313 cảnh báo phong cách của TB hành vi (BLKSEQ 223, PROCASSINIT 78, UNUSEDSIGNAL 8, WIDTHTRUNC 4), không fatal, không thuộc RTL |
| Yosys DUT | `read_verilog -sv …; hierarchy -check -top eits_lif_serial_join; proc; check -assert` | rc 0, không vấn đề |
| Yosys TB | không áp dụng (TB hành vi, không tổng hợp) | — |

## 4. CDC/RDC (cấu trúc, `cdc_rdc_check.py`)

| | RTL hiện tại (sync) | RTL async cũ (HEAD) |
|---|---|---|
| Flop | 24 `$dff` | 19 `$adff` (ARST ← `rst_n`) + 5 `$dff` |
| CLK của mọi flop | `clk` (24/24) | `clk` (24/24) |
| Latch | 0 | 0 |
| `rst_n` chạm chân CLK/async qua logic | **KHÔNG** | CÓ (`$adff.ARST`) |
| `rst_n` chạm chân flop | chỉ `$dff.D` (24, reset đồng bộ) | `$adff.ARST` 19, `.D` 19 + `$dff.D` 5 |
| Output phụ thuộc tổ hợp vào `rst_n` | 36 cổng | 36 cổng (giống hệt) |

Kết luận: một miền clock (`clk`), một đầu vào reset (`rst_n`), **0 đường async**, không flop nào sinh reset, nên **không có CDC và không có RDC bên trong khối**. Q5 chỉ bỏ 19 flop async; đường `rst_n` → output không đổi. Toàn bộ 40 file RTL canonical: 0 `negedge`, 0 `or posedge/negedge`.

`rst_n` được dùng làm logic ở đúng hai chỗ: `private_run = rst_n && !sticky_q && !external_failed` (dòng 243) và `fault = rst_n && effective_kill` (dòng 744), cộng nhánh reset ở dòng 755.

### Waiver và constraint
- **WAIVER-Q5-1** (đường `rst_n` → 36 output qua `private_run`/`fault`): cùng miền clock, chặn đầu ra bằng reset đồng bộ, đúng ý đồ spec A5.8; không phải CDC/RDC. Điều kiện: `rst_n` ở top phải đến từ flop thuộc miền `clk` (không glitch), vì đầu ra bị chặn tổ hợp nên một `rst_n` có glitch sẽ gây glitch ở các khối nhận.
- **CONSTRAINT-Q5-1** (cho Phase 8/11): không cần ràng buộc recovery/removal cho khối này (không có chân async); STA coi `rst_n` → 24 chân D và → 36 output là đường dữ liệu thường (setup/hold theo `clk`). Không dùng `set_false_path` cho `rst_n`.
- **Thay thế yêu cầu cũ**: `DEEPSEEK_RTL_PROMPT.md` §9 mục 4 ("recovery/removal bắt buộc cho `rst_n` của `lif_serial_join`") không còn áp dụng cho khối này vì không còn chân async; thay bằng CONSTRAINT-Q5-1. File prompt là lịch sử, không sửa.
- **Ngoài phạm vi Q5, vẫn mở**: reset riêng `ledger_cold_reset_n` của `eits_mean96_authority_ledger` và cây reset toàn chip (RDC ở cấp tích hợp, Phase 8). Phân tích này **không** thay STA/signoff.

## 5. Hồi quy
Chạy lại toàn bộ 25 TB + 6 biến thể = 31 lượt, đều `rc=0` và PASS; 29 lượt cũ vẫn tổng 880.678 check (không hồi quy); 2 lượt mới (GG=0, GG=1) 11.368.440 check mỗi lượt. Spec, 2 file RTL, `configs/**`, contract không đổi.

## 6. Việc kế tiếp (không thuộc Q5)
Phase 6 còn 5/7 controller chưa có TB (`conv_tile_controller`, `conv_parent_adapter`, `add_pair_controller`, `mean96_service_frontend`, `mean96_adapter`); khung TB này (mô hình owner độc lập, bất biến mỗi chu kỳ, mutation) dùng lại được. R6 `cancel_valid` vẫn open.

## 7. Chưa có synthesis cho bản reset đồng bộ (ghi nhận 10/11)
Không có số synthesis/P&R/STA nào cho `eits_lif_serial_join` ở trạng thái sync. Các receipt/manifest synthesis cũ của `lif_serial_join_guarded` ghim SHA của bản async và là lịch sử. Lần build Gowin do phiên khác ghi ở `reports/rtl_docs_build_20261110/README.md` (V2B e50) dùng bộ nguồn phẳng `build_src` **không chứa** `eits_lif_serial_join*.v`, nên không phải bằng chứng cho Q5. Tác động của reset đồng bộ lên tài nguyên và timing của khối này chưa đo; cần khi synthesis top engine (Phase 8/11).
