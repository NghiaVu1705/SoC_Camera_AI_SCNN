# Báo cáo tiến độ — EyeInTheSky SoC Camera AI (11/11/2026)

So với **Đặc tả v2.3** và ba kế hoạch **RTL v1.5 / Verification v1.5 / Firmware v1.2** (bộ tài liệu dựng lại ngày 11/11/2026 sau khi đối chiếu với mã trong gói `SoC_Camera_AI_FPGA/`).

## 1. Kết luận ngắn

Dự án đã xong phần **thư viện và khối rời**, chưa có phần **ghép lại thành hệ thống chạy được**:

- Thư viện engine canonical (40 tệp, 50 module), ảnh SoC V2B (camera → DDR3 → HDMI + một lát engine, 50 MHz) và 24 khối tích hợp P10 mức module đều có RTL và testbench PASS khi chạy lại hôm nay.
- `eits_engine_top_full` — "top engine đầy đủ" — mới là **khung bắt tay giao thức**: nạp số 0 vào weight bank và pool nguồn, phát 70/3.939 lệnh, chạy node không phải conv bằng dữ liệu đếm, không ghi tensor về DDR. Smoke 1 node FAIL vì lỗi nối dây ở chính top (không phải lỗi mô hình Icarus như nhật ký RTL ghi).
- Top SoC P10 (`eits_soc_top_p10`) chưa tồn tại; chưa có phép so golden nào; firmware chỉ PASS trên mock; chưa có P&R nào cho thiết kế đầy đủ.
- **Chưa cổng nghiệm thu nào (G1–G5, Q1) được chứng minh.** Phần còn lại lớn hơn ước lượng của kế hoạch cũ: khoảng 29–49 người-tuần RTL, 15–24 DV, 13–23 firmware.
- Ba rủi ro cấp chip chưa được ghi trong tài liệu cũ: phép cộng tài nguyên cho thấy thiết kế **chưa vừa FPGA** (~168k LUT so với 138k; ~356 BSRAM so với 340); hệ con DDR của P10 **trái quy ước native UI của IP Gowin**; và với mô hình nạp nguồn thật của RTL canonical (patch theo tile), coarse cần 0,38–0,65 triệu beat DDR mỗi lượt. Với tensor CHW và bộ phân xử DDR hiện có, riêng việc đó đã cần ít nhất 25,1 ms khi DDR trễ 0 và thêm 4,65 ms cho mỗi chu kỳ trễ đọc, nên **G2 (33,3 ms/khung) không đạt được với hệ con DDR hiện tại**; nó phụ thuộc vào việc pipeline bộ phân xử và chọn lại bố cục tensor.
- Điểm tích cực: đường đi tới engine chạy đúng đã rõ. Một harness ngoài cây nối các module canonical **nguyên bản** đã tính đúng 21/21 ca conv (11 ca dùng trọng số thật của gói), và các biến thể tái hiện đúng từng lỗi nối dây của top hiện tại.

| Lớp | Tiến độ theo checklist mới | Ghi chú |
|---|---|---|
| RTL | 68/121 việc (theo WBS cũ: 57/81 đóng hẳn, 11 xong một phần) | 53 việc còn lại chứa toàn bộ đường dữ liệu engine, top SoC, P&R |
| Kiểm chứng | 100/156 dòng | toàn bộ phần xong là mức module và ảnh V2; tích hợp/golden/coverage = 0 |
| Firmware | 28/50 việc (cũ: 26/30 đóng hẳn) | "xong" = PASS trên HOST với mock; ứng dụng đích chưa có |
| Cổng G1–G5, Q1 | 0/6 | G5 BLOCKED (cần chỉ thị board) |

## 2. Phạm vi và cách làm

- Đọc toàn văn: Đặc tả v2.2 (35 trang), RTL Plan v1.4, Verification Plan v1.4, Firmware Plan v1.1, ba nhật ký `worklogs/*.md`, `src/rtl_p10/INTERFACE.md`, `INTEGRATION_ADDENDUM.md`, `Verification/README.md`, `VERIFICATION_STATUS.md`.
- Đối chiếu mã: `src/rtl_p10/` (24 tệp RTL), `src/rtl_canonical/` (giao thức các kho), `src/rtl_soc/` (top V2), `firmware/`, `Verification/`, `src/model/`, `weights/`.
- Chạy lại hôm nay (không synthesis/P&R/bitstream/flash; không sửa RTL trong cây):

