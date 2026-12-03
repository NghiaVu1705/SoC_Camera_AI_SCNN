# Báo cáo phần AI — SoC Camera AI (EyeInTheSky / EITS)

Tài liệu duy nhất về phần AI của dự án. Mọi số liệu lấy từ các tệp đã gom trong thư mục này, có ghi nguồn. Ngày tổng hợp: 17/11/2026.

> **Trạng thái chung:** cả 4 mô hình là trọng số **dev** (`product_weights: false`, `scope = CANDIDATE_UNQUALIFIED`), cổng **B09 = HOLD, B11 = OPEN**. Chưa mô hình nào được qualified trên dữ liệu độc lập, và chưa chạy AI đầu-cuối trên board. Mọi độ chính xác dưới đây đo trên tập công khai giữ lại (held-out) hoặc tập dev nội bộ, **không phải** dữ liệu thật của Việt Nam.

## 1. Tóm tắt

| Mô hình | Nhiệm vụ | Node | Tham số | Đầu vào | Chỉ số chính (INT8, public test) | Đánh giá |
|---|---|---:|---:|---|---|---|
| coarse (A95) | Phát hiện xe, xe máy, người lái, đầu | 47 | 185.285 | 3×384×640 | AP50 vehicle **0,082**, rider 0,074, head 0,066 | **Không đạt** (mục tiêu 0,30) |
| helmet | Phân loại mũ bảo hiểm (3 lớp) | 13 | 31.299 | 3×96×96 | accuracy **0,881**, macro-F1 0,682 | Accuracy đạt, macro-F1 không đạt (mục tiêu 0,80) |
| plate | Định vị 4 góc biển số | 12 | 26.362 | 3×128×192 | sai số góc trung vị **2,71 px** (lưới 192×128) | Đạt (mục tiêu ≤ 4 px) |
| ocr | Đọc 1 dòng biển số (CTC) | 12 | 127.492 | 1×32×160 | exact-match **0,918**, CER 0,0185 | Đạt (mục tiêu exact ≥ 0,90, CER ≤ 0,05) |
| **Tổng** | | **84** | **≈ 370.438** | | | |

Plate + OCR đầu-cuối (góc dự đoán): exact-match 0,768, CER 0,058 (INT8, public test).

## 2. Cấu trúc từng mô hình

Số liệu từ `graph.json` của bundle (nguồn gốc: `weights/int8_bundle_b11_v2/manifest.json`; bản sao đầy đủ `graph/index/meta/params` nằm ở `SoC_Camera_AI_FPGA/src/model/contract/`). Số học: kích hoạt S8, trọng số INT8 (OIHW), bias S32, requant (M U24, shift U6), RNE, đầu ra thô S32.

| | coarse | helmet | plate | ocr |
|---|---|---|---|---|
| Graph id | `perception_coarse_dev_a95` | `helmet_roi96_dev_v1` | `plate_roi128x192_dev_v1` | `ocr_line32x160_dev_v1` |
| Thành phần | 34 conv2d, 1 conv spike-accumulate, 1 LIF hồi quy (state P4), 8 ADD-requant, 3 upsample 2× | 12 conv2d, 1 mean 6×6 | 12 conv2d | 11 conv2d, 1 mean-height 2 |
| Trọng số / bias | 182.816 / 2.469 | 30.592 / 707 | 25.744 / 618 | 126.560 / 932 |
| MAC hữu ích / lượt | 129,0 triệu | 3,40 triệu | 13,13 triệu | 8,11 triệu |
| Trọng số ROWS192 | 195.456 B (1.018 hàng) | 34.560 B (180) | 28.608 B (149) | 133.056 B (693) |
| Đầu ra | `vehicle_head` 8×48×80; `rider_head` 13×96×160 | `logits` 3×1×1 | `corners` 10×16×24 | `ctc_head` 36×1×40 |
| Ý nghĩa đầu ra | vehicle/motorcycle heatmap, w, h, dx, dy, ground-contact; rider, head (heatmap, w, h, dx, dy, head→rider, visibility); box mã hóa log | argmax: 0 helmet, 1 no_helmet, 2 unverifiable | heatmap, 4 góc (dx, dy), readability | bảng chữ 0–9, A–Z (bỏ W) + CTC blank, greedy decode |
| Tiền xử lý | letterbox 640×384, S8 = U8 − 128 | crop đầu, 96×96 nearest, pad 128 | ROI 192×128 nearest, pad 128, rectify 4 góc | xám `(77R+150G+29B+128)>>8`, 160×32, pad 128 |
| Đỉnh bộ nhớ kích hoạt | 1.474.560 B (+ state 122.880 B) | 64.512 B | 172.032 B | 51.200 B |

