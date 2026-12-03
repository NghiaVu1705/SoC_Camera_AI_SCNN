# Vòng huấn luyện cho bốn đồ thị SCNN dev (hạ tầng, chưa phải huấn luyện sản phẩm)

Tài liệu này mô tả hạ tầng trong `software/training/`: augmentation, bọc dữ liệu,
loss, đánh giá, checkpoint, vòng lặp và lần chạy smoke tổng hợp cho
`perception_coarse_dev_v1`, `helmet_roi96_dev_v1`, `plate_roi128x192_dev_v1`,
`ocr_line32x160_dev_v1`.

Mọi lần chạy hiện có đều dùng **dữ liệu tổng hợp sinh bằng mã**. Không có trọng số
sản phẩm, không có dữ liệu thật, không lật cờ nào (`DATASET_READY`,
`training_authorized` vẫn `false`). Vòng lặp từ chối dữ liệu thật khi
`configs/model_training.json` chưa cho phép huấn luyện.

Các guard ở mục 7 được siết sau lần đọc độc lập theo Plan 6.1 (`independent_read/BAO_CAO_DOC_DOC_LAP.md`, phát hiện
F-01…F-07; test ở `tests/training/test_training_hardening.py`). Chúng chặn nhầm lẫn và wrapper khai gian; chúng KHÔNG chặn
một tiến trình do người có quyền cố ý viết vòng lặp riêng quanh `ScnnDataset` (guard nằm ở `TrainingSource` và `Trainer`,
không ở loader).

## 1. Kiến trúc

```
ScnnDataset (thật)  hoặc  SyntheticDataset ──┐
                                             ▼
                 TrainingSource  (data.py)
                   ├─ guard split: chỉ train / dev / test
                   ├─ guard provenance: machine_draft bị từ chối; nguồn nhãn không rõ bị từ chối
                   ├─ augmentation (augment.py), chỉ split train, không đụng tới nhãn
                   ├─ collate_samples (mã đã nghiệm thu) → Batch(images, Supervision)
                   └─ DEC-8 cho plate (losses.mask_corner_and_readability)
                                             │
        sampler có seed (data.py) ───────────▼
   Trainer (loop.py): forward ─► PartialTaskLoss (software/ml/losses.py, giữ nguyên)
        ─► backward ─► cắt gradient ─► AdamW ─► (đánh giá DEV định kỳ + checkpoint)
                                             │
   evaluate.py (chỉ đo, dev/test) ◄──────────┤
   checkpoint.py: lưu/nạp nguyên tử, sidecar sha256, select_best_checkpoint (chỉ DEV)
```

| File | Vai trò |
|---|---|
| `augment.py` | Chính sách augmentation theo tác vụ, chỉ cho split train |
| `synthetic.py` | Bốn bộ dữ liệu tổng hợp có seed (không phải dữ liệu) |
| `data.py` | `TrainingSource`, `Batch`, sampler, cửa sổ coarse, guard split/provenance |
| `losses.py` | `build_loss`, bảng ngữ nghĩa kênh, DEC-8, guard BCE một phía, báo cáo loss |
| `evaluate.py` | `evaluate(model, source, split)`, các meter, `run_window`, quy tắc giải mã CTC |
| `checkpoint.py` | Lưu/nạp checkpoint, RNG, sidecar sha256, `select_best_checkpoint` |
| `loop.py` | `TrainConfig`, `Trainer`, `train` (resume, tích lũy gradient, dừng khi không hữu hạn, trần thời gian, tiêu chí phân kỳ) |
| `smoke.py` | `python -B -m software.training.smoke --out <THƯ_MỤC_MỚI>` |

Vòng lặp huấn luyện được mọi `nn.Module` có chữ ký gọi giống `DevGraphModel`
(`model(x)` cho đồ thị ROI; `model(x, state=..., frame=...)` trả về `ForwardResult`
cho coarse) và có thuộc tính `graph_id`, `graph_sha256`. Nhờ đó có thể thay bằng
mô hình QAT sau này.

Mặc định lấy từ `configs/model_training.json` qua `TrainConfig.from_pilot`: AdamW,
lr 3e-4, weight decay 1e-4, cắt gradient 1.0, seed 1729 / 1733, batch coarse 1
(cửa sổ 2 khung), helmet 8, plate 4, ocr 8. Mọi trường đều ghi đè được. Trần
`optimizer_steps_per_task_max` chỉ được áp dụng khi dùng dữ liệu thật (hiện bị từ chối);
`epochs_max` và `steps_per_epoch_max` không được ép riêng trong vòng lặp (192 = 3 × 64 nên trần tổng số bước bao trùm cả hai).
Với dữ liệu thật còn bắt buộc đặt `max_seconds` và `divergence_factor`, không được lỏng hơn hợp đồng pilot (mục 7).

