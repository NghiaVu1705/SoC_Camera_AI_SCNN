# Báo cáo: demo trên các video của thư mục Drive "Video" (06/11/2026)

Viết bởi phiên Claude Code. Demo HOST trên MacBook (`software/demo_host`), detector thay thế YOLO26x COCO; không phải đường sản phẩm SCNN/FPGA, không training, không đổi gate. Bản này thay bản chỉ có phần realtime (giữ ở `BAO_CAO_DEMO_DRIVE_20261106.md.r1`).

## 1. Tóm tắt

- 8/8 lần chạy có kết quả (4 video × realtime và offline; IMG_4148 dùng lại hai lần chạy của 05/11), trạng thái: completed.
- Realtime smooth (luật sản phẩm, abstain) giữ nhịp nguồn trên 4/4 video (thời gian chạy bằng độ dài video), phân tích 6,62–12,38 khung/s. Khung không vẽ kịp bị bỏ, nhiều nhất ở IMG_4150 (67,8%: nguồn 120 khung/s, vòng vẽ 38,6 khung/s; các lần realtime chạy không mở cửa sổ).
- Offline (video trình diễn, `label`), số xe qua vạch đếm: IMG_4148 1.809; IMG_4149 2.260; IMG_4150 1.393; IMG_4241 8.277.
- Không có ground truth: mọi số là đầu ra của pipeline. Đèn đỏ là đèn mô phỏng; tốc độ chỉ có trên IMG_4148 (khoảng cách khai báo). IMG_4241 thiếu sáng nên model mũ được khai báo ngoài miền: sự kiện không mũ không phát ở realtime và chỉ được vẽ kèm `?` ở offline.
- Kiểm tra biển số: đạt (mục 8).

## 2. Yêu cầu và quyết định

- CDA (chat 06/11): "demo trên tất cả video sau: https://drive.google.com/drive/folders/1lT-gWP98F0cRcM5B8s0YSAlU-xgwdWNO".
- Thư mục có 4 tệp: IMG_4148, IMG_4149, IMG_4150, IMG_4241. IMG_4150 là holdout của dự án (HARD_RULES): phiên bỏ qua và hỏi; CDA bấm "Chạy cả IMG_4150". Phiên thêm cờ `--allow-holdout` (mặc định vẫn từ chối; manifest và hồ sơ admission ghi `holdout: true`). Chỉ chạy suy luận, không chỉnh tham số theo kết quả của video này; scene của nó lấy y nguyên scene IMG_4149, cố định trước khi mở.
- Mỗi video chạy hai lần trên toàn bộ thời lượng: realtime smooth với luật sản phẩm (`--unreferenced abstain`: luật thiếu căn cứ không phát sự kiện) để đo việc giữ nhịp nguồn, và offline với `--unreferenced label` (sự kiện thiếu căn cứ vẫn vẽ, kèm mức tham chiếu) để có video trình diễn.

## 3. Video

| Video | Kích thước, fps | Khung (= container) | Thời lượng (container) | sha256 | Admission |
|---|---|---|---|---|---|
| IMG_4148 | 1280x720, 30,00 | 27.032 | 901,1 s | `b75b451322706dd8…` | ADMITTED_HOST_DEMO (không cảnh báo) |
| IMG_4149 | 3840x2160, 24,00 | 43.938 | 1.830,9 s | `d0da657690f043df…` | ADMITTED_HOST_DEMO (không cảnh báo) |
| IMG_4150 | 3840x2160, 119,93 | 102.280 | 852,8 s | `6471d05064fa2670…` | ADMITTED_HOST_DEMO (5 timestamp gaps longer than 1.5 frame periods (largest 0.033 s)) |
| IMG_4241 | 1280x720, 30,00 | 141.079 | 4.702,8 s | `cb31238c820d2d3b…` | ADMITTED_HOST_DEMO (không cảnh báo) |

IMG_4148 trên Drive trùng byte với bản đã demo ngày 05/11 (`data/raw/scnn_video_development_v1/IMG_4148.MOV`); IMG_4150 trên Drive trùng byte với bản cục bộ `data/raw/demo_road/IMG_4150.MOV`. sha256 của từng bản ghi trong `drive_copies_sha256.json`.

## 4. Kết quả các lần chạy