Tổng 84 node, 70 lớp có trọng số, 150,7 triệu MAC cho một lượt cả bốn graph. Lý tưởng ở 100 MHz: coarse 8,29 ms, cả bốn 9,86 ms (chưa tính nạp nguồn, nạp trọng số, DDR, CPU).

## 3. Điều phối và phối hợp

```mermaid
flowchart LR
  CAM["Camera DVP → DMA → DDR camera ring"] --> PRE["eits_p10_preprocess (FPGA)"]
  PRE -->|"3×384×640"| C["coarse + LIF P4"]
  C --> DEC["CPU AE350: decode / NMS / tracker"]
  DEC -->|"ROI đầu"| H["crop → helmet 96×96"]
  DEC -->|"ROI xe"| P["crop + homography → plate 128×192"]
  P -->|"4 góc, rectify"| O["OCR 32×160 (mỗi dòng)"]
  H --> R["CPU: luật vi phạm, CTC decode, event"]
  O --> R
```

- **Một engine dùng chung** (12 PE × SIMD16, 192 MAC/chu kỳ) chạy tuần tự từng mô hình. Mô hình chọn qua `JOB_DESC[9:8]` (0 coarse, 1 helmet, 2 plate, 3 OCR). Trọng số nạp lại theo graph, tổng 0,98 ms cho 4 graph.
- **FPGA:** capture/DMA, preprocess, crop/rectify ROI (CPU ghi `PRE_CROP/SCALE/HOMO`) và engine neural.
- **CPU AE350:** decode, ngưỡng, top-k, NMS, tracker, giải mã CTC, luật vi phạm, controller.
- **Chuỗi phụ thuộc:** coarse chạy trên toàn khung; helmet, plate, OCR chạy trên ROI do CPU cắt từ kết quả coarse.

> **Hạn chế:** đây là thiết kế. Bitstream hiện có một lát engine V0.9; firmware `eits_smoke_v2.bin` là smoke test; RTL hiện chỉ chạy được coarse (CR-P0-07); lịch T0+T1 ước tính 33,78 ms, vượt ngân sách 30 fps (33,33 ms).

## 4. Độ chính xác

Hai loại số đo, cùng mô hình bản FP32 và INT8 (PTQ per-channel). INT8 xấp xỉ FP32 trên mọi mô hình. Tệp gốc ở `eval/`.

### 4.1 Public test, held-out (`eval/public_test/`)

| Mô hình | Chỉ số | FP32 | INT8 |
|---|---|---:|---:|
| coarse (2.172 ảnh) | AP50 vehicle / rider / head | n/a | 0,082 / 0,074 / 0,066 |
| | F1 vehicle tốt nhất | n/a | 0,188 |
| | accuracy cờ xe máy trên xe đã khớp | n/a | 0,879 |
| helmet (312 crop) | accuracy | 0,875 | 0,881 |
| | macro-F1 helmet/no_helmet | 0,674 | 0,682 |
| | F1 helmet / no_helmet | 0,930 / 0,418 | 0,934 / 0,431 |
| | recall no_helmet (25 mẫu) | 0,56 | 0,56 |
| plate (CCPD) | sai số góc trung vị / trung bình / P90 (px lưới) | 2,72 / 3,49 / 6,75 | 2,71 / 3,37 / 6,24 |
| | sai số góc trung vị (px ảnh gốc) | 14,31 | 14,21 |
| ocr (1.126 biển CCPD) | exact-match | 0,902 | 0,918 |
| | CER | 0,0241 | 0,0185 |
| plate + ocr (đầu-cuối) | exact-match / CER | 0,671 / 0,081 | 0,768 / 0,058 |

### 4.2 Dev nội bộ (`eval/internal_dev/`)

| Mô hình | Tập | Chỉ số | FP32 | INT8 |
|---|---|---|---:|---:|
| coarse | dev600 | AP50 vehicle / rider / head (không giới hạn kích thước) | n/a | 0,091 / 0,069 / 0,121 |
| helmet | 243 mẫu | accuracy | 0,930 | 0,934 |
| | | macro-F1 | 0,883 | 0,891 |
| ocr | 1.252 biển | exact-match / CER | 0,903 / 0,0219 | 0,899 / 0,0232 |
| plate+ocr | dev | exact-match / CER đầu-cuối | n/a | 0,593 / 0,100 |

### 4.3 Đối chiếu mục tiêu

| Mục tiêu | Kết quả | Đạt |
|---|---|---|
| coarse AP50 ≥ 0,30 | 0,082 | Không |
| F1 vi phạm độc lập ≥ 0,75 (G4) | chưa có dữ liệu độc lập | Chưa đo |
| Plate exact-match ≥ 90% (Q1) | OCR 1 dòng 0,918; đầu-cuối plate+OCR 0,768 | Một phần |
| helmet macro-F1 ≥ 0,80 | 0,682 (lớp no_helmet chỉ 25 mẫu, F1 0,43) | Không |