## 2. Augmentation: bảng cho phép / cấm

Chính sách chỉ nhận `(image, valid)` và không bao giờ thấy nhãn, nên không thể sửa nhãn.
Ảnh vào và ra là FP32 trong [-1, 127/128] trên lưới u8; pixel đệm (mask hợp lệ = false)
được giữ nguyên từng bit; phép lật cũng lật mask. Mọi giá trị ngẫu nhiên lấy từ
`torch.Generator`, đúng 5 số đồng đều cho mỗi lần `draw`, nên kết quả tái lập theo seed.
Gọi cho split dev/test sẽ ném `AugmentationSplitError`.

Chuỗi photometric (mọi tác vụ): gamma 0.8–1.25, tương phản 0.8–1.2 quanh xám 128, dịch
sáng ±15 mức, nhiễu Gauss σ ≤ 3 mức, làm tròn và kẹp về [0, 255].

| Tác vụ | Cho phép | Cấm | Lý do / phác thảo chứng minh | Test |
|---|---|---|---|---|
| helmet_roi96 | photometric + lật ngang | xoay, dịch, scale/crop, cắt xén, lật dọc | Nhãn là một chỉ số lớp {helmet, no_helmet, unverifiable}, không có hình học và định nghĩa lớp không chứa dấu hiệu trái/phải, chữ hay hướng, nên L(Rx) = L(x). Photometric đơn điệu, không đảo cực tính. | `HelmetClaimTests`, `PhotometricPreservationTests` |
| plate_roi128x192 | chỉ photometric | lật, xoay, dịch, scale, cắt | Lật đảo chiều quay của thứ tự TL,TR,BR,BL (loader đòi chiều kim đồng hồ), chuyển ô sang 23−col với offset x đổi dấu, đổi góc xuất phát “trên cùng-trái”, đổi chẵn lẻ đệm letterbox và lật chữ đọc bởi kênh readability. Hợp đồng nhãn không có phép biến đổi nhãn tương ứng. | `PlateClaimTests` |
| ocr_line32x160 | chỉ photometric | lật, xoay, shear, dịch, scale | Lật tạo glyph ngoài bảng chữ và đảo thứ tự đọc; xoay/shear phá bố cục 4 pixel/bước của 40 bước CTC; dịch cắt glyph ở mép với dòng dài và đổi bố cục đệm giữa mà ràng buộc `len + lặp ≤ 40` giả định. | `OcrClaimTests` |
| perception_coarse | chỉ photometric | lật, xoay, dịch, scale | Nhãn là ô lưới stride 8/4 neo ở gốc letterbox; mọi phép hình học cần rasterize lại chính xác. Trạng thái P4 mã hoá hướng di chuyển nên lật đảo ngữ nghĩa wrong-way. | `CoarseClaimTests` |

Các phép photometric được kiểm bằng ba tính chất: (1) từng pixel ra chỉ phụ thuộc đúng
pixel vào (kiểm bằng test), nên mọi nhãn xác định bởi hình học (ô, góc, hộp, vị trí chữ)
không đổi; (2) đường cong chuyển đổi đơn điệu không giảm và giữ ít nhất 190/256 mức khác
nhau (đo được 199 ở các góc của hộp tham số); (3) với dữ liệu tổng hợp, bộ “oracle” định
nghĩa nhãn (tương quan mẫu cho helmet, bộ đọc glyph chính xác cho OCR) cho cùng nhãn
trước và sau augmentation. **Đây là lập luận cộng với kiểm chứng trên dữ liệu tổng hợp;
chưa xem ảnh thật nào.** Nhãn “unverifiable” do phơi sáng cực đoan là lý do các giới hạn
được đặt nhẹ. Chủ dữ liệu nên xem lại các giới hạn này.

## 3. Ngữ nghĩa kênh dense và loss

Loss là `PartialTaskLoss` giữ nguyên: mask false cho loss 0 và không bao giờ là âm ngầm.
`CHANNEL_SEMANTICS` trong `losses.py` là bảng máy đọc được; test đối chiếu nó với
`CHANNEL_LOSSES` và với đầu ra thật của `ScnnDataset` trên một hình học cố định.

`vehicle_head` (N, 8, 48, 80), stride 8 trên đầu vào 640×384:

