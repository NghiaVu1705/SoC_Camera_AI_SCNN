#!/bin/bash
# Opening B (rc3 + public_all_v3, no rc3 rows): two coarse recipes from coarse_r5 last, both with horizontal flips and
# regression weight 0.25; negative ratio 16 (r6a) or 48 (r6b).
T=/Users/m1/Documents/EITS-train-public-20261101
until /usr/bin/python3 -I -B $T/_tools/gate_public.py state >/dev/null && [ ! -d $T/_tools/gate.lock ]; do sleep 5; done
cd /Users/m1/Documents/EyeInTheSky_Next
COMMON="--data rc3 --data public:/Users/m1/Documents/EITS-public-datasets/_built/public_all_v3 --no-rc3-rows --init $T/runs/coarse_r5/last_model_state_DEV_ONLY.pt --cache-dir /Users/m1/Documents/EITS-public-datasets/_cache/coarse_v1 --coarse-hflip --coarse-positive-cells central --coarse-central-radius 1 --coarse-max-box vehicle=256,rider=224,head=96 --lr 4e-4 --warmup 50 --dev-limit 64 --sequence-frames 1 --regression-weight 0.25 --device mps"
exec caffeinate -i $T/_tools/run_gate.sh 60000 \
 "coarse_r6a|perception_coarse|$COMMON --negative-ratio 16" \
 "coarse_r6b|perception_coarse|$COMMON --negative-ratio 48"