| Video / chế độ | imgsz | Phân tích | Hiển thị, rơi | Thời gian chạy | Xe qua vạch (máy / ô tô / bus-tải / đạp) | Sự kiện theo mức; bỏ qua | Lượt phát hiện biển số | Tỉ lệ không mũ trong phiếu đọc được | RSS từ phút 1 (MiB) |
|---|---|---|---|---|---|---|---|---|---|
| IMG_4148/realtime | 480 | 11.156 khung, 12,38 khung/s | 30,0 khung/s, rơi 1 | 901 s cho 901 s video | 1.227 / 228 / 62 / 4 | NO_HELMET 44 VIDEO; WRONG_WAY 2 VIDEO; RED_LIGHT bỏ qua 261; SPEED bỏ qua 5 | 2.681 | 14,2% | 1.011–1.096 |
| IMG_4148/offline | 640 | 27.032 khung, 10,68 khung/s | không áp dụng | 2.530 s cho 901 s video | 1.514 / 233 / 58 / 4 | NO_HELMET 74 VIDEO; RED_LIGHT 309 SIMULATED; SPEED 31 DECLARED; WRONG_WAY 2 VIDEO | 3.105 | 13,9% | 1.016–1.220 |
| IMG_4149/realtime | 640 | 12.480 khung, 6,82 khung/s | 22,3 khung/s, rơi 3.026 | 1.831 s cho 1.831 s video | 1.241 / 349 / 114 / 1 | NO_HELMET 81 VIDEO; WRONG_WAY 6 VIDEO; RED_LIGHT bỏ qua 180 | 11.060 | 8,9% | 1.366–2.138 |
| IMG_4149/offline | 960 | 43.938 khung, 4,99 khung/s | không áp dụng | 8.813 s cho 1.831 s video | 1.794 / 358 / 106 / 2 | NO_HELMET 174 VIDEO; RED_LIGHT 251 SIMULATED; WRONG_WAY 6 VIDEO | 17.450 | 10,3% | 1.376–1.830 |
| IMG_4150/realtime | 640 | 5.651 khung, 6,62 khung/s | 38,6 khung/s, rơi 69.363 | 853 s cho 853 s video | 870 / 164 / 56 / 3 | NO_HELMET 49 VIDEO; WRONG_WAY 1 VIDEO; RED_LIGHT bỏ qua 138 | 4.868 | 9,8% | 1.790–2.096 |
| IMG_4150/offline | 960 | 25.570 khung (1 trong 4), 4,96 khung/s | không áp dụng | 5.153 s cho 853 s video | 1.167 / 170 / 53 / 3 | NO_HELMET 112 VIDEO; RED_LIGHT 176 SIMULATED | 8.305 | 11,8% | 1.050–1.709 |
| IMG_4241/realtime | 640 | 42.981 khung, 9,14 khung/s | 30,0 khung/s, rơi 7 | 4.703 s cho 4.703 s video | 5.764 / 1.769 / 165 / 14 | NO_HELMET bỏ qua 2.140 | 4.576 | 44,5% | 1.065–1.396 |
| IMG_4241/offline | 640 | 70.540 khung (1 trong 2), 10,53 khung/s | không áp dụng | 6.699 s cho 4.703 s video | 6.242 / 1.852 / 168 / 15 | NO_HELMET 2.530 UNVERIFIED | 5.298 | 44,2% | 510–1.184 |

"Lượt phát hiện biển số" là số lần detector biển số trả về một biển (tối đa 2 lần mỗi khung, mỗi track tối đa một lần mỗi 0,6 s), nên một biển được đếm nhiều lần; đây không phải số biển hay số xe.

Các lần realtime chạy với `--no-display`: cột "Hiển thị, rơi" đếm khung đi qua vòng vẽ và ghi video, không phải khung trên màn hình; chạy có cửa sổ ở 4K chưa được đo.

Đọc bảng:

