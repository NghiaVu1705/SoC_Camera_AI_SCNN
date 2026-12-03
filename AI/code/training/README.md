# software/training — hạ tầng huấn luyện cho bốn graph SCNN dev

> **Trạng thái:** hạ tầng và bằng chứng đo trên dữ liệu **tổng hợp** do mã sinh ra. Không có huấn luyện sản phẩm, không có trọng số sản phẩm, `DATASET_READY_SCNN` và `training_authorized` vẫn `false`. Số đo ở đây chứng tỏ cơ chế chạy thông, không chứng tỏ chất lượng.

Phạm vi: `perception_coarse_dev_v1`, `helmet_roi96_dev_v1`, `plate_roi128x192_dev_v1`, `ocr_line32x160_dev_v1` (graph dev trong `configs/dev/scnn_graphs_v1.json`). Chi tiết thiết kế: `README_loop.md` (dữ liệu, augmentation, loss, vòng lặp, checkpoint, đánh giá) và `README_quant.md` (QAT, export, parity). File này là bản tổng hợp và kết quả đo của phiên 24/10, cập nhật ngày 25/10 cho mã v8.

## 1. Ranh giới (đã cài thành guard, có test)

- **Dữ liệu thật** là mọi nguồn có dataset không phải `SyntheticDataset` (xác định theo `issubclass(type(dataset), SyntheticDataset)`, tính lại mỗi lần truy cập; không theo thuộc tính `synthetic` tự khai và không `isinstance`, N-03). `Trainer` từ chối nó (`TrainingNotAuthorized`) trừ khi `configs/model_training.json` có `training_authorized` đúng là literal JSON `true`; helmet và OCR trên rc3 thật đã được thử và bị từ chối đúng như vậy, kể cả khi wrapper khai `synthetic`. Sau cờ, dữ liệu thật còn phải: khai báo trần thời gian và tiêu chí phân kỳ không lỏng hơn hợp đồng pilot, với `divergence_baseline_steps` = 10 và `eval_every` ≤ 16 (`StopConditionsError`); dùng `DevGraphModel` FP32, `batch_size` không quá batch pilot của tác vụ và không tích lũy gradient (`PilotScopeError`); train và dev cùng một adapter, đúng vai và đúng tác vụ, không chung sample hay group (`SplitError`, `ValueError`); và khớp mọi trường `approved_*` mà Chủ dự án đã điền (`TrainingNotAuthorized`).
- Nhãn `machine_draft` và nguồn nhãn không xác định bị từ chối ở mọi điểm; split `test` không bao giờ được lặp; chọn checkpoint chỉ trên báo cáo `dev`.
- Từ v8: một nguồn tổng hợp chỉ phục vụ bản ghi do bộ sinh tạo (`_load` từ chối bản ghi mà `provenance` thiếu `synthetic=True`: `ProvenanceError`), nên một lớp con của `SyntheticDataset` bọc dữ liệu thật bị dừng ở lần truy cập đầu trừ khi nó tự giả cờ đó; `Trainer` nhớ theo danh tính mô hình, hai nguồn và cấu hình đã duyệt, và `fit()` ném `AdmissionChanged` nếu một trong chúng bị thay sau đó; `evaluate()` trả mô hình đúng như lúc vào kể cả khi phép đo hỏng giữa chừng; `resume` kiểm hash đồ thị và scheduler của checkpoint trước khi đồng hồ đã lưu có thể dừng lần chạy.
- Không sửa file đã track: `software/ml/*` (loader, graph, loss, backend số nguyên) và `configs/*` được dùng nguyên. Toàn bộ mã mới nằm ở `software/training/` và test ở `tests/training/` (không đặt trong `tests/software/` vì `scripts/verify_available.py` quét thư mục đó và sẽ đánh dấu `BLOCKED_UNREVIEWED`).
- Lần chạy smoke và pipeline ghi checkpoint/gói ứng viên **ngoài repo** (`--out` phải là thư mục chưa tồn tại ngoài cây repo).

## 2. File

