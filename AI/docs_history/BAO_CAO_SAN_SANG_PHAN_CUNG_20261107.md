# Software đã sẵn sàng đưa lên phần cứng để demo chưa?

Tính đến HEAD `eb80727b` (07/11/2026), theo yêu cầu của CDA ngày 07/11: "Báo cáo xem software đã sẵn sàng đưa lên phần cứng để demo chưa". Cách làm: ba tác tử đọc tài liệu và mã (phần cứng; đường mô hình SCNN; phần mềm demo) với trích dẫn file:dòng, một tác tử viết, rồi 8 khẳng định chính được kiểm lại độc lập (6 đứng vững, 2 được thu hẹp câu chữ và đã sửa ở đây). Lần này không chạy lại test, demo hay công cụ phần cứng. Đường dẫn trong repo tính từ `/Users/m1/Documents/EyeInTheSky_Next`, đường dẫn ngoài repo ghi tuyệt đối. Chỗ nào là suy luận thì ghi "(suy luận)".

## 1. Kết luận

**Chưa.** Nói đơn giản: thứ chạy được hôm nay là chương trình trên máy Mac. Bản chạy pipeline SCNN trên board Tang Mega 138K Pro thì chưa có.

- **Phần cứng:** chưa có top RTL toàn chip đã tích hợp (`top_whole_chip = null`), chưa có whole-chip fit và CST toàn chip; Specification chỉ có sơ đồ hệ đích làm ý đồ thiết kế. Ở mức từng stage, 14/28 stage chưa đạt 100 MHz và 2 stage chưa có số.
- **Firmware và mô hình số:** chưa có firmware khởi động được. Chưa có package số thật, QAT thật hay bản xuất cho các mô hình đã huấn luyện.
- **Chất lượng mô hình:** coarse và tracker của dự án chưa đạt mục tiêu. AP50 xe tốt nhất trong các graph coarse SCNN của dự án là 0,071 so với mục tiêu ≥ 0,40 (detector thay thế YOLO26x của demo Mac không phải graph SCNN). MOTA tốt nhất là −1,02 so với ≥ 0,50.
- **Cổng sản phẩm:** cả 5 cổng G1–G5 đều chưa đóng (0/5).
- **Quy tắc dự án:** HARD_RULES.md đặt phần cứng ở trạng thái PARKED / FROZEN_FOR_SW_DEMO và cấm nạp (flash) hay bring-up board; thay đổi phần cứng cần chỉ thị mới (HARD_RULES.md:14). Mở lại phần cứng nằm trong danh sách chờ quyết định của Chủ dự án (TASKS E).
- **Demo chính trên video thật (`software/demo_host`):** mặc định dùng detector thay thế YOLO26x (AGPL-3.0). README của nó khai rõ đây không phải đường sản phẩm SCNN/FPGA và không đóng cổng nào. Ba demo khác có trong repo (demo ROI tổng hợp với trọng số 0, `software.public_data.demo_video`, mô phỏng IoT `software/iot`) cũng đều chạy trên HOST, không chạy trên board.
- **Cách hiểu "demo trên phần cứng":** báo cáo này hiểu là chạy pipeline SCNN của dự án trên board. Nếu ý là dùng board làm bộ giải mã/hiển thị video còn mô hình chạy trên Mac như đợt tháng 9/2026, thì đó là dự án ngoài repo (SD_HDMI, xem mục 5). Tài liệu đã đọc không nói chỉ thị phần cứng của repo có áp dụng cho dự án đó hay không.

## 2. Bảng hiện trạng theo phần

