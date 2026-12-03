# Decision record — tracking fix and model continuation, 02/11/2026

Written by the Claude Code session. It quotes the owner's chat message and lists the terms of the work; it adds no
authority of its own. The terms of DECISION_RECORD_20261101.md (data rules, gate practice, code limits, what is not
done) continue unchanged; this file records only what is new.

## Owner's request (verbatim, chat, 01/11/2026 evening)

> "Bản demo cho thấy khả năng bám vết còn rất hỗn loạn, do model hay software? chưa hiển thị số phương tiện của từng
> loạn phương tiện đã được model xác định được trên demo. Hãy fix nó cùng với việc tiến hành fix model chưa đạt.Chỉ dừng
> lại khi đạt chuẩn"

## Standards

- Coarse, helmet, OCR, plate: the targets set on 01/11 at 15:45 (round report, section 2), unchanged. They are measured
  on the same held-out sets as on 01/11: coarse on the public test of `_built/public_all_v2` (COCO 2017 + DhakaAI,
  11,547 exhaustive vehicle boxes, no size cap), OCR on the CCPD-Green public test (1,126 plates), helmet on the HF
  public test (312 crops) and the rc3 dev (360), plate on the CCPD-Green public test. Records added later (v3: HELMET
  frames; v4: CCPD2019) do not enter these measurements.
- Tracking (new, set 02/11 before any final measurement): on the HELMET test clips 34-39 (10 fps, motorcycles of at
  least 58 px height, the smallest annotated box), MOTA >= 0.50 and identity switches per ground-truth track <= 1.0,
  with the project evaluator (greedy IoU 0.5; MOTA derived as 1 - (FN + FP + IDSW) / GT; not official IDF1/HOTA).
  VNTraffic (Zenodo 18195750, Vietnam, 30 fps, every vehicle boxed down to 25 px, no class) frames 250-500 are reported
  without a threshold: an out-of-distribution check of the same pipeline. Pipeline parameters are tuned only on HELMET
  dev clips 31-32 and VNTraffic frames 0-249.
- Counting on the demo: every confirmed track is counted once, under the class of its moto-probability vote at the
  moment it is first shown; the panel shows the tracks visible now and the running totals per class.

## Terms added on 02/11

- New data: CCPD2019 (MIT; original archive from a Hugging Face mirror, SHA-256 e4fd23c9...; OCR records crop the
  province glyph at 14 % of the rectified plate, measured on the column edge profile of 600 plates), MIO-TCD
  localization (CC BY-NC-SA 4.0; downloaded, builder written, not used so far), VNTraffic (CC BY 4.0; evaluation only,
  never trained on). LEDGER.json rewritten with the three entries (the previous ledger kept as LEDGER_20261101.json).
- `_built/public_all_v4` = v3 + CCPD2019 OCR/plate records; the coarse and helmet records and roles are identical to v3.
- Training-speed choice: the in-loop DEV pass of coarse runs uses 8 items (`--dev-limit 8`; the 64-item pass cost about
  three times the training compute). Checkpoints are still written at every evaluation; selection uses the decision
  suite (`_tools/eval_coarse.sh`: 600 dev images, HELMET dev clips, VNTraffic frames 0-249), never a test set.
- The trainer has warm-up and a constant learning rate only; annealing is done by chaining runs (each run starts from
  the previous run's last weights at a lower rate; the init path and SHA-256 are in each summary).
- Feasibility probe: `coarse_cap2a/b` train on 512 train images and are measured on those same images. If the graph
  cannot reach the coarse target on its own training images, the target is out of reach for the frozen architecture;
  that would be reported with the evidence and an architecture proposal, not acted on.
- OCR may train on the CPU (`--threads`) so the MPS device stays with coarse; no effect on the model or its identity.

## Additions during the work (02/11, 02:00–06:00)

- Diagnostic probes: small classifiers (a 3-layer CNN on OCR pixels; linear probes on the OCR graph's own feature maps)
  were fitted outside the trainer, only to test whether labels and features carry the green D/F and city-letter
  information. They are not project models, were not saved and feed nothing.
- OCR head reset: `context_1x5` and `ctc_head` of the OCR graph re-drawn with the graph's own initialiser
  (`runs/ocr_init_headreset*`, source and SHA-256 recorded next to each file); same graph, same loss, same trainer.
- `--ocr-char-repeat` (train role; 'C' anywhere or 'position:C') and the CCPD2019 OCR aspect filter (rectified quad at
  least 1.5:1; CCPD-Green untouched) added to software/public_data with tests.
- Extra helmet data (shravya11 bike-helmet, DeBoniz helmet; CC BY 4.0) built with a leakage guard against the target
  set (groups within 11 dHash bits of any alirahman08 image or its mirror dropped whole). Selection on the HF dev kept
  helmet_r2; the HF public test was measured once at the end. One earlier look at HF test numbers happened through the
  calibration script's built-in check on helmet_r4 (no selection used it).
- Demo counting gate `count_min_seconds = 0.85` chosen on VNTraffic frames 0-249 (count vs ground-truth vehicles),
  reported on frames 250-500.
- Coarse training stopped after the feasibility probe; the reasons and options are in DE_XUAT_KIEN_TRUC_COARSE_20261102.md.
- Gate openings for this request: A-J (10), each at most 1,800 s per run; the config was restored to the closed sha
  4d54095ceedd7de9362af0c8 after each and checked after the last.
