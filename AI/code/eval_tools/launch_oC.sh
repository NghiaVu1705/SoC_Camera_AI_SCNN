#!/bin/bash
# Opening C (rc3 + public_all_v3, no rc3 rows), both from coarse_r5 last, dev-limit 8 (the 64-image in-loop DEV pass cost
# ~3x the training compute; selection uses the decision suite anyway):
#  coarse_r7    main chain on the full train role, lr 2e-4, regression weight 0.1 (the r5 recipe), no flips;
#  coarse_cap2a feasibility probe: the same 512 train images as coarse_cap, lr 3e-4 (can the graph fit its own train set?).
T=/Users/m1/Documents/EITS-train-public-20261101
until /usr/bin/python3 -I -B $T/_tools/gate_public.py state >/dev/null && [ ! -d $T/_tools/gate.lock ]; do sleep 5; done
cd /Users/m1/Documents/EyeInTheSky_Next
COMMON="--data rc3 --data public:/Users/m1/Documents/EITS-public-datasets/_built/public_all_v3 --no-rc3-rows --init $T/runs/coarse_r5/last_model_state_DEV_ONLY.pt --cache-dir /Users/m1/Documents/EITS-public-datasets/_cache/coarse_v1 --coarse-positive-cells central --coarse-central-radius 1 --coarse-max-box vehicle=256,rider=224,head=96 --warmup 50 --dev-limit 8 --sequence-frames 1 --negative-ratio 16 --regression-weight 0.1 --device mps"
exec caffeinate -i $T/_tools/run_gate.sh 200000 \
 "coarse_r7|perception_coarse|$COMMON --lr 2e-4" \
 "coarse_cap2a|perception_coarse|$COMMON --train-limit 512 --lr 3e-4"
