# Báo cáo vòng dữ liệu công khai, 01/11/2026

Phạm vi: tìm dataset công khai cho hai model chưa train (coarse, plate), tải về, train; tối ưu tiếp hai model đã train
(helmet, OCR); thử trên tệp chưa gán nhãn; demo nhận diện và theo dấu trên video thật. Mọi trọng số là trọng số dev
(`product_weights: false`). Không có gate nào được tuyên bố. Mọi con số đo trên tập held-out công khai, hoặc trên dev
cùng nguồn rc3; không có số nào là ground truth độc lập của Việt Nam.

## 1. Kết luận

Yêu cầu "sau phiên này có đủ 4 model đạt yêu cầu" **chưa đạt**. Đối chiếu với mục tiêu đặt lúc 15:45, trước khi đo cuối:

| Model | Kết quả | Tiêu chí trượt |
|---|---|---|
| Plate | ĐẠT cả hai tiêu chí | — |
| Helmet | ĐẠT 3/4 tiêu chí | macro F1 trên test HF 0,674 (lớp no_helmet chỉ có 25 mẫu) |
| OCR | ĐẠT CER (0,040), KHÔNG ĐẠT exact-match (0,798 so với 0,90) | exact-match |
| Coarse | KHÔNG ĐẠT | AP50 vehicle 0,023 so với 0,30; F1 0,087 so với 0,40. Chỉ cờ xe máy đạt (0,860) |

Demo trên video thật chạy được đầu-cuối: phát hiện, theo dấu, helmet, plate. Track còn rời rạc vì detector coarse yếu
(2.294 lần sinh track trong 60 s).

## 2. Mục tiêu và kết quả đo cuối

Trọng số chốt:
- coarse: `runs/coarse_r5/last_model_state_DEV_ONLY.pt`
- helmet: `runs/helmet_r2/best_model_state_DEV_ONLY.pt`
- plate: `runs/plate_r3/last_model_state_DEV_ONLY.pt`
- OCR: `runs/ocr_ccpd_r2b/best_model_state_DEV_ONLY.pt`

Cả bốn được chọn theo dev. SHA-256 của từng trọng số nằm trong các tệp JSON ở `eval/final/`.

| Model | Chỉ số | Giá trị | Mục tiêu | Kết quả |
|---|---|---|---|---|
| helmet | accuracy, test công khai HF (312 crop) | 0,875 | ≥ 0,85 | ĐẠT |
| helmet | macro F1 helmet/no_helmet, test HF | 0,674 | ≥ 0,80 | KHÔNG ĐẠT (F1 no_helmet 0,42; 25 mẫu) |
| helmet | accuracy, rc3 dev (360, nguồn EdgeVision India) | 0,869 | ≥ 0,85 | ĐẠT |
| helmet | macro F1, rc3 dev | 0,894 | ≥ 0,80 | ĐẠT |
| OCR | exact-match, test CCPD (1.126 biển, góc chuẩn) | 0,798 | ≥ 0,90 | KHÔNG ĐẠT |
| OCR | CER, test CCPD | 0,040 | ≤ 0,05 | ĐẠT |
| OCR | CER, rc3 dev (biển VN) | 0,820 | báo cáo | lỗi định dạng dữ liệu, xem mục 6 |
| plate | sai số góc trung vị tại ô arg-max (lưới 192×128), test CCPD | 2,72 px | ≤ 4 px | ĐẠT |
| plate | tỉ lệ biển có sai số ≤ 8 px | 0,942 | ≥ 0,90 | ĐẠT |
| plate+OCR | exact-match đầu-cuối (góc dự đoán), test CCPD | 0,595 | báo cáo | CER 0,096 |
| coarse | AP50 vehicle, test công khai (11.547 vật) | 0,023 | ≥ 0,30 | KHÔNG ĐẠT |
| coarse | F1 vehicle tại ngưỡng chọn theo dev (0,8) | 0,087 | ≥ 0,40 | KHÔNG ĐẠT |
| coarse | độ chính xác cờ xe máy trên xe đã khớp | 0,860 | ≥ 0,85 | ĐẠT |
| coarse | AP ở IoU 0,3: vehicle / head / rider | 0,113 / 0,106 / 0,058 | báo cáo | — |
| coarse | AP50: head / rider | 0,027 / 0,009 | báo cáo | — |

