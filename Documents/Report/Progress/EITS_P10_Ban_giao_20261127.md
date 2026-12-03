# EyeInTheSky P10c trên Gowin GW5AST-138

| Cổng | Tiêu chí | Số đo và loại bằng chứng | Phiên bản | Trạng thái |
|---|---|---|---|---|
| D1 | Engine 50 MHz, DDR UI 100 MHz, route đủ, setup/hold đạt theo mọi ràng buộc | PRE2x giữ SDP route đủ. WNS setup neural −10,145 ns và DDR UI −6,702 ns, tổng 10.644 endpoint setup. Hold không có endpoint vi phạm. | P10c-PRE2x giữ SDP, STA sau route | CHƯA ĐẠT |
| G1 | Whole-chip route và setup/hold theo mục tiêu 100 MHz | STA PRE2x cho Fmax neural 33,172 MHz và DDR UI 59,874 MHz. Chưa có whole-chip STA đạt mục tiêu G1. | P10c-PRE2x giữ SDP, STA sau route | CHƯA ĐẠT |
| G2 | Xử lý từng frame 720p30 | PRE riêng 6/6 trên cadence 30 fps. P10c với DVP/VFB mô hình hoàn tất PRE 2/2 ở khoảng 20,45 ms từ EOF. Engine D5 coarse riêng 70,16–70,35 ms ở 50 MHz với BFM DDR cho beat liên tiếp. PRE và engine coarse vẫn tuần tự. Firmware đã đọc record head đồng thời với job khi record khả dụng. | P10c-PRE2x, RTL simulation và đo bridge | CHƯA ĐẠT |
| G3 | EOF tới kết quả xe đúng frame ≤100 ms | PRE 15,51 ms và engine coarse 70,35 ms trong hai bench. Ghi CHW riêng khoảng 46,0 ms quy đổi từ bench RTL bridge. Chưa có timestamp đồng bộ EOF tới kết quả trên AE350 thật. | P10c-PRE2x, RTL simulation và mô hình | BLOCKED |
| G4 | F1 độc lập ≥0,75 cho 4 vi phạm và chuỗi xe–sự kiện–biển | Host app mock qua hai xe, hai frame có đủ bốn loại sự kiện. Số liệu held-out cấp model, gồm F1 lớp không mũ 0,431 và AP50 xe 0,082. Chưa có tập có nhãn nghiệm thu chuỗi nghiệp vụ. | FW P10c-PRE2x, D5 cố định | BLOCKED |
| G5 | Soak hỗn hợp trên board ≥3.600 giây | Chưa có lượt board. Điều kiện còn thiếu gồm ảnh đủ D1 và chỉ thị riêng cho thiết bị. | P10c-PRE2x | BLOCKED |
| Q1 | Biển ≥90%, WAPE ≤5%, tốc độ MAE ≤3 và P95 ≤5 km/h, đèn 10–30/3/1 s, fairness ≤40 s, xung đột/clearance bằng 0 | Public held-out plate+OCR 76,8%. TB đèn kiểm 10/30, 3, 1 s và fairness trong các ca chạy. Chưa đo WAPE, MAE/P95 và chuỗi với dữ liệu nghiệm thu. | D5 công khai, RTL traffic P10c | BLOCKED |

[P10c-PRE2x và bằng chứng](evidence_20261127_210541_p10c_pwzgi6ho/) · [Đặc tả v2.4](../../Specification/EITS_Specification_20261111.tex) · [Kiểm toán 27/11](EITS_Danh_gia_du_an_20261127.md)

## 1. Baseline và thay đổi nguồn

Thư mục bàn giao không có `.git`. Kho tiền thân HEAD `3aafb019acc114c9b418729ba43abc8b1277c7a2` giúp truy báo cáo lịch sử. Bản so sánh theo nội dung xác định đúng top `eits_soc_top_p10` có `HAS_ENGINE=1`, `HUB_BYPASS=0`, `SNAP_AW=4` và `ENGINE_MHZ=50`. Sau bổ sung tệp stub dùng cho nhánh cấu hình vào ảnh chụp, cả 123 đầu vào phẳng khớp EXP-7 syn3. So với EXP-3, 104/123 mục giống nhau, 19 có thay đổi. Từng diff của danh sách pin cũ có đối chứng SHA đúng từ snapshot OOC 22/11. Giữ nguyên danh sách pin lịch sử và tạo manifest mới theo bytes của đúng lượt build. [So sánh EXP-3–EXP-7](evidence_20261127_210541_p10c_pwzgi6ho/baseline_flattened_comparison.log) · [Phân loại 29 tệp](evidence_20261127_210541_p10c_pwzgi6ho/p10_pin_review.md) · [Toolchain và pin](evidence_20261127_210541_p10c_pwzgi6ho/toolchain_and_pins.log)

