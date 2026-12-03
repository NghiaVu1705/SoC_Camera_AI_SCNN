#!/bin/bash
# Opening 2 (rc3 + public_all_v1): helmet_r2 + ocr_rc3_r1, after opening 1 has finished and the gate is closed.
T=/Users/m1/Documents/EITS-train-public-20261101
while ! grep -q "^finish:" $T/runs/opening1.log; do sleep 10; done
until /usr/bin/python3 -I -B $T/_tools/gate_public.py state >/dev/null && [ ! -d $T/_tools/gate.lock ]; do sleep 5; done
[ -f $T/runs/ocr_ccpd_r1/best_model_state_DEV_ONLY.pt ] || { echo "ocr_ccpd_r1 best state missing"; exit 2; }
cd /Users/m1/Documents/EyeInTheSky_Next
exec caffeinate -i $T/_tools/run_gate.sh 60000 \
 "helmet_r2|helmet_roi96|--data rc3 --data public:/Users/m1/Documents/EITS-public-datasets/_built/public_all_v1 --init $T/runs/helmet_r1/best_model_state_DEV_ONLY.pt --lr 2e-4 --warmup 100 --dev-limit 256 --device mps" \
 "ocr_rc3_r1|ocr_line32x160|--data rc3 --data public:/Users/m1/Documents/EITS-public-datasets/_built/public_all_v1 --init $T/runs/ocr_ccpd_r1/best_model_state_DEV_ONLY.pt --train-limit 1500 --dev-limit 0 --lr 3e-4 --warmup 100 --device mps"
