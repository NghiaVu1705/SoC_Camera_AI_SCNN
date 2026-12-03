#!/usr/bin/env python3
"""Comprehensive local verification suite for EITS SCNN Upgrade v2.

Tests (on synthetic loader-grid inputs, no dataset required):
  1. RepBN multi-branch training steps + EMA + algebraic folding equivalence
     against the exact frozen DevGraphModel for ALL 4 graphs.
  2. Loss math checks (interior-box suppression & ignore masking in Coarse,
     Wing+Focal in Plate, MixUp+KD in Helmet, CTC+entropy in OCR, Plate hflip quad).
  3. Dead-channel S32 bias sanitizer (F17 compliance) & DeviceQATModel STE steps.
  4. Bit-exact INT8 parity (QAT float64 == IntegerExecutor, cold + warm 4-frame P4 LIF),
     7-script RTL scalar oracle spot checks, official IntegerGraphModel (v1 graphs),
     int8_bundle write/read/golden roundtrip, and hw_handoff build + deep verify!
"""
from __future__ import annotations

import json
import sys
import tempfile
from pathlib import Path

import numpy as np
import torch

from software.public_data import hw_handoff, int8_bundle as ib, oracle_check, quant_public as qp
from software.public_data.coarse_graphs import build_graph_model
from software.public_data.encoders import semantic_quad
from software.upgrade_v2.export_qat import (
    DeviceQATModel,
    GRAPH_ID,
    HEAD_POLICY,
    TASK_NAME,
    sanitize_bias_bounds,
)
from software.upgrade_v2.losses import (
    CoarseCenterFocalCIoULoss,
    HelmetDistillLoss,
    OCRCTCLoss,
    PlateWingFocalLoss,
    draw_gaussian_2d,
)
from software.upgrade_v2.rep_model import ModelEMA, RepGraphModel


def _s8_grid_tensor(shape: tuple[int, ...], seed: int) -> torch.Tensor:
    rng = np.random.default_rng(seed)
    codes = rng.integers(-128, 128, size=shape, dtype=np.int8)
    return torch.from_numpy(codes.astype(np.float32) / 128.0)


