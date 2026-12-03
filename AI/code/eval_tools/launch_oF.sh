#!/bin/bash
# Opening F (rc3 + public_all_v6 = v5 with CCPD2019 OCR quads narrower than 1.5:1 dropped; CCPD-Green and helmet
# records unchanged):
#  ocr_scratch  the OCR graph from its initial weights (no --init): the r2b line never learns the green 'F' after the
#               city letter even with F plates x3 (it flips between always-D and random D/F), lr 1e-3, MPS;
#  helmet_r5    continuation of helmet_r4 (last) at lr 1e-4, MPS;
#  ocr_v4c      continuation of ocr_v4b (last) at lr 1e-4, CPU (4 threads).
T=/Users/m1/Documents/EITS-train-public-20261101
until grep -q "^finish:" $T/runs/openingE.log; do sleep 10; done
until /usr/bin/python3 -I -B $T/_tools/gate_public.py state >/dev/null && [ ! -d $T/_tools/gate.lock ]; do sleep 5; done
cd /Users/m1/Documents/EyeInTheSky_Next
.venv/bin/python -B - <<'PY'
import torch
from pathlib import Path
from software.training.checkpoint import load_checkpoint
for run in ("helmet_r4", "ocr_v4b"):
    d = Path("/Users/m1/Documents/EITS-train-public-20261101/runs") / run
    ck = sorted((d / "checkpoints").glob("step_*.pt"))[-1]
    out = d / "last_model_state_DEV_ONLY.pt"
    if not out.exists():
        torch.save(load_checkpoint(ck)["model_state"], out)
    print(run, "last state from", ck.name)
PY
V6=/Users/m1/Documents/EITS-public-datasets/_built/public_all_v6
OCR="--data rc3 --data public:$V6 --no-rc3-rows --dataset-repeat ccpd_green=3 --ocr-char-repeat F=3 --ocr-corner-jitter 0.06 --dev-limit 64"
exec caffeinate -i $T/_tools/run_gate.sh 200000 \
 "ocr_scratch|ocr_line32x160|$OCR --lr 1e-3 --warmup 200 --device mps" \
 "helmet_r5|helmet_roi96|--data rc3 --data public:$V6 --init $T/runs/helmet_r4/last_model_state_DEV_ONLY.pt --lr 1e-4 --warmup 50 --dev-limit 128 --device mps" \
 "ocr_v4c|ocr_line32x160|$OCR --init $T/runs/ocr_v4b/last_model_state_DEV_ONLY.pt --lr 1e-4 --warmup 50 --device cpu --threads 4"
