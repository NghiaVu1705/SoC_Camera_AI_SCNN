#!/bin/bash
# Opening A (rc3 + public_all_v2): ocr_ccpd_r3 (lr decay), helmet_r3 (no_helmet x3), coarse_cap (capacity test on 512 train images).
T=/Users/m1/Documents/EITS-train-public-20261101
until /usr/bin/python3 -I -B $T/_tools/gate_public.py state >/dev/null && [ ! -d $T/_tools/gate.lock ]; do sleep 5; done
cd /Users/m1/Documents/EyeInTheSky_Next
exec caffeinate -i $T/_tools/run_gate.sh 60000 \
 "ocr_ccpd_r3|ocr_line32x160|--data rc3 --data public:/Users/m1/Documents/EITS-public-datasets/_built/public_all_v2 --no-rc3-rows --init $T/runs/ocr_ccpd_r2b/best_model_state_DEV_ONLY.pt --ocr-corner-jitter 0.06 --lr 1e-4 --dev-limit 256 --device mps" \
 "helmet_r3|helmet_roi96|--data rc3 --data public:/Users/m1/Documents/EITS-public-datasets/_built/public_all_v2 --init $T/runs/helmet_r2/best_model_state_DEV_ONLY.pt --class-repeat no_helmet=3 --lr 1e-4 --warmup 50 --dev-limit 256 --device mps" \
 "coarse_cap|perception_coarse|--data rc3 --data public:/Users/m1/Documents/EITS-public-datasets/_built/public_all_v2 --no-rc3-rows --init $T/runs/coarse_r5/last_model_state_DEV_ONLY.pt --cache-dir /Users/m1/Documents/EITS-public-datasets/_cache/coarse_v1 --train-limit 512 --coarse-positive-cells central --coarse-central-radius 1 --coarse-max-box vehicle=256,rider=224,head=96 --lr 5e-4 --warmup 50 --dev-limit 64 --sequence-frames 1 --negative-ratio 16 --regression-weight 0.1 --device mps"