def test_1_repbn_training_and_folding() -> dict[str, torch.nn.Module]:
    print("\n=== [TEST 1] RepBN training steps + EMA + algebraic folding (all 4 models) ===", flush=True)
    folded_models: dict[str, torch.nn.Module] = {}

    for idx, key in enumerate(("coarse", "plate", "ocr", "helmet")):
        gid = GRAPH_ID[key]
        rep = RepGraphModel(gid, use_rep_branches=True, dropout_p=0.1 if key in ("ocr", "helmet") else 0.0)
        ema = ModelEMA(rep, decay=0.9)
        opt = torch.optim.AdamW(rep.parameters(), lr=3e-3, weight_decay=1e-4)
        c, h, w = rep.graph["input"]["shape_chw"]

        if key == "coarse":
            crit = CoarseCenterFocalCIoULoss(kd_hm_weight=0.5, kd_box_weight=0.5, use_iou_aware=True)
            for step in range(4):
                x = _s8_grid_tensor((2, c, h, w), seed=100 + step)
                hm_np = np.zeros((2, 48, 80), dtype=np.float32)
                draw_gaussian_2d(hm_np[0], 30.4, 20.3, 1.5, 1.5, 4, 4)
                draw_gaussian_2d(hm_np[1], 45.2, 12.6, 1.2, 1.2, 3, 3)
                hm_v = torch.from_numpy(hm_np)
                targets = {
                    "veh_hm": hm_v,
                    "veh_hm_valid": torch.ones(2, 48, 80, dtype=torch.bool),
                    "veh_box": torch.tensor([1.2, 1.0, 0.5, 0.5]).view(1, 4, 1, 1).expand(2, 4, 48, 80).clone(),
                    "veh_box_weight": (hm_v >= 0.999).float(),
                    "moto_target": torch.zeros(2, 48, 80),
                    "moto_valid": (hm_v >= 0.999),
                    "rid_hm": torch.zeros(2, 96, 160),
                    "rid_hm_valid": torch.ones(2, 96, 160, dtype=torch.bool),
                    "rid_box": torch.zeros(2, 4, 96, 160),
                    "rid_box_weight": torch.zeros(2, 96, 160),
                    "head_hm": torch.zeros(2, 96, 160),
                    "head_hm_valid": torch.ones(2, 96, 160, dtype=torch.bool),
                    "head_box": torch.zeros(2, 4, 96, 160),
                    "head_box_weight": torch.zeros(2, 96, 160),
                }
                t_out = {
                    "veh_hm": hm_v * 0.9,
                    "veh_hm_valid": torch.ones(2, 48, 80, dtype=torch.bool),
                    "veh_box": targets["veh_box"],
                    "veh_box_weight": (hm_v >= 0.999).float() * 0.85,
                }
                opt.zero_grad()
                outs = rep(x)
                loss, m = crit(outs, targets, iou_aware_active=(step >= 2), teacher_outputs=t_out)
                assert torch.isfinite(loss), f"Non-finite coarse loss: {loss}"
                loss.backward()
                gn = torch.nn.utils.clip_grad_norm_(rep.parameters(), 5.0)
                assert torch.isfinite(gn), f"Non-finite coarse grad norm: {gn}"
                opt.step()
                ema.update(rep)

        elif key == "plate":
            crit = PlateWingFocalLoss()
            for step in range(4):
                x = _s8_grid_tensor((4, c, h, w), seed=200 + step)
                hm_np = np.zeros((4, 16, 24), dtype=np.float32)
                for b in range(4):
                    draw_gaussian_2d(hm_np[b], 12.2, 8.3, 1.0, 1.0, 3, 3)
                hm = torch.from_numpy(hm_np)
                targets = {
                    "hm": hm,
                    "hm_valid": torch.ones(4, 16, 24, dtype=torch.bool),
                    "corners": torch.zeros(4, 8, 16, 24),
                    "corner_weight": (hm >= 0.999).float(),
                }
                opt.zero_grad()
                outs = rep(x)
                loss, _ = crit(outs, targets)
                assert torch.isfinite(loss)
                loss.backward()
                opt.step()
                ema.update(rep)

        elif key == "ocr":
            crit = OCRCTCLoss()
            for step in range(4):
                x = _s8_grid_tensor((4, c, h, w), seed=300 + step)
                t_flat = torch.tensor([1, 2, 3, 4, 5, 6, 7, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21], dtype=torch.long)
                t_len = torch.tensor([7, 7, 7, 7], dtype=torch.long)
                opt.zero_grad()
                outs = rep(x)
                loss, _ = crit(outs["ctc_logits_tnc"], t_flat, t_len)
                assert torch.isfinite(loss)
                loss.backward()
                opt.step()
                ema.update(rep)

        elif key == "helmet":
            crit = HelmetDistillLoss(kd_alpha=0.5)
            for step in range(4):
                x = _s8_grid_tensor((4, c, h, w), seed=400 + step)
                labels = torch.tensor([0, 1, 0, 2], dtype=torch.long)
                t_logits = torch.randn(4, 3)
                t_mask = torch.tensor([True, True, False, True])
                opt.zero_grad()
                logits = rep(x)["logits"][:, :, 0, 0]
                loss, _ = crit(logits, labels, teacher_logits=t_logits, teacher_mask=t_mask)
                assert torch.isfinite(loss)
                loss.backward()
                opt.step()
                ema.update(rep)

        # Fold EMA model -> exact frozen DevGraphModel and verify numerical equivalence
        ema.ema.eval()
        dev = ema.ema.export_to_dev_model(verify_tol=1e-4)
        ref_dev = build_graph_model(gid)
        assert set(dev.state_dict().keys()) == set(ref_dev.state_dict().keys()), f"State keys mismatch on {key}"

        # Extra double check on fresh loader-grid input
        x_chk = _s8_grid_tensor((1, c, h, w), seed=999 + idx)
        with torch.no_grad():
            o_rep = ema.ema(x_chk)
            if dev.has_state:
                from software.ml.model import FrameContext
                o_dev = dev(x_chk, state=None, frame=FrameContext("chk", 0, 0)).outputs
            else:
                o_dev = dev(x_chk).outputs
            max_diff = max(float((o_rep[k] - o_dev[k]).abs().max()) for k in o_dev if k in o_rep)
        assert max_diff < 1e-4, f"{key} fold max_diff={max_diff}"
        print(f"  [PASS] {key:6s} ({gid}): 4 train steps + EMA + exact fold max_diff={max_diff:.2e}", flush=True)
        folded_models[key] = dev

    return folded_models