| Phần | Hiện trạng | Sẵn sàng cho demo trên phần cứng? | Căn cứ |
| --- | --- | --- | --- |
| Phần cứng (board, bitstream, Fmax) | Board: Sipeed Tang Mega 138K Pro Dock (GW5AST-LV138FPG676AC1/I0). Dock thực, BOM, đấu nối camera, pin map và CST toàn chip chưa chốt. Chưa có top toàn chip, chưa có whole-chip fit. Fmax chỉ đo từng stage trong harness 4 chân ("Không phải whole-chip, không phải board"). Ở 100 MHz: 12/28 stage đạt, 14 chưa đạt (thấp nhất 27,6 MHz), 2 chưa có số (PR0004). Công suất chưa đo. Repo không có bitstream sản phẩm. 474 file .fs trong `/Users/m1/eits_native_runs` là build từng stage và build ví dụ LED của hãng (ba bản `led` dùng part GW5AST-LV138FPG676AES, khác part sản phẩm), không phải bitstream toàn chip. Không thấy dấu hiệu theo tên mục là đã nạp lên board, chưa tìm trong nội dung file (suy luận). | Chưa. Chưa có top toàn chip và bitstream sản phẩm. | README.md:3; docs/Plan.md:17; docs/Specification.md:38-39, 59, 61, 98, 849, 884, 901; reports/STATUS.md:9; hardware/fpga/flow/README.md:15-16; `ls` trên `/Users/m1/eits_native_runs`; `/Users/m1/eits_native_runs/led_20261017T015350Z/evidence/build/build_record.txt:2,4` |
| Bốn mô hình SCNN (coarse, helmet, plate, OCR) | Chỉ có trọng số dev FP32, chưa có dev độc lập hay tập test niêm phong (sealed). Coarse: AP50 xe 0,023 (v1), 0,071 (v2), 0,043 và 0,047 (A90, A95) so với ≥ 0,40 (STATUS chấm v1 với ≥ 0,30), không đạt. Helmet: accuracy 0,875 và macro F1 0,674 trên HF test (cần ≥ 0,85 và ≥ 0,80). Plate: lệch góc trung vị 2,72 px (đạt) trên CCPD; dữ liệu rc3 của dự án có 0 dòng nạp được. OCR: exact 0,902 (cần ≥ 0,90) trên CCPD, nhưng 0/81 trên biển Việt Nam ICDC test_old. | Chưa. Coarse và OCR biển Việt Nam chưa đạt, chưa có dữ liệu độc lập. | reports/STATUS.md:3, 14, 47-55, 66-72, 78, 89-93, 171, 177-179; reports/RESULTS.md:3, 24, 169, 187; reports/TASKS.md:16, 29-30; docs/Plan.md:104-108; `/Users/m1/Documents/EITS-train-public-20261101/eval/final_20261102/targets_table.json` |
| Package số và xuất mô hình | Năm package số hiện có chỉ là cấu trúc (DEV_STRUCTURAL_VALUE_UNSET; đếm trong file: 444 lần xuất hiện chuỗi VALUE_UNSET, gồm 439 giá trị chưa đặt và 5 nhãn phạm vi). v2, A90, A95 chưa có package, QAT hay bản xuất (Q8, CHỜ CDA). Trainer từ chối QAT trên dữ liệu thật cho tới DEC-10. `production_export_authorized` = false; xuất production cần B09 (HOLD) và B11 (OPEN). | Chưa. Chưa có package số thật, QAT thật, bản xuất. | configs/dev/scnn_numeric_packages_v1.json:12, 2603, 5197, 6614, 7990; docs/Specification.md:1163; reports/TASKS.md:44, 97-98; software/training/README_quant.md:50-51; configs/model_training.json:27-30; docs/Plan.md:35, 64-65, 91-100 |
| Firmware và IoT | Firmware đích chưa có main/BSP/startup/linker (chỉ có main của harness HOST); macro bật MMIO vật lý mặc định 0, bật lên là lỗi biên dịch, và chưa có địa chỉ MMIO vật lý. Firmware chỉ có callback trừu tượng và HOST mock, không có target bootable, chưa có tầng Ethernet. `software/iot` là DEV_DEMO cục bộ: `board_sim` chạy runtime C trên HOST với traffic tổng hợp, broker/DataHub/Grafana cục bộ thay dịch vụ thật. Chưa chạy với IoT Hub thật, chưa commit, không có test hay run log trong repo. | Chưa. Chưa có firmware bootable, chưa có Ethernet. | docs/Specification.md:98, 961; firmware/staging/phase1/README_VI.md:3-5; software/iot/README.md:9-11, 88-91; reports/STATUS.md:17 |
| Phần mềm demo (host demo) | Chạy trên Mac (chỉ có lần chạy M1 Pro/MPS được ghi lại; Python 3.9 trong venv ICDC) và phụ thuộc file ngoài repo. README khai "không phải đường sản phẩm SCNN/FPGA". Mặc định: detector thay thế YOLO26x (AGPL-3.0), helmet_r2 là mô hình dev duy nhất của dự án, biển số và OCR từ gói ICDC 27/08 (`--ocr next` có thể nạp OCR dev của dự án). 720p realtime: lần chạy 30 s hiển thị 30,0 fps, phân tích 11,4 fps; lần chạy 901 s phân tích 12,38 fps (khoảng 41% số khung nguồn). RSS 1.011–1.096 MiB (720p) và 1.366–2.138 MiB (4K), tăng 4–6 MiB/phút chưa rõ nguyên nhân. Webcam chưa từng chạy. 171 test. Suy luận: không chuyển nguyên trạng lên board được (cần Python, PyTorch, OpenCV, MPS; board có 1 GB DDR3, DLM 64 KiB). | Chưa. Chạy trên Mac, không phải đường lên board. | software/demo_host/README.md:3, 19, 23, 177-185, 193, 217, 226-233; reports/RESULTS.md:198, 205; reports/STATUS.md:13, 78, 115-116, 156; reports/TASKS.md:42, 71; docs/Specification.md:43, 946 |
| Tracker và luật vi phạm | Tracker chỉ có bản Python (`TrafficTrackerV2`, "HOST component, synthetic only"), chưa qualified. Không thấy tracker hay NMS trong C/C++/RTL (suy luận). Box ground-truth cho MOTA 0,90–0,95, nhưng coarse của dự án cho −1,02 (v1), −3,27 (v2), −2,45 (A90), −6,03 (A95), mục tiêu ≥ 0,50. Luật trong demo_host là bản Python phản chiếu ngữ nghĩa `firmware/src/runtime.c`, không gọi mã C. Firmware C chạy trên HOST qua `board_sim` với traffic tổng hợp. RED_LIGHT và SPEED thiếu tham chiếu vật lý nên chỉ ở mức SIMULATED/DECLARED. | Chưa. Chỉ có bản Python; chất lượng phụ thuộc detector. | software/ml/traffic_tracker_v2.py:1, 69-73; docs/Specification.md:103, 983; docs/Plan.md:69; firmware/src/roi_result.c:768; software/demo_host/violations.py:3-8; software/iot/board_sim.c:1-9; reports/STATUS.md:55, 57, 72-73, 94-95; reports/RESULTS.md:155; reports/TASKS.md:25, 28, 69-70 |