| File | Vai trò |
|---|---|
| `dev_model.py` | `DevGraphModel`: mô hình FP32 huấn luyện được dựng từ graph dev (`GraphModel` đóng băng, thêm đầu CTC) |
| `augment.py`, `synthetic.py` | Augmentation theo model (chỉ train, chỉ nhận ảnh nên không thể sửa nhãn); bốn bộ dữ liệu tổng hợp có seed |
| `data.py` | `TrainingSource`, `Batch`, sampler, cửa sổ coarse; guard split/provenance; thật/tổng hợp xác định theo `issubclass(type(dataset), …)`, kiểm vai và tác vụ của bản ghi khi dựng nguồn thật, `check_real_pair`; map `label_source` của rc3 sang lớp chuẩn |
| `losses.py` | `build_loss` (dùng `PartialTaskLoss` nguyên), bảng ngữ nghĩa kênh, DEC-8, guard BCE một phía |
| `evaluate.py`, `checkpoint.py`, `loop.py` | Đánh giá chỉ-đọc với mô hình (kể cả QAT; trạng thái được đặt lại nếu bị đổi hoặc phép đo hỏng); checkpoint nguyên tử + sidecar sha256 + chọn best trên dev (bỏ giá trị không hữu hạn, đòi manifest dev đúng) + kiểm tương thích resume (đồ thị, scheduler); `Trainer`/`train` (resume kiểm đồ thị và scheduler trước đồng hồ, tích lũy gradient, dừng khi không hữu hạn, trần thời gian cộng dồn chính xác, tiêu chí phân kỳ, phạm vi pilot trên dữ liệu thật, `AdmissionChanged`; báo cáo cấp phép ghi sha config đã mở cổng và sha mã) |
| `smoke.py` | `python -B -m software.training.smoke --out <MỚI_NGOÀI_REPO>`: bốn lần train tổng hợp ngắn |
| `quant.py`, `qat_model.py` | Fake-quant bám requant RNE (M U24, shift 0..55), ADD, mean, LIF/P4; `QATGraphModel` kế thừa `DevGraphModel` |
| `export.py`, `parity.py` | Xuất tham số số nguyên + gói ứng viên (byte xác định); parity chính xác và độ lệch FP32↔INT8 |
| `pipeline_check.py` | Chuỗi đầy đủ trên dữ liệu tổng hợp: FP32 → hiệu chuẩn → QAT → checkpoint → export → parity |

## 3. Luồng

```
rc3 adapter (ScnnDataset) hoặc synthetic ─► TrainingSource (guard split/provenance, augmentation chỉ train)
   ─► Trainer FP32 (AdamW, clip, PartialTaskLoss, đánh giá DEV định kỳ) ─► checkpoint best-trên-DEV
   ─► QATGraphModel.from_dev_model ─► calibrate(batch train) ─► Trainer QAT (thang kích hoạt được theo dõi)
   ─► checkpoint ─► export (INT8 + thang + ngưỡng) ─► parity: float64 QAT == IntegerGraphModel (kỳ vọng 0 lệch);
                                                      FP32 so với INT8 (độ lệch từng head, quyết định từng tác vụ)
```

## 4. Chạy

```
cd /Users/m1/Documents/EyeInTheSky_Next
.venv/bin/python -B -m unittest tests.training.test_training_augment tests.training.test_training_data tests.training.test_training_delta tests.training.test_training_evaluate tests.training.test_training_export_parity tests.training.test_training_followup tests.training.test_training_hardening tests.training.test_training_loop tests.training.test_training_losses tests.training.test_training_quant tests.training.test_training_reader_regressions tests.training.test_training_reader_residual_admission tests.training.test_training_reader_residual_attestation tests.training.test_training_reader_residual_evaluate tests.training.test_training_stops
.venv/bin/python -B -m software.training.smoke --out /tmp/eits_smoke_MOI
.venv/bin/python -B -m software.training.pipeline_check --out /tmp/eits_pipeline_MOI [--quick] [--calibration-batch N]
```