- IMG_4148: offline đếm 1.809 xe qua vạch, realtime 1.521 (84% của offline). Offline phân tích mọi khung (30 khung/s của nguồn) ở imgsz 640; realtime phân tích 12,38 khung/s ở imgsz 480.
- IMG_4149: offline đếm 2.260 xe qua vạch, realtime 1.705 (75% của offline). Offline phân tích mọi khung (24 khung/s của nguồn) ở imgsz 960; realtime phân tích 6,82 khung/s ở imgsz 640.
- IMG_4150: offline đếm 1.393 xe qua vạch, realtime 1.093 (78% của offline). Offline phân tích 1 trong 4 khung (30 khung/s của nguồn) ở imgsz 960; realtime phân tích 6,62 khung/s ở imgsz 640.
- IMG_4241: offline đếm 8.277 xe qua vạch, realtime 7.712 (93% của offline). Offline phân tích 1 trong 2 khung (15 khung/s của nguồn) ở imgsz 640; realtime phân tích 9,14 khung/s ở imgsz 640.
- Với IMG_4148, IMG_4149, IMG_4150, nhịp phân tích và imgsz cùng đổi giữa hai chế độ nên chênh lệch số đếm không tách được cho từng yếu tố; với IMG_4241 chỉ nhịp phân tích đổi (cùng imgsz).
- Lần thử 20 s ở phút 15 của IMG_4149, cả hai phân tích mọi khung (480 khung), chỉ đổi imgsz: 960 cho 177 track và 27 xe qua vạch, 640 cho 143 track và 24 xe (track nhiều hơn 24%, xe qua vạch nhiều hơn 12,5%); thông lượng 5,0 và 8,8 khung/s.
- Sự kiện vượt đèn đỏ của offline chạy trên đèn mô phỏng (`SIMULATED`): IMG_4148 309 (realtime bỏ qua 261); IMG_4149 251 (realtime bỏ qua 180); IMG_4150 176 (realtime bỏ qua 138). Đây là minh họa logic của luật, không phải số xe vượt đèn thật.
- Tỉ lệ phiếu "không mũ" (realtime / offline): IMG_4148 14,2% / 13,9%; IMG_4149 8,9% / 10,3%; IMG_4150 9,8% / 11,8%; IMG_4241 44,5% / 44,2%.

## 4b. Video có khung biển số (đêm 06–07/11)

CDA hỏi "Các video không thấy bám biển số?", bấm "Add plate boxes" rồi thêm "Bám và đọc biển luôn". Ba video trình diễn được dựng lại (cùng thiết lập offline như trên) với khung biển số vàng bám theo xe và chữ đọc cạnh khung: biển đã xác nhận (ít nhất 2 lần đọc khớp nhau, sai khác tối đa 1 ký tự, mang ≥ 50% trọng số; giữ tới khi còn dưới 35%), lần đọc tốt nhất kèm `?`, hoặc `dang doc`. Offline dò biển 6 lần mỗi khung phân tích, mỗi xe 0,3 s, và chờ OCR thay vì bỏ crop.

| Video | Khung, tốc độ | Lượt phát hiện biển số (trước → nay) | Xe qua vạch có ít nhất một lần đọc | … đã xác nhận | Sự kiện có biển đã xác nhận |
|---|---|---|---|---|---|
| IMG_4148 | 27.032, 12,70 khung/s | 3.105 → 5.655 | 1.475 / 1.809 (81,5%) | 378 (20,9%) | 90 / 416 |
| IMG_4150 | 25.570, 4,79 khung/s | 8.305 → 15.717 | 1.257 / 1.393 (90,2%) | 595 (42,7%) | 99 / 288 |
| IMG_4149 | 43.938, 4,90 khung/s | 17.450 → 32.056 | 2.120 / 2.260 (93,8%) | 918 (40,6%) | 136 / 431 |

- Số xe qua vạch và số sự kiện giống hệt lần offline trước của cùng video: thay đổi chỉ chạm phần biển số và phần vẽ.
- Chữ đọc là đầu ra của model, không có nhãn thật để đo độ đúng; chữ có `?` là chưa xác nhận.
- Mã: ba lần dựng lại dùng đúng mã của commit `665c893f` (sha256 của từng tệp trong manifest khớp); `b171ed4a` chỉ đổi lúc vẽ `dang doc` (bản sửa cuối của review); tài liệu ở `eb80727b`; chưa push.
- Hai lần dựng IMG_4148 bị dừng sạch để sửa theo review trước khi dựng lại: `aborted_run_IMG_4148_offline_plates_before_event_fix`, `aborted_run_IMG_4148_offline_plates_before_review_fix`.

## 5. Scene và mức tham chiếu của từng video