## 3. Vì sao chưa

1. **Chưa có top RTL toàn chip đã tích hợp.**
   - `top_whole_chip = null`. Không có "top nối AE350, DDR3, PLL trong 40 RTL".
   - Các cạnh capture, DMA, DDR bridge, scheduler, CPU, SD, IO là "yêu cầu tích hợp, chưa nối". Chưa có CST toàn chip.
   - Năm điểm lệch RTL đọc từ mã (chưa mô phỏng) phải kiểm trước khi nối top (RTL-1, HOLD).
   - Căn cứ: docs/Specification.md:59, 98, 252, 901, 989-997; reports/STATUS.md:9; reports/TASKS.md:126.
2. **Timing chưa đạt (đo ở mức từng stage), flow Gowin còn lỗi (PR0004, gw_sh dừng đột ngột).**
   - Ở 100 MHz: 12/28 stage đạt, 14 chưa đạt (thấp nhất `dw_formatter` 27,6 MHz, `conv_controller` 27,9 MHz). 2 stage chưa có số vì P&R dừng ở PR0004 (`conv_parent`, `source_hub`).
   - Điểm nghẽn là chân điều khiển: CE 13, địa chỉ BSRAM 3, RESET 1, tổng 17/26. Đạt 100 MHz cho nhóm bị chặn bởi cạnh đầu "cần đổi hợp đồng (dời phát hiện sang chu kỳ sau), chưa được duyệt".
   - Số đo chỉ ở từng stage. 6 stage đã đổi RTL nên số cũ không còn giá trị.
   - Căn cứ: docs/Specification.md:849, 884, 901; reports/RESULTS.md:222, 225-226, 229; reports/TASKS.md:125; reports/STATUS.md:9.