Kiểm guard trên rc3 thật mà không mở media: `data/curated/scnn_training_v1/work/dataset_completion002/infra_evidence/guards_check_v8.json` do `guards_check_v8.py` tạo (chỉ ba JSON của adapter, có tripwire; `guards_check_v5.py` và `guards_check.py` giữ nguyên làm lịch sử). `.../infra_evidence/real_loader_check.py` giải mã TOÀN BỘ 5.655 ảnh của rc3, kể cả các ảnh dưới `data/annotation_workspace` (F-09): đã chạy một lần ở mã v3, không chạy lại. Tổng hợp test + SHA nguồn: `.../infra_evidence/collect_tests.py`; mã v3 giữ ở `.../infra_evidence/snapshot_dossier_v3/`, mã v4 ở `.../snapshot_dossier_v4/`, mã v5 (dùng ở dossier v5 … v7) ở `.../snapshot_dossier_v5/` và `.../snapshot_dossier_v7/`. Pilot runner cho Chủ dự án tự chạy: `.../dataset_completion002/pilot/run_pilot.py` (xem `pilot/README.md`; phiên viết nó không chạy nó trên dữ liệu thật).

## 5. Kết quả đã đo (CPU, torch 2.8.0, Python 3.12.14)

**Test** (340 test, tất cả đạt; test kiểm kê cũ 109/118 của `test_scnn_dev_package` vẫn đạt; v5 có 306 test, v4 285, v3 242; v8 thêm 34 test ở năm module mới: `test_training_followup` 12, `test_training_reader_regressions` 13 và ba module `test_training_reader_residual_*` 9):

| Module | Test | Kết quả | Thời gian |
|---|---|---|---|
| `test_training_augment` | 23 | OK | 1.0 s |
| `test_training_data` | 37 | OK | 1.9 s |
| `test_training_delta` | 21 | OK | 14.2 s |
| `test_training_evaluate` | 31 | OK | 1.1 s |
| `test_training_export_parity` | 20 | OK | 7.8 s |
| `test_training_followup` | 12 | OK | 2.9 s |
| `test_training_hardening` | 43 | OK | 7.2 s |
| `test_training_loop` | 40 | OK | 26.9 s |
| `test_training_losses` | 16 | OK | 13.6 s |
| `test_training_quant` | 49 | OK | 16.2 s |
| `test_training_reader_regressions` | 13 | OK | 7.1 s |
| `test_training_reader_residual_admission` | 3 | OK | 2.0 s |
| `test_training_reader_residual_attestation` | 2 | OK | 0.0 s |
| `test_training_reader_residual_evaluate` | 4 | OK | 0.2 s |
| `test_training_stops` | 26 | OK | 15.2 s |

**Điều kiện dừng** (`infra_evidence/stop_conditions_check_v8.json`, chạy lại trên mã v8; 26 test ở `test_training_stops`, 21 ở `test_training_delta` (đồng hồ giả có chi phí bước, lượt DEV và ghi file), 12 ở `test_training_followup`; chuỗi S (10 đột biến vào logic dừng), chuỗi D (19, trong đó 11 vào đồng hồ và resume) và chuỗi E (19, gồm thứ tự kiểm khi resume) của `mutation_results_v8.json` đều bị test bắt): trần 2 s với đồng hồ thật dừng sau 29 bước ở 2,13 s và để lại 1 checkpoint (`stopped_time_cap`; số bước phụ thuộc tốc độ máy: v5 đo 26 bước ở 2,11 s); loss bị phóng ×100 từ bước 11 dừng ở bước 25 khi 3 cửa sổ liên tiếp có tỉ lệ 98,6, 87,7, 89,3 so với baseline (`stopped_diverged`). Đồng hồ cộng dồn chính xác từ v5: checkpoint lưu số giây đọc sau lượt DEV của chính lần đánh giá, resume từ checkpoint đã chạm trần dừng ngay (không đọc dữ liệu, không đi bước nào) sau khi đã kiểm hash đồ thị và scheduler của checkpoint (Q-01, v8), dữ liệu thật đòi số giây đã lưu. Trên rc3 thật xem đoạn dưới.

