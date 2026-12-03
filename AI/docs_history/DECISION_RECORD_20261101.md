# Decision record — public-dataset training round, 01/11/2026

Written by the Claude Code session at the owner's request. It quotes the owner's chat message and lists the terms of
the runs; it adds no authority of its own. Revised 01/11 15:05 after the code review (findings G-04, G-05).

## Owner's request (verbatim, chat, 01/11/2026)

> "Tìm dataset phù hợp cho cả 2 model trên internet, dùng sub agent bằng haiku 5.5 để tối ưu chi phí, sau đó download về
> phục vụ training, sau đó dùng tệp hiện chưa gán nhãn để test. Tối ưu luôn cho 2 model đã train, yêu cầu sau phiên này có
> đủ 4 model đạt yêu cầu. Và demo trên 1 đoạn video thực tế, rõ khả năng nhận diện và theo dấu"

Earlier owner words that this round relies on (28/10/2026, quoted in OWNER_DECISION_RECORD_20261028.md of the work item):
"Ok duyệt fit helmet+OCR, và hãy loại bỏ tất cả các ràng buộc cần quyền của tôi, uỷ quyền toàn bộ cho bạn".

## Terms of the runs

- Data: public datasets downloaded without account or click-through terms (LEDGER.json in
  ~/Documents/EITS-public-datasets): DhakaAI (CC0 1.0), HELMET Myanmar (CC BY 4.0), CCPD (MIT), Hugging Face
  alirahman08/motorcycle-detection-dataset folders helmet/ (CC BY 4.0) and helmet_license_plate/ (MIT); plus the
  project's admitted rc3 adapter for helmet and OCR (as in the 26/10 and 28/10 runs; the runner reads images by exact
  path, including under data/annotation_workspace; no session reads, lists or views them).
- Gate: configs/model_training.json is opened only while runs train (training_authorized true, the two approved pins set
  to the pins of the runs' data, step caps) and restored from HEAD by the shell trap of the invocation that opened it
  (`_tools/run_gate.sh`, lock directory, closed state verified; the first runs used `_tools/run_public.sh` with
  `git checkout`).
- Limits enforced by the code: FP32 DevGraphModel only, at most 1,800 s per run (per fit; the code keeps no total per
  model), DEV evaluation at least every 16 steps, divergence stop, pilot batch sizes.
- Facts recorded per run in runs/<label>/summary.json: data pins, argv, init weights path and SHA-256 (runs started from
  an earlier run's weights say so there), data parameters (negative subsampling, subsets), code SHA-256. The seconds of
  each run are in its summary; the report adds them up per model.
- Target policies for public data only, declared in the records and in software/public_data: coverage per record as a
  builder assumption (`builder_assumed_exhaustive` / `exhaustive` / `partial` / `outside_vehicle_context`),
  `collision_keep_larger`, CCPD vehicle ROI synthesised around the plate, CCPD corners in semantic TL,TR,BR,BL order,
  negative subsampling on the train role when a run says so.
- Not done: no pseudo-labelling or auto-labelling of project files; IMG_4150 not used; nothing uploaded or sent; no
  weights released (`product_weights: false`); no gate declared passed.
- Unlabelled project media used only for running the trained models (proxy statistics and the demo video for the team),
  never for training or selection.
