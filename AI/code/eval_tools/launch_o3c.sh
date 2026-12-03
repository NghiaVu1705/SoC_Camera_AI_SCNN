#!/bin/bash
# Opening 3b (rc3 + public_all_v2, no rc3 rows): coarse_r4b (central cells capped 3x3, oversize objects ignored) and
# ocr_ccpd_r2b, both continuing from the weights of the stopped opening 3 (coarse_r4, ocr_ccpd_r2).
T=/Users/m1/Documents/EITS-train-public-20261101
cd /Users/m1/Documents/EyeInTheSky_Next
exec caffeinate -i $T/_tools/run_gate.sh 60000 \
 "coarse_r4b|perception_coarse|--data rc3 --data public:/Users/m1/Documents/EITS-public-datasets/_built/public_all_v2 --no-rc3-rows --init $T/runs/coarse_r4/stopped_model_state_DEV_ONLY.pt --cache-dir /Users/m1/Documents/EITS-public-datasets/_cache/coarse_v1 --coarse-positive-cells central --coarse-central-radius 1 --coarse-max-box vehicle=256,rider=224,head=96 --lr 5e-4 --warmup 100 --dev-limit 64 --sequence-frames 1 --negative-ratio 16 --regression-weight 0.1 --device mps" \
 "ocr_ccpd_r2b|ocr_line32x160|--data rc3 --data public:/Users/m1/Documents/EITS-public-datasets/_built/public_all_v2 --no-rc3-rows --init $T/runs/ocr_ccpd_r2/stopped_model_state_DEV_ONLY.pt --ocr-corner-jitter 0.06 --lr 3e-4 --warmup 50 --dev-limit 256 --device mps"