**Gia cố sau các lần đọc độc lập (F-01 … F-07 ở v4; N-01, N-03, N-06, N-07 ở v5; Q-01, Q-13 và ba đề xuất tùy chọn của lần đọc đầu ở v8)** (`tests/training/test_training_hardening.py`: 43 test; `test_training_delta.py`: 21 test; `test_training_followup.py`: 12 test; `test_training_reader_*`: 22 test; `mutation_results_v8.json`: chuỗi M 33/33, chuỗi S 10/10, chuỗi D 19/19, chuỗi E 19/19 đột biến bị bắt (81/81); `infra_evidence/guards_check_v8.json`): trên rc3 thật, chỉ dựng nguồn và `Trainer` (không `fit`, không giải mã ảnh), tripwire bao quanh việc dựng ghi 0 truy cập media hoặc `data/annotation_workspace` bị từ chối trên 11.174 đường dẫn được kiểm; dưới `data/` chỉ chạm ba JSON của adapter. Mọi kết quả từ chối giống hệt v5; chỉ `code_sha256` của bốn module đổi mã (`checkpoint.py`, `data.py`, `evaluate.py`, `loop.py`) khác. Báo cáo `TrainResult.authorisation` ghi cả `gate_config_sha256` (SHA-256 của đúng các byte `configs/model_training.json` đã mở cổng) và `code_sha256` (SHA-256 mọi module của gói lúc dựng `Trainer`). Kết quả cho helmet (OCR giống hệt):

| Thử nghiệm | Kết quả |
|---|---|
| config thật (cờ false), cài đặt đúng hợp đồng | `TrainingNotAuthorized` |
| config thật (cờ false), nguồn bọc khai `synthetic` | `TrainingNotAuthorized` |
| cờ vá trong bộ nhớ là chuỗi `"false"` | `TrainingNotAuthorized` |
| cờ vá true, nguồn bọc khai `synthetic`, thiếu điều kiện dừng | `StopConditionsError` |
| cờ vá true, nguồn bọc khai `synthetic`, đúng hợp đồng | dựng được (chỉ dựng, không `fit`) |
| cờ vá true, thiếu điều kiện dừng | `StopConditionsError` |
| `divergence_baseline_steps` = 9 | `StopConditionsError` |
| `divergence_baseline_steps` = 10^9 | `StopConditionsError` |
| `eval_every` = 17 | `StopConditionsError` |
| `eval_every` = 192 | `StopConditionsError` |
| `batch_size` = 9 (batch pilot là 8) | `PilotScopeError` |
| `accumulation_steps` = 2 | `PilotScopeError` |
| mô hình QAT | `PilotScopeError` |
| `max_steps` = 193 | `ValueError` |
| đúng hợp đồng, ghim `approved_*` để trống | dựng được (chỉ dựng, không `fit`) |
| đúng hợp đồng, ghim `approved_*` khớp adapter | dựng được (chỉ dựng, không `fit`) |
| ghim `approved_split_manifest_sha256` sai | `TrainingNotAuthorized` |
| danh sách nhóm dev thiếu một nhóm | `TrainingNotAuthorized` |
| bản ghi vai train làm nguồn dev | `SplitError` |
| bản ghi vai dev làm nguồn train | `SplitError` |
| dataset hai vai làm nguồn train | `SplitError` |


**Smoke tổng hợp** (`infra_evidence/smoke_summary_v8.json`, chạy lại trên mã v8: mọi số giống hệt v5 (`regression_v5_to_v8.json`: 1.293 giá trị, 0 khác biệt ngoài `seconds`), v4, và số FP32 giống hệt v3; dev sinh cùng bộ sinh với train, seed khác; không phải chất lượng):

| Tác vụ | Bước | Loss đầu → cuối | Chỉ số dev chính đầu → cuối |
|---|---|---|---|
| helmet_roi96 | 150 | 1.203 → 0.02285 | accuracy (max) 0.3333 → 1 |
| ocr_line32x160 | 400 | 61.76 → 0.0001568 | character_error_rate (min) 4.308 → 0 |
| perception_coarse | 150 | 7.182 → 0.9788 | objectness_f1_macro (max) 0.0327 → 0.9281 |
| plate_roi128x192 | 300 | 3.162 → 0.211 | mean_corner_error_px (min) 35.02 → 6.546 |

**Parity chính xác** (float64 QAT so với `IntegerGraphModel`, từng nút, từng accumulator S32 và state P4; `infra_evidence/pipeline_report_v8.json`):

| Tác vụ | Số đầu vào | Phần tử so sánh | Phần tử lệch |
|---|---|---|---|
| helmet_roi96 | 8 | 1.844.016 | 0 |
| ocr_line32x160 | 8 | 2.316.800 | 0 |
| perception_coarse | 3 | 39.997.440 | 0 |
| plate_roi128x192 | 8 | 6.156.288 | 0 |