3. **Tài nguyên và tải chưa chứng minh được.**
   - DSP sổ cái 302/298 là HOLD (engine 216 + control 62 = 278, cộng dự phòng 24). BSRAM kế hoạch 314/340.
   - Stress69 = 109 730 154 slot/s (109,7%) là NO_GO theo chính sách Base12.
   - Lịch T0+T1 mặc định 24,98 → 33,78 ms vượt 33,33 ms (sàn số học, chưa đo trên board).
   - DDR3 "không xác định". Công suất chưa đo.
   - Căn cứ: docs/Specification.md:886, 896-898, 903, 919, 927, 939-941; docs/Plan.md:106.
4. **Chưa có firmware khởi động được.**
   - Không có main/BSP/startup/linker của firmware đích; macro MMIO vật lý mặc định tắt và chưa có địa chỉ MMIO. Layout boot/linker/startup/BSP cần quyết định cấp root.
   - Workspace 159 600 B lớn hơn DLM 65 536 B. Đầu ra coarse thô 921.600 B/frame lớn hơn output store 64 KiB.
   - QĐ13 "Chưa mở triển khai board"; "Firmware chỉ mở khi Chủ dự án cấp".
   - Căn cứ: docs/Specification.md:98, 946, 961; firmware/staging/phase1/README_VI.md:3-5, 21-23; docs/Plan.md:36, 54, 66.
5. **Chưa có package số, QAT, bản xuất dùng được.**
   - Năm package hiện có chỉ là cấu trúc (VALUE_UNSET). v2, A90, A95 chưa có gì (Q8, CHỜ CDA).
   - Trainer từ chối QAT trên dữ liệu thật tới DEC-10. Xuất production cần B09 (HOLD) và B11 (OPEN).
   - Tiền xử lý native: `NOT_IMPLEMENTED_NOT_QUALIFIED`.
   - Căn cứ: reports/TASKS.md:44, 97-98; software/training/README_quant.md:50-51; docs/Plan.md:35, 64-65, 91-100; configs/preprocessing.json:52.
6. **Mô hình chưa đạt mục tiêu, chưa có dữ liệu độc lập.**
   - Coarse: AP50 xe tốt nhất trong các graph SCNN của dự án 0,071 so với ≥ 0,40. Tracking: MOTA tốt nhất −1,02 so với ≥ 0,50. Với box ground-truth MOTA là 0,90–0,95, nên điểm yếu nằm ở detector.
   - OCR đọc đúng 0/81 biển Việt Nam.
   - Helmet (3/4 chỉ tiêu), plate và OCR chỉ đạt chỉ tiêu của đợt trên dữ liệu công khai (CCPD, HF) hoặc dev cùng nguồn với tập train (rc3).
   - Dev độc lập = 0, chưa có tập test niêm phong. Nhãn người (Job A 198, B 40, C 10, D 471) còn mở. G4 đòi F1 ≥ 0,75 độc lập.
   - Căn cứ: reports/STATUS.md:3, 14, 47-57, 66-72, 78, 170-176, 178-179; reports/TASKS.md:9-12, 16, 107; docs/Plan.md:21-25, 104-108.
7. **Tracker, NMS, CTC mới chỉ có bản Python trên HOST (suy luận).** Không tìm thấy tracker hay NMS trong C/C++/RTL. Số chu kỳ AE350 cho decode/NMS/tracker/CTC/luật là "không xác định". Căn cứ: docs/Specification.md:98, 103, 958, 983; software/ml/traffic_tracker_v2.py:1; firmware/src/roi_result.c:768; software/runtime/observation_packet_v2.h:34-40, 68.
8. **Cổng sản phẩm 0/5.** G1–G5 đều chưa đóng; B09 HOLD, B11 OPEN. G3 (EOF đến kết quả xe ≤ 100 ms) chưa có số, chỉ có cận dưới ≥ 12,4896 ms. "Không kết quả HOST nào đóng cổng". Việc tuyên bố cổng thuộc Chủ dự án. Căn cứ: reports/STATUS.md:16; docs/Plan.md:13, 19-25; docs/Specification.md:26, 933; README.md:53.
9. **Thông tin board thật chưa chốt.**
   - Dock Rev 1.5 hay Rev 1.2. Chân UART: N16/P15 hay U16/V16 trong CST; dự án ngoài repo dùng U22/V19 qua J23.
   - Đấu nối camera/PMOD. DDR3 "Population thực chưa verify". Ethernet "Wiring tùy biến chưa chốt".
   - Chế độ camera, định dạng, pin map, PCLK "không xác định".
   - Căn cứ: docs/Specification.md:38-39, 44, 50, 59, 61, 982-986; reports/TASKS.md:124; `/Users/m1/Documents/Build_something_good/SD_HDMI/EyeInTheSky_Sonix/docs/WIRING_VI.md:10, 18-20`.