| Lệnh | Kết quả | Bằng chứng |
|---|---|---|
| `Verification/bin/eits_dv all` | rc 0 — pins 8/8 + 40/40; unit 46/46, 23.763.846 check; SoC V2 26/26; 10/10 bench video; mutation 20/20; pin check 19/19; 11/11 TB P10 độc lập | `SoC_Camera_AI_FPGA/Verification/results/run_20261111_073554_all/` |
| 18 TB của `src/rtl_p10/tb` với vector sinh lại | 18/18 PASS (số check khớp nhật ký RTL) | `evidence_20261111/rtl_p10_tb/summary.txt` |
| Verilator `-Wall` từng module P10 | 22/23 sạch; `conv_parent` 1 cảnh báo | `evidence_20261111/rtl_p10_tb/lint_per_module.txt` |
| `make host-test`, `fw-p10`, `fw-images`, manifest | ALL PASS; ảnh P10 2.540 B; V2 khớp SHA; 129/129 | `evidence_20261111/firmware/` |
| Smoke engine nguyên trạng | `TB_P10_ENGINE: FAIL checks=6 errors=4`; lint top: UNDRIVEN 2, MULTIDRIVEN 2 | `evidence_20261111/engine/eng_run_one.log`, `lint_engine.log` |
| Thử sửa 12 lỗi trên bản sao ngoài cây | 1 node PASS; chương trình 84 node thật: 2/84 node rồi kẹt | `evidence_20261111/engine/it10_*.log`, `engine_top_scratch_NOT_APPLIED.patch` |
| `gen_p10_program.py`, `gen_p10_records.py` | 454.448 B và 110.720 B, PASS; SHA record khớp nhật ký | `evidence_20261111/model/program.map.json` |
| `canonical_flow/run_all.sh` (harness luồng conv, module canonical nguyên bản + `prim_sim.v`) | 34 dòng PASS (21 ca dương, 13 biến thể dương); 6 dòng FAIL có chủ đích tái hiện lỗi của top/mô hình | `evidence_20261111/canonical_flow/summary.txt` |
| Đếm chu kỳ và lưu lượng DDR theo node từ `src/model/layer_programs` | 70 node conv, 3.939 lệnh, 985.862 chu kỳ lý tưởng (khớp spec); ước lượng ở §7-E | `evidence_20261111/model/cycle_estimate_by_node.json`, `ddr_traffic_estimate.json` |

Giới hạn của báo cáo: không chạy synthesis/P&R nên mọi số diện tích/timing của P10 là số do phiên RTL ghi lại hoặc phép cộng; tài liệu IP DDR3 của Gowin không có trong gói nên kết luận về native UI dựa trên monitor/mô hình của chính ảnh V2B; một phần đọc mã do các tác tử phụ thực hiện, các điểm nặng đã được kiểm lại trực tiếp (ghi ở §7); các con số chu kỳ và lưu lượng DDR ở §7-E là ngoại suy từ mô phỏng module và phép đếm trên layer program, không phải số đo trên engine thật (chưa tồn tại).

## 3. Đánh giá bộ tài liệu gốc (bản 10/11)

**Điểm mạnh.** Phân vai tài liệu rõ (spec / plan / bằng chứng); kỷ luật "PASS phải có lệnh và log"; hợp đồng số (requant RNE, LIF, ADD, MEAN) và danh mục 50 module canonical chính xác; trung thực về trạng thái (ghi rõ CHƯA/BLOCKED); số đo V2B tái lập được.

**Khiếm khuyết khiến "không thể chỉ dựa vào tài liệu để code hoàn thành dự án":**