| Kênh | Loss | Ý nghĩa |
|---|---|---|
| 0 | BCE | objectness xe: 1 ở ô chứa tâm hộp; 0 chỉ ở ô nền đã được cấp phép |
| 1 | BCE | motorcycle: 1 là xe máy; 0 chỉ cho loại xe khác đã biết (profile DSV2) |
| 2, 3 | reg | rộng, cao hộp theo đơn vị stride |
| 4, 5 | reg | tâm x, y trong ô: `cx/8 − col`, `cy/8 − row` |
| 6, 7 | reg | điểm tiếp đất trừ tâm, chia 8 (chỉ khi có tiếp đất quan sát được) |

`rider_head` (N, 13, 96, 160), stride 4:

| Kênh | Loss | Ý nghĩa |
|---|---|---|
| 0 | BCE | objectness rider |
| 1, 2 | reg | rộng, cao hộp rider (đơn vị stride) |
| 3, 4 | reg | tâm rider trong ô |
| 5 | BCE | objectness head |
| 6, 7 | reg | rộng, cao hộp head |
| 8, 9 | reg | tâm head trong ô |
| 10, 11 | reg | (tâm rider − tâm head) / 4, chỉ khi liên kết được xác nhận |
| 12 | BCE | head visibility: 1 full_visible, 0 partial_visible (profile DSV2) |

`corners` (N, 10, 16, 24), stride 8 trên ROI 192×128:

| Kênh | Loss | Ý nghĩa |
|---|---|---|
| 0 | BCE | objectness biển số tại ô chứa tâm bbox; 0 ở ô nền đã cấp phép |
| 1–8 | reg | góc TL, TR, BR, BL (x, y), offset từ tâm ô: `(px − (8·col+4)) / 8` |
| 9 | BCE | readability: 1 readable, 0 limited/unreadable; unknown không giám sát |

**DEC-8** (`mask_corner_and_readability`): biển số không có parent được xác nhận chỉ giữ
box. Với các hàng batch có `parent_confirmed = False`, valid của kênh 1..9 bị xoá (giá trị
cũng đưa về 0 để giữ bất biến “giá trị bằng 0 khi mask false”); kênh 0 giữ nguyên. Loader
thật hiện từ chối biển số có parent chưa xác nhận (có test chốt giả định này), nên khoá
`parent_confirmed` vắng mặt được hiểu là đã xác nhận.

**BCE một phía thì suy biến.** Nếu một kênh BCE chỉ có nhãn dương (hoặc chỉ có nhãn âm),
cực tiểu của loss là logit hằng số: test `test_positive_only_objectness_collapses_to_everywhere_positive`
cho thấy sau 40 bước, objectness trung bình ở các ô không phải dương gần 1 (không có âm) so với
dưới 0.2 (có âm). Kênh nhận nhãn một phía gồm cả objectness của profile chỉ có dương (M1G1)
và `motorcycle` của DSV1. Biện pháp trong `loop.py`: trước khi huấn luyện, `Trainer` đếm số
phần tử dương/âm của mọi kênh BCE trên tối đa `audit_max_items` mẫu của tập train. Với
`positive_only_bce="refuse"` (mặc định) nó ném `PositiveOnlyBceError` và không huấn luyện;
với `"mask"` nó bỏ riêng các kênh đó khỏi mục tiêu (hồi quy vẫn học) và ghi danh sách vào
`TrainResult.masked_bce_channels`. Không có âm ngầm nào được tạo ra. Ở chế độ `mask` hãy đặt `selection_metric` rõ ràng (ví dụ
`entities.vehicle.box_w_mae_px`, `selection_mode="min"`), vì F1 coarse không quan sát được khi không có
ô âm; nếu không, `TrainResult.best` là `None` và `best_error` nêu lý do. `evaluate` cũng không
báo precision/F1 khi không có ô âm được cấp phép (trả `None`), vì dương giả trên ô không giám
sát là không quan sát được.

## 4. Coarse: cửa sổ 2 khung và BPTT

Một đơn vị tối ưu của coarse là một **cửa sổ gồm 2 khung liên tiếp** cùng epoch, `frame_id`
tăng đúng `expected_frame_step`, PTS tăng, không có `reset_reason` ở khung thứ hai (đúng
các điều kiện mà `GraphModel._old_state` không reset). Khung 1: khởi động lạnh
(`state=None`). Khung 2: dùng trạng thái đã commit của khung 1.