### 4.4 Lưu ý khi đọc số

- Số helmet/OCR dev và test lệch nhau tương đối nhiều; tập test helmet rất lệch lớp (287 helmet, 25 no_helmet, 0 unverifiable). Lớp `unverifiable` chưa bao giờ được dự đoán.
- OCR chỉ đọc 1 dòng. Dữ liệu biển Việt Nam hai dòng gán nhãn thành một chuỗi nên mô hình không đọc được loại crop này (CER trên dữ liệu VN trong báo cáo 01/11 là 0,69–0,86).
- Coarse yếu do năng lực mô hình (≈ 185k tham số) và nhãn rider/head suy diễn từ keypoint COCO. Các hướng tăng dung lượng bị giới hạn ngân sách FPGA.
- Bản demo và dữ liệu `local_vn_camera` có thể trùng nhau, nên demo không phải phép đo held-out.
- Báo cáo 01/11 (còn trong thư mục huấn luyện gốc) ghi số cũ hơn của các lượt train trước (ví dụ coarse AP50 0,023, OCR exact 0,798). Số trong tài liệu này là của bản cuối trong bundle `b11_v2`.

## 5. Dữ liệu

Dataset gốc (~38 GB, **không sao chép vào đây**): `~/Documents/EITS-public-datasets/`. Quyền ghi trong `datasets/LEDGER*.json`, trạng thái `DECLARED_BY_PUBLISHER_NOT_LEGALLY_VERIFIED`.

Bản dữ liệu sạch (đã lọc chỉ giữ phần dùng thực tế bởi `public_all_v2`, `public_all_v3`, `public_all_v6`, `tracking_eval.py` và xác minh bundle) gồm **11 gói, tổng 15,72 GiB (16.881.934.513 B)** đã được đẩy lên Google Drive tại `https://drive.google.com/drive/folders/1V9R8GfWYUHtXU9jLgEYORG3qJTfcF6dx?hl=vi`, xác minh khớp 100% kích thước byte và **đã dọn sạch** hai thư mục `~/Documents/EITS-upload-staging/` và `~/Documents/EITS-public-datasets/` trên máy local.

### 5.1 Kiểm toán toàn bộ nguồn dataset (38 GB gốc → 15,72 GiB sạch)

| Nguồn / thư mục | Licence | Vai trò thực tế | Dung lượng gốc | Xử lý làm sạch & gói đích |
|---|---|---|---:|---|
| `ccpd` (CCPD2020 xanh) | MIT | plate, OCR (`v2/v3/v6`) | 904 MB | **Giữ phần dùng:** 11.764 ảnh (`06_ccpd2020_green_clean.tar`, 899 MiB / 942.592.000 B) |
| `ccpd2019` (biển xanh dương) | MIT | plate, OCR (`v6`, `ocr_i1`) | 25 GB | **Lọc mạnh:** bỏ ~225k ảnh ngoài cap/filter; giữ 124.006 ảnh + LICENSE/README/splits (`10_ccpd2019_used_subset_clean.tar`, 8,45 GiB / 9.077.575.680 B) |
| `coco2017` (subset có xe) | CC BY 4.0 / Flickr | coarse (`v2/v3/v6`) | 3,5 GB | **Lọc tệp thừa:** giữ 15.139 ảnh + `instances/person_keypoints_train2017.json`; bỏ `annotations_trainval2017.zip` (242 MB) (`09_coco2017_vehicle_subset_clean.tar`, 3,23 GiB / 3.471.380.480 B) |
| `dhakaai` | CC0 1.0 | coarse vehicle (`v2/v3/v6`) | 1,6 GB | **Lọc:** giữ 2.937 ảnh + 2.934 XML khớp trong `train_extracted/`; bỏ `test1.rar` & `test_extracted` (101 MB) (`08_dhakaai_clean.tar`, 1,41 GiB / 1.519.052.800 B) |
| `helmet_myanmar_osf` | CC BY 4.0 | coarse + `tracking_eval` (clips 12–39) | 1,1 GB | **Lọc tệp nén trùng:** giữ `part_7_extracted/`, `annotation_extracted/`, `Readme.txt`, `data_split.csv`; bỏ `annotation.zip` (`07_helmet_myanmar_osf_clean.tar`, 1,05 GiB / 1.129.031.680 B) |
| `deboniz_helmet` | CC BY 4.0 | helmet (`v6`) | 1,5 GB | **Lọc rò rỉ/nhãn sai:** bỏ nhóm trùng alirahman08, `__MACOSX`, `.DS_Store`; giữ 4.558 ảnh + 4.558 nhãn YOLO (`05_deboniz_helmet_clean.tar`, 418 MiB / 437.985.280 B) |
| `hf_alirahman08_motorcycle` | CC BY 4.0 / MIT | helmet, coarse (`v2/v3/v6`) | 263 MB | **Lọc:** giữ 2.056 ảnh dùng + 2.056 nhãn YOLO + metadata (`04_hf_alirahman08_motorcycle_clean.tar`, 151 MiB / 158.074.880 B) |
| `shravya11_bike_helmet` | CC BY 4.0 / Public Domain | helmet (`v6`) | 440 MB | **Lọc rò rỉ:** bỏ 1.600+ ảnh trùng alirahman08; giữ 367 ảnh + JSON/XML/README (`03_shravya11_bike_helmet_clean.tar`, 22 MiB / 23.019.520 B) |
| `vn_vehicle_tracking` | CC BY 4.0 | benchmark tracking held-out (`tracking_eval.py`) | 78 MB | **Giữ nguyên & đã up Drive** (`vn_vehicle_tracking.tar`, 77,0 MiB / 80.769.024 B, ID `1p_s-edKo_5Qth0fFuJSct0GiKMewKdyX`) |
| `miotcd` | CC-BY-NC-SA-4.0 (NC) | Không dùng trong bản dựng nào | 3,6 GB | **Bỏ hẳn** (phi thương mại, `build_report` `public_all_v6` = 0 bản ghi) |
| `_built` (`v1..v6`, `ccpd_green_v*`, `coarse_v1`, `helmet_hf_v1`) | — | Tạo tập bản ghi & chia split | 1.018 MB | **Giữ `v2`, `v3`, `v6`**, bỏ các bản nháp còn lại (`02_built_manifests_v2_v3_v6.tar.gz`, 40,2 MiB / 42.150.568 B) |
| `LEDGER*.json`, `_scripts/`, `_cache/`, `_logs/` | — | Nguồn, licence, tải dữ liệu | ~30 MB | **Giữ `LEDGER*.json` + `_scripts/`** (`01_metadata_and_scripts.tar.gz`, 296 KiB / 302.601 B); **bỏ** `_cache` (29 MB) & `_logs` |

