#!/bin/bash
# Opening 3 (rc3 + public_all_v2, no rc3 rows): coarse_r4 (central positives) + ocr_ccpd_r2 (CCPD, corner jitter).
T=/Users/m1/Documents/EITS-train-public-20261101
while ! grep -q "^finish:" $T/runs/opening2.log; do sleep 10; done
until /usr/bin/python3 -I -B $T/_tools/gate_public.py state >/dev/null && [ ! -d $T/_tools/gate.lock ]; do sleep 5; done
for f in coarse_r3 ocr_ccpd_r1; do [ -f $T/runs/$f/best_model_state_DEV_ONLY.pt ] || { echo "$f best state missing"; exit 2; }; done
cd /Users/m1/Documents/EyeInTheSky_Next
exec caffeinate -i $T/_tools/run_gate.sh 60000 \
 "coarse_r4|perception_coarse|--data rc3 --data public:/Users/m1/Documents/EITS-public-datasets/_built/public_all_v2 --no-rc3-rows --init $T/runs/coarse_r3/best_model_state_DEV_ONLY.pt --cache-dir /Users/m1/Documents/EITS-public-datasets/_cache/coarse_v1 --coarse-positive-cells central --lr 5e-4 --warmup 200 --dev-limit 64 --sequence-frames 1 --negative-ratio 8 --regression-weight 0.1 --device mps" \
 "ocr_ccpd_r2|ocr_line32x160|--data rc3 --data public:/Users/m1/Documents/EITS-public-datasets/_built/public_all_v2 --no-rc3-rows --init $T/runs/ocr_ccpd_r1/best_model_state_DEV_ONLY.pt --ocr-corner-jitter 0.04 --lr 3e-4 --warmup 100 --dev-limit 256 --device mps"