Quyết định BPTT: **truyền gradient qua liên kết trạng thái trong cửa sổ**
(`P4State.commit(detach=False)`) và **bắt đầu lạnh ở cửa sổ kế tiếp**. Lý do: ngưỡng LIF và
phép chiếu P4 chỉ học được hiệu ứng thời gian nếu loss của khung 2 chạm tới khung 1; bộ nhớ
bị chặn ở 2 khung; khớp với `configs/model_training.json` (“commit(detach=false) trong pilot
hai khung liền kề đã duyệt; detach ở ranh giới chuỗi đã duyệt”); và không có trạng thái ẩn nào
vượt qua checkpoint nên resume chính xác. `bptt_through_state=False` chuyển sang
`commit(detach=True)`. Test chứng minh gradient của loss khung 2 chạm ảnh khung 1 khi BPTT
bật và không chạm khi tắt. Nếu mô hình reset một khung đáng lẽ ấm, `run_window` ném
`WindowStateError` thay vì huấn luyện lạnh một cách im lặng. Khung không nằm trong cửa sổ
nào bị bỏ và được báo trong `TrainResult.unused_train_items` (và `n_items_skipped` khi đánh giá).

## 5. Đánh giá

`evaluate(model, source, split)` chỉ đo: `torch.no_grad`, chế độ eval (khôi phục sau đó),
không optimizer, không chọn checkpoint, split phải là `dev` hoặc `test` và khớp `source.split`.
Nó chỉ-đọc với mô hình: `update_scales` của mô hình QAT bị tắt trong lúc đo rồi khôi phục (kể cả khi lỗi), và SHA-256
của toàn bộ `state_dict` được so trước/sau (`EvaluationMutatedModel` nếu khác), nên ảnh dev không vào observer nào (F-02). Trạng thái tìm thấy lúc vào được giữ lại và đặt lại khi phát hiện thay đổi, và cả khi phép đo hỏng giữa chừng, nên mô hình rời `evaluate` đúng như lúc vào (N-05, v8).
Báo cáo luôn có hai histogram nguồn nhãn (lớp chuẩn human/agent/publisher/synthetic/…
và chuỗi khai báo gốc), số mẫu và chỉ các con số tổng hợp (không có văn bản biển số).

| Tác vụ | Số đo |
|---|---|
| helmet | accuracy, precision/recall/F1 từng lớp, ma trận nhầm lẫn |
| ocr | tỉ lệ khớp chính xác, CER (Levenshtein cấp toàn tập) với quy tắc giải mã tham lam đã nghiệm thu |
| plate | sai số góc trung bình tính bằng pixel đầu vào (chỉ mẫu có giám sát góc; metric chọn checkpoint mặc định), độ chính xác đỉnh objectness (đúng ô, và trong vòng 1 ô vì ô lân cận không được giám sát), độ chính xác theo ô |
| coarse | precision/recall/F1 objectness tại ngưỡng nêu rõ (mặc định 0.5), sai số kích thước hộp theo pixel trên ô khớp |

`select_best_checkpoint(history, metric, mode, expected_data_manifest_sha256=...)` nằm ở `checkpoint.py`, chỉ chọn trên báo cáo
`dev` và ném `SelectionOnTestError` nếu bất kỳ báo cáo `test` nào có mặt. Chỉ giá trị hữu hạn được so sánh (NaN, ±inf bị bỏ qua;
tất cả không hữu hạn thì `SelectionError`), và khi tên manifest dev kỳ vọng được truyền vào (`Trainer` luôn truyền
`dev_source.manifest_sha256`) mọi báo cáo phải mang đúng `data_manifest_sha256` đó, nhãn "dev" một mình không đủ (F-07). Metric mặc định
cho mỗi tác vụ nằm trong `evaluate.PRIMARY_METRICS` (có thể dùng đường dẫn chấm, ví dụ
`entities.vehicle.box_w_mae_px`).

## 6. Định dạng checkpoint

Một file `torch.save` chỉ gồm tensor và kiểu Python thuần, nạp được bằng
`torch.load(path, weights_only=True)`; sidecar `<file>.sha256.json` ghi sha256 và kích thước.