10. **HARD_RULES đang chặn nạp và bring-up.**
    - "không gọi gw_sh, synthesis, P&R, Fmax, viết RTL mới, flash hoặc board bring-up"; "Thay đổi phần cứng cần chỉ thị mới".
    - Harness từ chối `--rtl-rq` ("Hardware execution is PARKED / FROZEN_FOR_SW_DEMO; use --host").
    - Plan: "nạp và nghiệm thu toàn hệ cần candidate, STA, DV, prerequisite".
    - TASKS: các hàng phần cứng 5.1–5.6 và toàn bộ mục D (F01–F04, A01/8.x, A02, A16-11…18, RTL-1) là HOLD; Q13 là CHỜ và EV1 là MỞ, cả hai chờ phần cứng hết PARKED.
    - Căn cứ: HARD_RULES.md:8-14, 23-24; scripts/verify_available.py:458, 465-466; hardware/fpga/flow/README.md:3-6, 22-23; docs/Plan.md:10, 36; reports/TASKS.md:13, 56, 114, 122-126.
11. **Tài liệu thi ViMach nói khác tài liệu trạng thái.**
    - Báo cáo ViMach viết "Sản phẩm đã được hiện thực trên nền tảng FPGA" và kể thử nghiệm 9/2026 trên cầu vượt. README của chính nó nói báo cáo "không có số đo trên board".
    - STATUS, Plan, Specification ghi board chưa activation, `top_whole_chip = null`, 0/5 cổng.
    - Ghi chú nguồn slide nói video board là "bản chạy trên board tháng 9/2026, trước RTL và firmware v1.0 trong repo; v1.0 mới được kiểm trên HOST, chưa nạp lên board".
    - README đặt STATUS làm nguồn duy nhất, nên về mức sẵn sàng, tài liệu trạng thái được ưu tiên (suy luận).
    - Không tài liệu nào đã đọc cho thấy RTL engine nơ-ron của EITS (v1.0 hay bản tháng 9) chạy trên FPGA (suy luận).
    - Căn cứ: scripts/report_vimach2026/chapters/12_ketluan.tex:22; scripts/report_vimach2026/chapters/04_phancung_board.tex:396; docs/ViMach_DoThiThongMinh_2026/README.md:23; scripts/slides_soc_camera/s_media.py:214-216, 240-242, 246; docs/Plan.md:108; reports/STATUS.md:16; README.md:18.

## 4. Cần gì để có demo trên phần cứng

Thứ tự dưới đây là đề xuất của báo cáo này, suy ra từ các điểm chặn ở mục 3 (suy luận). **[Chủ dự án]** đánh dấu bước cần Chủ dự án quyết định hoặc cấp.

1. **[Chủ dự án] Nói rõ "demo trên phần cứng" nghĩa là gì.**
   - Ba cách hiểu: (a) engine EITS chạy trên FPGA; (b) board làm bộ giải mã/hiển thị video, nối MCU/đèn giao thông, mô hình chạy trên Mac như tháng 9/2026; (c) board chỉ thu camera cho Mac.
   - Không file nào định nghĩa sản phẩm giao cho demo board ngoài G1–G5 và `configs/candidate_acceptance.json`.
   - Các bước 2–8 dành cho (a); (b) và (c) ở cuối mục.
2. **[Chủ dự án] Ra chỉ thị mở lại phần cứng.**
   - HARD_RULES.md:8-14: "Thay đổi phần cứng cần chỉ thị mới".
   - TASKS E (3): "Có mở lại phần cứng (GĐ5) để B09 có thể GO" (reports/TASKS.md:132).
   - Các hàng 5.1–5.6 là HOLD, "cần chỉ thị mở lại" (reports/TASKS.md:13). Firmware "chỉ mở khi Chủ dự án cấp" (docs/Plan.md:36).
   - Các bước 4–6 và 8 phụ thuộc bước này.