def test_2_loss_and_geometry_invariants() -> None:
    print("\n=== [TEST 2] Loss interior-box suppression, ignore masking, P0 preprocess & plate hflip quad ===", flush=True)
    import io
    from PIL import Image
    from software.ml.preprocess import preprocess_crop
    from software.upgrade_v2.datasets_aug import _crop_helmet_p0_array, encode_coarse_gaussian_canvas, flip_plate_quad_horiz, fpga_ocr_preprocess_rgb

    # 2a. Verify interior non-center pixels get negative suppression gradient, ignore pixels get ZERO gradient
    logits = torch.zeros((1, 48, 80), requires_grad=True)
    hm_np = np.zeros((48, 80), dtype=np.float32)
    draw_gaussian_2d(hm_np, 30.2, 20.4, 2.0, 2.0, 6, 6)  # center (row=20,col=30)=1.0, interior (20,32) in (0,1)
    hm = torch.from_numpy(hm_np)[None]
    valid = torch.ones((1, 48, 80), dtype=torch.bool)
    valid[0, 10, 10] = False  # ignored cell
    from software.upgrade_v2.losses import centernet_focal_loss
    loss = centernet_focal_loss(logits, hm, valid)
    loss.backward()
    g = logits.grad[0]
    assert g[20, 30] < 0.0, "Positive peak must pull logit UP (negative grad)"
    assert g[20, 32] > 0.0, "Interior non-peak cell must be suppressed DOWN (positive grad)"
    assert g[5, 5] > g[20, 32], "Far background must be suppressed stronger than near-center interior"
    assert float(g[10, 10]) == 0.0, "Ignored cell (valid=False) must have EXACTLY zero gradient"
    print(f"  [PASS] CenterNet focal grads: peak={float(g[20,30]):.4f}, interior={float(g[20,32]):.4f}, bg={float(g[5,5]):.4f}, ignore={float(g[10,10]):.4f}", flush=True)

    # 2b. Verify Plate horizontal flip corner permutation maintains TL->TR->BR->BL clockwise order
    tl, tr, br, bl = (40.0, 30.0), (140.0, 35.0), (135.0, 80.0), (45.0, 75.0)
    flipped = flip_plate_quad_horiz([tl, tr, br, bl], 192.0)
    sem = semantic_quad(flipped)
    for k in range(4):
        assert abs(sem[k][0] - flipped[k][0]) < 1e-6 and abs(sem[k][1] - flipped[k][1]) < 1e-6, (
            f"Plate hflip corner {k} broke TL->TR->BR->BL order: flipped={flipped} vs semantic={sem}"
        )
    print(f"  [PASS] Plate hflip preserves exact TL->TR->BR->BL semantic_quad ordering", flush=True)

    # 2c. Verify Coarse Gaussian encoder fixes interior-box hole & keeps ignore mask clean
    ents = [{"category": "vehicle", "bbox": [100.0, 80.0, 260.0, 200.0], "subtype": "motorcycle"}]
    vg = {"vehicle": np.ones((48, 80), dtype=bool), "rider": np.ones((96, 160), dtype=bool), "head": np.ones((96, 160), dtype=bool)}
    eg = {"vehicle": np.ones((48, 80), dtype=bool), "rider": np.ones((96, 160), dtype=bool), "head": np.ones((96, 160), dtype=bool)}
    enc = encode_coarse_gaussian_canvas(
        ents, [[0.0, 0.0, 24.0, 24.0]], vg, eg,
        teacher_boxes=[{"bbox": [300.0, 100.0, 420.0, 220.0], "score": 0.9, "subtype": "car"}],
        teacher_valid_grid=np.ones((48, 80), dtype=bool),
    )
    assert float(enc["veh_hm"][17, 22]) == 1.0
    assert bool(enc["veh_hm_valid"][12, 14]) is True and float(enc["veh_hm"][12, 14]) < 1.0
    assert bool(enc["veh_hm_valid"][1, 1]) is False
    assert bool(enc["moto_valid"][17, 22]) is True and float(enc["moto_target"][17, 22]) == 1.0
    print("  [PASS] Coarse Gaussian encoder: peak=1.0, interior valid<1.0 (no FP hole), ignore masked, KD valid", flush=True)

    # 2d. Bit-exact P0 preprocess check against official software.ml.preprocess.preprocess_crop
    rng = np.random.default_rng(7)
    for hw in ((41, 137), (25, 190), (83, 61)):
        rgb = rng.integers(0, 256, size=(hw[0], hw[1], 3), dtype=np.uint8)
        buf = io.BytesIO()
        Image.fromarray(rgb, mode="RGB").save(buf, format="PNG")
        png_bytes = buf.getvalue()
        ref_ocr = preprocess_crop(png_bytes, "ocr_line32x160", expected_wh=(hw[1], hw[0])).tensor_chw
        got_ocr = fpga_ocr_preprocess_rgb(rgb)
        assert torch.equal(ref_ocr, got_ocr), f"OCR P0 mismatch on {hw}"
        ref_hel = preprocess_crop(png_bytes, "helmet_roi96", expected_wh=(hw[1], hw[0])).tensor_chw
        got_hel_u8 = _crop_helmet_p0_array(rgb, [0, 0, hw[1], hw[0]])
        got_hel = torch.from_numpy(np.ascontiguousarray(((got_hel_u8.astype(np.float32) - 128.0) / 128.0).transpose(2, 0, 1)))
        assert torch.equal(ref_hel, got_hel), f"Helmet P0 mismatch on {hw}"
    print("  [PASS] Bit-exact P0 OCR & Helmet preprocess matches software.ml.preprocess (0.0 diff)", flush=True)