| # | Loại | Khiếm khuyết | Đã xử lý trong bản 11/11 |
|---|---|---|---|
| 1 | Cấu trúc | Hợp đồng mức bit nằm rải ở RTL Plan (tài liệu thay đổi thường xuyên) và hai tệp Markdown phía mã mà không tài liệu nào dẫn tới; các dẫn chiếu "RTL Plan §3.x" lệch một so với PDF | ICD gom về Spec Phụ lục D; sửa dẫn chiếu |
| 2 | Cấu trúc | "Nguồn chân lý" trỏ tới repo gốc (`docs/Specification.md`, `configs/**`, `reports/**`, `hardware/fpga/doc/*.md`, `HARD_RULES.md`) không có trong gói | Spec tự chứa + bảng ánh xạ đường dẫn |
| 3 | Lỗi thời | Viết lúc 18:30 ngày 10/11; sau đó có thêm 24 tệp RTL P10, 11 TB độc lập, runtime firmware và 5 change request tự "freeze" ở phía mã (CR-P0-01..05) | Cập nhật trạng thái; lập sổ CR |
| 4 | Nội dung | Bảng đồ thị chính là bundle R6; model được giao là A95 (47 node coarse) — mọi ngân sách G2/G3 tính trên model không có trong gói | Bảng theo model được giao (84 node, 985.862 chu kỳ) |
| 5 | Hợp đồng | Không định nghĩa vị trí tensor trong DDR: chỉ có 3 bit arena; coarse cần tới 6 tensor cùng tồn tại; bộ sinh gán ping-pong làm 11 node đọc sai nguồn | CR-P0-06 + bảng cấp phát đề xuất |
| 6 | Hợp đồng | Job luôn bắt đầu node 0 và dừng ở `next=0xFF` → helmet/plate/OCR không chạy được; mock firmware lại chạy 84 node/job | CR-P0-07 |
| 7 | Hợp đồng | "Cửa sổ nguồn 32 hàng ≤ 64 KiB" chỉ đúng cho lớp đầu vào (14 node coarse cần 92–123 KB) và không khớp RTL canonical, nơi pool chỉ chứa patch của một tile | CR-P0-08: đề xuất "một lần nạp = patch của một tile", đã mô phỏng; bố cục pool ở Spec Phụ lục D.12 |
| 8 | Hợp đồng | Head record ≤ 6.144 B nhưng không có quy tắc phân mảnh; RTL và firmware hiểu khác nhau | CR-P0-09 (mở) |
| 9 | Hợp đồng | Tham số ADD (M, shift mỗi nhánh) không có trong bundle nào; địa chỉ trọng số là chỉ số cục bộ theo model | CR-P0-14, CR-P0-10 |
| 10 | Thiếu | Không có yêu cầu cho đường dữ liệu thật của engine (nạp trọng số/nguồn, lặp tile×nhóm, ghi tensor), không có đặc tả tích hợp top SoC P10 | Spec §6.5 (R-EX-01..11), §7.4 (T-01..12); RTL Plan Phase 12, 13 |
| 11 | Thiếu | Không có ngân sách fit hợp lệ; số OOC 9.001 LUT của engine là của netlist đã bị tối ưu mất đường số học | Spec §7.4.4, RTL Plan §3.13 |
| 12 | Trình bày | Kế hoạch firmware mang tiêu đề PDF của RTL Plan; README ghi §3.5 thay vì §3.4; số đếm DV không thống nhất (112/105/102) | Sửa; số đếm bằng script |

## 4. Bộ tài liệu đã dựng lại

Bản 10/11 được giữ nguyên làm lịch sử. Bản mới (LaTeX + PDF, biên dịch bằng Tectonic):

| Tài liệu | Tệp | Thay đổi chính |
|---|---|---|
| Đặc tả v2.3 (64 trang) | `Documents/Specification/EITS_Specification_20261111.{tex,pdf}` | ICD mức bit (Phụ lục D, gồm bố cục pool nguồn và giao thức nạp D.12), sổ CR-P0-01..15 + quyết định D1–D5 (§3.5), yêu cầu thực thi node R-EX-01..11 (§6.5), đặc tả tích hợp top P10 T-01..12 + ngân sách (§7.4), mô hình chu kỳ và lưu lượng DDR (§9.1.1), bảng 84 node + cấp phát tensor (Phụ lục E), danh mục 24 module P10 (Phụ lục F) |
| RTL Plan v1.5 (59 trang) | `Documents/Plan/RTL/EITS_RTL_Plan_20261111.{tex,pdf}` | 121 việc (68 xong); Phase 12 "đường dữ liệu engine", Phase 13 "top SoC P10"; nguyên nhân gốc + bảng 22 lỗi của khung top (§3.11); thiết kế các khối còn thiếu, giao thức nguồn/trọng số/numeric và output/LIF đã đối chiếu canonical, mô hình chu kỳ, lưu lượng DDR (§3.12); kế hoạch cắt LUT/BSRAM (§3.13); ước lượng 29–49 người-tuần |
| Verification Plan v1.5 (28 trang) | `Documents/Plan/Verification/EITS_Verification_Plan_20261111.{tex,pdf}` | 156 dòng (100 xong); bảng phủ 24 module P10, bảng độ sâu TB; kiến trúc TB engine với golden; kiểm chéo ICD; native UI + phát lại lưu lượng DDR của coarse; firmware lái RTL; harness `canonical_flow` làm điểm xuất phát |
| Firmware Plan v1.2 (23 trang) | `Documents/Plan/Firmware/EITS_Firmware_Plan_20261111.{tex,pdf}` | 50 việc (28 xong); F6 "ứng dụng đích P10", F7 "sửa lệch ICD"; bảng lệch firmware ↔ RTL; luồng một khung |