3. **[Chủ dự án] Quyết định về mô hình và dữ liệu** (TASKS E, reports/TASKS.md:128-140):
   - Chọn đồ thị coarse và hướng B/C/D (E (5), Q15). A90/A95 nằm dưới dải 250.000–500.000 tham số của Hướng A nên dùng chúng "là thay đổi cần CDA quyết". Đổi đồ thị phải requalify theo QĐ14.
   - Package số cho v2/A90/A95 (E (8), Q8): cần sửa `software/ml/numeric_package.py`, ngoài phạm vi đã duyệt.
   - Nạp nhãn người vào rc4 (E (2)). Giữ hay đổi tập test helmet (E (6)). Hướng cho OCR biển Việt Nam (E (7)).
   - Huấn luyện dài hơn hoặc đổi công thức cần B09 hoặc hợp đồng mới (E (1)).
   - Nếu muốn đèn đỏ và tốc độ không chỉ abstain: đo khoảng cách bẫy tốc độ và cấp video có đèn thật (E (10), Q21, Q22).
   - Căn cứ bổ sung: reports/STATUS.md:9, 97; docs/Plan.md:38.
4. **Chốt thông tin board và dựng top toàn chip** (sau bước 2): xác nhận revision Dock, chân UART, đấu nối camera/PMOD (A02), lập CST toàn chip, xử lý lỗi flow Gowin PR0004/gw_sh (A16-11…18), kiểm 5 điểm RTL (RTL-1), nối capture/DMA/DDR/scheduler/CPU/SD/IO (A01/8.x). Căn cứ: reports/TASKS.md:122-126; docs/Specification.md:59, 98, 989-997.
5. **Đạt 100 MHz và khép sổ tài nguyên** (sau bước 2):
   - 14 stage chưa đạt, 2 stage chưa có số. Nhóm bị chặn bởi cạnh đầu cần đổi hợp đồng, việc này "chưa được duyệt" nên cần **[Chủ dự án]** (reports/RESULTS.md:225). Specification đóng băng từ 28/10 nên mọi thay đổi cần chỉ thị (docs/Specification.md:3).
   - DSP 302/298 chờ biên nhận chiếm chỗ DSP_R A/B.
   - Stress69 109,7% là NO_GO theo Base12. A90/A95 dưới trần theo sàn PM1 nhưng chưa adopt (xem bước 3).
   - Đích là whole-chip fit, route, setup/hold ở 100 MHz (G1).
   - Căn cứ: docs/Specification.md:884, 896-898, 927; reports/STATUS.md:9, 97; docs/Plan.md:19-25.
6. **[Chủ dự án] Firmware target** (Chủ dự án cấp mở firmware):
   - Quyết định layout boot/linker/startup/BSP (cần quyết định cấp root) và địa chỉ MMIO thật.
   - Cho workspace 159 600 B vừa DLM 65 536 B hoặc bật workspace DDR.
   - Làm đường camera/capture. Port tracker/NMS/CTC/luật sang C (suy luận: hiện chỉ có Python). Thêm tầng Ethernet nếu muốn gửi EITS_TELEMETRY_1.
   - Căn cứ: docs/Plan.md:36, 66; docs/Specification.md:946, 961; firmware/staging/phase1/README_VI.md:21-23; software/iot/README.md:88-89.
7. **Huấn luyện, QAT, bit-exact, xuất mô hình:** đưa mô hình tới mục tiêu trên dữ liệu độc lập, làm package số thật (hiện VALUE_UNSET), QAT trên dữ liệu thật (DEC-10), bit-exact toàn đồ thị (B11), xuất production (cần B09 và B11). Căn cứ: reports/TASKS.md:97-98; docs/Plan.md:35, 91-100; software/training/README_quant.md:50-51.
8. **Nạp và nghiệm thu trên board:** "cần candidate, STA, DV, prerequisite" (docs/Plan.md:36). Đo G2 (mọi khung camera ở 30 fps), G3 (≤ 100 ms), G5 (soak hỗn hợp ≥ 3.600 s). **[Chủ dự án]** là người tuyên bố cổng (README.md:53; HARD_RULES.md:30).

