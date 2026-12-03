# QAT, export INT8 và parity cho bốn graph SCNN dev

Công cụ HOST cho `perception_coarse_dev_v1`, `helmet_roi96_dev_v1`, `plate_roi128x192_dev_v1`,
`ocr_line32x160_dev_v1`. Không cấp quyền training (`training_authorized=false`), không tạo checkpoint
hay trọng số sản phẩm, không mở media. Mọi phép đo đi kèm dùng trọng số ngẫu nhiên có seed và đầu vào
tổng hợp: chúng chứng minh cơ chế, không chứng minh chất lượng hay hiệu chuẩn.

## File

| File | Vai trò |
|---|---|
| `quant.py` | `round_ste`, `floor_ste`, `ratio_to_mult_shift`, `rne_requant`, `quantise_weight`, `quantise_conv_parameters`, `quantise_input`, `ActivationObserver` |
| `qat_model.py` | `QATGraphModel`, `calibrate`, `build_qat_model`, `QATTrace`, `IntegerParameters` |
| `export.py` | `export_integer_layers`, `make_integer_model`, `write_candidate_package` |
| `parity.py` | `compare_qat_vs_integer`, `compare_fp32_vs_int8`, `greedy_ctc_symbols` |

## Thiết kế

- `QATGraphModel` kế thừa `DevGraphModel`: cùng module nút và cùng tham số FP32 (master). `forward` là bản
  fake-quant; `forward_fp32` chạy lại bản FP32 của đúng trọng số đó; `from_dev_model` sao chép trọng số FP32.
- Mỗi tensor là mã số nguyên (lưu trong float) kèm một scale thực: `thực = mã × scale`. `forward_codes` trả
  `QATTrace` (mã mọi nút, accumulator S32, state P4). `forward` trả head ở đơn vị thực `acc × unit` nên
  `PartialTaskLoss` dùng nguyên.
- Tham số số nguyên (trọng số, bias, M/shift, ngưỡng) được tính lại từ master weight ở mỗi forward bằng float64,
  nên huấn luyện và export dùng cùng các số nguyên. Gradient: STE (round/floor có gradient đơn vị); `clamp` giữ
  gradient của `torch.clamp` (bằng 0 ngoài khoảng, như ReLU/LIF của mô hình FP32).
- State P4 của QAT nằm ở đơn vị nguyên S16, khác đơn vị thực của `forward_fp32`: không đưa state của bên này vào bên kia.

### Chính sách scale

| Đại lượng | Chính sách |
|---|---|
| Input | scale cố định 1/128 (mã S8 = U8 − 128; loader đưa `(U8 − 128)/128`) |
| Trọng số conv | int8 đối xứng theo kênh ra, `s_w = max\|w\|/127`, mã trong [−127, 127] |
| Trọng số head (`requant=false`) | một scale cho cả tensor, mọi kênh dùng chung đơn vị `unit = s_w·s_x` |
| Bias | S32 tại `s_w·s_x` (bão hoà theo S32) |
| Activation | một scale mỗi tensor `max\|y\|/127`, EMA (momentum 0,9); ReLU dùng [0, 127] của cùng scale |
| Requant | `(M, shift) = ratio_to_mult_shift(s_w·s_x / s_ra)` từng kênh (M < 2^24, shift ≤ 55, độ chính xác cao nhất; bit 0 cuối của M gộp vào shift) |
| ADD | mỗi nhánh một cặp `(M, shift)` về đơn vị ra; scale ra = EMA max-abs của tổng thực |
| Spike / upsample / mean | spike scale 1; upsample và mean giữ scale vào |
| P4 | đơn vị state = scale của `p4_current`; `current_to_state = 1` cho M=1, shift=0; ngưỡng nguyên = ngưỡng thực / đơn vị state, làm tròn, kẹp 1..32767; surrogate fast-sigmoid tính trên khoảng cách đơn vị thực |