- Tổng cộng 163.402 tệp ảnh duy nhất được tham chiếu qua `public_all_v2`, `public_all_v3`, `public_all_v6` đều đã kiểm tra tồn tại trên đĩa (0 tệp thiếu).
- Cấu hình, báo cáo dựng, và chia tập (`config.json`, `build_report.json`, `splits.json` của `v2`, `v3`) cùng `UPLOAD_MANIFEST.json`, `SHA256SUMS.txt` đã gom trong `AI/datasets/`.
- Lỗi dữ liệu đã sửa trước khi train (rà soát 8 agent): crop CCPD bị xoay 90°, rò rỉ biển số giữa train/dev/test (đã chia theo định danh biển, hash), coverage head/rider sai, lọc hộp head. Chi tiết: `BAO_CAO_VONG_DU_LIEU_CONG_KHAI_20261101.md` (thư mục gốc huấn luyện, mục 4).

### 5.2 Danh mục 15 gói trên Google Drive (`1V9R8GfWYUHtXU9jLgEYORG3qJTfcF6dx`)

Tất cả **15 gói dữ liệu công khai, nội bộ & video thành phẩm (tổng 33,06 GiB / 35.498.070.193 B)** kèm `UPLOAD_MANIFEST.json` (`1uDwuS15lulwHxOkz_41iTtlnD5kJt1Ft`) và `SHA256SUMS.txt` (`19Dt5wM8TiitPsY0HDEBzZ-XJW5A5-sYk`) đã có trên Drive và khớp 100% kích thước byte:

