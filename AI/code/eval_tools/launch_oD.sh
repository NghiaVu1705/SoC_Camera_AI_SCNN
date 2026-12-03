#!/bin/bash
# Opening D (rc3 + public_all_v4 = v3 + CCPD2019 OCR/plate records; coarse records and roles identical to v3):
#  coarse_r7b   anneal of coarse_r7 (last) at lr 5e-5, same recipe;
#  coarse_cap2b anneal of the 512-image feasibility probe at lr 5e-5;
#  ocr_v4a      OCR on CCPD2019 + CCPD-Green (green x3; plates with F x3: the r2b reader never outputs the green
#               'F' after the city letter, 12 % of plates, although a small CNN probe separates D/F at 99 %), from
#               ocr_ccpd_r2b best, on the CPU (4 threads) so the MPS device stays with the coarse runs.
T=/Users/m1/Documents/EITS-train-public-20261101
until grep -q "^finish:" $T/runs/openingC.log; do sleep 10; done
until /usr/bin/python3 -I -B $T/_tools/gate_public.py state >/dev/null && [ ! -d $T/_tools/gate.lock ]; do sleep 5; done
cd /Users/m1/Documents/EyeInTheSky_Next
.venv/bin/python -B - <<'PY'
import torch
from pathlib import Path
from software.training.checkpoint import load_checkpoint
for run in ("coarse_r7", "coarse_cap2a"):
    d = Path("/Users/m1/Documents/EITS-train-public-20261101/runs") / run
    ck = sorted((d / "checkpoints").glob("step_*.pt"))[-1]
    out = d / "last_model_state_DEV_ONLY.pt"
    if not out.exists():
        torch.save(load_checkpoint(ck)["model_state"], out)
    print(run, "last state from", ck.name)
PY
V4=/Users/m1/Documents/EITS-public-datasets/_built/public_all_v4
COMMON="--data rc3 --data public:$V4 --no-rc3-rows --cache-dir /Users/m1/Documents/EITS-public-datasets/_cache/coarse_v1 --coarse-positive-cells central --coarse-central-radius 1 --coarse-max-box vehicle=256,rider=224,head=96 --warmup 50 --dev-limit 8 --sequence-frames 1 --negative-ratio 16 --regression-weight 0.1 --device mps"
exec caffeinate -i $T/_tools/run_gate.sh 200000 \
 "coarse_r7b|perception_coarse|$COMMON --init $T/runs/coarse_r7/last_model_state_DEV_ONLY.pt --lr 5e-5" \
 "coarse_cap2b|perception_coarse|$COMMON --init $T/runs/coarse_cap2a/last_model_state_DEV_ONLY.pt --train-limit 512 --lr 5e-5" \
 "ocr_v4a|ocr_line32x160|--data rc3 --data public:$V4 --no-rc3-rows --init $T/runs/ocr_ccpd_r2b/best_model_state_DEV_ONLY.pt --dataset-repeat ccpd_green=3 --ocr-char-repeat F=3 --ocr-corner-jitter 0.06 --lr 3e-4 --warmup 50 --dev-limit 64 --device cpu --threads 4"
