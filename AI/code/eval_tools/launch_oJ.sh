#!/bin/bash
# Opening J (rc3 + public_all_v6):
#  ocr_j1  second head reset, now from the ocr_i1 backbone: the head still emits the city letter at frame 0 for every
#          plate (a per-frame probe finds the A/non-A evidence at frames 5-9, 0.83-0.92), so the head is re-drawn and
#          trained with both priors flattened from the start: green x6, F plates x5, plates whose city letter is not A
#          x8; lr 5e-4, MPS;
#  ocr_j2  continuation of ocr_i1 (last) at lr 1e-4 with its data options (the fallback candidate), CPU (4 threads).
T=/Users/m1/Documents/EITS-train-public-20261101
until grep -q "^finish:" $T/runs/openingI.log; do sleep 10; done
until /usr/bin/python3 -I -B $T/_tools/gate_public.py state >/dev/null && [ ! -d $T/_tools/gate.lock ]; do sleep 5; done
cd /Users/m1/Documents/EyeInTheSky_Next
.venv/bin/python -B - <<'PY'
import hashlib, json, torch
from pathlib import Path
from software.training.checkpoint import load_checkpoint
from software.public_data.train_public import GRAPH, load_state
from software.training.dev_model import build_dev_model
T = Path("/Users/m1/Documents/EITS-train-public-20261101")
for run in ("ocr_i1", "ocr_i2"):
    d = T / "runs" / run
    ck = sorted((d / "checkpoints").glob("step_*.pt"))[-1]
    out = d / "last_model_state_DEV_ONLY.pt"
    if not out.exists():
        torch.save(load_checkpoint(ck)["model_state"], out)
    print(run, "last state from", ck.name)
src = T / "runs/ocr_i1/last_model_state_DEV_ONLY.pt"
model = build_dev_model(GRAPH["ocr_line32x160"]); load_state(model, src)
torch.manual_seed(20261103)
for name in ("context_1x5", "ctc_head"):
    conv = model.nodes[name].conv
    torch.nn.init.kaiming_normal_(conv.weight, mode="fan_in", nonlinearity="relu" if model.nodes[name].activation == "relu" else "linear")
    torch.nn.init.zeros_(conv.bias)
(T / "runs/ocr_init_headreset2").mkdir(exist_ok=True)
out = T / "runs/ocr_init_headreset2/state_DEV_ONLY.pt"
torch.save(model.state_dict(), out)
(T / "runs/ocr_init_headreset2/state_DEV_ONLY.json").write_text(json.dumps({
    "schema": "EITS_PUBLIC_INIT_1", "source": str(src), "source_sha256": hashlib.sha256(src.read_bytes()).hexdigest(),
    "reset_nodes": ["context_1x5", "ctc_head"], "init": "kaiming_normal fan_in (relu / linear), zero bias, seed 20261103",
    "out_sha256": hashlib.sha256(out.read_bytes()).hexdigest(), "scope": "dev-only initial weights; closes no gate"}, indent=1) + "\n")
print("head reset 2 written")
PY
V6=/Users/m1/Documents/EITS-public-datasets/_built/public_all_v6
COMMON="--data rc3 --data public:$V6 --no-rc3-rows --ocr-corner-jitter 0.06 --warmup 50 --dev-limit 64"
exec caffeinate -i $T/_tools/run_gate.sh 200000 \
 "ocr_j1|ocr_line32x160|$COMMON --init $T/runs/ocr_init_headreset2/state_DEV_ONLY.pt --dataset-repeat ccpd_green=6 --ocr-char-repeat F=5,0:B=8,0:C=8,0:D=8,0:E=8,0:F=8,0:G=8,0:H=8,0:J=8,0:K=8,0:L=8,0:M=8,0:N=8,0:P=8,0:Q=8,0:R=8,0:S=8,0:T=8,0:U=8,0:V=8,0:X=8,0:Y=8,0:Z=8 --lr 5e-4 --device mps" \
 "ocr_j2|ocr_line32x160|$COMMON --init $T/runs/ocr_i1/last_model_state_DEV_ONLY.pt --dataset-repeat ccpd_green=6 --ocr-char-repeat F=2,0:B=4,0:C=4,0:D=4,0:E=4,0:F=4,0:G=4,0:H=4,0:J=4,0:K=4,0:L=4,0:M=4,0:N=4,0:P=4,0:Q=4,0:R=4,0:S=4,0:T=4,0:U=4,0:V=4,0:X=4,0:Y=4,0:Z=4 --lr 1e-4 --device cpu --threads 4"