| Cấu hình | Bằng chứng chức năng | Chu kỳ/frame | Unrouted | CLS | BSRAM | DSP |
|---|---|---|---|---|---|---|
| EXP-3 | Route đủ, sinh ảnh, setup chưa đạt | Chưa đo toàn tuyến | 0 | 59.508/69.120 | 294/340 | 152,5/298 |
| EXP-4 | Regression lịch sử trước route | Chưa đo | 169 | 59.643/69.120 | 294/340 | 152,5/298 |
| EXP-5 | Thay đổi RTL DDR và guard so với EXP-4 | Chưa đo | 324 | 59.547/69.120 | 294/340 | 152,5/298 |
| EXP-6 | Ràng buộc vật lý và seed placement khác | Chưa đo | 1.194 | 59.484/69.120 | 294/340 | 152,5/298 |
| EXP-7, baseline từ syn3 | Canonical 40/40 và pin lõi 8/8. Pin P10 cũ 26/55. P&R kết thúc 21:23 với PR0004. | PRE coarse 4.392.867 trên BFM cô lập, toàn tuyến chưa đo | 256 | 59.064/69.120 | 311/340 | 152,5/298 |
| P10c-PRE2x, route_option 2 | PRE, ICD, ABI, FW trace, IRQ, formal và lint bên dưới | PRE 775.564, coarse engine 3.507.961–3.517.290 ở mô hình DDR có pipeline, toàn tuyến chưa đo | chưa đo, watchdog rc=124 | chưa đo | 224/340 ở synthesis | chưa đo |
| P10c-PRE2x, route_option 0 | Cùng netlist, route kết thúc với PR0004 | Cùng RTL | 408 | 59.397/69.120 | 310/340 | 152,5/298 |
| P10c-PRE2x, route_option 0, giữ SDP rộng | Route đủ và sinh .fs, STA setup trượt | Cùng RTL | 0 | 59.469/69.120 | 224/340 | 152,5/298 |
| P10c-PRE2x giữ SDP, nhân bản tài nguyên | Một tùy chọn P&R khác, PR0004 | Cùng RTL | 1.403 | 59.390/69.120 | 224/340 | 152,5/298 |
| P10c-PRE2x giữ SDP, SerDes retiming | Route đủ, bảng STA khớp từng byte với đối chứng SDP rộng | Cùng RTL | 0 | 59.469/69.120 | 224/340 | 152,5/298 |
| PRE2x + so khớp owner trước mux, bản thử | Byte-equivalence D5 cold và kiểm cùng chu kỳ. PR0004. | Coarse cold 3.507.961 ở cùng BFM | 2.092 | 59.323/69.120 | 224/340 | 152,5/298 |

Nguồn tài nguyên của EXP-3 đến EXP-6 là các `eits_soc_top_p10.rpt.txt` trong `impl_p10`. Phép kiểm route trên các log lịch sử loại EXP-3, EXP-4, EXP-5 và EXP-6 với mã 1. Lượt EXP-7 khởi chạy trước phiên đã kết thúc sau 11.725 s, `PR0004`, 256 net chưa route và thiếu STA/bitstream. Giảm 68 net so với EXP-5 và 938 so với EXP-6. So với EXP-3 đã route, CLS giảm 444 nhưng BSRAM tăng 17 khối. [EXP-7 kết thúc](evidence_20261127_210541_p10c_pwzgi6ho/exp7_route_result.log) [Lệnh và số liệu STA từng clock EXP-3](evidence_20261127_210541_p10c_pwzgi6ho/test_sta_gate.log)