Hai chế độ scale: `calibrate(model, batches)` đặt lại observer, chạy các batch (graph có state: các frame liên
tiếp của một epoch, có commit) rồi đóng băng; hoặc `model.update_scales = True` để observer cập nhật EMA ở mỗi
forward. Chưa hiệu chuẩn thì `RuntimeError("QAT_SCALE_UNCALIBRATED")`.

Với `update_scales=True`, chỉ forward của vòng huấn luyện (ảnh train) được cập nhật observer. `evaluate()` tắt cờ này
trong lúc đo (khôi phục sau đó, kể cả khi lỗi) và so SHA-256 của toàn bộ `state_dict` trước/sau (`EvaluationMutatedModel`
nếu khác; từ v8 trạng thái tìm thấy lúc vào còn được đặt lại khi phát hiện thay đổi và khi phép đo hỏng giữa chừng), nên ảnh dev không bao giờ vào observer hay scale xuất ra. Đây là phát hiện F-02 của lần đọc độc lập
(`independent_read/BAO_CAO_DOC_DOC_LAP.md`); test ở `tests/training/test_training_hardening.py`. `Trainer` từ chối mô hình QAT
trên dữ liệu thật (`PilotScopeError`) cho tới khi QAT được cấp phép (DEC-10): pipeline QAT hiện chỉ chạy trên dữ liệu tổng hợp.
Khi QAT chạy trên dữ liệu thật, tập hiệu chuẩn phải là `calibration_set.json` nạp qua `TrainingSource(split="train")`;
hiện chưa có mã nạp tập đó (F-10), nên "hiệu chuẩn chỉ trên train" vẫn là quy ước.

## Ánh xạ sang hợp đồng số (`software/ml/integer_ops.py`)

| Bước fake-quant | Tái hiện | Mức khớp |
|---|---|---|
| Input `clamp(round(x·128))` | mã S8 của integer model | chính xác trên lưới loader |
| Conv, tích luỹ + bias | `conv2d_s32` (S8×S8 → S32, bias một lần) | chính xác (tổng số nguyên < 2^53) |
| Requant + ReLU/clamp | `requant_s8` / `_rne` (RNE theo biên độ, khôi phục dấu) | chính xác khi `\|acc·M\| < 2^53`, ngược lại `OverflowError` |
| `conv2d_spike_accumulate` | `conv2d_s32(activation_kind="S1")` | chính xác |
| ADD | `add_aligned_s8`: mỗi nhánh RNE riêng, không clamp nhánh, tổng, clamp một lần | chính xác |
| `mean_fixed_6x6` / `height_mean_fixed2` | `fixed_mean6x6` `(s+18)//36`, `height_mean2` `(s+1)//2` | chính xác |
| `nearest_upsample2x` | `nearest2x_s8` | chính xác |
| LIF | `lif_current_s8`: leak `old − (old>>3)`, dòng RNE(M, shift), kẹp S16, so ngưỡng, trừ ngưỡng | chính xác (kể cả cold start) |

## Chính xác và xấp xỉ

- Chính xác: forward float64 so với `IntegerGraphModel` nạp các lớp đã export, trên từng nút, từng accumulator S32 và
  state P4 (test dùng trọng số ngẫu nhiên có seed; coarse nhiều frame có commit, frame gap, gain dòng khác 1,
  scale bị co để hit mọi clamp).
- Forward float32 (chế độ huấn luyện) chạy cùng mã; tích requant vẫn được tạo bằng float64 nên chỉ có thể rời kết quả
  số nguyên khi một tổng riêng phần của conv vượt 2^24 (bias S32 rất lớn). Test đo float32 trùng float64 trên các mô hình
  ngẫu nhiên có seed; đảm bảo cuối cùng cho một bộ trọng số vẫn là `compare_qat_vs_integer` (float64).