| Khoá | Nội dung |
|---|---|
| `schema`, `graph_id`, `graph_sha256` | định danh đồ thị; nạp vào mô hình khác bị từ chối |
| `global_step`, `epoch`, `step_in_epoch` | vị trí (luôn ở ranh giới bước tối ưu) |
| `config`, `config_sha256` | cấu hình đầy đủ; hash gồm trường quyết định quỹ đạo, mô tả nguồn train/dev và chính sách augmentation |
| `data_manifest_sha256` | hash manifest tập train |
| `model_state`, `optimizer_state`, `scheduler_state` | trạng thái (scheduler `None` nếu không có warm-up) |
| `rng` | trạng thái RNG torch CPU, `random` và NumPy (khoá NumPy lưu dạng tensor) |
| `history` | `train` (từng bước), `dev` (báo cáo đánh giá), `masked_bce_channels`, `train_label_provenance`, `elapsed_seconds` (số giây cộng dồn đọc ngay trước khi ghi file khi có trần; không có trần thì giữ giá trị mang theo từ checkpoint đã resume, 0 với lần chạy mới) |

Ghi nguyên tử: file tạm cùng thư mục, fsync, rồi công bố bằng hard link (không bao giờ ghi đè);
sidecar ghi tương tự. Hash cấu hình hay hash manifest lệch thì `resume` bị từ chối ngay (`_read_resume`). Hash đồ thị và việc scheduler có hay không cũng được kiểm ở đó (`checkpoint.check_resume_compatibility`), TRƯỚC khi số giây đã lưu có thể làm `fit` dừng ngay: một checkpoint của đồ thị khác bị từ chối (`CheckpointIntegrityError`) dù số giây đã lưu đã chạm trần (Q-01, đã sửa ở v8; ở v5 … v7 nó được báo `stopped_time_cap` mà không khôi phục trọng số, một lỗ do chính sửa N-01 tạo ra). Số giây đã lưu được đọc ngay sau các kiểm đó và trước khi kiểm dữ liệu: nếu đã chạm trần mà còn việc thì `fit` dừng ngay `stopped_time_cap`, không đọc dữ liệu và không đi bước nào (mục 7). `restore_training_state` gọi lại cùng phép kiểm đó rồi mới khôi phục trạng thái.
Thứ tự dữ liệu và augmentation là hàm thuần của (seed, epoch, vị trí trong epoch) nên không
cần lưu trạng thái sampler.

## 7. Các guard của vòng lặp

- split test không bao giờ được lặp: `Trainer` ném `SplitError` trước khi chạm bất kỳ mẫu nào;
  `ScnnDataset` cũng không có vai trò test.
- **dữ liệu thật** là mọi nguồn có dataset mà kiểu (`type()`) KHÔNG kế thừa `SyntheticDataset` (`issubclass(type(dataset), SyntheticDataset)`, tính lại mỗi lần truy cập; không dùng `isinstance`, nên `__class__` giả hay
  `Mock(spec=…)` không qua được; thuộc tính `synthetic` tự khai bị bỏ qua và `TrainingSource.synthetic` chỉ-đọc, F-01, N-03). Một lớp con cố ý của `SyntheticDataset` bọc dữ liệu thật bị dừng ở lần truy cập đầu (`_load` từ chối bản ghi của nguồn tổng hợp mà `provenance` thiếu cờ `synthetic=True` của bộ sinh: `ProvenanceError`, v8) trừ khi nó tự giả cờ đó; gán lại `__class__` của một dataset thật, hay gán lại `source.dataset` sau khi `Trainer` duyệt nguồn, vẫn nằm ngoài guard (kỷ luật quy trình). Dữ liệu thật bị từ chối
  (`TrainingNotAuthorized`) trừ khi `approval_gates.training_authorized` đúng là literal JSON `true` (chuỗi `"false"`, số `1`,
  danh sách… đều bị từ chối, F-04) và trần bước là số nguyên dương. `max_steps` được tính là nhỏ nhất của
  `optimizer_steps_per_task_max` và `epochs_max × steps_per_epoch_max` (F-06), nên hạ bất kỳ trần nào trong config đều ràng buộc vòng lặp.
- **gắn với dữ liệu được duyệt (F-04):** nếu Chủ dự án điền `approved_split_manifest_sha256` / `approved_annotation_manifest_sha256`
  thì mỗi giá trị phải bằng ghim `splits` / `records` của config adapter đang dùng, và `approved_development_group_ids` (nếu điền; một danh sách dùng chung cho mọi tác vụ) phải chứa
  mọi group của nguồn dev và không chứa group nào của nguồn train; sai thì `TrainingNotAuthorized`. Trường để null thì không kiểm, và
  `TrainResult.authorisation` ghi rõ lần chạy có gắn với dữ liệu hay không (`bound_to_data`), số group đã duyệt (đếm group khác nhau), SHA-256 của đúng các byte `configs/model_training.json` đã mở cổng (`gate_config_sha256`) và SHA-256 mọi module của gói lúc dựng `Trainer` (`code_sha256`) (N-06).
