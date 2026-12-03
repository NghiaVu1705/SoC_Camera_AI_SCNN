# Đề xuất kiến trúc cho graph coarse — cần chủ dự án quyết định

Viết ngày 02/11/2026 trong phiên Claude Code. Đây chỉ là đề xuất. Không có thay đổi kiến trúc nào được thực hiện: kiến
trúc SCNN Hybrid, graph `perception_coarse_dev_v1`, trainer `software/training` và ý nghĩa các kênh đầu ra vẫn giữ nguyên.

## 1. Vấn đề

Mục tiêu coarse đặt ngày 01/11 lúc 15:45: AP50 vehicle ≥ 0,30 trên test công khai (COCO 2017 + DhakaAI, 11.547 box),
F1 ≥ 0,40 ở ngưỡng chọn theo dev, cờ xe máy ≥ 0,85. Sau 6 giờ train (112.873 bước, mỗi bước một ảnh), AP50 trên 600
ảnh dev vẫn ở 0,030–0,032 và trên test công khai là 0,023. Detector yếu cũng là nguyên nhân chính làm tracking trên demo
hỗn loạn (mục 3).

## 2. Bằng chứng không đạt được nếu giữ nguyên graph

| Phép đo | Kết quả |
|---|---|
| Quy mô graph | 63.333 tham số; vùng nhìn lý thuyết của `vehicle_head` khoảng 79 px (stem s2 → s4 63 px → p3_refine 3×3 ở stride 8) trên khung 640×384, trong khi xe dài tới 256 px và hơn |
| Train thêm theo chuỗi r5 → r7 → r7b (25.793 bước, có hạ learning rate) | AP50 trên 600 ảnh dev: 0,0316 → 0,0312 → 0,0300 |
| Phép thử khả thi: 512 ảnh train, 26.744 bước (khoảng 52 epoch), có hạ learning rate | AP50 đo trên **chính 512 ảnh đó**: 0,128 (bỏ vật > 256 px) và 0,082 (đủ vật); F1 tốt nhất 0,26 |
| Theo kích thước (600 ảnh dev; trên train y hệt) | Khung dự đoán bị co về 40–130 px: xe dưới 16 px có khung rộng gấp 3,5–4 lần; xe trên 256 px chỉ được 0,35 lần |
| Train và dev | Số đo theo kích thước trên 600 ảnh train gần như trùng với dev: thiếu fit, không phải overfit |

Một graph không đạt AP50 0,30 ngay trên các ảnh đã học thì không thể đạt mức đó trên ảnh chưa thấy. Batch 1 là bắt
buộc vì graph có trạng thái theo thời gian (`software/ml/model.py`: "Stateful graph requires exactly one camera frame"),
nên tăng batch để train nhanh hơn cũng không làm được trong phạm vi hiện tại.

## 3. Phần software tracking không phải nút thắt

Đưa box ground truth thẳng vào cùng pipeline tracking (không qua detector):

| Đầu vào | HELMET test MOTA | ID switch / track | VNTraffic test MOTA |
|---|---|---|---|
| Box GT sạch | 0,90–0,95 | 0,00 | 0,98 |
| GT, mất 10% box, lệch 5%, 0,5 box giả / khung | 0,77–0,83 | 0,36–0,42 | 0,85–0,86 |
| GT, mất 30% box, lệch 10%, 2 box giả / khung | 0,35 | 1,6–2,8 | 0,37–0,46 |
| Detector coarse hiện tại | âm | — | âm |

Có detector tương đối tốt thì tracking vượt chuẩn (MOTA ≥ 0,5; ID switch ≤ 1 trên mỗi track).

## 4. Các hướng đề xuất (mỗi hướng đều cần chủ dự án duyệt)

- **A. Tăng năng lực graph coarse, vẫn trong họ SCNN Hybrid.** Thêm nhánh stride 16/32 cho `vehicle_head` để vùng nhìn
  ≥ 256 px. Tăng số kênh backbone 2–4 lần (khoảng 0,25–1 triệu tham số). Giữ nhánh LIF theo thời gian. Phải đánh giá
  lại tài nguyên phần cứng (đang PARKED theo HARD_RULES).
- **B. Đổi cách mã hoá box và hàm loss.** Dùng log(w), log(h) và thêm loss theo IoU (GIoU), thay cho w/8, h/8 tuyến
  tính với smooth L1. Việc này chạm vào `software/training` và `software/ml/losses.py` (đã đóng băng theo dossier v9),
  nên dossier phải được ký lại.
- **C. Cho phép batch > 1 khi train trên ảnh tĩnh.** Ảnh tĩnh có nhánh trạng thái khởi động lạnh ở mọi ảnh, nên có thể
  gom batch mà không đổi ý nghĩa. Train có thể nhanh khoảng 10 lần. Phải sửa `software/ml/model.py` hoặc trainer.
- **D. Giữ nguyên graph và đổi mục tiêu.** Đo coarse đúng với vai trò bộ đề xuất vùng thô, ví dụ chỉ tính xe 16–128 px
  hoặc dùng recall ở IoU 0,3. Hướng này hạ chuẩn, nên phải do chủ dự án quyết định, không phải phiên làm việc.

Phiên làm việc đã dừng train coarse sau phép thử khả thi. Phần tracking và demo dùng trọng số coarse tốt nhất hiện có
(chọn theo dev), kèm cảnh báo rõ về chất lượng.