- Xấp xỉ: gradient là STE và surrogate; scale là EMA nên phụ thuộc dữ liệu hiệu chuẩn. Không có khẳng định nào về chất lượng
  của mô hình đã huấn luyện.

## Export và gói ứng viên

- `export_integer_layers` trả đúng dtype/shape mà `_integer_parameter_layers` yêu cầu (`i1` OIHW, `<i4`, `<u4`, `u1`, `<i2`).
- `make_integer_model` dựng `IntegerGraphModel` qua `make_synthetic_parameter_binding` (fixture
  `TRAINED_EXPORT_PARITY_<16 hex của SHA blob>`). Đây chỉ là lớp bọc chẩn đoán HOST dùng lại cổng nhận tham số
  synthetic vì `model.py` không được sửa; nó không là binding của mô hình đã huấn luyện và không qualify gì.
- `write_candidate_package(out_dir, model, source_checkpoint_sha256)` ghi byte xác định (không timestamp, không
  pickle) vào thư mục mới hoặc rỗng, không ghi đè: `parameters.bin` (little-endian, phẳng), `parameters_index.json`
  (name, dtype, shape, offset, nbytes, sha256) và `package.json` (schema
  `EITS_SCNN_TRAINED_NUMERIC_PACKAGE_CANDIDATE_1`, `scope=CANDIDATE_UNQUALIFIED`, `training_authorized=false`, SHA graph /
  gói release / checkpoint, `scales`, `filled_records`, `unfilled_records`).
- `filled_records` ánh xạ từng bản ghi `VALUE_UNSET` của gói release sang entry blob hoặc giá trị inline. Không điền được:
  `trained_values_status` (cờ trạng thái), `state_lifecycle/max_gap_ns/value` (chính sách triển khai, graph coarse),
  `preprocessing/upstream_crop_or_rectification/value` (ba graph ROI). `preprocessing/real_unit_scale` được điền 1/128 theo quy ước loader.

## Parity

- `compare_qat_vs_integer(model, inputs)`: input là mảng `int8` CHW; trả số phần tử lệch và max |sai khác| theo từng nút,
  từng accumulator và state. Graph có state coi `inputs` là các frame liên tiếp.
- `compare_fp32_vs_int8(model, inputs)`: sai số head theo đơn vị thực (max/mean tuyệt đối, tương đối, Pearson, mã trọng số
  đỉnh từng kênh head) và chỉ số tác vụ (helmet argmax; OCR greedy CTC với blank 35 không phát nhưng cập nhật `previous`,
  hoà lấy lớp nhỏ nhất, chỉ so chỉ số lớp; plate/coarse: dấu và ngưỡng của kênh objectness). `proposed_thresholds` chỉ là đề xuất.

## Giới hạn đã biết

- Cần hiệu chuẩn hoặc `update_scales=True` trước khi chạy/export; observer rỗng hoặc activation chết (toàn 0) có thể làm
  `ratio_to_mult_shift` báo `RATIO_TOO_LARGE`.
- Scale activation theo max-abs nhạy với điểm ngoại lai; ReLU chỉ dùng 7 bit. Head dùng một scale trọng số: kênh có trọng
  số nhỏ hơn nhiều so với kênh lớn nhất chỉ còn vài mức (xem `weight_peak_code_per_channel`).
- LIF: độ phân giải state bằng độ phân giải mã dòng; vùng chết leak dương 1..7 đơn vị; ngưỡng bão hoà ở 32767 nếu
  `ngưỡng thực / đơn vị state` lớn hơn; `current_to_state` phải ≥ 0.
- Không mô phỏng tràn S32 ở tổng riêng phần mà tổng cuối không lộ ra. Chỉ CPU (float64 không có trên MPS).
- Gói ứng viên không là numeric package qualified; B11 vẫn mở.

## Chạy test

```sh
cd /Users/m1/Documents/EyeInTheSky_Next
.venv/bin/python -B -m unittest tests.training.test_training_quant tests.training.test_training_export_parity -v
```