**Nếu chọn (b):**
- Đường đã có bằng chứng là dự án ngoài repo (SD_HDMI, 22–26/09/2026). Chạy lại nó (flash hoặc nạp JTAG) là board bring-up, mà HARD_RULES.md:8-10 chặn trong repo này nếu chưa có chỉ thị mới (suy luận: chạy lại = bring-up). **[Chủ dự án]** cần nói rõ chỉ thị đó có áp dụng cho dự án ngoài repo hay không, vì tài liệu không nêu.
- Trước đó phải xác minh board đang nạp gì và Dock còn sẵn với camera, LCD, thẻ SD không. Tài liệu cuối ghi HD v15 trong flash (22/09), và bản release 26/09 ghi "chưa xác nhận phần cứng".

**Nếu chọn (c):** chưa có tài liệu về đường thu camera trên board. Chế độ camera, định dạng, pin map, PCLK là "không xác định" và đấu nối camera/PMOD chưa chốt (docs/Specification.md:38, 982-986; reports/TASKS.md:124).

## 5. Có thể demo gì ngay bây giờ

Chỉ phần chạy trên Mac (HOST), và phải ghi nhãn đúng như vậy. Không phần nào dưới đây chạy trên board.

1. **Demo trên Mac (`software/demo_host`).**
   - Phân tích video bằng pipeline HOST (detector thay thế YOLO26x, helmet_r2, plate và OCR của ICDC). Đầu ra là video chú thích, sự kiện vi phạm và `SUMMARY.md`/`summary.json`.
   - Ví dụ IMG_4148 (901 s), realtime, `--unreferenced abstain`: NO_HELMET 44, WRONG_WAY 2. RED_LIGHT 261 và SPEED 5 chỉ được đếm, không phát sự kiện. Phân tích 12,38 fps, tức khoảng 41% số khung nguồn.
   - Chế độ `label` (mặc định) hiển thị thêm RED_LIGHT (SIMULATED) và SPEED (DECLARED), xếp vào mục "Không phải bằng chứng".
   - Đã có sẵn trên Desktop (`~/Desktop/EITS_demo_video_06-11/`, TEAM_ONLY): ba video trình diễn có khung biển số bám theo xe và chữ đọc (07/11), các bản realtime, và video tổng hợp 368 vi phạm mức VIDEO (`TONG_HOP_VI_PHAM_TEAM_ONLY.mp4`, 15:40, kèm danh sách).
   - Phải nói kèm:
     - Không video nào có ground truth, mọi số là đầu ra pipeline, không phải độ chính xác.
     - Detector thay thế là AGPL-3.0.
     - Video, sự kiện, bằng chứng là TEAM_ONLY. Bản đưa ra ngoài phải dựng lại với OCR tắt, biển số và đầu bị che.
     - Nên dùng sạc công suất cao. Ở 4K IMG_4149: 6,82 fps với 65 W, 1,3 fps với sạc 20 W khi pin tụt từ 9% xuống 2%.
     - IMG_4150 là holdout. Nó chỉ chạy với `--allow-holdout` sau khi chủ dự án bấm "Chạy cả IMG_4150" ngày 06/11, và cờ này không tự kiểm được sự chấp thuận.
   - Căn cứ: software/demo_host/README.md:60, 62, 160, 177-185, 202-206; reports/STATUS.md:119-121, 126, 130, 135; reports/RESULTS.md:3, 197-198; software/demo_host/app.py:941-944, 1237-1239; HARD_RULES.md:15-17.
2. **Mô phỏng IoT trên HOST (`software/iot`).**
   - `board_sim` chạy runtime C thật của firmware (đếm làn, điều khiển đèn hai pha có ACK, bốn predicate vi phạm, hàng đợi sự kiện) với traffic tổng hợp. Dữ liệu đi qua gateway tới broker, DataHub, Grafana cục bộ trên 127.0.0.1, không có dữ liệu rời máy.
   - README ghi "Không có số đo nào ở đây" và chưa chạy với IoT Hub thật. Cần Grafana (brew), Python 3.13 và trình biên dịch C. Chưa commit, không có test hay run log trong repo.
   - `demo_host` có thể gửi sự kiện qua `--iot-udp` (nhãn board "eits-mac-demo", các bộ đếm trạng thái đặt cứng bằng 0, không xử lý ACK).
   - Căn cứ: software/iot/README.md:9-11, 29-30, 36-38, 88-91; software/demo_host/app.py:244, 253-255, 272-277; reports/STATUS.md:17.