So với đầu phiên:

| Model | Đầu phiên | Cuối phiên |
|---|---|---|
| helmet, rc3 dev | acc 0,853 (28/10) | acc 0,869 |
| helmet, test HF | acc 0,734 | acc 0,875 |
| OCR, test CCPD | CER 0,895 (mô hình 28/10) | CER 0,040; exact-match 0,798 |
| plate | chưa train | 2,72 px |
| coarse | chưa train | AP50 0,023 |

## 3. Dữ liệu công khai đã tải (không tài khoản, không click-through)

Licence ghi trong `~/Documents/EITS-public-datasets/LEDGER.json`; trạng thái quyền: `DECLARED_BY_PUBLISHER_NOT_LEGALLY_VERIFIED`.

| Dataset | Licence | Dùng cho | Số lượng dùng |
|---|---|---|---|
| CCPD2020 (biển xanh) | MIT | plate, OCR | 11.764 ảnh; 3.298 nhóm định danh biển |
| HF alirahman08 `helmet/`, `helmet_license_plate/` | CC BY 4.0 / MIT | helmet crop, head/rider cho coarse | 3.292 crop helmet; 1.951 ảnh coarse |
| DhakaAI | CC0 1.0 | coarse vehicle | 2.933 ảnh |
| HELMET Myanmar (part_7, Yangon_II) | CC BY 4.0 | coarse xe máy (partial) | 516 khung |
| COCO 2017 train (ảnh có xe) | annotation CC BY 4.0; ảnh theo licence Flickr từng ảnh | coarse vehicle/rider/head | 15.139 ảnh; 70.652 xe; 7.092 rider; 3.743 head |

Phần lớn thời gian tìm kiếm do agent Haiku làm (theo yêu cầu).

Không dùng được:
- Các phần còn lại của HELMET: OSF tải khoảng 0,5 MB/s, mỗi phần 4,3–4,8 GB.
- Dataset trên Kaggle: cần tài khoản.

## 4. Sửa lỗi trước khi train lượt 2

Lượt rà code đối kháng gồm 8 agent; các phát hiện nặng đều được xác nhận.

- **OCR:** 32–45% crop CCPD bị xoay 90° (quy ước "đỉnh cao nhất trước"). Đã sửa: góc theo thứ tự ngữ nghĩa
  TL, TR, BR, BL; `rectify_quad` tự chuẩn hóa; có test.
- **Rò rỉ CCPD:** cùng biển số nằm ở cả train, dev và test (86,8% ảnh dev trùng chuỗi với train). Đã sửa: nhóm theo
  định danh biển, chia vai trò theo hash.
- **Coarse:** coverage head/rider "exhaustive" sai ở `helmet_license_plate`; mẫu âm chỉ chặn theo từng category.
  Đã sửa: chặn bằng mọi box của mọi category, như `_coarse` của dự án; coverage khai báo theo từng record.
- **Hộp head:** hộp "helmet" cỡ cận cảnh trong `helmet/` → lọc theo hình dạng (≤ 6% diện tích, h/w ≤ 2,2).
- **Chia vai trò:** DhakaAI theo khối chuỗi ảnh của từng người chụp; HELMET theo khối clip, có clip đệm.
- **Đánh giá:** bắt EncodeError, tập con theo hash, ghi pin và SHA trọng số.
- **Demo:** xử lý TrackerError, kiểm return code của ffmpeg, thêm `-noautorotate`.
- **Gate:** trap chỉ khôi phục khi chính lần gọi đó đã mở gate, có khóa; decision record bỏ câu tự cấp quyền.

Thiết kế mục tiêu thay đổi trong phiên. Tất cả là chính sách riêng của vòng công khai, khai báo trong record và
docstring:
- **Plate:** hồi quy góc trên mọi ô có tâm nằm trong biển. Trước đó chỉ ô tâm được train, nên ô arg-max thường đọc
  hồi quy chưa train: exact-match đầu-cuối 0,26 → 0,60.