| Video | Scene | Đèn đỏ | Tốc độ | Ngược chiều | Không mũ |
|---|---|---|---|---|---|
| IMG_4148 | `img4148_outbound.json` (05/11): 3 làn từ bản đồ làn ICDC, vạch dừng ảo y = 200, lịch pha 30/3/8 s, bẫy tốc độ 6 m khai báo | SIMULATED | DECLARED | VIDEO | VIDEO |
| IMG_4149 | `img4149_outbound_4k.json`: 4 làn từ bản đồ làn ICDC (`camera_views.IMG_4149`, duyệt 26/08), vạch dừng ảo y = 760 (140 px trong các làn), lịch pha 30/3/8 s, không có bẫy tốc độ, vạch đếm y = 1400 trong phạm vi bốn làn | SIMULATED | NONE | VIDEO | VIDEO |
| IMG_4150 | `img4150_outbound_4k.json`: giống hệt scene IMG_4149 (bản đồ làn chép đa giác của IMG_4149, tức là giả định cùng vị trí máy quay, chưa kiểm trên video này) | SIMULATED | NONE | VIDEO | VIDEO |
| IMG_4241 | `img4241_auto.json`: không có bản đồ làn (chưa rõ có cùng điểm quay với IMG_4148/4149 hay không; phiên không xem khung). Vạch đếm y = 537 đặt theo luồng xe của một lần xem nhanh 60 s (phút 39), vuông góc hướng chuyển động chính; không làn, không vạch dừng, không đèn, không bẫy tốc độ | NONE | NONE | NONE | UNVERIFIED |

IMG_4241 thiếu sáng: độ sáng trung bình 69/255, thấp nhất 33, trên 472 khung lấy mỗi 10 s (IMG_4148: 133; IMG_4149: 125; `domain_luma_20261106.jsonl`, chỉ số đo, không xem khung). Trong lần xem nhanh 60 s, 72,1% phiếu mũ đọc được là "không mũ" (IMG_4148 offline: 13,9%); cả video là 44,5% ở lần realtime và 44,2% ở lần offline. Vì vậy model mũ được khai báo ngoài miền đã kiểm (`--helmet-unverified`): nhãn mũ có dấu `?`; lần realtime (abstain) bỏ qua 2.140 sự kiện không mũ, lần offline (`label`) vẫn vẽ 2.530 sự kiện với mức `UNVERIFIED` và dấu `?`, không phải bằng chứng.

## 6. Điều kiện chạy