| Gói trên Google Drive | Drive File ID | Kích thước (B) | SHA-256 (8 ký tự đầu) | Nội dung |
|---|---|---:|---|---|
| `01_metadata_and_scripts.tar.gz` | `1wuU3s5mjNgSVaRieTF5Gb6sSiTr28cRz` | 302.601 | `d9c6e93b…` | `LEDGER*.json` + `_scripts/*` |
| `03_shravya11_bike_helmet_clean.tar` | `1-vtcf5Cu4cVGVsIoXGXW9FSZiHEbQAT4` | 23.019.520 | `51f32b74…` | 367 ảnh shravya11 + nhãn |
| `02_built_manifests_v2_v3_v6.tar.gz` | `13Vo85sTD8AoRCrWPbqIELWss74UKDVRq` | 42.150.568 | `4ac78262…` | `_built/public_all_v2, v3, v6` |
| `vn_vehicle_tracking.tar` | `1p_s-edKo_5Qth0fFuJSct0GiKMewKdyX` | 80.769.024 | `0a7ec56e…` | VNTraffic tracking benchmark |
| `04_hf_alirahman08_motorcycle_clean.tar` | `1FuOIk6MnxeG7UF1ZCxKmyksCJ9lk50Vn` | 158.074.880 | `e7bded7e…` | 2.056 ảnh alirahman08 + nhãn |
| `05_deboniz_helmet_clean.tar` | `1DsV1cBjPD_bM-VYi-ikUacNx5wm-xNot` | 437.985.280 | `5edd5aba…` | 4.558 ảnh DeBoniz + nhãn |
| `12_raw_video_IMG_4148_dev.tar` | `1CViHgJRgrowoIcvFMNfUWou50Y2uGLi0` | 639.129.600 | `7432ea16…` | Video gốc dev `IMG_4148.MOV` (15 phút, 720p30) |
| `06_ccpd2020_green_clean.tar` | `1mSrIrwImAvXljBsJap_hMBR4J7blGCsb` | 942.592.000 | `0c88cf3c…` | 11.764 ảnh CCPD2020 biển xanh |
| `07_helmet_myanmar_osf_clean.tar` | `1t7ddpx4yD_vKCJmafs_kHTkHJ4fnRGvj` | 1.129.031.680 | `6a2ee0c8…` | HELMET Myanmar OSF (`part_7` + nhãn) |
| `08_dhakaai_clean.tar` | `1nlehh9jDFFDVARv6l8R3-SDOVW8Uv0ZM` | 1.519.052.800 | `23fa9b75…` | 2.937 ảnh DhakaAI + 2.934 XML |
| `09_coco2017_vehicle_subset_clean.tar` | `1TX2hSRRW7ap7DG_rWv8efhYvvkRKEE3-` | 3.471.380.480 | `c1821d5d…` | 15.139 ảnh COCO 2017 có xe + JSON |
| `14_demo_submission_videos_and_reports.tar` | `1-IOqtV6B86SCYfYdwojT2YeZcYQWldbT` | 4.110.469.120 | `597ea665…` | Video thành phẩm demo, violation reel, InnoWorks/ViMach & báo cáo |
| `11_internal_rc3_and_curated_datasets.tar` | `1g006csTmXhaGclaTVkyYlplN9fGsozUN` | 4.349.665.280 | `8c2f7867…` | Dữ liệu nội bộ `EyeInTheSky_Next/data` (`annotation_workspace`, `curated`, `rc3`, `local_source_v1`...) |
| `10_ccpd2019_used_subset_clean.tar` | `1X1_DlIa51rhKLUBUcNoHfIJeK4Qaa4Me` | 9.077.575.680 | `c6bffec5…` | 124.006 ảnh CCPD2019 dùng thực tế |
| `13_raw_video_IMG_4150_holdout.tar` | `12pnSby6BJRFfXXhjva-wCJbe9qOBafyM` | 9.516.871.680 | `061c74b4…` | Video gốc holdout `IMG_4150.MOV` |

Khi cần tải lại về máy để train hoặc kiểm tra, dùng `gdrive readonly download <FILE_ID> --out <path>` rồi giải nén và kiểm tra bằng `shasum -a 256 -c datasets/SHA256SUMS.txt`.

## 6. Huấn luyện

Tất cả dùng AdamW, weight decay 1e-4, gradient clip 1,0, seed 1729, thời gian giới hạn (`stopped_time_cap`, ~30 phút/lượt). Cấu hình đầy đủ ở `logs/<run>/summary.json`.

| Mô hình | Run chốt | Bước | Batch | LR | Chọn checkpoint |
|---|---|---:|---:|---|---|
| coarse | `coarse_c95_final_s6` (Hướng C, batch > 1, cold-start mọi khung) | 14.584 (233.344 ảnh) | 16 | 2e-4, cosine theo thời gian, min 0,05 | cuối (last) |
| helmet | `helmet_r2` | 5.360 | 8 | 2e-4 | best, bước 4.512 |
| plate | `plate_r3` (scratch → r1 → r2 → r3) | 9.168 | 4 | 3e-4 | cuối (last) |
| ocr | `ocr_i1` | 13.921 | 8 | 2.5e-4 | best, bước 5.728 |

Lượng tử hóa: PTQ per-channel (`*_ptq_pc`), hiệu chỉnh trên 64 mẫu `internal_train` (batch 16). Riêng OCR có bước QAT 6.960 bước, chọn bước 6.500. Số học QAT float64 khớp backend số nguyên. Mã: `code/training/` (QAT, export, parity), `code/public_data/quant_public.py`, `int8_bundle.py`, `hw_handoff.py`.

## 7. Cấu trúc thư mục `AI/`