- **OCR:** lắc góc 4–6% khi train.
- **Coarse:**
  - Ô dương ở vùng trung tâm 40% của vật, tối đa 3×3 ô (trước đó các ô quanh tâm không được giám sát).
  - Bỏ qua vật lớn hơn 256 / 224 / 96 px (vehicle / rider / head) trong ảnh letterbox.
  - Trọng số hồi quy 0,05–0,1, vì với gradient bị cắt ở norm 1,0, loss hồi quy lấn át objectness.
  - Lấy mẫu con ô âm trên tập train.

## 5. Các lượt train

8 lần mở gate; mỗi lần khôi phục về sha đóng `4d54095c…`. Config hiện trùng HEAD.

| Run | Dữ liệu | Khởi tạo | Bước | Giây |
|---|---|---|---|---|
| helmet_r1 | rc3 + helmet_hf_v1 | fit 28/10 | 4.848 | 1.803 |
| helmet_r2 | rc3 + public_all_v2 | helmet_r1 | 5.360 | 1.800 |
| ocr_ccpd_r1 | public_all_v1 (CCPD) | fit 28/10 lr1e-3 | 7.936 | 1.801 |
| ocr_rc3_r1 | rc3 + 1.500 CCPD | ocr_ccpd_r1 | 10.320 | 1.800 |
| ocr_ccpd_r2 / r2b | CCPD, lắc góc | ocr_ccpd_r1 | ~2.064 + 7.984 | ~560 + 1.801 |
| plate_r1 / r2 / r3 | CCPD | scratch → r1 → r2 | 7.390 / 10.281 / 9.168 | 1.802 / 1.801 / 1.801 |
| coarse_r1 … r5 | coarse_v1 → public_all_v1 → public_all_v2 (+COCO) | chuỗi warm start | 11.008 / 7.472 / 6.944 / ~1.168 / 6.736 / 8.192 | ~1.800 mỗi lượt |

Chi tiết từng run (argv, pin dữ liệu, SHA khởi tạo, SHA code) nằm trong `runs/<run>/summary.json`. Phần lớn các đợt
chạy song song 2–4 run dưới cùng một bộ pin.

## 6. Ghi chú theo model

- **Helmet:** rc3 dev là nguồn EdgeVision India (không phải Việt Nam). Lớp `unverifiable` chưa bao giờ được dự đoán
  (F1 0). 626 crop "local_vn_camera" trong rc3 không ghi số khung, nên có thể trùng với video demo; demo không phải
  phép đo held-out cho helmet.
- **OCR:** dữ liệu rc3 OCR (Kaggle VN) phần lớn có nhãn 8–9 ký tự, trong khi tỉ lệ khung crop trung vị chỉ 2,6. Điều
  này khớp với biển hai dòng được gán nhãn thành một chuỗi; bộ đọc một dòng (CTC 32×160) không thể đọc loại crop này.
  Vì vậy CER rc3 kẹt ở 0,69–0,86 với mọi model. Chưa kiểm chứng bằng mắt, vì không mở ảnh trong annotation_workspace.
  Biến thể `ocr_rc3_r1` có CER rc3 0,693 nhưng exact-match CCPD chỉ 0,733.
- **Plate:** ROI xe của CCPD được tổng hợp quanh biển (không có detector xe thật). Số đo là của đường giải mã demo
  (ô arg-max). Lượt giải mã thứ hai trên ROI hẹp không giúp trên CCPD; demo vẫn dùng nó cho ROI xe thật.
- **Coarse:** graph dev 63k tham số, nhận diện hộp ở IoU 0,5 rất yếu. Ở IoU 0,3 khá hơn (DhakaAI 0,12–0,18). Head
  rider từ keypoint COCO là nhãn suy diễn. Đây là giới hạn năng lực model và dữ liệu, không phải lỗi pipeline.

## 7. Thử trên tệp chưa gán nhãn: IMG_4148 (15 phút, 1280×720, 30 fps)

Chỉ có số đếm đại diện; không có ground truth nên không có độ chính xác. Không lưu ảnh hay chuỗi biển nào.
Mỗi giây 1 khung, 902 khung, xem `video_test/IMG_4148_proxy_every30.json`.