## 5. Tiến độ so với đặc tả

### 5.1 Cổng nghiệm thu

| Cổng | Điều kiện | Hiện trạng 11/11 |
|---|---|---|
| G1 | Whole-chip route + setup/hold 100 MHz | CHƯA — chưa có engine thật, chưa có top P10, chưa có fit; canonical đứng riêng 28–48 MHz |
| G2 | Mọi frame 30 fps | CHƯA — coarse (A95) lý tưởng 8,29 ms/lượt ở 100 MHz; ước lượng thiết kế: ~1,30 triệu chu kỳ tính (13,0 ms @100 MHz, 26,1 ms @50 MHz) + 0,38–0,65 triệu beat DDR; bộ phân xử DDR hiện có không đáp ứng; chưa có số đo trên engine thật |
| G3 | EOF → kết quả ≤ 100 ms | CHƯA — chỉ có cận dưới |
| G4 | F1 ≥ 0,75 cho 4 vi phạm | CHƯA — model `CANDIDATE_UNQUALIFIED`, B11 OPEN |
| G5 | Soak board ≥ 3.600 s | BLOCKED — cần chỉ thị board |
| Q1 | Plate/count/speed/controller | CHƯA |

### 5.2 Theo phân hệ

Cột "Mức" là ước lượng của người lập báo cáo theo khối lượng còn lại, không phải số đo.

| Phân hệ (mục spec) | Yêu cầu | Hiện trạng | Mức |
|---|---|---|---|
| Thư viện canonical (Ch. 4–6) | 50 module đúng hợp đồng số/guard/FSM | RTL đủ; 50/50 có TB, 8/8 pin SHA; nhưng `conv_tile_controller`, `conv_parent_adapter`, `compute_array`, `shared_numeric_domain` chỉ có smoke 3–9 check | Xong ở mức module |
| Ảnh SoC V2B (Ch. 7) | camera → VFB/DDR3 → DVI + lát engine | build 10/11: 0 setup/hold ở 50 MHz, 30.381 logic, 238 BSRAM; sim 26/26; chưa lên board | Xong (mô phỏng + P&R) |
| ABI P10: CSR/descriptor/sequencer (§3.4, PL D) | job theo chương trình 84 node | module PASS (38+269+15; DV 517+14); 4 lệch ICD; job không chọn được model | ~80% mức module |
| DMA / phân xử DDR / cầu CPU | 5 client, CPU đọc/ghi DDR | module PASS với mô hình riêng; trái quy ước IP (mã lệnh, đơn vị địa chỉ, mask); chưa có CDC; một giao dịch bay, ≥ 4 chu kỳ/lệnh — không đủ cho lưu lượng patch theo tile | Phải làm lại một phần |
| Preprocess + camera ring | 4 model bit-exact; camera → DDR | bit-exact oracle (28.692 + 80.647 check), OOC 108,6 MHz; writer rơi pixel với camera chạy tự do; chưa nối top | ~85% mức module |
| Output drain / head | head record + ring | module PASS; chưa có quy tắc phân mảnh, ACK, CRC nối tiếp 35 chu kỳ/beat | ~60% mức module |
| Kernel ADD/UP/MEAN | 13 node không phải conv | 4 kernel PASS; chưa có bộ thực thi node, tham số ADD chưa có đường tới phần cứng | Kernel xong; node 0% |
| LIF (`p4_lif`, `p4_spike_proj`) | state qua khung, spike → conv S1 | canonical đúng trong mô phỏng thử (13 chu kỳ/vector, lạnh/ấm khớp bit); chưa instantiate; thiếu RTL chuyển spike → nguồn S1 | 0% tích hợp |
| Engine đầy đủ (§6.5 R-EX) | 84 node, 3.939 lệnh, khớp golden | khung bắt tay; 0/11 yêu cầu R-EX đạt. Luồng conv canonical đã chạy đúng trong harness ngoài cây (21 ca), nên giao thức cho loader/executor đã xác định | ~5% |
| Top SoC P10 (§7.4 T-01..12) | `eits_soc_top_p10` | chưa có tệp; 0/12 | 0% |
| Firmware runtime | boot → job → decode → luật → spool | thư viện PASS trên HOST (17 mục tiêu); `main_p10.c` là stub; 6 lệch ICD | thư viện xong; ứng dụng 0% |
| Golden / chất lượng số | 0 mismatch từng node | golden có sẵn ngoài gói (403/403 khớp SHA) nhưng chưa dùng lần nào | 0% |
| Fit / timing chip | ≤ 138k LUT, 340 BSRAM, 100 MHz | cộng dồn ~168k LUT, ~356 BSRAM; không có số đo | chưa chứng minh |
| Board | DDR3/camera/HDMI thật, soak | chưa nạp | BLOCKED |