- **vai và cặp train/dev (F-05):** dựng `TrainingSource` thật là kiểm ngay (chỉ metadata) mọi bản ghi có đúng vai của split
  (`internal_train` cho train, `internal_validation` cho dev); khác thì `SplitError`; và `graph_id` của mọi bản ghi phải là tác vụ của nguồn (khác thì `ValueError` ngay lúc dựng, N-07). Sau cờ, `Trainer` còn đòi train và dev cùng loại
  (cùng thật hoặc cùng tổng hợp), cùng một config adapter, không chung `sample_id` hay `group_id` (`check_real_pair`).
- **phạm vi pilot trên dữ liệu thật (F-06, F-02):** chỉ `DevGraphModel` FP32 (đúng kiểu; mô hình QAT bị `PilotScopeError` tới khi QAT
  được cấp phép, DEC-10), `batch_size` không quá `pilot.tasks[task].batch_size` của config, không tích lũy gradient
  (`accumulation_steps == 1`).
- **cái đã được duyệt được nhớ (v8):** các cổng của `Trainer.__init__` nhớ theo DANH TÍNH mô hình, hai nguồn và cấu hình đã xét; `fit()` ném `AdmissionChanged` nếu một trong bốn đã bị thay bằng đối tượng khác sau đó (một thuộc tính bị gán lại bên trong một nguồn không được nhận ra: kỷ luật quy trình).
- nhãn `machine_draft` bị từ chối; với `allow_machine_draft_for_loader_check=True` batch trả về
  `supervision=None` (chỉ kiểm tra đọc ảnh) và `Trainer`/`evaluate` không nhận nguồn kiểu đó.
- nguồn nhãn không xác định được thì bị từ chối. Bản ghi adapter rc3 khai báo `label_source`
  tường minh trong `annotation.provenance` (loader đưa dict đó vào `item.provenance["annotation"]`);
  `label_source` ở đầu `provenance` cũng được hiểu. Chuỗi được chấp nhận và lớp chuẩn:
  `publisher → publisher`, `agent_unreviewed → agent`, `human_unreviewed → human`,
  `human_legacy_not_rereviewed → human`, cộng với `human`, `agent`, `synthetic`,
  `mechanical_projection`, `machine_draft`. Chuỗi gốc được giữ trong `Batch.label_source_detail`
  vì “unreviewed” quan trọng với báo cáo: `evaluate` trả hai histogram (`label_provenance` theo
  lớp chuẩn, `label_provenance_detail` theo chuỗi gốc) và `TrainResult.train_label_provenance` là
  histogram trên mẫu kiểm của tập train. Chuỗi lạ, giá trị không phải chuỗi và hai khai báo khác
  nhau đều bị từ chối; `machine_draft` ở bất kỳ chỗ nào thắng mọi khai báo khác (kể cả khi `method`
  là `source_existing`). Chỉ khi bản ghi không khai báo `label_source` nào mới suy ra từ
  `annotation.method` (`agent_manual_through_UI → agent`, `source_existing → publisher`,
  `mechanical_projection → mechanical_projection`, chi tiết ghi `method:<tên>`); đó là phương án
  dự phòng, không phải đường chính.
- loss/gradient/tham số không hữu hạn: dừng, ghi `status="stopped_non_finite"` và lý do, không
  áp dụng bước lỗi, không bỏ qua im lặng.
- **trần thời gian** `max_seconds` (hợp đồng pilot, Q13): kiểm sau mỗi bước tối ưu bằng đồng hồ
  `loop._now` (thay được trong test). Khi chạm trần mà còn việc, vòng lặp đánh giá DEV một lần,
  ghi một checkpoint rồi dừng với `status="stopped_time_cap"` (lần đánh giá cuối nằm ngoài trần,
  tối đa một lượt DEV; không đánh giá lần hai nếu bước đó vừa đánh giá). Trần chạm đúng ở bước cuối
  không biến một lần chạy đã xong thành bị dừng. Đồng hồ **cộng dồn qua resume** (F-06, chính xác từ v5 theo N-01): khi có trần, mỗi
