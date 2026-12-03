#!/bin/bash
# Opening 2 (rc3 + public_all_v2): helmet_r2, ocr_rc3_r1 (corner jitter), coarse_r3 and plate_r3 (inside-cell corners);
# coarse and plate read no rc3 rows. Starts after opening 1 has finished and the gate is closed.
T=/Users/m1/Documents/EITS-train-public-20261101
while ! grep -q "^finish:" $T/runs/opening1.log; do sleep 10; done
until /usr/bin/python3 -I -B $T/_tools/gate_public.py state >/dev/null && [ ! -d $T/_tools/gate.lock ]; do sleep 5; done
for f in ocr_ccpd_r1 coarse_r2 plate_r2; do [ -f $T/runs/$f/best_model_state_DEV_ONLY.pt ] || { echo "$f best state missing"; exit 2; }; done
cd /Users/m1/Documents/EyeInTheSky_Next
exec caffeinate -i $T/_tools/run_gate.sh 60000 \
 "helmet_r2|helmet_roi96|--data rc3 --data public:/Users/m1/Documents/EITS-public-datasets/_built/public_all_v2 --init $T/runs/helmet_r1/best_model_state_DEV_ONLY.pt --lr 2e-4 --warmup 100 --dev-limit 256 --device mps" \
 "ocr_rc3_r1|ocr_line32x160|--data rc3 --data public:/Users/m1/Documents/EITS-public-datasets/_built/public_all_v2 --init $T/runs/ocr_ccpd_r1/best_model_state_DEV_ONLY.pt --train-limit 1500 --dev-limit 0 --ocr-corner-jitter 0.04 --lr 3e-4 --warmup 100 --device mps" \
 "coarse_r3|perception_coarse|--data rc3 --data public:/Users/m1/Documents/EITS-public-datasets/_built/public_all_v2 --no-rc3-rows --init $T/runs/coarse_r2/best_model_state_DEV_ONLY.pt --cache-dir /Users/m1/Documents/EITS-public-datasets/_cache/coarse_v1 --lr 5e-4 --warmup 200 --dev-limit 64 --sequence-frames 1 --negative-ratio 32 --regression-weight 0.05 --device mps" \
 "plate_r3|plate_roi128x192|--data rc3 --data public:/Users/m1/Documents/EITS-public-datasets/_built/public_all_v2 --no-rc3-rows --init $T/runs/plate_r2/best_model_state_DEV_ONLY.pt --plate-regression-cells inside --lr 3e-4 --warmup 100 --dev-limit 256 --negative-ratio 16 --device mps"
