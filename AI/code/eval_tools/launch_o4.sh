#!/bin/bash
# Opening 4 (rc3 + public_all_v2, no rc3 rows): coarse_r5 alone, continuing coarse_r4b (same targets, lower lr).
T=/Users/m1/Documents/EITS-train-public-20261101
while ! grep -q "^finish:" $T/runs/opening3b.log; do sleep 10; done
until /usr/bin/python3 -I -B $T/_tools/gate_public.py state >/dev/null && [ ! -d $T/_tools/gate.lock ]; do sleep 5; done
[ -f $T/runs/coarse_r4b/best_model_state_DEV_ONLY.pt ] || { echo "coarse_r4b best state missing"; exit 2; }
cd /Users/m1/Documents/EyeInTheSky_Next
exec caffeinate -i $T/_tools/run_gate.sh 60000 \
 "coarse_r5|perception_coarse|--data rc3 --data public:/Users/m1/Documents/EITS-public-datasets/_built/public_all_v2 --no-rc3-rows --init $T/runs/coarse_r4b/best_model_state_DEV_ONLY.pt --cache-dir /Users/m1/Documents/EITS-public-datasets/_cache/coarse_v1 --coarse-positive-cells central --coarse-central-radius 1 --coarse-max-box vehicle=256,rider=224,head=96 --lr 3e-4 --warmup 50 --dev-limit 64 --sequence-frames 1 --negative-ratio 16 --regression-weight 0.1 --device mps"