| Đường dẫn | Nội dung |
|---|---|
| `code/ml/` | Định nghĩa mô hình, graph, dataset, loss, preprocess, decode, `integer_ops.py` |
| `code/training/` | Vòng huấn luyện, QAT, quantization, export, evaluate, parity (kèm README gốc) |
| `code/public_data/` | Dựng dataset công khai, train/eval public, bundle INT8, `hw_handoff.py` |
| `code/upgrade_v2/` | Pipeline nâng cấp 4 mô hình (RepBN folding, CenterNet Gaussian Focal+CIoU, Wing Loss, YOLO11l/ConvNeXt-Small KD, CUDA STE QAT, kiểm thử parity & Colab bundle) |
| `code/eval_tools/` | Script chạy eval/train (`eval_*.sh`, `launch_*.sh`, `gate_public.py`) |
| `configs/` | `research_graphs.json`, `model_training.json`, `preprocessing.json`, `ocr_charset_vn.json`, `dev/`… |
| `weights/fp32_dev/` | 4 checkpoint FP32 chốt (`.pt`) |
| `weights/int8_qat_state/` | Trạng thái QAT + `scales.json` + `qat_record.json` mỗi mô hình |
| `weights/int8_bundle_b11_v2/` | `bundle.bin` (539.968 B, SHA-256 `208f1d9d…1f42`), `manifest.json`, `golden_index.json`, `BUNDLE_FORMAT.md`, kết quả verify |
| `weights/fpga_rows192/` | Trọng số cho RTL: `rows192`, `params_g12`, `lif_cfg2944`, manifest (bản sao từ `SoC_Camera_AI_FPGA/weights/`) |
| `eval/public_test/`, `eval/internal_dev/` | JSON kết quả đánh giá + parity dev16 |
| `logs/<run>/` | Log, `summary.json`, `train_log.jsonl`, `dev_history.jsonl` của 4 run chốt |
| `datasets/` | Ledger nguồn/licence, script tải, cấu hình dựng tập, `build_clean_staging.py`, `stage_and_upload_phase2.py`, `upload_to_gdrive.sh`, `clean_local_after_upload.sh`, `UPLOAD_MANIFEST.json`, `SHA256SUMS.txt` |
| `docs_history/` | Toàn bộ báo cáo lịch sử (`BAO_CAO_*.md`), `DECISION_RECORD_*.md`, `DE_XUAT_KIEN_TRUC_COARSE_20261102.md`, `BUNDLE_FORMAT.md`, `hw_handoff_v1_REVIEW_20261108.md` |

## 8. Tái lập

1. Cài môi trường theo `requirements-ml.lock` (ở repo gốc `~/Documents/EyeInTheSky_Next/`). Không `pip install` toàn cục.
2. Tải dữ liệu sạch từ Google Drive (`1V9R8GfWYUHtXU9jLgEYORG3qJTfcF6dx`) theo `datasets/UPLOAD_MANIFEST.json`.
3. Train: `code/public_data/train_public.py` (helmet, plate, ocr) và `train_coarse_batched.py` (coarse). Đánh giá: `evaluate_public.py`, các script `code/eval_tools/eval_*.sh`.
4. Lượng tử hóa và đóng gói: `quant_public.py`, `int8_bundle.py`, `hw_handoff.py`. Kiểm bundle: `oracle_check.py`.

## 9. Việc còn thiếu

1. Nâng coarse (AP50 0,082 so với mục tiêu 0,30): cần mô hình/dữ liệu tốt hơn trong ngân sách FPGA.
2. Helmet: thêm mẫu `no_helmet` và `unverifiable`.
3. OCR: hỗ trợ biển hai dòng hoặc tách dòng, nhãn dữ liệu Việt Nam.
4. Dữ liệu thật độc lập để qualify (B11) và đo F1 theo G4.
5. RTL/firmware chạy AI đầu-cuối trên board (graph sequencer, scheduler, DMA, driver).

## 10. Trạng thái dọn dẹp trên máy local

Đã sao lưu toàn bộ phần dùng được lên Google Drive (`33,06 GiB`, 15 gói) + gom vào `SoC_Camera_AI/AI/` (~31 MB) và **đã xóa hoàn toàn** các thư mục dữ liệu/train/video nặng trên máy local (giải phóng tổng cộng **~248 GB**, dung lượng trống trên ổ đĩa đạt **468 GB**):