**Độ lệch FP32 ↔ INT8** (đơn vị thực, trọng số huấn luyện tổng hợp, đo lại ở v4 sau khi `evaluate()` không còn cập nhật observer bằng ảnh dev (F-02) và giống hệt ở v5 và v8 (`regression_v4_to_v5.json`, `regression_v5_to_v8.json`): các số này thay các số của v3; **ngưỡng đề xuất chỉ để tham khảo: sai số TB tương đối ≤ 5%, Pearson ≥ 0,99, không phải kết luận đạt**). Cột "batch 1" là cùng quy trình với hiệu chuẩn ban đầu từng ảnh một; cột "lần chạy sớm" là phiên bản script đã thay thế (xuất thang hiệu chuẩn lại từ từng ảnh một):

| Head | Sai số TB tương đối | Pearson | Pearson kênh nhỏ nhất | Batch 1 | Lần chạy sớm |
|---|---|---|---|---|---|
| helmet_roi96/logits | 3,10% | 0,9994 | 0,9996 | 1,76% | 15,21% |
| ocr_line32x160/ctc_head | 6,70% | 0,9993 | 0,9952 | 9,10% | 3,23% |
| perception_coarse/rider_head | 3,70% | 0,9992 | 0,9312 | 3,70% | 3,32% |
| perception_coarse/vehicle_head | 6,40% | 0,9976 | 0,8592 | 6,40% | 6,15% |
| plate_roi128x192/corners | 1,47% | 0,9999 | 0,9929 | 1,68% | 1,46% |

Chỉ số dev chính của mô hình FP32 so với QAT (thang theo dõi được xuất; "hiệu chuẩn lại" là độ nhạy đo trên bản sao):

| Tác vụ | Chỉ số | FP32 | QAT (xuất) | QAT (hiệu chuẩn lại) |
|---|---|---|---|---|
| helmet_roi96 | accuracy | 1 | 1 | 1 |
| ocr_line32x160 | character_error_rate | 0 | 0 | 0 |
| perception_coarse | objectness_f1_macro | 0.9581 | 0.9733 | 0.9691 |
| plate_roi128x192 | mean_corner_error_px | 6.546 | 5.819 | 5.862 |

**Đọc rc3 thật qua `TrainingSource`** (`infra_evidence/real_loader_check.json`, đo ở mã v3, KHÔNG chạy lại vì nó giải mã mọi ảnh của rc3, kể cả dưới `data/annotation_workspace`, F-09; chỉ đọc, 0 forward, 0 loss):

| Tác vụ | Vai | Dòng | Nguồn nhãn (chi tiết) |
|---|---|---|---|
| helmet_roi96 | internal_train | 3.406 | agent_unreviewed 1.251, human_unreviewed 2.155 |
| helmet_roi96 | internal_validation | 360 | agent_unreviewed 141, human_unreviewed 219 |
| ocr_line32x160 | internal_train | 1.672 | agent_unreviewed 161, human_unreviewed 57, publisher 1.454 |
| ocr_line32x160 | internal_validation | 185 | agent_unreviewed 6, human_unreviewed 5, publisher 174 |
| perception_coarse | internal_train | 32 | human_legacy_not_rereviewed 32 |
| perception_coarse | internal_validation | 0 | — |
| plate_roi128x192 | internal_train | 0 | — |
| plate_roi128x192 | internal_validation | 0 | — |

Điểm đáng chú ý: coarse trên rc3 là 32 ảnh tĩnh (32 epoch riêng) nên cửa sổ 2 khung = 0 và chỉ có cửa sổ 1 khung; kênh objectness của `vehicle_head` có 415 nhãn dương và 0 nhãn âm; coarse và plate không có lát dev nên `Trainer` (đòi nguồn dev) không dựng được cho hai model này.

## 6. Hạn chế đã biết