Kiểm pin trên cây thật bằng `zsh Verification/bin/eits_dv pincheck` trả 1 ở đúng một so sánh với V2. CST P10 dòng 70 đưa `ddr_hclk` lên BUFG, trong khi V2 dòng 61 là LOCAL_CLOCK. Đây là thay đổi kế thừa từ Wave 1, có bằng chứng hold về 0 trong lượt đó. Toàn bộ 121 pin, 112 tên cổng vật lý, 9 cặp vi sai và 26 câu lệnh SDC qua các kiểm tương ứng. CST/SDC của PRE2x khớp EXP-7 và EXP-3 theo SHA. Chưa đóng cổng tương thích CST V2 nguyên văn. [Lệnh và log](evidence_20261127_210541_p10c_pwzgi6ho/independent_pincheck.log) · [CST P10](../../../SoC_Camera_AI_FPGA/src/constraints/eits_soc_p10.cst#L70) · [Worklog Wave 1](../../../SoC_Camera_AI_FPGA/worklogs/RTL_STATUS.md#L1506)

### STA từng miền của EXP-3

Đơn vị period và slack là ns. Số slack dương là đường xấu nhất xuất hiện trong phần chi tiết của Gowin. Những nhóm không có báo cáo min slack riêng ghi “chưa đo”. TNS và số endpoint vi phạm lấy từ summary, kể cả các clock chưa có đường chi tiết.

| Miền | Chu kỳ | Setup WNS hiện trong báo cáo | Setup TNS / endpoint | Hold WNS hiện trong báo cáo | Hold TNS / endpoint |
|---|---:|---:|---:|---:|---:|
| clk | 20 | +11,728 | 0 / 0 | chưa đo | 0 / 0 |
| exts_hclk | 20 | +4,985 | 0 / 0 | chưa đo | 0 / 0 |
| ddr_hclk | 20 | chưa đo | 0 / 0 | chưa đo | 0 / 0 |
| flash_spi_pad | 20 | chưa đo | 0 / 0 | chưa đo | 0 / 0 |
| flash_spi_clk | 20 | chưa đo | 0 / 0 | chưa đo | 0 / 0 |
| rtc_clk_32k | 30.517,578 | chưa đo | 0 / 0 | chưa đo | 0 / 0 |
| cmos_pclk | 11,900 | +1,034 | 0 / 0 | +0,181 | 0 / 0 |
| ae_core | 1,250 | chưa đo | 0 / 0 | chưa đo | 0 / 0 |
| neural_clk | 20 | −7,076 | −27.048,650 / 9.254 | +0,196 | 0 / 0 |
| cam_xclk | 41,667 | chưa đo | 0 / 0 | chưa đo | 0 / 0 |
| mem_clk | 2,500 | chưa đo | 0 / 0 | chưa đo | 0 / 0 |
| clk_x1 | 10 | −5,583 | −3.088,174 / 1.473 | +0,126 | 0 / 0 |
| clk_tmds_5x | 2,697 | chưa đo | 0 / 0 | chưa đo | 0 / 0 |
| clk_pix | 13,483 | +2,321 | 0 / 0 | chưa đo | 0 / 0 |

## 2. Kiểm chứng và giới hạn của các verdict

| Phép kiểm | Đối chứng và kết quả |
|---|---|
| Traffic | Ban đầu simulator trả 0 dù TB ghi 7 lỗi. TB dùng mặc định 50.000.000 chu kỳ/s và chỉ quan sát vài trăm chu kỳ. Cả bảy lỗi bắt đầu từ việc test kết thúc trước mốc rời IDLE hoặc trước mốc đợi ACK. Runner chặn cả verdict FAIL, thiếu verdict và verdict mâu thuẫn. Sau hiệu chỉnh timebase và kiểm chính xác thời lượng, 37.533 checks, 0 lỗi. Ca âm ép sai một kỳ vọng bị runner chặn. |
| Mean6 | Bổ sung đúng `eits_p10_mean_vector` vào closure, 132 checks. Oracle số nguyên tổng hợp 170.838 checks, bắt đủ 8 mutation. |
| DDR formal | Dùng `pop_q[3:0]` cùng một pop nghiệp vụ trên các lane, kiểm mô hình và trạng thái hàng đợi phù hợp. Chín formal jobs kết thúc với verdict PASS, gồm BMC+induction context/write stage và BMC scoreboard depth 10. |
| DDR native | Verilator trước sửa TB 641 lỗi, sau sửa 19.898.596 checks, 0 lỗi. Hai tác vụ DMA dùng chung `ch_beats` làm write 50 beat bị cấp 9. Giữ RTL, tách bookkeeping và IRQ theo kênh. Sửa bổ sung G8 để loại đúng kỳ vọng CPU bị hủy sau khi native DDR và các client khác đã quiescent. Ma trận DDR full cuối 11/11, 40.555.346 checks và 38/38 đối chứng âm bị bắt. Mutant G8 mất native write bị bắt với lỗi đầu MI_CMD_HOLD. Full Icarus runner kết thúc 124 ở phần DDR dài, G4 riêng kiểm 288.283 và 0 lỗi trên Icarus. |
| ICD, ABI, top/IRQ, FW trace | ICD 204/204, ABI C 93/93. Trên 105/105 RTL đúng SHA P&R, top 53 checks và 8 IRQ, FW trace 1.319 checks, 2 records 128 B và CRC32 đúng. CPU ở phép trace là stub. |
| Golden D2 | BLOCKED. Chủ dự án xác nhận cả hai thư mục nguồn đã dọn khỏi máy 17–18/11. Bản local chỉ giữ manifest/bundle, thiếu tensor .s8/.s16/.s32 của bộ 403 tệp. Tập public/holdout trên Drive và tập độc lập G4 chưa tồn tại. Không dùng số đo tương đương tổng hợp hay bundle check thay cho D2. |

Chi tiết 7 lỗi traffic và lệnh chạy/mutation, nguồn file/dòng, hash RTL dùng lại và từng verdict nằm trong [nhật ký DV](../../../SoC_Camera_AI_FPGA/Verification/results/run_20261127_p10_closure_dv.xmCvE1/dv_summary.txt). Lệnh lint tổng trên cây P10c và các log con có trong [candidate_lint.log](evidence_20261127_210541_p10c_pwzgi6ho/candidate_lint.log).

Hồi quy độc lập bổ sung đạt 46/46 unit canonical, 23.763.846 checks, 38 kịch bản canonical-flow có verdict và 743 kiểm đóng gói. Hai dòng V2 dùng DPB giả cũ được runner ghi SKIP. Convparent 6.586.248 checks, CDC top 116 giao cắt (7 waiver, 30 baseline), reset fanout top 508 net (max 2.275), reg map 1.692. Ca camera→PRE trước sửa có 79.199 lỗi từ DE vẫn cao trong khi driver testbench chờ. Rerun cùng RTL và oracle đạt 80.694 checks. [Canonical unit và convparent](evidence_20261127_210541_p10c_pwzgi6ho/independent_canonical_full.log) · [Canonical flow](evidence_20261127_210541_p10c_pwzgi6ho/independent_canonical.log) · [CDC](evidence_20261127_210541_p10c_pwzgi6ho/independent_top_static.log) · [Reset fanout](evidence_20261127_210541_p10c_pwzgi6ho/independent_top_rst_argv.log) · [Camera→PRE](evidence_20261127_210541_p10c_pwzgi6ho/test_cam_preprocess_rerun.log)

Các runner author đã được bổ sung closure và vector hợp lệ từ generator tương ứng. Head writer 294.125, source loader 4.742.435, node executor 86.523.738, weight loader 469.348 và tensor writer tổng hợp 613.453 checks. Regmap chạy cả bảng tự sinh và bảng truyền tường minh. Ma trận source-loader flow đủ 21 ca và 45 lượt Verilator (gồm prefetch và 8-slot ở ba ca), 8.654 checks, 0 lỗi. Engine smoke Icarus trong lượt generic cũ chạm timeout 3.600 s. Verilator đã chạy đủ 28 target engine trong lượt coverage đúng SHA. [Lệnh source-flow](evidence_20261127_210541_p10c_pwzgi6ho/source_flow_matrix.log) MEAN36 author tổng hợp vẫn FAIL 16 kiểm ngân sách trên EXP-7 và PRE2x: ideal 368 so với 347, S6 395/391 so với 380 và vẫn dưới bound contract 404. Không xuất hiện lỗi số học trong lượt đó. [Lệnh và verdict theo ca](eits_p10_author_closure.HIVWy8/author_closure_summary.txt)

CDC engine retest cùng DUT qua 1.066.205 checks Icarus, 1.056.839 Verilator và 1.079.327 với cấu hình FIFO đọc sản phẩm FAW_RD=4/RD_STYLE=1. Scoreboard ban đầu dùng lịch sử Gray chưa hợp lệ trong reset, đòi error bit ở cổng PRE không có bit đó và bỏ write đã nhận nhưng chưa ACK. Các ca bơm lỗi Gray hai bit, fake PRE data khác 0 và byte ngoài tập {old,new} bị bắt. [Lệnh và log CDC](eits_p10_xing_triage.pWRW0p/)

Verilator coverage riêng PRE, đúng SHA staging: VM-03b 152/157 line, 370/378 branch, 538/596 control-toggle và 3/3 user, 0 waiver. Ba test watchdog bổ sung mỗi test 7 checks, đều trả PRE error một lần và 0 accepted write. Hợp hai lượt 153/157 line (97,45%), 372/378 branch (98,41%), 538/596 control-toggle và 3/3 user. [PRE coverage gốc](p10c_pre2x_pre_full_cov.f3UB59F7/pre_only_report.log) · [PRE coverage bổ sung](p10c_pre2x_pre_timeout_cov.To8CwcB2/combined_prep.UgWkvwK7/pre_report.log)

Verilator coverage toàn bộ dùng staging đúng SHA của P10c-PRE2x. 52/52 log có verdict dương, 31.700.904 checks. Theo waiver gốc, line 1.840/2.029 (90,69%), branch 4.742/5.314 (89,24%), control-toggle 18.829/22.980 (81,94%) và user 51/51. Báo cáo thô giữ line 1.840/2.037 (90,33%), branch 4.742/5.314, control-toggle 18.829/24.772 (76,01%), toggle instrumented 115.164/182.286 (63,18%) và user 51/51. 1.800 điểm trừ theo policy cũ, gồm bus điều khiển/observability đã chốt cấu hình. Waiver COV-02 lệch số dòng nên loại 0 điểm ở bảng gốc. Phép chẩn đoán chỉ remap vùng observability tương ứng loại thêm đúng 1 line, mẫu số 2.028. Không áp policy chẩn đoán lên gate kết quả. Runner sau sửa yêu cầu rc=0, verdict dương, checks>0, errors=0 và vắng verdict FAIL trước khi nhận một dataset. Đối chứng FAIL dù rc=0 bị loại. [Báo cáo kế hoạch](p10c_pre2x_coverage.jCAXcfXA/coverage_closure_report.md) · [Lệnh toàn lượt](p10c_pre2x_coverage.jCAXcfXA/commands.log)

## 3. Thông lượng và phương án tiếp theo

Trong BFM PRE cùng tải, nhóm trạng thái EXTRACT/ACC/CALC của baseline chiếm 491.520 + 983.040 + 245.760 = 1.720.320 chu kỳ. Tổng thời gian BUSY lớn hơn vì fetch/scale/pack và giao dịch DDR. Dùng nhánh full crop 2:1 đúng 1280×720 → 640×384. Nhánh dùng công thức 4 mẫu với trọng số 1/4, một lần RNE rồi padding/chuyển S8. Tỉ lệ hoặc crop khác vẫn qua đường tổng quát. [Bảng trạng thái, lệnh và dữ liệu PRE](EITS_P10_PRE_20261127.md)

| PRE, cùng BFM | Chu kỳ coarse | Thời gian ở 50 MHz | Cửa sổ 6 frame 30 fps | Tài nguyên open mapping và rủi ro |
|---|---:|---:|---:|---|
| Baseline | 4.392.867 | 87,857 ms | 2 hoàn tất, 4 missed | 2.587 FF, 24 RAM, 18.037 cell |
| Chỉ pack song song | 3.655.587 | 73,112 ms | 2 hoàn tất, 4 missed | 3.420 FF, 23 RAM, 19.254 cell, không xử lý loop per-pixel |
| PRE2x + pack | 775.564 | 15,511 ms | 6 hoàn tất, 0 missed | 3.421 FF, 23 RAM, 22.816 cell, thêm datapath tổng 4 mẫu |
| PRE2x + line buffer native 256, bản đối chứng | 603.244 | 12,065 ms | Chưa đo trong cùng cửa sổ | 3.939 FF, 23 RAM, 23.953 cell. Thêm 518 FF so với PRE2x. Chưa có route. |

Cùng top và cùng tải camera/DDR/VFB, baseline nhận PRE 1/2, bỏ 1 vì busy, mất 4.633.576 chu kỳ (92,672 ms) từ EOF tới PRE done. PRE2x hoàn tất 2/2 frame 720p với EOF cách 1.666.666 chu kỳ. Biến thể native đối chứng hoàn tất 2/2, mất 874.714 và 875.758 chu kỳ (17,494 và 17,515 ms). EOF→PRE done lần lượt 1.023.060 và 1.022.032 chu kỳ. Có 844.053 pixel underrun VFB trong đoạn khởi động trước EOF đầu. Sau đó 0 underrun/drop trong ca này. Engine idle và AE350 là stub. [Lệnh mô phỏng và kết quả](p10_pre_capture_corrected.aNI9bfWS/commands.log)

PRE2x kiểm 28.692 giá trị bằng oracle trên Verilator và Icarus, SAT cho mọi bộ 4 mẫu U8. Bộ độc lập VM-03b đầy đủ đạt 4.979.207 kiểm tra, 0 lỗi trên 1.027 ca và 181 ca cấu hình, có randomized DDR, ties-to-even, padding, crop, arena và backpressure. [VM-03b](p10_pre_vm03b.BZQQgbBH/summary.txt) Ca cùng vector và DDR profile 7 giảm 4.586.230 xuống 971.754 chu kỳ. `ROW_WAIT` giảm 388.824 xuống 93.624 ở biến thể native đối chứng. Chọn giữ PRE2x trong lượt P&R vì biến thể native chưa có bằng chứng tích hợp tương đương và riêng mức giảm thêm 3,45 ms không xử lý được thời gian engine+head. [Bằng chứng PRE](EITS_P10_PRE_20261127.md)

Engine độc lập chạy chính chương trình D5, weight stage và records thật, tensor đầu vào tổng hợp đủ kích thước ở cả bốn model. Clock 50 MHz, auto ACK, DDR có hai kiểu BFM. Số transaction và dump head giống từng byte giữa hai BFM cho cả 5 job. [So sánh từng job](evidence_20261127_210541_p10c_pwzgi6ho/engine_compare.log)

| Job | DDR phục vụ tuần tự | DDR cho trả beat nối tiếp | Chu kỳ có pending read mà chưa có valid, BFM pipeline |
|---|---:|---:|---:|
| Coarse lạnh | 4.145.242 · 82,905 ms | 3.507.961 · 70,159 ms | 185.019 |
| Coarse nối frame, giữ state | 4.156.026 · 83,121 ms | 3.517.290 · 70,346 ms | 187.887 |
| Helmet | 117.309 · 2,346 ms | 94.613 · 1,892 ms | 561 |
| Plate | 302.344 · 6,047 ms | 247.535 · 4,951 ms | 756 |
| OCR | 205.460 · 4,109 ms | 184.240 · 3,685 ms | 883 |

Các chu kỳ pending read có thể trùng với tính toán. So hai BFM trên cùng DUT cho thay đổi lap thực 0,64 triệu chu kỳ coarse. Replay `SIM=verilator JOBS=3 zsh Verification/p10/run_p10_ddr_replay.sh <fresh>` tái lập 443.593.477 checks, 0 lỗi, coarse 27,588 ms và 4 model 31,97 ms. Replay là các request sinh từ trace, khoảng compute open-loop, DDR arbiter và VFB/camera background. Chưa bao gồm PRE, RTL compute thật, CPU head/decode, hoặc ROI lặp theo số xe. Phép DDR-only L=16 V=nominal 1.125.008 UI cycles vượt mục tiêu phụ 1,0 triệu. [Replay](evidence_20261127_210541_p10c_pwzgi6ho/d5_replay.log) · [Lịch engine BFM pipeline](evidence_20261127_210541_p10c_pwzgi6ho/engine_pipelined.log)

Profile D5 cold đo đúng 3.507.961 chu kỳ. Tám node ADD chiếm 950.223 chu kỳ cao hơn replay quy đổi. Riêng node 43 p2_add dùng 577.391 chu kỳ, gồm 184.320 đọc DDR tuần tự, 380.160 chờ/tiến requant và 11.520 đưa lệnh ghi. SLOTS 2→4 giảm coarse xuống 3.182.561 chu kỳ. ADD8 mở đường chọn requant cho lane 4–7, giảm coarse xuống 3.254.521 và riêng p2_add còn 439.151 chu kỳ. Lần ADD8 đầu sai dữ liệu vì mux gọn chưa nối lane 4–7. Sau khi sửa, mỗi thí nghiệm khớp 45 tensor trung gian và dump head với đối chứng trên cùng input cold. Ghép cả hai biến thể trên cùng dữ liệu cold cho 2.929.121 chu kỳ (58,58242 ms ở 50 MHz), giảm đúng 578.840 chu kỳ. Mức giảm cộng dồn ở cả 47 node. Cả 46 đầu ra khớp từng byte. Các phương án ở nhánh thử nghiệm và chưa có số liệu route. [Đối chứng ghép](eits_p10_engine_combined.IM5P4b/cycle_comparison.tsv) [Lệnh, kết quả và SHA](eits_p10_engine_profile.zuFNti/profile_summary.txt)

Cầu CPU P10c ở L=16 đọc tuần tự trung bình 4,12 hclk/từ với read-combining, bản cũ 18. AHEAD=1 có lợi khi đọc nối tiếp nhưng tăng native requests và chậm ở GAP=6, vì vậy giữ mặc định AHEAD=0. Việc ghi 230.400 từ S32 để lắp đủ CHW quy đổi khoảng 46,0 ms từ 9,98 hclk/từ ở 50 MHz trong BFM một client. Tổng head/read/CHW/decode của mô hình S3 83,69 ms. Các con số là phép thử hoặc mô hình riêng, không phải sao chép tổng để công bố EOF→result. [Lệnh và log bridge](evidence_20261127_210541_p10c_pwzgi6ho/head_bridge_final.log) · [Phân tích firmware](evidence_p10_fw_final.BontJF/FIRMWARE.md)

Để xét thay đổi kiến trúc tiếp theo, có hai ranh giới cần chứng minh. Chồng PRE/engine cần chứng minh ownership hai input buffer và không ghi đè các trang CHW của chương trình D5. Tăng tốc head có thể ghép ghi ở phần cứng với ràng buộc ordering/flush và vẫn dựng đủ CHW theo CR-P0-09. Hai head coarse thật của bench RTL, 270 record mỗi frame, khớp CRC32. Đổi thứ tự store sang channel-first giữ nguyên cả 230.400 từ CHW và đưa số nhóm ghi liên tiếp cùng beat 32 B từ 216.960 xuống 28.800 trong mô hình. Cầu hiện tại vẫn thực thi từng store. [Mô hình và lệnh](evidence_20261127_210541_p10c_pwzgi6ho/model_head_write_combining.log) Phương án chỉ xuất candidate/peak thay raw head làm thay đổi CR-P0-09 và cần quyết định riêng trước khi thử trên đường chạy chính.

## 4. Firmware thật và nghiệp vụ

Firmware dùng track đang active theo từng detection/job/frame, ROI plate chỉ nhận khi tọa độ biển thuộc xe đó, xóa thông tin OCR qua từng xe, ghép vị trí/tốc độ/làn và trạng thái đèn quan sát theo frame. Chuyển camera ring FIFO cũ nhất, xử lý UART và camera khi đợi engine, kiểm `JOB_DONE_ID` khi ISR đã clear IRQ. Đợi DDR link tối đa 3.000 ms trước lần ghi DDR đầu tiên. FIFO đợi CAMR.DONE_SEQ trước khi giữ hoặc ACK frame. PRE tính vùng scratch plate 786.432 byte khi kiểm heap. FW2 độc lập chạy đủ 8 suite. Riêng PRE 27.526 checks và camera 226.270 checks, 0 lỗi strict. Bản bỏ điều kiện bảo vệ bị bắt, gồm ba ca ordinal quay vòng. API legacy lấy frame mới nhất vẫn có 200 ghi nhận khi mô hình drain kéo dài. [FW2 và đối chứng](evidence_p10_fw_dma.dM54t1/DMA_FIRMWARE.md) Tính năng lane/site dùng `EITS_P10_SITE_CONFIG`. Ảnh hiện tại không đóng dữ liệu hiệu chuẩn giả. [Firmware](evidence_p10_fw_final.BontJF/FIRMWARE.md)

Host app test 1.649 checks trên hai xe qua hai frame với thứ tự detection đảo. Frame 1 nhận hai sự kiện không mũ và biển 11A/22B. Frame 2 nhận vượt đèn, ngược chiều và quá tốc độ cho xe 1, quá tốc độ cho xe 2 và bỏ trường biển vì sai vùng chủ. Tám packet được ACK, một packet retry giống byte, sai CRC và sai sequence bị từ chối. Header 32 B và prefix violation 16 B giữ định dạng. Trailer app chứa frame sequence LE32 và text OCR có length. Công cụ đọc capture phân biệt STATUS/violation, xác minh CRC16/CRC32, seq, plate hash và sinh ACK tương ứng. Cả hai ca CRC sai bị từ chối. [Các test app và build](evidence_p10_fw_final.BontJF/FIRMWARE.md) · [Test decoder](evidence_20261127_210541_p10c_pwzgi6ho/test_uart_decode.log)

Đã kiểm boot trên host (350 checks và boot pipe 130), RV32 GCC -Werror 43.044 byte, stack còn 29.712 byte, ảnh cuối SHA256 `b60b84c20487b7a41a0356ecd797a7c3e0c624391104ed86fb946ad90528b7cd`. Firmware lắp đủ head CHW. OCR hiện đọc envelope của bốn góc, do PRE_HOMO theo v2.4 chỉ được áp dụng cho PRE plate. Chưa có kết quả xác nhận OCR phối cảnh, biển hai dòng, hoặc định lượng sai số tốc độ/đếm làn tại site. [Lượt build cuối và giới hạn](evidence_p10_fw_final.BontJF/FIRMWARE.md)

## 5. Thí nghiệm timing

EXP-3 route đủ và giữ 0 endpoint hold vi phạm. Neural worst setup từ guard FF qua tile control/source hub tới enable RAM/RQ transport, khoảng 83% là delay route. DDR worst từ FSM VFB đến monitor và write staging, khoảng 78–80% là delay route. EXP-4 thêm FF tap monitor và nhân bản guard. Cây EXP-7 giữ tap đã đăng ký, ready VFB độc lập mã và các đường P_RUN nội bộ, nên cần STA sau route mới để xác định thứ hạng path hiện hành. Không suy thứ hạng từ synthesis. [STA EXP-3](../../../SoC_Camera_AI_FPGA/impl_p10/20261125_ppa_w4e_exp3/eits_soc_top_p10.tr) · [Thay đổi EXP-4](../../../SoC_Camera_AI_FPGA/worklogs/RTL_STATUS.md)

Thử nghiệm mới chỉ thay PRE trong 123 đầu vào, cùng SDC/CST và Gowin V1.9.12.03. Giả thuyết là PRE2x xử lý đúng hơn 5 lần cùng đầu vào và pack giảm RAM, với chi phí tăng FF/LUT. Synthesis EXP-7 syn3 → PRE2x cho Logic 72.532 → 73.389, Register 56.439 → 57.285, BSRAM 225 → 224, neural Fmax dự báo 74,659 MHz và UI 179,139 MHz ở cả hai. Lệnh P&R và verdict quan sát được nằm trong [route_experiment.log](evidence_20261127_210541_p10c_pwzgi6ho/route_experiment.log). Thử thêm route_option 0 trên đúng netlist/SDC/CST đó, giữ place_option 4. Hướng thử nhằm kiểm khả năng route trong thời gian ngắn hơn theo kết quả lịch sử `stage2_j`. Route_option 0 kết thúc sau 29 phút 29 giây với 408 net thiếu route, lỗi PR0004 và chưa có STA. Lượt route_option 2 chạm watchdog 90 phút ở routing pha 0 và trả mã 124, chưa có báo cáo số net hay STA. So với EXP-7, hai lượt khác cả RTL PRE và thuật toán router nên không quy 152 net tăng cho PRE. Một lượt thứ ba tắt duy nhất chuyển SDP 32/36 sang 16/18, giữ route_option 0, để đo giả thuyết tắc tài nguyên BRAM. [Router 0](evidence_20261127_210541_p10c_pwzgi6ho/route_option0/commands.log) · [Thử giữ SDP rộng](evidence_20261127_210541_p10c_pwzgi6ho/route_wide_bsram/commands.log) Runner giữ từng thư mục, kiểm exit và yêu cầu có báo cáo timing thực, route đủ, 0 endpoint setup/hold cùng đúng clock mới cho D1 qua. [Đối chứng build và SHA](evidence_20261127_210541_p10c_pwzgi6ho/candidate_input_comparison.log)

Giữ SDP rộng đưa BSRAM **310 → 224**, net chưa route **408 → 0** trong đối chứng cùng netlist và `route_option 0`. Logic 73.838 → 73.837, CLS 59.397 → 59.469 và DSP 152,5 giữ nguyên. Lượt đo mất 21 phút 22 giây, `gw_sh` trả 0 và sinh .fs. Checker trả 1 theo STA. Các trường WNS, TNS và endpoint của 14 clock có trong [route_sta.txt](evidence_20261127_210541_p10c_pwzgi6ho/route_wide_bsram/route_sta.txt).

| Nhóm đường xấu ở lượt đã route | Fmax / ràng buộc | WNS | TNS / endpoint | Truy vết |
|---|---:|---:|---:|---|
| Neural | 33,172 / 50 MHz | −10,145 ns | −52.834,875 ns / 9.962 | Từ `u_nx/exec_sel_r1_q` (fanout 130), qua owner command numeric domain và LIF tới CE của `u_tc/input_pixel_q`. 12 level, 25,980 ns route (87,0%), gồm một hop 10,818 ns trong u_nd. |
| DDR UI | 59,874 / 100 MHz | −6,702 ns | −1.001,344 ns / 682 | Trong DDR PHY Gowin từ `dqts0_r` lane 0 tới TX2/TX3 OSERDES của DDR DM1 (H9, bank 6). 15,558 ns route (94,9%) trên hai level, fanout cone 108. |

[Chi tiết đường neural](evidence_20261127_210541_p10c_pwzgi6ho/route_wide_bsram/eits_soc_top_p10.tr#L5578) · [Chi tiết DDR PHY](evidence_20261127_210541_p10c_pwzgi6ho/route_wide_bsram/eits_soc_top_p10.tr#L1717). Hai nhóm từ lần EXP-3 đã đổi thứ hạng. Trọng tâm chuyển sang cone chọn owner/coherence và route fanout nội bộ PHY. FPGA giữ nguyên IP và timing exceptions qua các lượt đối chứng. Trên cone neural, miter SAT 4.301 biến và 10.891 mệnh đề chứng minh phương án so job từng producer rồi mux kết quả 1 bit giữ guard và handshake cùng chu kỳ. Hai đối chứng lỗi bị bắt cả khi offer RELEASE lần đầu và khi đang chờ ACK. Chưa triển khai phương án này vào RTL đã ghim. [Miter và lệnh](eits_p10_release_timing_proof.0q8L2P/timing_path.md)

Tại lane DDR PHY, LUT n258_6_s0 có 108 tải. Vị trí chân DM1 ở H9 giữ nguyên CST. Lượt thử thứ tư thêm duy nhất -replicate_resources 1 trên cấu hình giữ SDP. cmd.do khác duy nhất ở cờ -replicate khi chuẩn hóa đường dẫn, process config khác Replicate_Resources=false→true. Giả thuyết là nhân bản logic hạ fanout để rút đoạn 15,555 ns của nhánh tới chân cố định. Lượt kết thúc sau 27 phút 1 giây, mã 1, còn 1.403 net và chưa có STA. Kiểm tiếp một thay đổi riêng là serdesRetiming trên cấu hình SDP rộng. Process config và cmd.do giới hạn khác biệt đúng cờ này. Lượt SerDes kết thúc sau 19 phút 57 giây, route đủ. Toàn bộ bảng verdict D1 trùng từng byte với đối chứng giữ SDP. WNS neural và DDR UI giữ −10,145 và −6,702 ns. [So sánh STA](evidence_20261127_210541_p10c_pwzgi6ho/route_serdes/ab_result.log) [Lệnh SerDes](evidence_20261127_210541_p10c_pwzgi6ho/route_serdes/commands.log) [Truy vết và xác nhận tùy chọn](p10c_ddr_ui_phy.kMOttXlw/DDR_UI_PHY.md) · [Lệnh A/B](evidence_20261127_210541_p10c_pwzgi6ho/route_replicate/commands.log)

Phép so khớp owner trước mux đã được triển khai ở bản sao có receiver P10 riêng. Hai tệp đầu vào FPGA khác baseline PRE2x, gồm engine top cập nhật và receiver mới. Receiver public/canonical giữ SHA. Lint không tăng danh sách 80 cảnh báo hiện có. Kiểm cùng chu kỳ 14.969 checks, gồm 16 ca RELEASE. Đối chứng bỏ kiểm job bị bắt ngay offer đầu. Coarse cold giữ 3.507.961 chu kỳ và 46/46 đầu ra khớp từng byte. Lượt Gowin riêng giữ cùng cấu hình SDP rộng và timing constraints để đánh giá WNS. Ở synthesis, Logic 73.389 → 73.427, Register 57.285 → 57.156 và 224/340 BSRAM giữ nguyên. P&R kết thúc sau 33 phút 43 giây, PR0004, 2.092 net chưa route. Sau packing có 59.323 CLS, 224 BSRAM và 152,5 DSP. Chưa có số WNS của biến thể. Giữ ảnh đối chứng PRE2x SDP rộng và giữ nhánh so khớp tách biệt. [Đối chiếu synthesis](evidence_20261127_210541_p10c_pwzgi6ho/route_neural_preselect/synthesis_comparison.log) [Nguồn, kiểm chứng và SHA](eits_p10_release_preselect_impl.sZIRCm/implementation_summary.md) · [Lệnh P&R](evidence_20261127_210541_p10c_pwzgi6ho/route_neural_preselect/commands.log)

## 6. Hiện vật và dữ liệu nghiệm thu

- [P10c-PRE2x](evidence_20261127_210541_p10c_pwzgi6ho/p10c-pre2x/) định danh bằng manifest FPGA, firmware RV32 và hai bundle. Ảnh route giữ SDP nằm trong gói thử, SHA-256 `5e4b6f6f4ce9c621c2327655c2c597a4ed28f0e4ebf484f8cacc2603e9971e9a`. [Lệnh dựng lại ảnh và phán quyết STA](evidence_20261127_210541_p10c_pwzgi6ho/p10c-pre2x/fpga/route_wide_bsram/README.md) SHA program `e6b0a9797c0fad9fed7eedbf565252871d90f5e468c3fe2e5aefd67ae34de13b`, records `c999f54a8845130c859ef1a520d8c2dbe240f3fe0534043a6cf6fd612d83ebee`. Cả hai được tái sinh và kiểm parser/checksum. Heap replay D2 vẫn BLOCKED.
- [Trình tự board](evidence_20261127_210541_p10c_pwzgi6ho/board_runbook.md) ghi cách đo boot, camera, HDMI, AE350, UART và soak. Chỉ Chủ dự án có thể mở bước flash và bring-up.
- Public held-out cho biết AP50 vehicle/rider/head 0,082/0,074/0,066, helmet no_helmet F1 0,431, OCR trên crop 91,8% và ghép plate+OCR 76,8%. Người phụ trách dữ liệu cần cấp bộ độc lập có GT từng vi phạm, liên kết xe–event–plate, nhãn đếm theo lane, mốc tốc độ và timestamp chuẩn. Người phụ trách site cần cung cấp stop line, hướng, pha và hiệu chuẩn tốc độ. Các metric nghiệm thu G4 và Q1 còn chưa đo trên tập này. [Báo cáo held-out](../../../AI/README.md)

Tại mốc bàn giao, sáu lượt P&R của phiên có log kết thúc. Lượt đối chứng SDP rộng là ảnh duy nhất trong gói. G2 cần giảm chi phí schedule nội bộ engine và ghi/đọc head. D1 cần sửa đường owner/coherence và đường PHY đến DM1 ở 100 MHz. G3, G5 và các phép đo chất lượng hiện trường còn phụ thuộc board, quyền thực thi và dữ liệu đã nêu ở bảng cổng.