3. **Demo ROI tổng hợp với trọng số 0:** 4/4 đúng, khoảng 3,7 frame/s trên HOST, "chỉ chứng minh đường ống". Kết quả kiểm thử HOST đã ghi (chưa chạy lại ở đây): harness 134/134, 118 suite 2.056 test, training 340, tests/demo_host 171. Chỉ ở phạm vi tổng hợp/dev, không có gì được kiểm trên phần cứng. Căn cứ: reports/STATUS.md:10, 108, 156; docs/Specification.md:1030; README.md:26-28.
4. **Không được trình bày như chạy trên board.**
   - Không có gì chạy SCNN của dự án trên board. Bằng chứng board duy nhất có tài liệu là dự án ngoài repo SD_HDMI (22–26/09/2026). FPGA giải mã MP4 từ SD và hiển thị (HD v15: ba vòng 29,9900 / 29,9969 / 29,9997 fps, HDMI underflow 0, tài liệu ghi "chưa chạy SNN"). FPGA cũng nối UART với MCU Sonix. Mô hình chạy trên Mac.
   - Quan sát LCD và thử cấp nguồn lại thật của HD v15 còn ghi "Còn chờ quan sát trực tiếp". Bản release cuối 26/09 ghi "chưa xác nhận phần cứng".
   - Nếu dùng video board tháng 9 để minh họa, phải ghi đúng: bản trước RTL và firmware v1.0 trong repo, heat map do phần mềm trước đó tính trên laptop.
   - Video đường phố `V0001.MP4` có khả năng là board phát lại video do Mac chú thích (suy luận, chưa kiểm vì không được mở file media).
   - Chạy lại phần này cần flash hoặc nạp JTAG, tức bring-up (mục 4).
   - Căn cứ: `/Users/m1/Documents/Build_something_good/SD_HDMI/SD_HDMI_HD/DEMO_RESULT.md:3-5, 11-13, 30-31, 34-35`; `/Users/m1/Documents/Build_something_good/SD_HDMI/EyeInTheSky_Sonix/README.md:5`; `/Users/m1/Documents/Build_something_good/SD_HDMI/EyeInTheSky_Sonix/releases/IMG_4150_20260926_U22_V19_dlm/README_VI.md:11`; scripts/slides_soc_camera/s_media.py:214-216, 240-242, 246; scripts/slides_soc_camera/README.md:58-60.

## Ghi chú về căn cứ và điểm chưa rõ

- Số liệu lấy từ README, STATUS, RESULTS, TASKS, Plan, Specification, tài liệu của các dự án ngoài repo và vài file JSON/manifest. Không mở file media hay TEAM_ONLY; không chạy lại test hay demo.
- Tiêu đề STATUS, TASKS, RESULTS ghi 05/11/2026 dù có nội dung 06–07/11 (reports/STATUS.md:1, 128, 156; reports/TASKS.md:1, 73-86; reports/RESULTS.md:1, 200-216).
- Điều gì thực sự chạy trên board trong thử nghiệm 9/2026 chưa rõ. ViMach ghi video 45 giây "phiên bản thử nghiệm chạy trên board". Ghi chú slide nói heat map tính trên laptop. README ngoài repo nói nơ-ron chạy trên Mac (scripts/report_vimach2026/chapters/04_phancung_board.tex:371, 396; scripts/slides_soc_camera/s_media.py:214-216, 246; `/Users/m1/Documents/Build_something_good/SD_HDMI/EyeInTheSky_Sonix/README.md:5`).
- Còn chưa rõ:
  - Board hiện nạp gì và Dock còn sẵn với camera, LCD, SD không.
  - Slack P&R của bản U22/V19 cuối là +0,014 ns hay 0,115 ns (`/Users/m1/Documents/Build_something_good/SD_HDMI/EyeInTheSky_Sonix/docs/HARDWARE_BRINGUP_20260926_VI.md:14`; `.../releases/IMG_4150_20260926_U22_V19_dlm/README_VI.md:11`).
  - Ethernet trên Dock có dùng được không.
  - Marking thật của Dock: AC1/I0 hay AES.
  - HARD_RULES có áp dụng cho dự án ngoài repo không.
  - Giấy phép AGPL-3.0 của YOLO26x khi trình diễn hoặc phân phối ra ngoài. Repo chỉ ghi "AGPL-3.0, stand-in, không phải model sản phẩm" (software/demo_host/README.md:11-12; reports/STATUS.md:78).