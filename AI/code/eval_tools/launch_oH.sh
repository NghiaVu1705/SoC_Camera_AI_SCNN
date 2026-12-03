#!/bin/bash
# Opening H (rc3 + public_all_v6): OCR with a re-drawn head. The r2b backbone carries the green D/F glyph (linear probe
# 0.98-0.99) but its head emits plate position 1 at frames 6-9 (the separator dot, probe 0.58-0.72) and position 0 at
# frame 0, i.e. from the priors; context_1x5 and ctc_head are re-drawn (runs/ocr_init_headreset) so the alignment is
# learnt again on top of the kept features:
#  ocr_hr_bal  green x10 and F plates x7 (the D/F slot about half and half), MPS;
#  ocr_hr_nat  green x3, natural D/F ratio, CPU (4 threads).
T=/Users/m1/Documents/EITS-train-public-20261101
until grep -q "^finish:" $T/runs/openingG.log; do sleep 10; done
until /usr/bin/python3 -I -B $T/_tools/gate_public.py state >/dev/null && [ ! -d $T/_tools/gate.lock ]; do sleep 5; done
cd /Users/m1/Documents/EyeInTheSky_Next
.venv/bin/python -B - <<'PY'
import torch
from pathlib import Path
from software.training.checkpoint import load_checkpoint
for run in ("ocr_bal", "helmet_r6"):
    d = Path("/Users/m1/Documents/EITS-train-public-20261101/runs") / run
    ck = sorted((d / "checkpoints").glob("step_*.pt"))[-1]
    out = d / "last_model_state_DEV_ONLY.pt"
    if not out.exists():
        torch.save(load_checkpoint(ck)["model_state"], out)
    print(run, "last state from", ck.name)
PY
V6=/Users/m1/Documents/EITS-public-datasets/_built/public_all_v6
INIT=$T/runs/ocr_init_headreset/state_DEV_ONLY.pt
COMMON="--data rc3 --data public:$V6 --no-rc3-rows --init $INIT --ocr-corner-jitter 0.06 --lr 5e-4 --warmup 100 --dev-limit 64"
exec caffeinate -i $T/_tools/run_gate.sh 200000 \
 "ocr_hr_bal|ocr_line32x160|$COMMON --dataset-repeat ccpd_green=10 --ocr-char-repeat F=7 --device mps" \
 "ocr_hr_nat|ocr_line32x160|$COMMON --dataset-repeat ccpd_green=3 --device cpu --threads 4"