checkpoint lưu số giây cộng dồn đọc ngay trước khi ghi file (`history.elapsed_seconds`), tức sau lượt DEV của chính lần đánh giá đó, nên chỉ lệch đúng
thời gian ghi file (v4 lưu số đọc ở lần kiểm trần trước, lệch một bước cộng một lượt DEV). Quyết định dừng vì trần dùng đúng giá trị được lưu, nên checkpoint cuối
của một lần dừng-trần luôn chứa ≥ trần. `fit(resume_from=…)` tiếp tục từ số đã lưu; nếu số đó đã ≥ trần mà còn việc thì dừng ngay `stopped_time_cap`, trước khi đọc dữ liệu
hay đi bước nào. Trên dữ liệu thật checkpoint thiếu `elapsed_seconds` bị từ chối (`CheckpointIntegrityError`); lần chạy tổng hợp không trần và không resume lưu 0 (checkpoint giữ
nguyên từng byte), resume không đặt trần lưu lại giá trị mang theo, và checkpoint cũ không có khoá này bắt đầu từ 0. Trần không phải ngắt cứng: mỗi lần chạy quá trần tối đa một bước tối ưu cộng một lượt DEV (cả hai bị chặn
bởi batch pilot), cộng lượt kiểm kê nhãn train (`audit`, tối đa `audit_max_items` = 512 ảnh) mà một lần resume dưới trần (và lần đánh giá đầu của lần chạy mới) làm trước bước đầu (lần đọc thứ tư đo vượt 8,5 s so với cận 6,0 s của bước cộng DEV; từ v8 docstring đầu `loop.py` ghi lượt kiểm kê này và `test_training_followup` ghim độ vượt bằng đồng hồ giả), và độ vượt này không cộng dồn qua các lần resume. Đồng hồ chỉ đếm tới checkpoint gần nhất: thời gian của phần chạy bị gián đoạn sau checkpoint đó và
thời gian dừng giữa hai lần chạy không được tính.
  Đã đo (đồng hồ thật): trần 2 s dừng sau 29 bước ở 2,13 s (`infra_evidence/stop_conditions_check_v8.json`; v5 đo 26 bước ở 2,11 s: số bước phụ thuộc tốc độ máy lúc đo).
- **tiêu chí phân kỳ** `divergence_factor` (hợp đồng pilot, Q13; hàm `divergence_check`, tính chỉ từ lịch sử
  nên resume không cần trạng thái riêng): baseline = trung bình loss train của `divergence_baseline_steps`
  (mặc định 10) bước đầu có phần tử giám sát; một cửa sổ = các bước giữa hai lần đánh giá DEV liên tiếp, giá trị
  = trung bình loss train của các bước có giám sát; phân kỳ khi `divergence_evaluations` (mặc định 3) cửa sổ
  cuối liên tiếp ĐỀU vượt `factor` lần baseline (so sánh chặt: đúng bằng ngưỡng chưa là phân kỳ). Một cửa sổ
  thấp hơn ngưỡng đặt lại chuỗi (dao động ngắn không phải phân kỳ); cửa sổ không có bước dùng được bị bỏ qua;
  baseline không dương thì tắt kiểm tra và ghi `disabled_baseline_not_positive`. Kiểm sau mỗi lần đánh giá DEV
  (kể cả lần cuối ở `max_steps`) và dừng với `status="stopped_diverged"` sau khi đã ghi checkpoint của lần đánh giá đó.
  Định nghĩa "loss" là loss train (vòng lặp không tính loss dev); đây là cách làm rõ của phiên cho câu đã chốt
  ở Q13, ghi trong hợp đồng pilot.
- **dữ liệu thật phải khai báo điều kiện dừng:** `max_seconds` và `divergence_factor` bắt buộc
  (`StopConditionsError` nếu thiếu), và không được lỏng hơn hợp đồng: `PILOT_MAX_SECONDS = 1800`,
  `PILOT_DIVERGENCE_FACTOR = 10`, `PILOT_DIVERGENCE_EVALUATIONS = 3` (được dừng sớm hơn, không muộn hơn). Hai tham số định nghĩa
  cửa sổ của tiêu chí cũng bị ghim (F-03): `divergence_baseline_steps == PILOT_DIVERGENCE_BASELINE_STEPS = 10` và
  `eval_every <= PILOT_EVAL_EVERY_MAX = 16`, vì giá trị khác sẽ làm yếu hoặc tắt tiêu chí. Kiểm tra
  này đến sau cờ cấp phép (`TrainingNotAuthorized` vẫn đến trước). Với hai model pilot, trần tổng 3.600 s
  là tổng hai trần 1.800 s (`pilot/run_pilot.py` của work item cưỡng chế ngân sách chung: trần mỗi task = min(1.800, 3.600 − đã dùng)). Cả bốn trường (`max_seconds`, `divergence_factor`,
  `divergence_baseline_steps`, `divergence_evaluations`) không đổi quỹ đạo huấn luyện nên không nằm trong `identity()` và
  resume được phép đổi chúng (trên dữ liệu thật vẫn bị ghim như trên).
