# Đánh giá lại EyeInTheSky ngày 02/12/2026

## Tóm tắt điều hành

- **P10 đã tiến bộ rõ ở từng khối.** PRE2x giảm thời gian tiền xử lý coarse từ 87,86 xuống 15,51 ms trong cùng mô hình DDR. Firmware phát được bốn loại vi phạm trong test host, có COBS/ACK và gửi lại. [PRE và lệnh đo][pre] · [Kiểm tra firmware][evidence]
- **D1 vẫn mở.** Bản `d1_21b_westcam` route đủ và sinh bitstream, nhưng có 4.020 endpoint vi phạm setup và 615 vi phạm hold. `d1_13` gần ngưỡng hơn với 432 vi phạm setup, hold sạch. `d1_21c` đã tổng hợp, kết quả route ghi ở mục 2. [STA westcam][west] · [STA d1_13][d113]
- **Thông lượng đã chuyển nút thắt sang engine và đọc head.** Profile hai lane tiết kiệm tài nguyên. Trên `d1_21c`, riêng job coarse nóng trong mô phỏng vẫn mất **118,86 ms ở 50 MHz**, giảm từ 130,07 ms ở `d1_21b`. Bản 12 lane nhanh hơn đã đo EOF→danh sách xe từ 122,10 đến 191,30 ms trong mô phỏng tích hợp hai frame. [Replay 21b][r21b] · [Replay 21c][evidence] · [So sánh kiến trúc][arch]
- **Chưa có cổng sản phẩm nào đủ bằng chứng nghiệm thu (0/6).** Ba checklist vẫn ghi 309/327 việc theo bản 23/11. Lượt này giữ nguyên số checklist và nêu tiến độ theo từng cổng, ứng viên và loại phép đo. [Tiêu chí][spec] · [Kiểm đếm][evidence]
- **Ưu tiên trước mắt** là lấy một ứng viên demo đạt timing, đồng thời tách thí nghiệm kiến trúc đáp ứng 30 fps thành đường công việc riêng. Cần giữ cùng danh tính RTL–ràng buộc–firmware–model từ mô phỏng đến bitstream và board. [Kế hoạch hành động](#hanh-dong)

## Mục lục

1. [Tiến độ so với ngày 27/11](#tien-do)
2. [Các ứng viên FPGA và timing](#fpga)
3. [Trạng thái các cổng nghiệm thu](#cong)
4. [Điểm nghẽn và việc ưu tiên](#hanh-dong)
5. [Phạm vi và lệnh kiểm tra](#kiem-tra)

<a id="tien-do"></a>

## 1. Tiến độ so với ngày 27/11

| Hạng mục | Thay đổi và bằng chứng | Việc còn mở |
|---|---|---|
| **Tiền xử lý và dữ liệu vào** | Đường coarse PRE2x + pack chạy 775.564 chu kỳ ở 50 MHz, giảm khoảng 5,66 lần từ 4.392.867 chu kỳ. Test PRE riêng hoàn tất 6/6 khung ở cadence 30 fps. Đã có hai vùng input độc lập để gối PRE với engine, tránh vùng tensor bị chồng trong bố trí thử ban đầu. [Bảng PRE][pre] · [Bố trí hai vùng][arch] | Cần đo thông lượng toàn tuyến trên cùng ứng viên. Số PRE riêng làm chuẩn cho nhánh full crop 2:1. Đường crop/tỉ lệ tổng quát và tải nhiều ROI có chi phí khác. [Cấu hình benchmark][pre] |
| **RTL và tài nguyên** | Đã thử chia sẻ clock engine/EXTS, thu gọn bộ đệm DDR, gộp RAM ghi và dùng profile `FOLD_RQ=1` hai lane, ADD bốn lane, hai slot. `d1_21b_westcam` sau route dùng 54.151/69.120 CLS và 264/340 BSRAM, giảm từ 59.508 CLS và 294 BSRAM ở EXP-3. [Handoff PPA][ppa] · [RTL profile][engine] · [Tài nguyên hậu route][area] · [EXP-3][old] | Đánh đổi thông lượng lớn. `d1_21c` thêm tách tải enable của MEAN36 thành bốn phần và cho phép nhận vector requant kế tiếp cùng nhịp phát nhóm cuối. Xác nhận hai SHA trong cây khớp patch đã promote. [Thay đổi 21c][cpatch] · [Lệnh tái kiểm][evidence] |
| **DV và tính đúng số học** | Tái kiểm trực tiếp trên cây hiện tại cho **204/204 ICD**, **37.533 check traffic**, **132 check mean6** và **9/9 job formal**, trong đó hai job DDR trước đây lỗi cổng `pop` nay chạy được. Runner yêu cầu cả mã thoát và verdict có số check dương, 0 lỗi. Trên `d1_21b`, test đồng thời camera 720p, VFB/DVI, PRE và job helmet có 30 check không lỗi. [Nhật ký tái kiểm][evidence] · [Runner][runner] · [Phạm vi demo mô phỏng][demotb] · [Kết quả demo][demo] | Bộ golden ngoài gói theo D2 vẫn thiếu ở đường dẫn mặc định. Tôi đã tái chạy replay trên `d1_21c` và xác nhận cả **5 job bốn model, 129 file đầu ra khớp SHA** của bộ dữ liệu đóng gói riêng. Bộ replay có coarse lạnh và nóng. Phép kiểm depth nonconv của `d1_21b` vẫn dừng ở `MULT18X18`, dù mô phỏng có hơn một triệu check không lỗi. Cần đóng cách ánh xạ primitive vào phép kiểm depth và hồi quy build cuối. [Golden][evidence] · [Replay][replaysh] · [Nonconv][nonconv] |
| **Firmware** | Lỗi track tạm của 27/11 đã được xử lý. Ứng dụng lấy track theo ROI và liên kết kết quả theo xe. Test host chạy lại có 1.649 check, phát cả bốn loại vi phạm, 1 lần gửi lại, 8 ACK hợp lệ và 2 ACK bị từ chối. Console PTY qua ba kịch bản UART/boot. Ảnh target 46.808 byte trong cửa sổ 64 KiB, SHA khớp ảnh build lưu. [Đường luật][fwrules] · [Kết quả tái kiểm][evidence] · [Bản build FW][fwbuild] | Boot XIP với dự phòng UART, polling mặc định, probe PLIC và watchdog đã có mã và bằng chứng mock. Cần đo trên AE350 thật, gồm RX/ACK, DDR calibration, timing PLIC/WDT và độ bền. [Firmware target][fwmain] · [Runbook][runbook] |
| **AI và dữ liệu** | Có pipeline train/quant/export v2, gói Colab và parity phần mềm được ghi nhận. Trọng số P10 hiện còn thuộc bundle ứng viên. Chỉ số công khai có thể kiểm trong gói vẫn là AP50 xe khoảng 0,082, helmet macro-F1 0,682 và plate+OCR 76,8%. [Pipeline v2][aiv2] · [Chỉ số][aimetrics] · [Manifest khóa phát hành][aimodel] | Chưa thấy báo cáo tiếp nhận trọng số v2 và kết quả nghiệm thu độc lập tương ứng. Cần ground truth bốn vi phạm, biển và xe theo sự kiện, lịch sử đèn và hiệu chuẩn tốc độ. [Các trường còn mở][aigate] |
| **Bring-up và ASIC** | Có bộ kiểm hậu P&R, trình đóng gói flash, mô phỏng quy trình nạp và console live. Các ca đóng gói có cả kiểm hỏng hash/kích thước. ASIC vẫn có hồ sơ GDS cho CSR và dot16. [Self-test đóng gói][pack] · [Runbook][runbook] · [Hồ sơ GDS][asic] | Bộ test đóng gói dùng ảnh EXP-3, chưa có bằng chứng ứng viên P10 vượt STA và chạy thật. Ba tier ASIC còn lại chưa có GDS trong hồ sơ kiểm tra, ASIC nằm ngoài đường găng FPGA. [Self-test đóng gói][pack] · [Tình trạng tier][asic] |

Các checklist giữ **114/121 RTL**, **148/156 DV** và **47/50 firmware**, tổng **94,5% theo số dòng kế hoạch gốc**. Công việc giảm mạnh ở nhóm lỗi runner và đường firmware. Việc tối ưu kiến trúc cho G2/G3, CDC vật lý và đo board chưa có trọng số công sức trong kế hoạch. [Kiểm đếm từ LaTeX][evidence]

<a id="fpga"></a>

## 2. Các ứng viên FPGA và timing

| Lượt | Route | Neural / mục tiêu 50 MHz | DDR UI / mục tiêu 100 MHz | Camera / mục tiêu 84,034 MHz | Endpoint setup / hold |
|---|---|---:|---:|---:|---:|
| EXP-3, 25/11 | Đủ | 36,934 | 64,172 | 92,032 | 10.727 / 0 [Worklog EXP-3][exp3] |
| `d1_13` | Đủ | **48,644** | **94,764** | **83,682** | **432 / 0** [Kiểm từ hiện vật có netlist][d113] |
| `d1_20_westptr3` | Đủ | 36,670 | 57,160 | 78,022 | 8.149 / 247 [STA][w20] |
| `d1_21b_westcam`, 02/12 13:56 | Đủ, có bitstream | 40,091 | 63,217 | 56,595 | 4.020 / 615 [STA][west] · [Lệnh tái kiểm][evidence] |
| `d1_21b_insloc`, 15:08 | Dừng sau 3.600 giây, mã 124 | — | — | — | — [Log thời gian][timeout] |
| `d1_21c_p4_stock_pnr` | Đang định tuyến lúc **15:47 UTC+7**, log đến Routing Phase 0. Tổng hợp xong lúc 15:21:37 | — | — | — | — [Ảnh chụp trạng thái][evidence] |

Dữ liệu cho thấy **giảm CLS/BSRAM chưa kéo được timing tới D1**. Ở `westcam`, đường setup xấu nhất của neural đi từ `loaded_words` tới CE của RAM trọng số (−4,943 ns). Miền UI có đường `tmo_cnt→CE` (−5,819 ns) và các đường arbiter. Camera có đường `beat_addr_q→beat_addr_q` với skew 5,560 ns và đường hold từ thanh ghi DVP tới capture, slack −4,055 ns. Log Gowin cảnh báo `cmos_pclk_d` dùng tài nguyên định tuyến clock chung. Đây là các vị trí nên truy trước khi thử thêm seed. Vì các lượt dùng netlist/CST khác nhau, chưa thể gán toàn bộ chênh lệch cho một thay đổi floorplan. [UI][staui] · [Camera][stacam] · [Neural][staneu] · [Hold][stahold] · [Cảnh báo clock][pclk]

**CDC vật lý còn một cổng riêng.** Trên `westcam`, lint cấu trúc của ứng viên 21b ghi 105 giao cắt và 0 lỗi. Phân tích hậu route nối được 360/363 cặp logic và có SDF cho 360 cặp, margin nhỏ nhất được ước tính 14,44 ns trước uncertainty. Báo cáo vẫn mở bao phủ corner, jitter hai cạnh, tham số clock/control tối thiểu và ba bit địa chỉ chưa ghép cặp. Ràng buộc DVP cũng dùng tCO giả định. [CDC lint][cdclint] · [Bundle timing][bundle] · [Giả định DVP][sdc]

<a id="cong"></a>

## 3. Trạng thái các cổng nghiệm thu

| Cổng | Trạng thái | Bằng chứng và khoảng cách còn lại |
|---|---|---|
| **D1** | **Chưa đạt** | Có ảnh route đủ. Các clock bắt buộc chưa đạt setup/hold sau route trên cùng ứng viên. `d1_13` là đối chứng tốt cho setup, còn profile hai lane mới có ưu thế tài nguyên. [STA d1_13][d113] · [STA 21b][west] |
| **G1** | **Chưa đạt** | Đặc tả giữ mục tiêu whole-chip 100 MHz. D1 là mốc engine 50 MHz và UI 100 MHz. [D1 và G1 trong đặc tả][d1] |
| **G2** | **Chưa đạt** | 30 fps cho 1,667 triệu chu kỳ neural mỗi frame ở 50 MHz. Coarse nóng giảm từ **6.503.595** trên `d1_21b` xuống **5.942.926 chu kỳ** trên `d1_21c` trong replay cùng bộ vector (−8,62%). Bản mới mất **118,86 ms ở 50 MHz**, gấp **3,57 lần** ngân sách toàn frame ngay ở riêng coarse. Quy đổi ở 100 MHz là **59,43 ms**, với giả định giữ nguyên số chu kỳ. Bản 12 lane nhanh nhất được báo cáo dùng 2.883.378 chu kỳ warm, tương đương 57,67 ms ở 50 MHz, 28,83 ms ở 100 MHz trước PRE, head và ROI. [Số chu kỳ 21b][r21b] · [Đo 12 lane][arch] · [Replay 21c][evidence] |
| **G3** | **Chưa đạt** | Đã có baseline tích hợp với hai frame về tới danh sách xe. Phép đo đạt khoảng cách hai kết quả tốt nhất 102,54 ms, còn EOF→kết quả là 122,10 và 191,30 ms. CPU chạy host, bus có mô hình wait-state. Cần đo lại bằng timestamp cùng frame ID trên AE350 thật. [Timeline tích hợp][arch] |
| **G4** | **Thiếu dữ liệu nghiệm thu** | Ca mô phỏng chứng minh vòng ứng dụng phát sự kiện. Yêu cầu F1 ≥0,75 cho từng loại vi phạm và chuỗi xe–sự kiện–biển cần dữ liệu độc lập có nhãn. [Ca host][evidence] · [Tiêu chí dữ liệu][aigate] |
| **G5** | **Bị chặn** | Chưa thấy log P10 boot thật và soak ≥3.600 giây. Có runbook và bằng chứng đóng gói offline. Ca đo vẫn cần ứng viên hợp lệ, board và chỉ thị vận hành. [Runbook][runbook] · [Đặc tả][spec] |
| **Q1** | **Chưa đủ bằng chứng** | Bộ điều khiển đèn có test thời gian/clearance ở RTL. Biển, đếm và tốc độ còn phải đo cùng bộ nhãn thực. Biển ghép đầu-cuối trên public test 76,8%, trong khi ngưỡng plate exact theo Q1 là 90%. Hai tập có phạm vi khác nhau. [Kết quả AI][aimetrics] · [Tiêu chí Q1][spec] · [Test traffic][evidence] |

<a id="hanh-dong"></a>

## 4. Điểm nghẽn và việc ưu tiên

| Ưu tiên | Điểm nghẽn và nguyên nhân | Việc tiếp theo và điều kiện đóng |
|---|---|---|
| **P0 · Timing vật lý** | `d1_21b_westcam` route đủ nhưng camera bị skew và hold âm, còn neural/UI chậm. Nhiều lượt stock dừng ở đầu route. [Timing][west] · [Camera][stacam] · [Timeout][timeout] | Lấy `d1_13` làm đối chứng timing và `d1_21c` làm ứng viên mới. Giữ mỗi lần so sánh cùng netlist hoặc constraint để tách hiệu ứng. Phân tích clock camera và fanout weight RAM, xử lý theo nhóm path. Chốt đủ route, setup/hold, kiểm CDC bundle theo PVT và kiểm danh sách clock/constraint trước khi coi D1 đóng. |
| **P0 · Kiểm chứng cùng phiên bản** | Pin canonical khớp 40/40, pin lõi 8/8, pin P10 lịch sử còn 21/55. Manifest 21c khớp hai file sửa mới nhưng chưa bao phủ toàn closure. Script signoff live và runbook vẫn ghi `d1_20`. [Pin tái kiểm][evidence] · [Patch 21c][cpatch] · [SHA cứng trong signoff][signoff] | Sinh manifest đầy đủ theo ứng viên, kể cả CST thực sự đưa vào P&R, gán SHA vào báo cáo, bitstream, FW và bundle. Chạy lại miter hai lane với backpressure/reset tại điểm nhận-phát cùng nhịp, test MEAN36, formal và hồi quy mục tiêu. Khôi phục hoặc tái sinh bộ D2 theo manifest đã duyệt. Buộc gói nạp trỏ tới kết quả signoff của chính SHA bitstream và firmware. |
| **P0 · Kiến trúc 30 fps** | Rút từ 12 lane xuống 2 lane tạo sáu nhóm requant mỗi vector, chậm hơn đáng kể. Tăng PRE và ping-pong đã giảm/che được một phần thời gian. Dữ liệu head vẫn tạo 230.400 store S32/frame, có kịch bản tích hợp dùng khoảng 19,71 ms riêng store. [Hai lane][rq] · [Ngân sách head][head] | Giữ profile hai lane làm đối chứng fit. Chạy ma trận 2/4/12 lane cùng vector, cùng tải DDR/VFB và cùng đầu/cuối timestamp. Đo phần chờ và phần tính. Ưu tiên tái cân bằng requant và chuyển CHW bằng DMA hoặc giải mã streaming nếu vẫn giữ đầu ra số học. Chỉ chọn hướng sau khi ước tính tổng ngân sách ở clock thực sự đạt được và xác nhận 30 fps không rơi frame. |
| **P0 · Board** | Có kit đóng gói và test COBS/ACK qua PTY. Chưa có xác nhận RX, PLIC và WDT trên silicon. Bản `--dry-run` xác nhận gói và câu lệnh, nhánh nạp nhận artifact theo tham số và phần kiểm D1 đang là bước riêng. [Nạp và kiểm pack][flash] · [Đường thực thi][flashend] · [Runbook][runbook] | Khi có chỉ thị và ứng viên D1 đúng SHA, kiểm bench theo revision và dòng chứng cứ đã đóng, chạy theo thứ tự boot/calibration→HDMI→camera→infer/UART→soak. Ghi dữ liệu kiểm tra board và checksum ảnh đã nạp. Nhánh V2B smoke có thể có lịch riêng để hạ rủi ro tích hợp. |
| **P1 · Chất lượng AI** | Pipeline v2 tạo công cụ cải thiện, còn độ chính xác và dữ liệu độc lập quyết định G4/Q1. Ghép biển theo xe trên host đã kiểm được với đầu vào dựng sẵn. [Pipeline][aiv2] · [Hồ sơ tiêu chí][aigate] · [Ca host][evidence] | Ấn định đơn vị giữ tập test, giao dữ liệu và tiêu chí gán nhãn. Huấn luyện và đánh giá v2 trên split phù hợp, sau đó duyệt đổi SHA D5 nếu chọn bundle mới. Lặp đối chiếu số học và đo tài nguyên/thông lượng cho ứng viên cuối. |

**Quyết định điều độ cần chốt.** Theo đuổi một mốc **demo P10 có timing và phép đo board** với profile dễ fit, đồng thời giữ nguyên mục tiêu G2/G3 cho **ứng viên sản phẩm có thông lượng cao hơn**. Hai mốc cần có bộ số riêng. Tránh dùng kết quả board của profile demo để nghiệm thu 30 fps. [Đặc tả][spec] · [Đánh đổi kiến trúc][arch]

<a id="kiem-tra"></a>

## 5. Phạm vi và lệnh kiểm tra

Đánh giá đối chiếu cây live với audit 27/11, giao nhận 27–28/11, hai báo cáo handoff 01/12, audit demo, runbook và các hiện vật P&R/DV đến 02/12. Gói hiện hành không có `.git`. Dùng manifest, bản patch và SHA của RTL, netlist, constraint để truy thay đổi. Kết quả hậu P&R trích từ các lượt có sẵn. Phép kiểm lần này chạy offline trong thư mục riêng, gồm checker STA, mô phỏng, formal, kiểm integrity và test host. Không nạp board hay khởi chạy thêm lượt tổng hợp/P&R. [Audit trước][old] · [Quy tắc dự án][hard] · [Nhật ký 02/12][evidence]

Test host đi thẳng vào ca FW4 với bundle đang đóng gói để kiểm đường nghiệp vụ. Lượt đầu dùng đường dẫn có dấu cách, recipe Make tách đối số và chương trình in usage. Lượt chạy lại dùng đường dẫn tạm không có dấu cách. Kiểm thực thi engine sử dụng script replay đã lưu, chuẩn bị bộ tệp và vector lưu sẵn rồi chép các tệp RTL P10 hiện tại trùng tên vào bản chạy. Phạm vi là engine và bộ output được chốt trong replay. [Lệnh và mã thoát][evidence] · [Script replay][replaysh]

[evidence]: <evidence_20261202_reaudit/kiem_tra.txt>
[old]: <EITS_Danh_gia_du_an_20261127.md#L5>
[pre]: <EITS_P10_Ban_giao_20261127.md#L83>
[arch]: <EITS_P10_Arch_Report_20261128.md#L43>
[head]: <EITS_P10_Arch_Report_20261128.md#L68>
[ppa]: <EITS_P10_D1_19_PPA_Handoff_20261201.md#L21>
[runbook]: <EITS_P10_Board_Bringup_Demo_Runbook_20261201.md#L5>
[spec]: <../../Specification/EITS_Specification_20261111.tex#L385>
[d1]: <../../Specification/EITS_Specification_20261111.tex#L898>
[hard]: <../../../HARD_RULES.md#L5>
[exp3]: <../../../SoC_Camera_AI_FPGA/worklogs/RTL_STATUS.md#L1560>
[area]: <evidence_20261201_000217_d1_closure.9mXAcc/pnr/d1_21b_westcam_pnr/eits_soc_top_p10.rpt.txt#L50>
[cpatch]: <evidence_20261201_000217_d1_closure.9mXAcc/audit/promoted_d1_21c/d1_21c_vs_d1_21b.patch#L1>
[d113]: <evidence_20261201_000217_d1_closure.9mXAcc/bringup_kit/selftest_d1_13_with_vg_out/check_p10_route.log#L3>
[w20]: <evidence_20261201_000217_d1_closure.9mXAcc/pnr/d1_20_westptr3_pnr/check_p10_route.log#L3>
[west]: <evidence_20261201_000217_d1_closure.9mXAcc/pnr/d1_21b_westcam_pnr/check_p10_route.log#L3>
[timeout]: <evidence_20261201_000217_d1_closure.9mXAcc/pnr/d1_21b_insloc_pnr/timing_pnr.log#L2>
[staui]: <evidence_20261201_000217_d1_closure.9mXAcc/pnr/d1_21b_westcam_pnr/eits_soc_top_p10.tr#L186>
[stacam]: <evidence_20261201_000217_d1_closure.9mXAcc/pnr/d1_21b_westcam_pnr/eits_soc_top_p10.tr#L216>
[staneu]: <evidence_20261201_000217_d1_closure.9mXAcc/pnr/d1_21b_westcam_pnr/eits_soc_top_p10.tr#L246>
[stahold]: <evidence_20261201_000217_d1_closure.9mXAcc/pnr/d1_21b_westcam_pnr/eits_soc_top_p10.tr#L321>
[pclk]: <evidence_20261201_000217_d1_closure.9mXAcc/pnr/d1_21b_westcam_pnr/gw_sh_pnr.log#L26>
[bundle]: <evidence_20261201_000217_d1_closure.9mXAcc/pnr/d1_21b_westcam_pnr/bundle_out/bundle_summary.json#L37>
[cdclint]: <evidence_20261201_000217_d1_closure.9mXAcc/rtl_dv/live_d1_21b/cdc_soc_top.log#L120>
[demo]: <evidence_20261201_000217_d1_closure.9mXAcc/rtl_dv/live_d1_21b/demo_concurrent.log#L8>
[r21b]: <evidence_20261201_000217_d1_closure.9mXAcc/rtl_dv/live_d1_21b/full84_replay_live_d1_21b.log#L1651>
[nonconv]: <evidence_20261201_000217_d1_closure.9mXAcc/rtl_dv/live_d1_21b/nonconv_exec.log#L22>
[fwbuild]: <evidence_20261201_000217_d1_closure.9mXAcc/fw_closure/fw_p10_repro_build.log#L40>
[pack]: <evidence_20261201_000217_d1_closure.9mXAcc/bringup_kit/pack_p10_flash_selftest.log#L4>
[replaysh]: <evidence_20261128_p10c_arch/rtl_dv/replay/replay.zsh#L5>
[engine]: <../../../SoC_Camera_AI_FPGA/src/rtl_p10/eits_engine_top_full.v#L1262>
[rq]: <../../../SoC_Camera_AI_FPGA/src/rtl_p10/eits_p10_compute_array.v#L344>
[runner]: <../../../SoC_Camera_AI_FPGA/Verification/p10/run_p10_tb.sh#L23>
[demotb]: <../../../SoC_Camera_AI_FPGA/Verification/soc_sim/tb_p10_demo_concurrent.v#L2>
[sdc]: <../../../SoC_Camera_AI_FPGA/src/constraints/eits_soc_p10.sdc#L54>
[fwmain]: <../../../SoC_Camera_AI_FPGA/firmware/target/ae350_smoke/src/main_p10.c#L163>
[fwrules]: <../../../SoC_Camera_AI_FPGA/firmware/target/ae350_smoke/src/eits_p10_app.c#L526>
[signoff]: <../../../SoC_Camera_AI_FPGA/tools/bringup/verify_d1_signoff.sh#L186>
[flash]: <../../../SoC_Camera_AI_FPGA/tools/bringup/flash_tang138k.sh#L244>
[flashend]: <../../../SoC_Camera_AI_FPGA/tools/bringup/flash_tang138k.sh#L501>
[aiv2]: <../../../AI/README.md#L214>
[aimetrics]: <../../../AI/README.md#L89>
[aimodel]: <../../../AI/weights/int8_bundle_b11_v2/manifest.json#L327>
[aigate]: <../../../AI/configs/candidate_acceptance.json#L6>
[asic]: <../../../SoC_Camera_AI_ASIC/Report-OpenROAD/GDS_PREVIEWS.md#L10>