## 6. Tiến độ so với ba kế hoạch

### 6.1 RTL (v1.5: 121 việc)

| Phase | Tổng | Xong | Bản 10/11 ghi |
|---|---|---|---|
| 0–5 Baseline, review, lá số học, guard, kho, đường nguồn | 35 | 35 | 35/35 |
| 6 Bộ điều khiển | 10 | 7 | 2/7 |
| 7 Sửa GAP | 9 | 8 | 6/9 |
| 8 P10 mức module | 21 | 10 | 0/10 |
| 9 Integration smoke | 7 | 0 | 0/5 |
| 10 Tài liệu | 6 | 0 | 0/4 |
| 11 Gowin | 12 | 8 | 8/11 |
| 12 Đường dữ liệu engine (mới) | 11 | 0 | — |
| 13 Top SoC P10 (mới) | 10 | 0 | — |
| **Tổng** | **121** | **68** | 51/81 |

Theo WBS 81 việc của bản cũ: 57 đóng hẳn (+6: P6-03, P6-05, P7-04, P7-05, P8-06, P8-07), 11 xong ở mức module nhưng còn tồn tại (P6-01/02/06, P8-01/02/03/04/05/08/09/10), 13 chưa bắt đầu.

### 6.2 Kiểm chứng (v1.5: 156 dòng)

| Nhóm | Tổng | Xong | Bản 10/11 ghi |
|---|---|---|---|
| Môi trường | 12 | 8 | 6/6 |
| Unit TB 50 module | 50 | 50 | 39/50 |
| Numeric/oracle | 10 | 9 | 6/6 |
| Controller/mean96 | 10 | 7 | 2/7 |
| Integration | 16 | 6 | 6/10 |
| Khối P10 | 28 | 8 | 0/10 |
| Lint | 9 | 5 | 4/6 |
| CDC/RDC | 7 | 3 | 3/6 |
| Coverage | 6 | 1 | 0/5 |
| Regression/signoff | 8 | 3 | 2/6 |
| **Tổng** | **156** | **100** | 68/112 |

Lưu ý khi đọc con số: 95,7% của 23,76 triệu check đến từ hai lượt `lif_serial_join`; DV độc lập mới phủ 17/24 module P10; chưa có coverage đo bằng công cụ, chưa có SVA/formal.

### 6.3 Firmware (v1.2: 50 việc)

| Nhóm | Tổng | Xong | Bản 10/11 ghi |
|---|---|---|---|
| F0 BSP | 4 | 4 | 4/4 |
| F1 Boot/memory | 4 | 4 | 2/4 |
| F2 Driver | 9 | 8 | 4/8 |
| F3 AI runtime | 6 | 6 | 0/6 |
| F4 Dịch vụ | 3 | 3 | 0/3 |
| F5 Test/integration | 6 | 3 | 1/5 |
| F6 Ứng dụng đích P10 (mới) | 12 | 0 | — |
| F7 Sửa lệch ICD (mới) | 6 | 0 | — |
| **Tổng** | **50** | **28** | 11/30 |

## 7. Phát hiện kỹ thuật chính (đều có file:dòng trong các tài liệu mới)

**A. Chặn hoàn thành engine**

| # | Phát hiện | Vị trí | Kiểm bằng |
|---|---|---|---|
| A1 | Smoke FAIL do hai `assign` ngược chiều: `nd_mac_busy` không có driver nhưng dùng tính `numeric_command_quiescent` | `eits_engine_top_full.v:297, 586, 778, 1133–1134` | đọc trực tiếp + lint + mô phỏng |
| A2 | Sau A1 còn 11 lỗi nối dây/FSM (candidate buộc 0, thiếu COMPUTE/RELEASE, xung một chu kỳ bị mất, `is_conv` lấy op node trước, watchdog bị vô hiệu…) | cùng tệp; bảng F1–F22 ở RTL Plan §3.11 | mô phỏng trên bản sao |
| A3 | Parent rút gọn không phát plan DENSE → 41 node (35 CONV, 5 HEAD, SPIKE) không chạy được | `eits_p10_conv_parent.v:63–76` | mô phỏng: kẹt ở node 2 |
| A4 | Không có đường dữ liệu thật: weight bank và pool nguồn nạp số 0; 70/3.939 lệnh; node không phải conv dùng dữ liệu đếm; không ghi tensor | `eits_engine_top_full.v:1262, 1363, 1630–1695, 1714` | đọc trực tiếp |
| A5 | Không có RTL chuyển spike → nguồn S1 cho `p4_spike_proj`; LIF/state/spike store chưa instantiate | — | đọc + mô phỏng thử canonical |

