#!/bin/bash
# Opening I (rc3 + public_all_v6): continuation of the head-reset OCR line.
#  ocr_i1  from ocr_hr_bal (last), green x6, plates with F x2, plates whose city letter is not A x4 (the head emits the
#          city letter at frame 0 from the 98 % 'A' prior: B->A and C->A are now the largest error), lr 2.5e-4, MPS;
#  ocr_i2  from ocr_hr_nat (last), green x3, natural ratios, lr 2.5e-4, CPU (4 threads).
T=/Users/m1/Documents/EITS-train-public-20261101
until grep -q "^finish:" $T/runs/openingH.log; do sleep 10; done
until /usr/bin/python3 -I -B $T/_tools/gate_public.py state >/dev/null && [ ! -d $T/_tools/gate.lock ]; do sleep 5; done
cd /Users/m1/Documents/EyeInTheSky_Next
.venv/bin/python -B - <<'PY'
import torch
from pathlib import Path
from software.training.checkpoint import load_checkpoint
for run in ("ocr_hr_bal", "ocr_hr_nat"):
    d = Path("/Users/m1/Documents/EITS-train-public-20261101/runs") / run
    ck = sorted((d / "checkpoints").glob("step_*.pt"))[-1]
    out = d / "last_model_state_DEV_ONLY.pt"
    if not out.exists():
        torch.save(load_checkpoint(ck)["model_state"], out)
    print(run, "last state from", ck.name)
PY
V6=/Users/m1/Documents/EITS-public-datasets/_built/public_all_v6
COMMON="--data rc3 --data public:$V6 --no-rc3-rows --ocr-corner-jitter 0.06 --lr 2.5e-4 --warmup 50 --dev-limit 64"
exec caffeinate -i $T/_tools/run_gate.sh 200000 \
 "ocr_i1|ocr_line32x160|$COMMON --init $T/runs/ocr_hr_bal/last_model_state_DEV_ONLY.pt --dataset-repeat ccpd_green=6 --ocr-char-repeat F=2,0:B=4,0:C=4,0:D=4,0:E=4,0:F=4,0:G=4,0:H=4,0:J=4,0:K=4,0:L=4,0:M=4,0:N=4,0:P=4,0:Q=4,0:R=4,0:S=4,0:T=4,0:U=4,0:V=4,0:X=4,0:Y=4,0:Z=4 --device mps" \
 "ocr_i2|ocr_line32x160|$COMMON --init $T/runs/ocr_hr_nat/last_model_state_DEV_ONLY.pt --dataset-repeat ccpd_green=3 --device cpu --threads 4"