- Mọi số đo là dữ liệu tổng hợp và mô hình huấn luyện vài trăm bước; không có chất lượng, không có F1 thật.
- BCE một phía suy biến: `Trainer` từ chối theo mặc định (`PositiveOnlyBceError`), chế độ `mask` bỏ kênh đó khỏi mục tiêu. Nền chưa bao giờ được tạo ngầm. `PartialTaskLoss` không có `pos_weight` nên mất cân bằng dương/âm khi có nền thật chưa được xử lý.
- LIF/P4 học thời gian cần chuỗi khung liền kề có PTS đo được; ảnh tĩnh chỉ train được với `sequence_frames=1`. BPTT mặc định xuyên trạng thái trong cửa sổ 2 khung, bắt đầu lạnh ở cửa sổ kế (quyết định ghi trong `README_loop.md` mục 4).
- DEC-8 xử lý khóa `parent_confirmed` vắng như "đã xác nhận" vì loader đã nghiệm thu từ chối plate chưa xác nhận parent; nếu rc sau cho phép loại plate đó, loader phải phơi khóa này.
- `make_integer_model` dùng cổng binding SYNTHETIC_ONLY của backend (không sửa `model.py`) như lớp bọc chẩn đoán HOST; gói ứng viên là `CANDIDATE_UNQUALIFIED`, không phải numeric package qualified; B11 vẫn mở.
- Float32 của QAT trùng float64 chỉ khi tổng riêng phần của conv < 2^24; bảo đảm cuối cùng là `compare_qat_vs_integer` (float64). Không mô phỏng tràn S32 của tổng riêng phần.
- Chỉ CPU được đo; MPS chạy thử vài bước nhưng không có test, resume/tái lập trên MPS chưa đo.
- Hiệu chuẩn: thang kích hoạt là EMA của peak theo batch; công thức (kích thước batch, số batch, xuất thang theo dõi hay hiệu chuẩn lại) ảnh hưởng độ lệch INT8 và chưa được cố định.
- Trần thời gian không phải ngắt cứng: mỗi lần chạy quá trần tối đa một bước tối ưu cộng một lượt DEV, cộng lượt kiểm kê nhãn train (`audit`, tối đa 512 ảnh) mà một lần resume dưới trần làm trước bước đầu (Q-11, lần đọc thứ tư); độ vượt này không cộng dồn qua resume (checkpoint lưu số giây đọc sau lượt DEV; ở v4 số lưu lệch một bước cộng một lượt DEV: N-01, đã sửa). Đồng hồ chỉ đếm tới checkpoint gần nhất: thời gian của phần chạy bị gián đoạn sau đó và thời gian dừng giữa hai lần chạy không được tính. Tổng 3.600 s cho hai model do `pilot/run_pilot.py` cưỡng chế.
- Guard nằm ở `TrainingSource` và `Trainer`; một vòng lặp tự viết gọi thẳng `ScnnDataset` không đi qua chúng (điều kiện C3 của các lần đọc độc lập); một lớp con cố ý của `SyntheticDataset` bọc dữ liệu thật cũng qua mặt guard kiểu (N-03). Runner của Chủ dự án (`pilot/run_pilot.py`) đi qua `Trainer`. Lần chạy pilot đọc ảnh dưới `data/annotation_workspace` (F-09): ai được chạy là quyết định của Chủ dự án.
- F-01 … F-07 đã được một phiên độc lập đọc lại (delta, `independent_read_delta/`): không còn phát hiện Cao hay Trung bình. Phần sửa N-01, N-03, N-06, N-07 được kiểm bằng test và đột biến và được lần đọc thứ tư (`independent_read_v5_v6/`) đọc lại: Cao 0, Trung bình 0; pilot runner đã được ba phiên độc lập đọc (`pilot/`, `independent_read_pilot_runner/`, `independent_read_v5_v6/`, `independent_read_runner_v7/`). **Ở v8 đã sửa trong mã này:** Q-01 (hash đồ thị và scheduler được kiểm trong `_read_resume`, trước đường dừng-khi-resume), Q-13 (hai bộ đọc cấu hình pilot đọc bằng `json.loads` trên byte như bộ thứ ba, nên BOM và UTF-16 được xử lý như nhau), Q-11 và Q-12 (docstring), N-05 (`evaluate()` trả mô hình đúng như lúc vào), cùng hai đề xuất tùy chọn khác của lần đọc đầu (nguồn tổng hợp chỉ phục vụ bản ghi mang cờ của bộ sinh; `AdmissionChanged`) và test hồi quy độc lập của lần đó. Phần sửa v8 này CHƯA được một phiên độc lập đọc. Chưa sửa (đã ghi): N-02 (ghim `approved_*` tùy chọn trong mã; runner cưỡng chế ghim hoặc `--allow-unbound`), N-04 (phạm vi helmet + OCR do dữ liệu, không do mã).

