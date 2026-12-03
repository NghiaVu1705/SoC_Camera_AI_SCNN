#!/bin/bash
# Opening G (rc3 + public_all_v6):
#  ocr_bal    from ocr_ccpd_r2b best; green x10 and plates with F x7, so the green slot after the city letter is about
#             half D, half F: the r2b features do not separate D from F (linear probe on its own features: balanced
#             accuracy 0.61-0.64, while a small CNN on the same pixels reaches 0.99), so the prior must stop paying; MPS;
#  helmet_r6  from helmet_r2 best with the extra crops but the HF folders served x4 / x2 (helmet_r4 lost HF dev accuracy
#             as the no_helmet share rose from ~24 % to ~45 %); MPS.
T=/Users/m1/Documents/EITS-train-public-20261101
until grep -q "^finish:" $T/runs/openingF.log; do sleep 10; done
until /usr/bin/python3 -I -B $T/_tools/gate_public.py state >/dev/null && [ ! -d $T/_tools/gate.lock ]; do sleep 5; done
cd /Users/m1/Documents/EyeInTheSky_Next
.venv/bin/python -B - <<'PY'
import torch
from pathlib import Path
from software.training.checkpoint import load_checkpoint
for run in ("ocr_scratch", "helmet_r5", "ocr_v4c"):
    d = Path("/Users/m1/Documents/EITS-train-public-20261101/runs") / run
    ck = sorted((d / "checkpoints").glob("step_*.pt"))[-1]
    out = d / "last_model_state_DEV_ONLY.pt"
    if not out.exists():
        torch.save(load_checkpoint(ck)["model_state"], out)
    print(run, "last state from", ck.name)
PY
V6=/Users/m1/Documents/EITS-public-datasets/_built/public_all_v6
exec caffeinate -i $T/_tools/run_gate.sh 200000 \
 "ocr_bal|ocr_line32x160|--data rc3 --data public:$V6 --no-rc3-rows --init $T/runs/ocr_ccpd_r2b/best_model_state_DEV_ONLY.pt --dataset-repeat ccpd_green=10 --ocr-char-repeat F=7 --ocr-corner-jitter 0.06 --lr 3e-4 --warmup 50 --dev-limit 64 --device mps" \
 "helmet_r6|helmet_roi96|--data rc3 --data public:$V6 --init $T/runs/helmet_r2/best_model_state_DEV_ONLY.pt --dataset-repeat hf_alirahman08_helmet=4,hf_alirahman08_helmet_license_plate=2 --lr 1e-4 --warmup 50 --dev-limit 128 --device mps"
