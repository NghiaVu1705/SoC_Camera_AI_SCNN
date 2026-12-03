# Báo cáo: sửa tracking, đếm theo loại xe và tiếp tục sửa các model chưa đạt — 02/11/2026

Phạm vi: yêu cầu của chủ dự án tối 01/11, nguyên văn trong DECISION_RECORD_20261102.md. Mọi trọng số đều là dev-only,
không đóng gate nào, không phát hành, không push. Kiến trúc SCNN Hybrid giữ nguyên.

## 0. Kết luận

- **Tracking hỗn loạn chủ yếu do model coarse, không phải do software.** Software đã được sửa (ghép track không phân
  lớp, bình chọn lớp theo cả track, NMS, cổng đếm) và đã được kiểm chứng: đưa box ground truth vào cùng pipeline cho MOTA
  0,90–0,98. Với detector hiện tại, MOTA vẫn âm.
- **Demo có thêm số đếm theo loại xe:** "Đang thấy" và "Đã đếm" cho xe máy và ô tô/khác. Cổng đếm được hiệu chỉnh trên
  ground truth VNTraffic: 69 xe đếm được so với 62 xe thật trên nửa giữ lại.
- **OCR đã đạt chuẩn.** Exact-match 0,902 (chuẩn ≥ 0,90, hơn ngưỡng 2 biển trên 1.126) và CER 0,024. Nguyên nhân gốc
  được tìm ra và sửa trong phạm vi training (mục 4).
- **Coarse và tracking không đạt chuẩn**, và không thể đạt nếu giữ nguyên kiến trúc. Phép thử khả thi cho thấy graph
  không fit nổi cả ảnh train của chính nó (AP50 0,128 so với chuẩn 0,30 trên test). Đã dừng train và viết đề xuất
  kiến trúc; đổi kiến trúc thuộc quyền chủ dự án.
- **Helmet vẫn 3/4 tiêu chí.** Thêm khoảng 4 nghìn crop no_helmet (đã lọc trùng với tập test) không cải thiện dev HF, nên
  giữ model cũ. Macro F1 trên test HF là 0,674, chuẩn ≥ 0,80.

Bảng chuẩn, đo một lần trên các tập đích của ngày 01/11 (`eval/final_20261102/`):

| Model | Chỉ số | 01/11 | 02/11 | Chuẩn | Kết quả |
|---|---|---|---|---|---|
| OCR | exact-match, test CCPD-Green (1.126 biển) | 0,798 | **0,902** | ≥ 0,90 | ĐẠT (sát ngưỡng) |
| OCR | CER, test CCPD-Green | 0,040 | **0,024** | ≤ 0,05 | ĐẠT |
| plate | sai số góc trung vị / tỉ lệ ≤ 8 px | 2,72 px / 0,942 | không đổi | ≤ 4 px / ≥ 0,90 | ĐẠT |
| plate+OCR | exact-match đầu-cuối (góc dự đoán) | 0,595 | 0,671 | báo cáo | — |
| helmet | accuracy / macro F1, test HF (312 crop) | 0,875 / 0,674 | không đổi | ≥ 0,85 / ≥ 0,80 | 1/2 |
| helmet | accuracy / macro F1, rc3 dev (360) | 0,869 / 0,894 | không đổi | ≥ 0,85 / ≥ 0,80 | ĐẠT |
| coarse | AP50 vehicle, test công khai (11.547 box) | 0,023 | 0,023 | ≥ 0,30 | KHÔNG ĐẠT |
| coarse | F1 vehicle ở ngưỡng chọn theo dev (0,8) | 0,087 | 0,087 | ≥ 0,40 | KHÔNG ĐẠT |
| coarse | độ chính xác cờ xe máy | 0,860 | 0,860 | ≥ 0,85 | ĐẠT |
| tracking | MOTA, HELMET test clip 34–39 | khoảng −1,1 | −1,02 | ≥ 0,50 | KHÔNG ĐẠT |
| tracking | ID switch / track, HELMET test | 1,2–1,6 | 0,97 | ≤ 1,0 | ĐẠT |
| tracking | MOTA, VNTraffic khung 250–500 | — | −0,32 | báo cáo | — |

Trọng số chốt (dev-only): coarse `runs/coarse_r5/last`, helmet `runs/helmet_r2/best`, plate `runs/plate_r3/last`, OCR
`runs/ocr_i1/step12000_model_state_DEV_ONLY.pt` (SHA-256 8a5e5bec…). Cả bốn đều được chọn theo dev.


## 1. Tracking hỗn loạn: do model hay do software?