- `~/Documents/EITS-public-datasets/` (38 GB) — đã lọc sạch thành gói `01`..`10` + `vn_vehicle_tracking` trên Drive và xóa local.
- `~/Documents/EITS-train-public-20261101/` (130 GB) — đã gom trọng số/eval/log/báo cáo chính vào `SoC_Camera_AI/AI/` và xóa 129 GB checkpoint nháp.
- `~/Documents/EyeInTheSky_Next/data/` (54 GB) — đã lọc bỏ 40 GB trùng lặp/backup, đẩy gói `11`, `12`, `13` lên Drive và xóa local.
- `~/Documents/EITS-demo-drive-20261106/` (24 GB) & `~/Documents/EyeInTheSky_tu_lieu_video/` (2,6 GB) — đã đẩy gói thành phẩm `14` lên Drive, lưu báo cáo vào `docs_history/` và xóa local.
- Vẫn giữ nguyên code/docs/hardware trong `~/Documents/EyeInTheSky_Next/` (~6 GB) và spec phần cứng `../Documents/Specification/EITS_Specification_20261111.tex`.

## 11. Gói nâng cấp huấn luyện GPU (`code/upgrade_v2/` — Tương thích 100% FPGA RTL)

Gói `code/upgrade_v2/` nâng cấp toàn bộ 4 mô hình (`coarse A95`, `plate v1`, `ocr v1`, `helmet v1`) **không thay đổi bất kỳ lớp hay đồ thị FPGA nào** (drop-in với `rows192`, `params_g12`, `lif_cfg2944`, `bundle.bin`), sẵn sàng chạy 1-click trên Google Colab A100/L4:

- **Kỹ thuật nâng cấp chính**:
  - **RepBN Algebraic Folding** (`rep_model.py`): thêm `BatchNorm2d(eps=1e-3)` và nhánh song song `3×3 + 1×1 + Identity` (`1×5 + 1×3 + 1×1 + Id` cho OCR) khi train + `ModelEMA`, gập đại số float64 về đúng 1 `Conv2d` đóng băng (sai số tối đa $\le 4.77 \times 10^{-7}$).
  - **Coarse A95**: thay vùng ignore rỗng bên trong khung xe bằng CenterNet 2D Gaussian + Penalty-Reduced Focal Loss, tách riêng `motorcycle_flag` BCE, CIoU + IoU-aware peak, Mosaic + HFlip + Scale/Shift, và **YOLO11l Knowledge Distillation** (`teachers.py`).
  - **Plate v1**: mở rộng dữ liệu gấp 10× (`public_all_v6`, 108.610 biển, nhân ×4 CCPD-Green), ROI jitter + HFlip bảo toàn thứ tự góc `TL→TR→BR→BL`, Wing Loss + Gaussian Focal.
  - **OCR v1**: dùng toàn bộ `public_all_v6` (101.409 biển, cân bằng ký tự hiếm), corner-jitter trước `rectify_quad`, CTC + entropy regularizer và tiền xử lý P0 bit-exact.
  - **Helmet v1**: **ConvNeXt-Small ImageNet Teacher KD** (soft logits TTA) + 2-stage traffic-domain fine-tune + Focal CE + MixUp + Cutout.
  - **INT8 QAT & FPGA Export** (`export_qat.py`): hiệu chuẩn PTQ trên `internal_train`, tinh chỉnh CUDA STE QAT (`DeviceQATModel`), bộ lọc chống kẹp bias S32 (F17), chọn tự động PTQ vs QAT theo `internal_validation`, đánh giá `public_test`, xuất `bundle_v3/` và `hw_handoff_v2/` (`ROWS192` / `PARAM_G12` / `LIF_CFG2944`).
- **Kiểm chứng độc lập trên M1 Pro** (giải nén `dist/eits_upgrade_v2_code.tar.gz` ra thư mục trống, chạy `python -B -m software.upgrade_v2.test_upgrade_v2`):
  - RepBN folding: `coarse` `4.77e-07`, `plate` `2.38e-07`, `ocr` `1.04e-07`, `helmet` `3.73e-09`.
  - `DeviceQATModel == Official QAT`: `0.00e+00` diff trên cả 4 mô hình; bộ lọc F17 S32 bias pass.
  - Parity bit-exact INT8: `0` sai lệch trên `19.5M` phần tử cold + `39.0M` chuỗi warm 4 khung P4 (`coarse`), `1.55M` (`plate`), `582K` (`ocr`), `461K` (`helmet`); `0` sai lệch trên cả 7 script RTL scalar oracle & official `IntegerGraphModel`; `hw_handoff` build (423 files, 26.94 MB) + deep verify = `0` lỗi.