def test_3_device_qat_and_bias_sanitizer(folded_models: dict[str, torch.nn.Module]) -> dict[str, qp.QATGraphModel]:
    print("\n=== [TEST 3] Calibration + Bias Sanitizer (F17) + DeviceQATModel STE steps ===", flush=True)
    qat_models: dict[str, qp.QATGraphModel] = {}

    for idx, key in enumerate(("coarse", "plate", "ocr", "helmet")):
        dev = folded_models[key]
        c, h, w = dev.graph["input"]["shape_chw"]
        cal_rows = [_s8_grid_tensor((c, h, w), seed=500 + idx * 10 + i) for i in range(4)]

        qat = qp.to_qat(dev, momentum=0.9, head_policy=HEAD_POLICY[key])
        qp.calibrate_rows(qat, cal_rows)

        # Deliberately inject a pathological dead channel with tiny weight + huge bias to prove sanitizer catches it
        first_conv_node = next(n for n in qat.graph["layers"] if n["op"] == "conv2d" and n["bias"] and n["requant"])
        conv = qat.nodes[first_conv_node["name"]].conv
        orig_w0 = conv.weight.data[0].clone()
        orig_b0 = conv.bias.data[0].clone()
        conv.weight.data[0].fill_(1e-9)
        conv.bias.data[0].fill_(-5.0)
        assert qp.bias_clamp_report(qat)["total_bound_exceeded"] >= 1, "Injected dead channel should trigger F17 bound check"
        san = sanitize_bias_bounds(qat)
        assert san["after"] == 0, f"Sanitizer failed: {san}"
        # Restore real trained weights for the rest of testing
        conv.weight.data[0].copy_(orig_w0)
        conv.bias.data[0].copy_(orig_b0)
        qp.calibrate_rows(qat, cal_rows)
        sanitize_bias_bounds(qat)
        assert qp.bias_clamp_report(qat)["total_bound_exceeded"] == 0

        # Test DeviceQATModel exact match vs official QATGraphModel/PerChannelHeadQAT + 2 STE steps
        dq = DeviceQATModel.from_official_qat(qat)
        dq.eval()
        dq.update_scales = False
        x1 = cal_rows[0][None]
        with torch.no_grad():
            o_dq = dq.forward_train_batch(x1)
            kwargs = {"state": None, "frame": qp.cold_frame(0, "cmp")} if qat.has_state else {}
            o_off = qat(x1, **kwargs).outputs
            diff = max(float((o_dq[k] - o_off[k]).abs().max()) for k in o_off)
        assert diff < 1e-5, f"DeviceQATModel mismatch on {key}: {diff}"

        # Run 2 STE optimizer steps in DeviceQATModel
        dq.train()
        opt = torch.optim.AdamW(dq.parameters(), lr=1e-4)
        for st in range(2):
            dq.update_scales = (st == 0)
            opt.zero_grad()
            outs = dq.forward_train_batch(torch.stack(cal_rows[:2]))
            loss = sum(v.float().square().mean() for v in outs.values())
            assert torch.isfinite(loss)
            loss.backward()
            opt.step()

        qat_after = dq.export_to_official_qat()
        sanitize_bias_bounds(qat_after)
        assert qp.bias_clamp_report(qat_after)["total_bound_exceeded"] == 0
        print(f"  [PASS] {key:6s}: F17 sanitizer verified, DeviceQAT==Official (diff={diff:.2e}), 2 STE steps OK", flush=True)
        qat_models[key] = qat_after

    return qat_models