| Chỉ số | Giá trị |
|---|---|
| Xe mỗi khung (ngưỡng 0,7) | trung bình 7,0 (p10 = 2, p90 = 12) |
| Tỉ lệ xe gắn cờ xe máy | 11% |
| Head mỗi khung (ngưỡng 0,95) | 5,1; trong đó 92% "mũ" |
| Rider mỗi khung | 0,83 |
| Tìm thấy biển trên xe cao ≥ 60 px | 4,7% số ROI |
| Chuỗi OCR khớp mẫu biển VN | 0% (OCR chốt học CCPD; định dạng VN chưa học được) |

## 8. Demo (TEAM_ONLY, phiên làm việc không xem)

- **Tệp:** `demo/IMG_4148_demo_t44s_60s_tracked_TEAM_ONLY.mp4`, 60 s từ giây 44. Đoạn này được chọn tự động là đoạn
  đông xe nhất theo số phát hiện.
- **Nội dung hiển thị:**
  - Hộp track có ID và nhãn "xe may" / "o to/khac". Hộp dày là quan sát, hộp mảnh là dự đoán khi mất dấu.
  - Hộp head (xanh = mũ, đỏ = không mũ) chỉ khi gắn với track xe máy.
  - Tứ giác biển màu vàng. Không vẽ chuỗi biển.
- **Số liệu:**
  - 7,4 khung/giây (MPS); 14,6 phát hiện mỗi khung.
  - 1.480 track xác nhận, 2.294 lần sinh track; 74% khung-track là dự đoán bù.
  - 158 track có phiếu helmet: 152 "mũ", 6 "không mũ".
- **Cấu hình:** tracker (khoảng trống 1,0 s, IoU 0,1, xác nhận sau 5 lần) và ngưỡng 0,5 được chỉnh trên đoạn 10 s của
  chính video này theo số đếm đại diện. Đây là tinh chỉnh cho demo, không phải phép đo.

## 9. Việc tiếp theo để đạt mục tiêu

1. **Coarse:** cần dữ liệu đúng miền (camera đường phố VN, xe máy, có hộp head/rider người duyệt) và/hoặc graph lớn hơn.
   Đây là quyết định kiến trúc, đang FROZEN theo HARD_RULES.
2. **OCR VN:** tách crop rc3 hai dòng thành từng dòng, kèm chuỗi tương ứng (do người gán nhãn), rồi train lại.
3. **Helmet:** thêm mẫu no_helmet và train lớp `unverifiable`.
4. **Đánh giá thật:** GT độc lập của Việt Nam cho G4/Q1. Chủ dự án quyết.

## 10. Tuân thủ

- Gate chỉ mở trong lúc train (8 lần); mỗi lần khôi phục và kiểm sha. Không push.
- Không liệt kê hay xem `data/annotation_workspace`. Metadata adapter rc3 chỉ được đọc để đếm gộp; không in chuỗi biển.
- Không đụng IMG_4150. Không upload, không gán nhãn giả.
- Code đã commit trên `codex/clean-baseline` theo yêu cầu của chủ dự án:
  - `b0a1ed87`: đúng bản code đã tạo ra mọi con số trong báo cáo này.
  - `37aa7063`: sửa theo lượt rà trước commit (42 phát hiện mức thấp/trung bình, không lỗi chặn); test public_data
    tăng từ 16 lên 34. Test training vẫn qua 15/15 module.
  - Build lại bằng `37aa7063` chỉ khác `public_all_v2` ở 3 bản ghi DhakaAI được co giãn hộp, ảnh Navid_153 được thêm
    và 3 đường dẫn `.JPG`. Coarse r4b/r5 (ô trung tâm + lấy mẫu con ô âm) không tái tạo đúng từng bit với cách đếm ô
    dương đã sửa.
- Dữ liệu và kết quả nằm ngoài repo:
  - `~/Documents/EITS-public-datasets` (gồm cache coarse 21 GB, có thể xóa).
  - `~/Documents/EITS-train-public-20261101` (`runs/`, `eval/`, `video_test/`, `demo/`, `_tools/`, decision record).
- Các bản build cũ (`ccpd_green_v1/v2/v3`, `coarse_v1`, `helmet_hf_v1`, `public_all_v1`) đã được thay bằng
  `public_all_v2`; giữ lại để truy vết.