- **Tài nguyên đã tải lên Google Drive (`1V9R8GfWYUHtXU9jLgEYORG3qJTfcF6dx`)**:
  - Colab Notebook 1-click: [`EITS_Train_Upgrade_v2_Colab.ipynb`](https://colab.research.google.com/drive/1lebhWtSNaAQg3hZcqYV0GA5Ffbkoy9iW) (Drive ID: `1lebhWtSNaAQg3hZcqYV0GA5Ffbkoy9iW`)
  - Gói mã nguồn độc lập: `eits_upgrade_v2_code.tar.gz` (Drive ID: `1SBEmHCuPXSPLwoCVnB5PyCjRZzLZzS6y`, 172 files, 1.24 MB, SHA-256 `76a3d3f9c8a22384c4afef9391514b67e23fe10b2c86c19b64202f5e99e6233c`)


## 11. Pipeline nâng cấp v2 (Google Colab A100/L4 — giữ nguyên 100% FPGA RTL)

Toàn bộ bộ mã nguồn nâng cấp nằm tại `code/upgrade_v2/` và giữ nguyên 100% 4 đồ thị đóng băng (`perception_coarse_dev_a95`, `helmet_roi96_dev_v1`, `plate_roi128x192_dev_v1`, `ocr_line32x160_dev_v1`) — tương thích drop-in với RTL (`ROWS192`, `PARAM_G12`, `LIF_CFG2944`, `bundle.bin`), không cần sửa RTL:

- **Cải tiến kỹ thuật**:
  - `rep_model.py`: Multi-branch RepConv + BatchNorm (`3×3+1×1+Id+BN`, OCR `1×5+1×3+1×1+Id+BN`, `eps=1e-3`) gập đại số float64 về đúng 1 `Conv2d` đóng băng + khởi tạo bias objectness (`-2.5`) và log-size + `ModelEMA`.
  - `losses.py`: CenterNet 2D Gaussian Penalty-Reduced Focal Loss (diệt lỗ hổng interior-box FP) + tách riêng `motorcycle_flag` BCE + CIoU + IoU-aware peak + Wing Loss cho 4 góc biển số + Focal CE/MixUp/KD cho Helmet + CTC/entropy cho OCR.
  - `datasets_aug.py` & `teachers.py`: Mosaic + HFlip + Scale/Shift cho Coarse; YOLO11l KD (`internal_train` only); dùng toàn bộ `public_all_v6` (108,610 biển số, gấp 10× `plate_r3`) cho Plate và 101,409 biển số (kèm corner-jitter trước `rectify_quad` & tiền xử lý P0 bit-exact) cho OCR; ConvNeXt-Small ImageNet Teacher KD + 2-stage traffic-domain fine-tune cho Helmet.
  - `export_qat.py`: Calibrate PTQ + bộ lọc S32 bias guard (`F17`) + CUDA STE QAT fine-tuning (`DeviceQATModel`) + chọn chặt theo `internal_validation` + đánh giá `public_test` + đóng gói/kiểm chứng `bundle_v3/` & `hw_handoff_v2/` + xuất bảng `BEFORE_VS_AFTER_SUMMARY.md`.
- **Kiểm chứng cục bộ trên Apple M1 Pro** (chạy từ gói độc lập `dist/eits_upgrade_v2_code.tar.gz`, 0 symlink ngoài):
  - RepBN folding sai số tối đa $\le 4.77 \times 10^{-7}$ cho cả 4 mô hình.
  - Tiền xử lý P0 nhanh cho OCR & Helmet khớp bit-exact (`0.0` diff) với `software.ml.preprocess.preprocess_crop`.
  - `DeviceQATModel == Official QAT` (`0.00e+00` diff), bộ lọc F17 S32 bias guard đạt `0` vi phạm.
  - Parity bit-exact `QAT float64 == IntegerExecutor`: `0` sai lệch trên tổng cộng 61.157.522 phần tử (bao gồm chuỗi warm 4 khung P4 LIF cho Coarse), `0` sai lệch trên cả 7 script RTL scalar oracle, `0` sai lệch với official `IntegerGraphModel` (3 mô hình v1), và `hw_handoff` deep verify (`423` file, `0` lỗi).
- **Tài nguyên sẵn sàng chạy trên Google Drive (`1V9R8GfWYUHtXU9jLgEYORG3qJTfcF6dx`)**:
  - **Notebook 1-click Google Colab**: `EITS_Train_Upgrade_v2_Colab.ipynb` (ID: `1lebhWtSNaAQg3hZcqYV0GA5Ffbkoy9iW`) — mở trực tiếp tại: https://colab.research.google.com/drive/1lebhWtSNaAQg3hZcqYV0GA5Ffbkoy9iW
  - **Gói mã nguồn độc lập**: `eits_upgrade_v2_code.tar.gz` (ID: `1SBEmHCuPXSPLwoCVnB5PyCjRZzLZzS6y`, 172 file, 1,24 MB, SHA-256 `76a3d3f9c8a22384c4afef9391514b67e23fe10b2c86c19b64202f5e99e6233c`).
  - *Trạng thái*: Đã hoàn thiện, kiểm chứng cục bộ 100% và tải lên Drive; chưa chạy huấn luyện GPU trên Colab (chờ chạy bằng tài khoản Google AI Ultra A100/L4).