**B. Lệch hợp đồng**

| # | Phát hiện | Vị trí |
|---|---|---|
| B1 | Hệ con DDR P10 đảo mã lệnh đọc/ghi, coi địa chỉ là byte 29 bit (camera ring `0x2000_0000` trùng VFB, spool trùng tensor A), đảo cực tính mask; TB PASS vì mô hình mang cùng giả định | `eits_p10_ddr_arb.v:243–245`, `ddr_subsys.v:167` so với `eits_vid_ddr_mon.v:136` |
| B2 | Job không chọn được model; mock firmware chạy 84 node/job | `eits_p10_csr.v:572, 685`; `mock_p10_top.c:325` |
| B3 | Gán arena ping-pong: 11 node coarse đọc sai nguồn; cửa sổ nguồn 14 node > 64 KiB; node 10 bị ghi K/G/tile = 1/1/1 (đúng là 4/4/9) | `gen_p10_program.py:200–225, 31` |
| B4 | Tham số ADD không có trong bundle nào | bundle chương trình/record |
| B5 | RTL ↔ firmware: CRC-16 event (30 so với 32 byte), mã đèn đỏ/xanh đảo, định dạng spool, nghĩa head record, `memset` theo byte lên DDR trong khi cầu chỉ nhận 32/64 bit | `eits_event.c:46`, `eits_traffic.h:23`, `mem.c:15` |
| B6 | RTL lệch chính `INTERFACE.md`: SCOREBOARD2 bit 20/21 thay vì 28/29; `HOST_CTRL.irq_en` ghi bit 1 đọc bit 2; phụ thuộc chưa xong thì treo vô hạn (watchdog không nổ) | `eits_p10_csr.v:353, 365, 645–649` |

**C. Khối rời còn lỗi/giới hạn**

| # | Phát hiện | Vị trí |
|---|---|---|
| C1 | Camera ring writer bỏ pixel trong 2 chu kỳ sau mỗi beat khi camera không dừng được (TB dừng nguồn theo `cam_stall`) | `eits_p10_cam_ring_writer.v:107–133` |
| C2 | Output drain: CRC nối tiếp 35 chu kỳ/beat (head rider ~8,7 ms @100 MHz); địa chỉ payload không mask khi quay vòng; ring không phân biệt đầy/rỗng; ACK buộc 0 | `eits_p10_output_drain.v` |
| C3 | `sim/DPB.v` bỏ qua byte-enable → mọi kết quả S8 của output store sai trong mô phỏng engine dùng mô hình này | `src/rtl_p10/sim/DPB.v:39` |
| C4 | TB của phiên RTL đọc vector từ `/tmp` gắn cứng; log OOC/TB gốc chỉ ở `/tmp` | `src/rtl_p10/tb/*.v` |
| C5 | Bản đồ phủ P10 của DV: 5 module chưa có TB độc lập, 1 waiver lỗi thời | `eits_dv p10cov` |

**D. Khả thi cấp chip**

| # | Phát hiện |
|---|---|
| D1 | Cộng số sau route của từng khối: ~168k LUT+ALU (121% chip; riêng `source_hub` 52k, ADD_GEN 22k), ~356 BSRAM (105%) — trước khi tính keo nối |
| D2 | Số OOC "9.001 LUT / 41,3 MHz" của engine không đại diện (đường số học bị tối ưu mất); nhiều khối canonical đứng riêng chỉ đạt 28–48 MHz trong khi G1 đòi 100 MHz |
| D3 | Băng thông: VFB + camera ring đã chiếm 62–104% số chu kỳ của bộ phân xử "một giao dịch bay"; CPU phải đọc 921.600 B head mỗi khung qua cầu không cache; engine thêm 0,38–0,65 triệu beat mỗi lượt coarse (E6) |
| D4 | Ngoại vi demo (SD, Ethernet, GPIO đèn 10 tín hiệu) không có IP, chân hay driver; AE350 trong ảnh không có SPI master/MAC |

**E. Kết quả đối chiếu RTL canonical — đầu vào trực tiếp cho Phase 12**