**Chủ yếu do model coarse.** Bằng chứng:

1. Trên HELMET test (clip 34–39, có ground truth), với cấu hình demo cũ, lỗi chủ yếu là box sai: recall 0,21,
   precision 0,14, MOTA khoảng −1,1. Số lần đổi ID chỉ 38–54.
2. Detector chập chờn: chỉ khoảng 86% detection còn ở khung kế tiếp. Có nhiều box giả nhỏ hơn cỡ được gán nhãn. Box lệch:
   42% GT khớp ở IoU 0,5 trong khi tâm của 81% GT đã được phủ.
3. Phép thử bằng box ground truth (không qua detector) cho thấy software tracking đạt chuẩn khi detection đủ tốt:

| Đầu vào cho tracker | HELMET test MOTA | ID switch / track | VNTraffic test MOTA |
|---|---|---|---|
| Box GT sạch | 0,90–0,95 | 0,00 | 0,98 |
| GT, mất 10% box, lệch 5%, 0,5 box giả / khung | 0,77–0,83 | 0,36–0,42 | 0,85–0,86 |
| GT, mất 30% box, lệch 10%, 2 box giả / khung | 0,35 | 1,6–2,8 | 0,37–0,46 |
| Detector coarse thật (r5), cấu hình chốt | −1,02 | 0,97 | −0,32 |

Phần software cũng góp một phần nhỏ, và đã được sửa (mục 2): ghép track theo lớp làm đứt track mỗi lần cờ xe máy đổi
(10–13% số lần), và các box gần trùng (3,2 cặp mỗi khung) đẻ thêm track.

## 2. Những gì đã sửa ở software

- `software/public_data/tracking_eval.py` (mới): `TrackPipeline` gồm NMS, ghép track không phân lớp, nhãn lớp theo
  bình chọn xác suất xe máy của cả track, giữ track bằng detection điểm thấp kiểu ByteTrack (tùy chọn), lọc box quá nhỏ,
  và chỉ vẽ, chỉ đếm track sau vài lần quan sát. Kèm bộ đo trên ground truth HELMET và VNTraffic, phép thử bằng box GT
  (`oracle`) và lệnh `tune` chỉ chọn tham số trên dev.
- `software/public_data/demo_video.py`: demo chạy trên `TrackPipeline` và có thêm khung số liệu:
  "Đang thấy: xe máy n | ô tô/khác m" và "Đã đếm: xe máy … | ô tô/khác … | tổng …". Mỗi track được đếm một lần, theo
  lớp được bình chọn tại lúc track xuất hiện lần đầu.
- Cấu hình chốt (`tracking/demo_pipeline_20261102.json`) chỉ chọn trên dev (HELMET clip 31–32, VNTraffic khung
  0–249): MOTA trung bình tốt nhất trong các cấu hình còn hiện ít nhất 10% xe trên dev. Ngưỡng cao hơn chỉ làm MOTA bớt
  âm bằng cách giấu xe (ngưỡng 0,9: recall 4–7%).
- Benchmark mới: VNTraffic (Zenodo 18195750, CC BY 4.0, video giao thông Việt Nam 1920×1080, 30 fps, có ground truth
  MOT). Chỉ dùng để đo, không train.

## 2b. Demo mới

- Tệp: `demo/IMG_4148_demo_t44s_60s_tracked_v3_TEAM_ONLY.mp4` và `.json` (60 s từ giây 44, chỉ cho nhóm). Phiên làm
  việc không xem khung hình nào. Bản v2 cùng thư mục đã bị thay bởi v3: v2 đếm track sau 3 lần quan sát, nên tổng bị phồng
  lên 1.073 xe trong 60 s.
- Khung số liệu trên video có hai dòng: "Đang thấy: xe máy n | ô tô/khác m" và "Đã đếm: xe máy … | ô tô/khác … |
  tổng …". Kết quả đếm của bản v3: 149 xe, gồm xe máy 15 và ô tô/khác 134.
- Cổng đếm: một track chỉ được đếm khi có đủ 0,85 s box quan sát (26 khung ở 30 fps). Cổng này chọn trên VNTraffic
  khung 0–249: đếm sau 3 lần quan sát cho 231 track trong khi chỉ có 66 xe; đếm sau 26 lần cho 65. Trên nửa giữ lại
  (khung 250–500): đếm 69, thực tế 62.
- Lưu ý khi xem: tỉ lệ lớp chưa đáng tin. Cờ xe máy của coarse gán hầu hết track trên video Việt Nam thành "ô tô/khác",
  và VNTraffic không có nhãn lớp để hiệu chỉnh. Số lần sinh track giảm 18% (từ 2.294 xuống 1.873 mỗi phút) nhưng vẫn cao,
  vì detector chập chờn.