- Sáng 06/11 sạc nối qua cổng USB-C từ 09:44:17 đến 11:01:46 (một lần nối liền, nhật ký hệ thống); `pmset -g adapter` lúc 11:00:45 đọc 20 W (12 V, 1,67 A). Sạc này không giữ được pin: 12% lúc cắm, 2% từ 10:51:17 (`power_system_log_20261106.txt`). Lần thử 20 s imgsz 640 (09:45:09, pin 15%) và lần realtime IMG_4149 dừng để dời vạch dừng (09:57:04, pin 10%) chạy bình thường (detector 67,9 và 71,7 ms ở imgsz 640). Lần realtime IMG_4149 đầy đủ 10:01:52–10:57:31 (pin 9% xuống 2%) chậm hẳn: detector trung bình 525,2 ms so với 77,4 ms ở lần chạy trên sạc 65 W, phân tích 1,33 so với 6,82 khung/s; lần này được giữ làm bằng chứng (`run_IMG_4149_realtime_throttled_20W`), không dùng làm kết quả. Lần realtime IMG_4241 lúc 10:58:08 (pin 2%) còn chậm hơn (detector 4.891,2 ms so với 65,4 ms, phân tích 0,20 khung/s) nên bị dừng có kiểm soát (manifest `interrupted`). pmset không ghi sự kiện nhiệt nào; việc máy hạ hiệu năng khi pin cạn là suy từ thời gian đo và mức pin. Lần dừng để dời vạch dừng vào trong làn cũng giữ trong `aborted_*` (manifest `interrupted`). Giờ bắt đầu ở đây là lúc tạo thư mục kết quả.
- Các lần chạy của 06/11 trong bảng dùng sạc 65 W (nhật ký hàng đợi ghi công suất lúc bắt đầu); hai lần IMG_4148 của 05/11 chạy khi cắm sạc, không ghi công suất. Máy vẫn có các ứng dụng khác của người dùng (trình duyệt, Zalo...), nên khung/s là số đo trong điều kiện đó.
- Hàng đợi (`queue.sh`, `queue_offline.sh`) chờ sạc ≥ 60 W và pin ≥ 20% trước mỗi lần chạy, và có watchdog định dừng sạch lần chạy khi nguồn yếu. Watchdog đó không dừng được gì: lần chạy là job nền của script bash, bash cho job nền bỏ qua SIGINT, nên Python không cài bộ bắt ngắt (đã kiểm bằng một thử nghiệm nhỏ: Python chạy trong job nền nhận `SIG_IGN`). Nó chỉ kích hoạt trong lần offline IMG_4150: máy chạy bằng pin 16:18:21–16:20:39 (138 s, pin 100%) (nhật ký pmset); watchdog thấy mất sạc (`pmset -g adapter` không còn dòng Wattage) và gửi SIGINT 5 lần (16:18:22–16:20:23). Với pin 100%, ngắt lần chạy vì mất sạc là chính sách sai. Trong cùng lần chạy còn một lần chạy bằng pin 17:18:46–17:18:49 (3 s, pin 100%) mà watchdog (đọc mỗi 30 s) không thấy. Lần chạy không bị ảnh hưởng (manifest `completed`, đủ 25.570 khung phân tích); nhãn `INTERRUPTED_FOR_POWER` trong `queue_off4150.log` là sai.
- Lần offline IMG_4241 chạy bằng `queue_offline_v2.sh`: cùng điều kiện chờ, chỉ dừng khi pin dưới 10% mà không có sạc, và khởi động lần chạy với SIGINT mặc định. Đường dừng của nó tìm tiến trình Python dưới caffeinate, nhưng caffeinate của macOS chạy chương trình trong chính tiến trình ban đầu và để tiến trình con giữ assertion, nên đường này sẽ không tìm thấy tiến trình nào. Trong lần chạy (17:49:54–19:42:07), watchdog ghi: AC 65 W, pin 100% lúc 17:50:25; nhật ký pmset: không có lúc nào chạy bằng pin; đường dừng không được dùng.
- Offline: IMG_4149 mọi khung ở imgsz 960; IMG_4150 bước khung 4 (30 khung phân tích/giây của nguồn 120) ở imgsz 960; IMG_4241 bước khung 2 (15 khung/giây) ở imgsz 640 với `--helmet-unverified`. Bước khung giữ thời gian chạy offline trong ngày; số đếm phụ thuộc nhịp này.
- Bản H.264 được ghi bằng bộ mã hóa phần cứng trong lúc lần chạy offline khác đang chạy: lần offline IMG_4149 (13:47:51–16:15:05) trùng lúc ghi bản H.264 của IMG_4150/realtime (13:54:26–13:55:36), IMG_4241/realtime (13:47:51–13:54:25); lần offline IMG_4150 (16:15:52–17:42:00) trùng lúc ghi bản H.264 của IMG_4149/offline (16:16:43–16:18:46); lần offline IMG_4241 (17:49:54–19:42:07) trùng lúc ghi bản H.264 của IMG_4150/offline (17:52:17–17:53:28). Phần trùng ở đầu mỗi lần chạy: IMG_4149 465 s trong 8.834 s (5,3%); IMG_4150 123 s trong 5.168 s (2,4%); IMG_4241 70 s trong 6.733 s (1,0%). Ảnh hưởng lên khung/s không đo được vì manifest chỉ có khung/s của cả lần chạy. Khung/s cả lần IMG_4149 offline là 4,99, gần bằng lần thử 20 s chạy riêng ở cùng imgsz 960 (5,03); IMG_4150 và IMG_4241 offline không có lần chạy riêng cùng cấu hình để so.
- Mã: IMG_4149/offline, IMG_4150/realtime, IMG_4150/offline, IMG_4241/offline dùng đúng mã của commit `b4210a5e` (sha256 của từng tệp `software/demo_host/*.py` trong manifest khớp). Commit `9bca0269` (sửa sau audit trước commit) chỉ đổi `admission.py`, `app.py`, `config.py`, `violations.py` và không đổi những gì một lần chạy phân tích. IMG_4149/realtime và IMG_4241/realtime dùng bản trước đó (khác ở `admission.py`, `app.py`, `calibrate.py`, `report.py`: `--allow-holdout`, `--frame-step`, holdout qua symlink; với hai video này bước khung là 1 và không có holdout, nên đường phân tích như nhau). IMG_4148 dùng mã của 05/11 (mục 3d của STATUS).

## 7. Đầu ra (TEAM_ONLY, chỉ trên máy này)