## 7. Quyết định của Chủ dự án (24/10) áp dụng cho hạ tầng

Nguồn: `data/curated/scnn_training_v1/work/dataset_completion002/decisions/OWNER_DECISIONS_Q1_Q15_20261024.md`; hồ sơ hiện hành: `.../calibration_b09/dossier_v8/B09_dossier.md`.

- **Phạm vi chạy trên dữ liệu thật:** chỉ pilot có giới hạn cho `helmet_roi96` (pretraining) và `ocr_line32x160`; coarse (không có nguồn dev, objectness một phía) và plate (0 dòng) ngoài pilot (Q9, Q6, Q7). Trần là trần pilot của `configs/model_training.json` (3 epoch, 192 bước mỗi tác vụ, 64 bước mỗi epoch); từ v4 `Trainer` cưỡng chế nhỏ nhất của ba trần (192 = 3 × 64), `batch_size` không quá batch pilot (helmet 8, OCR 8), không tích lũy gradient, chỉ mô hình FP32. Fit dài để `UNSET` (Q13).
- **Điều kiện dừng đã cài trong mã (v3, siết ở v4, đồng hồ chính xác ở v5, thứ tự kiểm khi resume ở v8):** trần thời gian `max_seconds` (đề xuất 1.800 s mỗi model; hai model nên tổng 3.600 s; cộng dồn qua resume) và tiêu chí phân kỳ (baseline = trung bình loss 10 bước đầu có giám sát; phân kỳ khi 3 cửa sổ đánh giá DEV liên tiếp đều vượt 10 lần baseline), kèm dừng khi không hữu hạn; với dữ liệu thật cả hai là bắt buộc, bị chặn trên bởi `PILOT_MAX_SECONDS`, `PILOT_DIVERGENCE_FACTOR`, `PILOT_DIVERGENCE_EVALUATIONS`, và hai tham số định nghĩa cửa sổ bị ghim (`divergence_baseline_steps` = 10, `eval_every` ≤ 16) (xem `README_loop.md` mục 7). Cách làm rõ "loss" thành loss train theo cửa sổ nằm trong hợp đồng pilot v8.
- **Cờ:** `Trainer` đọc `approval_gates.training_authorized` trong `configs/model_training.json` (chỉ literal JSON `true` mở cổng) và, nếu Chủ dự án điền, các ghim `approved_split_manifest_sha256`, `approved_annotation_manifest_sha256`, `approved_development_group_ids`; phiên không sửa file đó. Đặt cờ là việc của Chủ dự án, sau khi ký (dòng 1 và dòng 3 thu hẹp); năm lần đọc độc lập theo Plan 6.1 đã xong (`independent_read/`: PASS trong phạm vi pilot; `independent_read_delta/`, `independent_read_pilot_runner/`, `independent_read_v5_v6/`, `independent_read_runner_v7/`: không lần nào có phát hiện Cao hay Trung bình; phần sửa v8 chưa được đọc), pilot runner đã sẵn (`pilot/run_pilot.py`, Chủ dự án tự chạy), và quyết định F-09 (ai chạy pilot, đọc ảnh dưới `data/annotation_workspace`) vẫn của Chủ dự án.
- **Không QAT trong pilot** (DEC-10 hoãn tới sau DATASET_READY). Công thức hiệu chuẩn đã chốt cho lần sau: batch 16 ảnh, 4 batch từ tập calibration, momentum 0,9, xuất thang theo dõi trong QAT; ngưỡng parity chỉ để báo cáo, tiêu chí cuối là giữ chỉ số tác vụ trên dev độc lập (B11) và được đặt sau (Q12).
- **Nền cho objectness (Q6):** giữ `positive_only_bce="mask"` cho tới khi có thẻ `complete_frame` đã được người thứ hai kiểm; cần chính sách lấy mẫu/trọng số nền trước lần chạy đầu có nền.

## 8. Điều KHÔNG được khẳng định

Không có chất lượng model, không có kết luận về dữ liệu thật, không có trọng số sản phẩm, không có numeric package qualified, không có bằng chứng phần cứng. Không gate nào được tuyên bố qua.