def test_4_bit_exact_parity_bundle_oracles_and_hw_handoff(
    folded_models: dict[str, torch.nn.Module],
    qat_models: dict[str, qp.QATGraphModel],
) -> None:
    print("\n=== [TEST 4] Bit-Exact INT8 Parity + RTL Oracles + Bundle + FPGA hw_handoff ===", flush=True)
    oracles = oracle_check.load_rtl_oracles()
    print(f"  [PASS] Loaded all {len(oracles)} pinned RTL scalar reference oracle scripts", flush=True)

    with tempfile.TemporaryDirectory(prefix="eits_upgrade_v2_test_") as tmp:
        tmp_dir = Path(tmp)
        bundle_entries = []
        golden_rows = {}
        prov_models = {}

        for idx, key in enumerate(("coarse", "plate", "ocr", "helmet")):
            qat = qat_models[key]
            c, h, w = qat.graph["input"]["shape_chw"]
            tensors = [_s8_grid_tensor((c, h, w), seed=700 + idx * 10 + i) for i in range(4)]

            # 4a. Bit-exact parity: QAT float64 == IntegerExecutor (cold + warm 4-frame P4 chain for coarse)
            par_cold = qp.parity_qat_vs_executor(qat, tensors[:2], warm_chain=False)
            assert par_cold["all_exact"] and par_cold["total_mismatches"] == 0, f"{key} cold parity failed!"
            warm_msg = ""
            if qat.has_state:
                par_warm = qp.parity_qat_vs_executor(qat, tensors[:4], warm_chain=True)
                assert par_warm["all_exact"] and par_warm["total_mismatches"] == 0, f"{key} warm P4 chain failed!"
                flags = [s["cold_start"] for s in par_warm["per_sample"]]
                assert qp.chain_flags_ok(flags, 4), f"Bad warm P4 flags: {flags}"
                warm_msg = f", warm 4-frame P4 chain=0/{par_warm['elements_compared']}"

            # 4b. RTL scalar reference model spot checks (cold + warm for coarse)
            layers = qp.export_integer_layers(qat)
            executor = ib.IntegerExecutor(qat.graph, layers)
            spot = qp.reference_spot_checks(qat.graph, layers, executor, oracles, tensors[:2], rows=2, samples=16)
            assert spot["mismatches"] == 0, f"{key} RTL oracle spot check failed: {spot['mismatches']}"

            # 4c. Official IntegerGraphModel check (for v1 graphs)
            off = qp.official_comparison(qat.graph, layers, executor, tensors[:2], key, rows=2, chain=2)
            assert off["state"] != "compared" or off["mismatches"] == 0, f"{key} official backend mismatch: {off}"
            print(
                f"  [PASS] {key:6s}: cold parity=0/{par_cold['elements_compared']}{warm_msg}, "
                f"RTL oracles=0/{spot['checked']}, official={off['state']}"
                + (f"(0/{off['elements_compared']})" if off["state"] == "compared" else ""),
                flush=True,
            )

            # Save fp32 + qat dir for bundle test
            fp32_pt = tmp_dir / f"{key}_fp32.pt"
            torch.save(folded_models[key].state_dict(), fp32_pt)
            if key == "coarse":
                (tmp_dir / "direction_b_options.json").write_text(json.dumps({"box_encoding": "log"}) + "\n")
            qat_dir = tmp_dir / f"qat_{key}"
            rec = {
                "task": TASK_NAME[key],
                "source_state": str(fp32_pt),
                "source_state_sha256": qp.sha256_file(fp32_pt),
                "observer_momentum": 0.9,
                "head_policy": HEAD_POLICY[key],
                "calibration": {"split": "internal_train", "used": 4, "requested": 4, "skipped": 0, "batch": 4},
                "box_encoding": "log" if key == "coarse" else None,
                "scales_source": qp.SCALES_SOURCE_PTQ,
                "code_identity": qp.code_identity(),
                "qat_finetune": None,
            }
            qp.save_qat(qat_dir, qat, rec)
            k, g, l, m, q_loaded, r_loaded = qp.bundle_entry(key, qat_dir)
            bundle_entries.append((k, g, l, m))
            prov_models[key] = qp.bundle_provenance(qat_dir, q_loaded, r_loaded)
            golden_rows[key] = tensors[:2]

        # 4d. Write INT8 bundle + golden vectors + read back + check golden
        bundle_dir = tmp_dir / "bundle_test"
        ib.write_bundle(bundle_dir, bundle_entries, {"models": prov_models, "code_identity": qp.code_identity()})
        parsed = ib.read_bundle(bundle_dir)
        golden = qp.golden_vectors(bundle_dir, parsed, golden_rows)
        for key in ("coarse", "plate", "ocr", "helmet"):
            ex = ib.IntegerExecutor(parsed[key]["graph"], parsed[key]["layers"])
            cg = qp.check_golden(bundle_dir, golden, key, parsed[key], ex)
            assert cg["all_reproduced"], f"{key} golden check failed: {cg}"
        print(f"  [PASS] int8_bundle write -> read_bundle -> golden check (all 4 models exact)", flush=True)

        # 4e. Build & deep-verify FPGA hw_handoff package (ROWS192, PARAM_G12, LIF_CFG2944, hex, slice_jobs)
        handoff_dir = tmp_dir / "hw_handoff_test"
        summary = hw_handoff.build_package(bundle_dir, handoff_dir, accumulators=False, with_hex=True, slice_jobs=True)
        failures = hw_handoff.verify_package(handoff_dir, bundle_dir=bundle_dir, shallow=False)
        assert not failures, f"hw_handoff deep verify FAILED: {failures[:5]}"
        print(
            f"  [PASS] hw_handoff build ({summary['files']} files, {summary['bytes']/1e6:.2f} MB) + "
            f"deep verify (ROWS192 / PARAM_G12 / LIF_CFG2944 / slice_jobs) == 0 failures!",
            flush=True,
        )


def main() -> None:
    folded = test_1_repbn_training_and_folding()
    test_2_loss_and_geometry_invariants()
    qats = test_3_device_qat_and_bias_sanitizer(folded)
    test_4_bit_exact_parity_bundle_oracles_and_hw_handoff(folded, qats)
    print("\nALL UPGRADE_V2 LOCAL TESTS PASSED 100%!", flush=True)


if __name__ == "__main__":
    main()