| Lần chạy | Thư mục | Video kết quả H.264 | Khung (manifest) |
|---|---|---|---|
| IMG_4148/realtime | `~/Documents/EITS-demo-overpass-20261105/run_realtime_full_abstain` | 1280x720, 30,00 khung/s, 27.032 khung (khớp) | 27.032 |
| IMG_4148/offline | `~/Documents/EITS-demo-overpass-20261105/run_offline_full_label` | 1280x720, 30,00 khung/s, 27.032 khung (khớp) | 27.032 |
| IMG_4149/realtime | `~/Documents/EITS-demo-drive-20261106/run_IMG_4149_realtime` | 1280x720, 24,00 khung/s, 43.938 khung (khớp) | 43.938 |
| IMG_4149/offline | `~/Documents/EITS-demo-drive-20261106/run_IMG_4149_offline` | 1280x720, 24,00 khung/s, 43.938 khung (khớp) | 43.938 |
| IMG_4150/realtime | `~/Documents/EITS-demo-drive-20261106/run_IMG_4150_realtime` | 1280x720, 30,00 khung/s, 25.585 khung (khớp) | 25.585 |
| IMG_4150/offline | `~/Documents/EITS-demo-drive-20261106/run_IMG_4150_offline` | 1280x720, 29,98 khung/s, 25.570 khung (khớp) | 25.570 |
| IMG_4241/realtime | `~/Documents/EITS-demo-drive-20261106/run_IMG_4241_realtime` | 1280x720, 30,00 khung/s, 141.079 khung (khớp) | 141.079 |
| IMG_4241/offline | `~/Documents/EITS-demo-drive-20261106/run_IMG_4241_offline` | 1280x720, 15,00 khung/s, 70.540 khung (khớp) | 70.540 |

- Bản gốc mp4v nằm cùng thư mục với bản H.264; video có biển số và nhãn vẽ lên, chỉ dùng nội bộ.
- Bản để trình chiếu (CDA yêu cầu): `~/Desktop/EITS_demo_video_06-11/`, 8 bản H.264 (bản sao APFS, không tốn thêm dung lượng; 3 bản có khung biển số thay cho bản offline cũ) và ghi chú `DOC_TRUOC.txt`; Desktop của máy không đồng bộ iCloud.
- Tóm tắt từng lần chạy: `SUMMARY.md` và `summary.json` trong mỗi thư mục chạy; sự kiện, nhật ký track và ảnh bằng chứng cũng ở đó (có biển số, không đưa ra ngoài).
- Hồ sơ admission: `admission_IMG_4149`, `admission_IMG_4150`, `admission_IMG_4241` (mỗi thư mục có `video_admission.json`) trong thư mục vòng này; IMG_4148: `~/Documents/EITS-demo-overpass-20261105/admission_img4148/` (hai lần chạy 05/11 kiểm bằng hồ sơ này) và `admission_img4148_final/` (bảng video ở mục 3, cùng sha256).
- Số liệu của báo cáo này: `collected_final.json`; sha256 bản Drive và bản cục bộ của IMG_4148, IMG_4150 (trùng byte): `drive_copies_sha256.json` (sha256 bản Drive của IMG_4149, IMG_4241 nằm trong hồ sơ admission); độ sáng: `domain_luma_20261106.jsonl`; nhật ký nguồn: `power_log_20261106.txt` (pmset) và `power_system_log_20261106.txt` (số đọc `pmset -g adapter` trong phiên, cổng sạc và mức pin theo nhật ký hệ thống); kiểm đột biến của 17 test mới: `mutation_check_20261106.txt`.

## 8. Kiểm tra biển số

`scripts/plate_check.py` lấy 2.432 chuỗi biển số (và 952 mảnh từ 4 ký tự có chữ số) từ sự kiện của 19 thư mục chạy của hai vòng, rồi tìm trong 31 tệp: `SUMMARY.md` và `summary.json` của mọi lần chạy có tóm tắt, `collected_final.json`, STATUS, TASKS, RESULTS và README của demo. Kết quả: không có chuỗi biển số nào; các mảnh trùng chỉ nằm trong sha256 hoặc là số đếm, số đo. Script chỉ in số đếm; chuỗi trùng được che khi in. Báo cáo này được kiểm lại sau khi ghi.

## 9. Giới hạn