Lập bằng harness `evidence_20261111/canonical_flow/` (module canonical nguyên bản + `prim_sim.v` của Gowin; kết quả mong đợi tính bằng conv + requant RNE độc lập). Lệnh: `OUT_ROOT=/tmp/eits_canonical_flow_1111 ./run_all.sh` → 34 dòng PASS, 6 dòng FAIL có chủ đích.

| # | Kết quả | Hệ quả |
|---|---|---|
| E1 | Pool nguồn canonical chỉ chứa **patch của một tile** (DENSE ≤ 16.384 B, DW ≤ 6.936 B, STEM 1.734 B, OCR 2.560 B); formatter không có ngõ origin; số 61.440 là giới hạn mặt phẳng *ra* | "Cửa sổ 32 hàng" của P0 không thực hiện được trên RTL canonical → CR-P0-08; ba trường `src_*` của bảng tham số không có bên dùng |
| E2 | Bố cục pool theo 5 layout, trình tự nạp 7 bước (không backpressure, beat sai là fault dính), trình tự weight bank LOAD → COMPUTE → RELEASE mỗi node; thứ tự byte của `rows192.bin`/`params_g12.bin` khớp formatter (11 ca trọng số thật PASS) | Ghi thành hợp đồng ở Spec Phụ lục D.12 và thiết kế ở RTL Plan §3.12.4 |
| E3 | BULK256 chỉ có ở `eits_weight_bank_core`; vỏ `eits_weight_bank` mà top đang dùng gắn cứng LEGACY32 (`eits_weight_bank.v:126`) | Nạp trọng số 48 chu kỳ/hàng (97.920 chu kỳ cho 2.040 hàng) trừ khi top đổi sang lõi |
| E4 | Bốn biến thể âm tái hiện đúng lỗi của `eits_engine_top_full`: candidate buộc 0 (dòng 588–665) → treo; `out_phase` hằng (dòng 1130) → fault; biểu thức quiescent (dòng 586) → treo; đảo `sh2`/`sw2` (dòng 1056–1057) → sai 96/96 pixel khi stride bất đối xứng (hai node thật có stride 2×1: OCR `b3_dw`, `b4_dw` = node 75, 77) | Xác nhận bảng sửa F1–F22; `(rq_credits_used==0) && !mac_busy` là biểu thức quiescent chạy đúng |
| E5 | Chu kỳ mỗi lệnh đo được: DENSE `T·K+32`, OCR `40T+32`, STEM 312, DW 216/252. Ngoại suy một lượt: coarse 993.312 chu kỳ conv (lý tưởng 828.960), plate 106.952, OCR 59.495, helmet 31.798; cộng kernel/LIF/trọng số, coarse ≈ 1,30 triệu chu kỳ | 13,0 ms @100 MHz, 26,1 ms @50 MHz trước DDR và CPU |
| E6 | Lưu lượng DDR mỗi lượt coarse theo mô hình patch: 1.919 lần nạp patch, đọc 5,75 MB, ghi 4,11 MB. Tensor CHW truy cập từng đoạn: 650.743 beat trong 464.884 lệnh; tensor xen kênh: 382.890 beat trong 81.970 lệnh | FSM của `eits_p10_ddr_arb` tốn ≥ 4 chu kỳ UI mỗi lệnh ngoài beat ⇒ ≥ 2.510.279 chu kỳ = **25,1 ms @100 MHz với DDR trễ 0**, +4,65 ms cho mỗi chu kỳ trễ đọc. Pipeline lệnh (P8-03d) và chọn bố cục tensor (P12-02) là điều kiện cần của G2 |

Phép đếm E5/E6 là ước lượng thiết kế (giả định ghi ở Spec §9.1.1), chưa phải số đo trên engine thật; độ trễ đọc thật của IP DDR3 chưa biết.

## 8. Đường găng và rủi ro lớn nhất

1. **Fit** (D1/D2): nếu không cắt được `source_hub` và ADD_GEN thì không có P&R nào thành công; kết quả fit quyết định có phải viết lại một phần thư viện canonical (đụng nguyên tắc "G1 chỉ tính canonical").
2. **Đường dữ liệu engine** (Phase 12): weight loader → source loader → node executor (gồm plan DENSE) → tensor writer → non-conv → LIF; tiêu chí duy nhất là khớp golden từng node.
3. **Hợp đồng DDR** (B1): phải đối chiếu tài liệu IP Gowin trước khi nối bất cứ thứ gì vào DDR3 thật.
4. **Mười điểm hợp đồng mở** (CR-P0-06..15): viết khối mới trước khi chốt sẽ phải làm lại.
5. **Hiệu năng G2** (E5/E6): phần tính của coarse đã ~13 ms ở 100 MHz (26 ms ở 50 MHz); DDR là số hạng chi phối và bộ phân xử hiện có không đáp ứng. Phải đo độ trễ lệnh của IP DDR3 và làm P8-03d **trước** khi viết source loader; nếu engine chỉ chạy được 50 MHz thì G2 gần như không còn dư địa (quyết định D1).