- nhóm micro-batch không có phần tử giám sát nào: không bước tối ưu (tránh weight decay không
  có tín hiệu), được đếm trong `steps_without_supervision`.

## 8. Chạy

```
cd /Users/m1/Documents/EyeInTheSky_Next
.venv/bin/python -B -m unittest tests.training.test_training_augment -v
.venv/bin/python -B -m unittest tests.training.test_training_data -v
.venv/bin/python -B -m unittest tests.training.test_training_losses -v
.venv/bin/python -B -m unittest tests.training.test_training_evaluate -v
.venv/bin/python -B -m unittest tests.training.test_training_loop -v
.venv/bin/python -B -m unittest tests.training.test_training_stops -v
.venv/bin/python -B -m unittest tests.training.test_training_hardening -v
.venv/bin/python -B -m unittest tests.training.test_training_delta -v
.venv/bin/python -B -m unittest tests.training.test_training_followup -v
.venv/bin/python -B -m unittest tests.training.test_training_reader_regressions -v
.venv/bin/python -B -m unittest tests.training.test_training_reader_residual_attestation tests.training.test_training_reader_residual_evaluate tests.training.test_training_reader_residual_admission -v
.venv/bin/python -B -m software.training.smoke --out <THƯ_MỤC_MỚI_NGOÀI_REPO>
```

Thư mục `--out` phải chưa tồn tại và nằm ngoài repo. Test của `data`/`loop` dùng fixture PNG
tí hon ghi vào thư mục tạm (`tests/software/test_scnn_dataset.py::Fixture`), không đọc dữ liệu
trong repo.

## 9. Điều KHÔNG được khẳng định

- Không có huấn luyện sản phẩm, trọng số sản phẩm, chỉ số chất lượng, F1 hay độ chính xác trên
  dữ liệu thật. Mọi số liệu trong smoke là trên dữ liệu tổng hợp và chỉ chứng tỏ vòng lặp chạy.
- Không nói gì về tính đúng của nhãn thật, độ phủ dữ liệu, tính độc lập của dev, hay sẵn sàng
  của bộ dữ liệu; không lật cờ nào.
- Tái lập bit-by-bit chỉ được đo trên CPU, trong cùng môi trường torch 2.8.0: resume cho trọng số
  cuối trùng từng bit với lần chạy liền mạch; hash trọng số cuối của lần chạy 6 bước trùng giữa
  1, 2 và 8 luồng và giữa các tiến trình. Không có phát biểu cho thiết bị khác.
- Đường MPS (`device="mps"`/`"auto"`) chỉ được chạy thử 2 bước mỗi tác vụ ngoài bộ test (cả bốn tác vụ
  chạy được; loss CTC của OCR được tính trên CPU vì `aten::_ctc_loss` chưa có kernel MPS). Không có test,
  chưa đo resume hay tính tái lập trên MPS; các test chạy trên CPU.
- Chỉ mới kiểm với `DevGraphModel` FP32; mô hình QAT chỉ chạy qua `Trainer` trên dữ liệu tổng hợp (trên dữ liệu thật bị từ chối).
- Guard nằm ở `TrainingSource` và `Trainer`. Một vòng lặp tự viết gọi thẳng `ScnnDataset` không đi qua chúng; đó là kỷ luật quy
  trình (điều kiện C3 của các lần đọc độc lập), chưa phải bất biến của mã; runner của Chủ dự án (`pilot/run_pilot.py`) đi qua `Trainer`. Một lớp con cố ý của `SyntheticDataset` bọc dữ liệu thật chỉ còn qua mặt được khi nó tự giả cờ `synthetic=True` của bộ sinh trong provenance (N-03; từ v8 `_load` kiểm cờ đó).
- Lần chạy pilot đọc ảnh dưới `data/annotation_workspace` (F-09): ai được chạy là quyết định của Chủ dự án, không phải của mã.
- Augmentation: bằng chứng là lập luận cộng với kiểm chứng trên dữ liệu tổng hợp, chưa có ảnh thật.
- Số đo precision/F1 coarse chỉ có ý nghĩa khi có ô âm được cấp phép; với giám sát chỉ có dương
  thì chỉ recall và sai số hộp là quan sát được.