- Detector là YOLO26x COCO, model thay thế; model coarse của dự án chưa đạt mục tiêu.
- Không có nhãn thật trên các video này: mọi số là đầu ra của pipeline, không phải độ chính xác. Số đếm phụ thuộc nhịp phân tích và imgsz (mục 4).
- Offline dùng `label`: sự kiện đèn đỏ `SIMULATED` và sự kiện không mũ `UNVERIFIED` (IMG_4241) có trong video và số đếm nhưng không phải bằng chứng; lần realtime (abstain) cho thấy luật sản phẩm sẽ phát gì.
- IMG_4149 nằm trong dữ liệu train của gói ICDC (detector xe), và crop mũ/OCR của rc3 là bản sao dữ liệu train/val của ICDC: model mũ và OCR có thể đã thấy người lái và biển số của video này, nên kết quả mũ trên IMG_4149 không phải đo ngoài tập.
- IMG_4150 không còn là holdout "chưa ai nhìn" cho phần demo: CDA duyệt chạy suy luận trên nó; không có tham số nào được chỉnh theo kết quả.
- IMG_4241 là ô `test_benchmark` của chính sách chia dữ liệu đóng băng 16/10 (lúc đó chưa có tệp). Vòng này đã chạy và đo nó (vạch đếm từ lần xem nhanh, `--helmet-unverified` từ tỉ lệ phiếu), nên nó không còn là video chưa ai đụng tới; vai trò của nó chờ CDA (TASKS Q31).
- Đèn đỏ trên IMG_4148/4149/4150 là đèn mô phỏng; tốc độ chỉ có trên IMG_4148 với khoảng cách khai báo; IMG_4241 không có làn nên không xét đèn đỏ, tốc độ, ngược chiều.

## 10. Việc còn lại

- Đã commit theo yêu cầu của CDA (nút "Commit 06/11 demo", TASKS Q26): `b4210a5e` (feat(demo_host): 4K labels, helmet reference levels, holdout flag and offline frame step), `9bca0269` (fix(demo_host): pre-commit audit fixes for level overrides and the holdout mark), `9d42b449` (docs(reports): record the demo of 06/11 on the four videos of the Drive folder); nhánh `codex/clean-baseline`, chưa push. Hồi quy trên đúng cây trước mỗi commit và sau commit cuối: `regression/pre_commit.log`, `pre_commit2.log`, `post_commit.log`. Khung biển số (nút "Commit plate boxes", TASKS Q32): `665c893f` (như đã dựng ba video), `b171ed4a` (sửa cuối), `eb80727b` (tài liệu); hồi quy: `plates_asrun.log`, `plates_tree.log`, `plates_post_commit.log`.
- Tham chiếu vật lý cho tốc độ và đèn đỏ (khoảng cách đo thật, đèn thật trong khung: Q21, Q22); bản đồ làn cho IMG_4241 (Q27); model mũ cho điều kiện thiếu sáng (Q28); kiểm vị trí máy quay của IMG_4150 (Q29); `run` dừng sạch khi chạy nền (Q30); vai trò của IMG_4241 sau khi đã lộ (Q31, CDA quyết).
- RSS của các lần offline, từ phút 1 (MiB): IMG_4148 1.016–1.220, cuối 1.220 sau 0,7 giờ; IMG_4149 1.376–1.830, cuối 1.694 sau 2,4 giờ; IMG_4150 1.050–1.709, cuối 1.388 sau 1,4 giờ; IMG_4241 510–1.184, cuối 970 sau 1,9 giờ. Đỉnh nằm trước mẫu cuối ở IMG_4149, IMG_4150, IMG_4241; mẫu cuối là đỉnh ở IMG_4148. Nguyên nhân phần tăng chậm (Q23) chưa xác định.
- Script hàng đợi của vòng này (ngoài repo) có các lỗi ghi ở mục 6; không dùng lại nếu chưa sửa.

## 11. Ghi chú quy tắc

Phiên không xem khung hình nào và không in chuỗi biển số. Các số lấy từ manifest, summary, hồ sơ admission, ffprobe, thời gian tệp, nhật ký hàng đợi và nhật ký chạy, bản chụp nhật ký nguồn (pmset và nhật ký hệ thống macOS), số đọc `pmset -g adapter` của phiên, sha256 bản Drive và bản cục bộ của IMG_4148, IMG_4150 và bản ghi độ sáng (độ sáng trung bình của một khung mỗi 10 s, tính bằng script, không hiển thị khung). IMG_4150 chỉ được mở sau khi CDA duyệt rõ ràng, việc mở được ghi trong manifest, và không đo độ sáng trên video này.