## 3. Coarse: không đạt chuẩn nếu giữ kiến trúc

Chi tiết và đề xuất: `DE_XUAT_KIEN_TRUC_COARSE_20261102.md`. Tóm tắt:

- Đã train thêm 4 run (r6a, r6b, r7, r7b). Tốc độ train nhanh gấp đôi nhờ giảm vòng đánh giá dev trong lúc train
  (`--dev-limit 8`). AP50 trên 600 ảnh dev vẫn ở 0,030–0,032 (r5: 0,0316).
- Phép thử khả thi: sau khoảng 52 epoch trên 512 ảnh train, AP50 đo trên chính các ảnh đó chỉ đạt 0,128 (bỏ vật
  > 256 px) và 0,082 (đủ vật).
- Graph 63 nghìn tham số có vùng nhìn khoảng 79 px. Khung dự đoán bị co về 40–130 px. Số đo trên train và dev bằng nhau,
  tức thiếu fit.
- Đã dừng train coarse. Trọng số coarse vẫn là `runs/coarse_r5/last` (tốt nhất theo dev).

## 4. OCR

**Nguyên nhân gốc.** Lỗi exact-match của model 01/11 tập trung ở một vị trí. Model không bao giờ đọc ra `F` đứng sau
chữ cái thành phố trên biển xanh lá (12% số biển); 154 trên 159 biển `F` ở dev bị đọc thành `D`, kể cả trên tập train.
Các phép thử cho thấy:

- Nhãn đúng và ảnh có đủ thông tin: một CNN nhỏ phân biệt D/F đúng 99% trên dev, chỉ từ điểm ảnh.
- Đặc trưng của chính graph OCR cũng chứa thông tin đó: probe tuyến tính trên vùng trái của crop đạt 0,98–0,99 ở mọi
  tầng.
- Phần đầu CTC phát ký tự vị trí 1 ở khung 6–9, tức chỗ dấu chấm ngăn cách, nơi probe chỉ đạt 0,58–0,72. Thông tin
  D/F nằm ở khung 11–15. Tương tự, chữ cái thành phố luôn được phát ở khung 0, còn thông tin nằm ở khung 5–9. Model
  phát ký tự theo xác suất tiên nghiệm (88% `D`, 98% `A`) chứ không đọc chữ.

**Cách sửa (chỉ ở training, graph giữ nguyên).** Giữ backbone, khởi tạo lại `context_1x5` và `ctc_head` bằng chính bộ
khởi tạo của graph (`runs/ocr_init_headreset*`), rồi train với dữ liệu làm phẳng tiên nghiệm: biển xanh lá ×10, biển
có `F` ×7, thêm CCPD2019. Sau đó train tiếp có lặp theo vị trí ký tự (`--ocr-char-repeat F=2,0:B=4,…`).

| Model | exact-match, dev xanh lá (1.252 biển) | Lỗi ở vị trí D/F |
|---|---|---|
| ocr_ccpd_r2b (01/11) | 0,765 | 12,7% |
| r2b + lặp F ×3 / ×7, không khởi tạo lại đầu | 0,51–0,75 | 13–41% (chỉ dời tiên nghiệm) |
| ocr_hr_bal (khởi tạo lại đầu, D/F cân bằng) | 0,889 | 0,6% |
| **ocr_i1, bước 12.000 (chốt)** | **0,903** | 0,5% |

Lỗi còn lại chủ yếu là chữ cái thành phố khác `A` bị đọc thành `A` (khoảng 2% số biển). Lần khởi tạo lại thứ hai
(`ocr_j1`, cân bằng cả chữ cái thành phố) không dời được vị trí phát: vẫn phát ở khung 0. Ghi chú: model đọc biển Việt
Nam (rc3 dev) vẫn ở CER 0,73, vì crop rc3 là biển hai dòng gán nhãn thành một chuỗi (đã nêu trong báo cáo 01/11).


## 5. Helmet

- Dữ liệu thêm: hai bộ trên Hugging Face, `shravya11/bike-helmet-dataset` (hai phần có nhãn) và
  `DeBoniz/helmet-detection-dataset`, đều CC BY 4.0, có box đầu kèm nhãn helmet/no helmet. Hai bộ này đăng lại rất nhiều
  ảnh của bộ alirahman08, mà tập test HF (tập đích) thuộc bộ đó. Vì vậy builder mới (`build_helmet_extra.py`) bỏ trọn
  mọi nhóm có ảnh cách ảnh alirahman08 (hoặc ảnh lật của nó) không quá 11 bit dHash. Riêng phần shravya11 mất 1.600 trên
  2.140 ảnh; 1.511 ảnh trong số đó cách 0–1 bit. Sau khi lọc còn thêm 4.205 crop no_helmet và 2.732 crop helmet cho train
  (trước đó train chỉ có 665 crop no_helmet từ HF).