## 9. Quyết định cần Chủ dự án

| Mã | Nội dung | Ảnh hưởng |
|---|---|---|
| CR-P0-01..05 | Phê chuẩn 5 thay đổi đã thi công ở phía mã (cửa sổ HOST, preprocess + bỏ cửa sổ V0.9, RQ r2, bundle record + parent rút gọn) | hợp thức hoá hiện trạng |
| CR-P0-06, 07, 10, 14 | Đặt tensor theo trang; điểm vào job theo model; địa chỉ trọng số theo model; tham số ADD | điều kiện vào của Phase 12 |
| CR-P0-08 | Mô hình nạp nguồn = patch theo tile (cơ sở kỹ thuật đã rõ, chỉ cần phê chuẩn và bỏ ba trường `src_*`) | source loader, bộ sinh chương trình |
| CR-P0-09 | Phân mảnh head (còn mở: đề xuất một record cho mỗi lệnh tile × nhóm) | head writer, firmware |
| CR-P0-11, 12, 13, 15 | Chính sách guard; native UI DDR3; chủ sở hữu spool; giao diện đèn | top P10, an toàn |
| D1 | Clock engine và cách hiểu G1 (mốc 50 MHz trung gian? cho phép biến thể pipeline?) | fit/timing |
| D2 | Dùng golden ngoài gói (đưa vào gói hay trỏ đường dẫn) | DV |
| D3 | Nơi lưu bundle 565 KB trên board (flash/SD/UART) | firmware |
| D4 | Phạm vi SD/Ethernet/đèn giao thông ở mốc đầu | top, firmware |
| D5 | Chốt model coarse trước khi đo G2/G3 | hiệu năng |
| Cho phép | RTL mới (Phase 12/13), synthesis OOC engine thật, P&R top P10 | theo `AGENTS.md` |

## 10. Việc nên làm tiếp (theo thứ tự)

1. **Không cần quyết định nào:** áp bảng sửa F1–F12 + sửa TB (RTL Plan P12-01), sửa 4 lệch ICD của CSR (P8-01b), sửa 4 lệch phía firmware không phụ thuộc CR (F7-01, 02, 05, 06), dựng hạ tầng DV mốc D4 (vector tái lập, `check_icd`, TB native UI dùng mô hình V2, golden trong luồng), đưa harness `canonical_flow` vào `Verification/` làm TB chính thức (VC-01b).
2. Trình Chủ dự án bảng CR/D ở §9.
3. Đi dọc một model nhỏ trước: helmet (13 node, không ADD/LIF) qua weight loader → source loader → node executor → tensor writer cho tới khi khớp golden.
4. Song song: làm lại hợp đồng native UI + CDC cầu CPU, đo độ trễ lệnh của IP DDR3 và pipeline bộ phân xử (P8-03b/d) rồi mới chốt bố cục tensor trong DDR (P12-02); bắt đầu cắt LUT ngay khi helmet chạy đúng.
5. Plate/OCR → coarse (ADD, UP2X, LIF) → top SoC P10 → firmware lái RTL → P&R.

## 11. Bằng chứng và tệp kèm

- `Documents/Report/Progress/evidence_20261111/` — log của mọi lệnh ở §2, bản vá thử nghiệm của khung top (**chưa áp dụng vào cây**), bảng cấp phát tensor đề xuất, bản đồ chương trình 84 node, ước lượng chu kỳ và lưu lượng DDR theo node.
- `Documents/Report/Progress/evidence_20261111/canonical_flow/` — harness luồng conv canonical (TB, hai bộ sinh, `run_case.sh`, `run_all.sh`, `summary.txt`, `README.md`); là testbench kiểm toán, không phải mã dự án.
- `SoC_Camera_AI_FPGA/Verification/results/run_20261111_073554_all/` — do `eits_dv all` tự ghi.
- Không tệp nào trong `src/`, `firmware/`, `Verification/` (trừ thư mục `results/` mới), `weights/`, `impl/` bị sửa; bốn tài liệu bản 10/11 giữ nguyên.