- Ba biến thể có thêm dữ liệu (r4; r5 là r4 train tiếp; r6 lặp phần HF ×4/×2) đều có macro F1 trên dev HF thấp hơn
  helmet_r2 (0,81–0,83 so với 0,883). rc3 dev nhích lên (macro tới 0,91). Theo quy tắc chọn trên dev, giữ helmet_r2.
- Chỉ số trên tập test HF được đo một lần ở bước đo cuối.

Kết quả đo cuối của helmet_r2 (không đổi so với 01/11): test HF accuracy 0,875 (ĐẠT), macro F1 0,674 (KHÔNG ĐẠT; F1
no_helmet 0,42 trên 25 mẫu; lỗi dồn vào 4 nhóm ảnh nguồn, 26 trên 39 lỗi); rc3 dev accuracy 0,869 và macro F1 0,894 (ĐẠT).
Dev HF (243 crop) cho macro 0,883 trong khi test cho 0,674. Tập test nhỏ và dồn cụm, nên ít liên hệ với dev.


## 6. Plate

Không train lại. plate_r3 đã đạt cả hai tiêu chí ngày 01/11 (sai số góc trung vị 2,72 px; 94,2% biển dưới 8 px).

## 7. Dữ liệu, mã nguồn và kiểm thử

- Dữ liệu mới (LEDGER.json, bản cũ giữ ở LEDGER_20261101.json): CCPD2019 (MIT), MIO-TCD (CC BY-NC-SA 4.0, đã tải,
  chưa dùng), VNTraffic (CC BY 4.0, chỉ để đo), shravya11 bike-helmet và DeBoniz helmet (CC BY 4.0).
- Bản dựng dữ liệu: `_built/public_all_v4` (thêm CCPD2019), `v5` (thêm helmet), `v6` (bỏ 558 quad CCPD2019 hẹp hơn
  1,5:1 khiến OCR encoder dừng run). Tập đích của các chuẩn không đổi: coarse đo trên test của v2; OCR, plate, helmet
  dùng đúng các bản ghi của ngày 01/11.
- Mã nguồn (chưa commit): `tracking_eval.py`, `build_helmet_extra.py`, `build_miotcd.py`, `calibrate_helmet.py` (mới).
  Sửa: `demo_video.py`, `dataset.py` (tuỳ chọn lặp theo lớp, theo dataset, theo ký tự OCR kể cả theo vị trí; lật ngang
  cho coarse), `encoders.py` (target cho ảnh lật), `train_public.py` (cờ mới, `--threads`), `build_ccpd.py` (giới hạn
  cho bộ CCPD2019, lọc tỉ lệ quad OCR), `build_all.py`, `evaluate_public.py`.
- Kiểm thử: `tests/public_data/test_public_data.py`, 38 test, đều qua.

## 8. Việc còn lại và các quyết định cần chủ dự án

1. **Coarse và tracking:** chọn một hướng trong `DE_XUAT_KIEN_TRUC_COARSE_20261102.md` (A: graph lớn hơn, có nhánh
   stride 16/32; B: log-scale box + loss IoU; C: batch > 1 cho ảnh tĩnh; D: đổi mục tiêu coarse). Software tracking đã
   sẵn sàng: có detector đủ tốt là đạt chuẩn tracking.
2. **Helmet:** chuẩn macro F1 trên test HF (25 mẫu no_helmet, dồn cụm) chưa đạt sau ba cách: lặp lớp, hiệu chỉnh ngưỡng,
   thêm dữ liệu. Một tập test lớn và đa dạng hơn (ví dụ test của DeBoniz, 615 crop) sẽ đo đáng tin hơn. Đổi tập đích là
   việc của chủ dự án.
3. **OCR:** đạt chuẩn nhưng sát ngưỡng. Lỗi chữ cái thành phố (khoảng 2%) là bước tiếp theo nếu cần biên độ an toàn.
4. Mã nguồn chưa commit (chỉ commit khi được yêu cầu). Các lần mở gate cho yêu cầu này: A–J, 10 lần, mỗi lần tối đa
   30 phút; cấu hình
   luôn được khôi phục về sha 4d54095c… (đã kiểm tra sau lần cuối).

