r"""Element spot checks of an integer forward against the Python reference models of the RTL arithmetic (07/11/2026).

``scripts/*_reference.py`` are Python reference models of the arithmetic of the frozen RTL blocks (docs/Specification.md
B2.3, A6.9). They are not an RTL simulation (hardware is parked), and this module loads 7 of the 18 scripts, the
operator-level scalar models; the other 11 are map or block level models that ``tests/software`` checks against
``software.ml.integer_ops`` on synthetic operands. That test repeats here on the operands of TRAINED models (real weights,
real calibrated M/shift, real activations): for sampled output elements of every node of a traced forward it recomputes
the value with the scalar model of that operator and compares.

Loading: the pin file ``configs/dev/scnn_numeric_packages_v1.json`` is read with the project's pinned-JSON reader
(``read_pinned_json`` against ``NUMERIC_PACKAGE_BUNDLE_SHA256``, the same identity ``load_numeric_packages`` demands; this
hashes the bundle file only and never reads ``configs/model_training.json``); one basename must carry one pin; each
script is read once, its SHA-256 must equal that pin and it is executed in a fresh module; the two private aliases of
``lif_current_reference`` are bound to the admitted ``add_aligned_reference`` and ``lif_scalar_reference`` modules for
that execution only. No code under ``scripts/verification`` is used. Any admission failure raises ``RuntimeError``.

Coverage per operator: conv / spike conv = ``conv_mac_reference.conv_mac_s32`` (dot16 blocks in OIHW / (cin, kh, kw)
order with zero padding) on the S32 accumulator, then ``requant_scalar_reference.requant_s8`` for requantised nodes (a
raw S32 head must equal its accumulator);
ADD = ``add_aligned_reference.add_aligned_s8``; LIF = ``lif_current_reference.lif_current_s8_step`` (state and spike);
mean = ``fixed_mean_reference``; nearest 2x = ``nearest_upsample_reference.nearest2x_s8`` where the model admits the
shape (32x24x40, 32x48x80: whole map), else the copy rule out[c, 2y+i, 2x+j] = in[c, y, x] is checked directly. The copy
rule restates the formula of the model and is not a call of it: the report counts those points apart
(``copy_rule_points``), so ``oracle_points`` are the points that went through a reference model.

What the numbers mean (audit fix 07/11/2026): each node contributes ``min(samples, elements)`` DISTINCT output elements
(sampling without replacement, ``default_rng([seed, node number])``); a whole-map comparison counts every element. A
cold forward (``old_state`` None) compares the LIF model with ``state_valid`` False; a warm forward needs the
``old_state`` it ran with, and ``spot_check`` refuses a result whose ``stats['cold_start']`` disagrees with ``old_state``
instead of reporting false mismatches or silently skipping the leak path.
"""
from __future__ import annotations

import hashlib
from pathlib import Path
import sys
import types
from typing import Any, Mapping
from unittest.mock import patch

import numpy as np

from software.ml.dev_graphs import read_pinned_json
from software.ml.numeric_package import NUMERIC_BUNDLE_SCHEMA, NUMERIC_PACKAGE_BUNDLE_SHA256

ROOT = Path(__file__).resolve().parents[2]
PACKAGE_PATH = ROOT / "configs/dev/scnn_numeric_packages_v1.json"
SCRIPTS = ("requant_scalar_reference.py", "add_aligned_reference.py", "conv_mac_reference.py", "fixed_mean_reference.py",
           "nearest_upsample_reference.py", "lif_scalar_reference.py", "lif_current_reference.py")
ALIASES = {"_eits_next_state_current_add_1": "add_aligned_reference.py",
           "_eits_next_state_current_lif_1": "lif_scalar_reference.py"}
UPSAMPLE_ORACLE_SHAPES = ((32, 24, 40), (32, 48, 80))
ORACLE_SCOPE = "Python reference models of the RTL arithmetic (scripts/*_reference.py), not an RTL simulation"
SAMPLING = "distinct output elements per node (without replacement), numpy default_rng([seed, node number])"


def collect_pins(package: Mapping[str, Any]) -> dict[str, str]:
    """Basename -> SHA-256 of every oracle source of every package of the numeric package bundle. A source must be
    ``scripts/<name>`` and one basename must carry one pin in all packages (audit fix 07/11/2026: the first version
    merged the packages with last-wins)."""
    pins: dict[str, str] = {}
    try:
        for entry in package["packages"]:
            for source in entry["oracle_sources"]:
                path, digest = str(source["path"]), source["sha256"]
                name = Path(path).name
                if path != "scripts/" + name:
                    raise RuntimeError("ORACLE_PIN_PATH " + path)
                if pins.setdefault(name, digest) != digest:
                    raise RuntimeError("ORACLE_PIN_CONFLICT " + name)
    except (KeyError, TypeError) as error:
        raise RuntimeError("ORACLE_PIN_FILE_STRUCTURE") from error
    return pins


def oracle_pins() -> dict[str, str]:
    """The pins of the release numeric package bundle, read with ``read_pinned_json`` (file digest and schema checked
    against the constants of ``software.ml.numeric_package``). RuntimeError when the file does not match."""
    try:
        package = read_pinned_json(PACKAGE_PATH, NUMERIC_PACKAGE_BUNDLE_SHA256, NUMERIC_BUNDLE_SCHEMA)
    except (ValueError, OSError) as error:
        raise RuntimeError("ORACLE_PIN_FILE " + str(error)) from error
    return collect_pins(package)


def load_rtl_oracles() -> dict[str, types.ModuleType]:
    """The 7 reference-model scripts of ``SCRIPTS`` as fresh modules, after the pin checks (see the module docstring).
    Each module carries ``EITS_SOURCE_SHA256``, the digest of the bytes that were executed."""
    pins = oracle_pins()
    sources = {}
    for name in SCRIPTS:
        raw = (ROOT / "scripts" / name).read_bytes()
        if hashlib.sha256(raw).hexdigest() != pins.get(name):
            raise RuntimeError(f"ORACLE_PIN_MISMATCH {name}")
        sources[name] = raw
    modules: dict[str, types.ModuleType] = {}

    def load(name: str) -> types.ModuleType:
        if name in modules:
            return modules[name]
        aliases = {alias: load(target) for alias, target in ALIASES.items() if alias.encode() in sources[name]}
        for alias in aliases:
            if alias in sys.modules:
                raise RuntimeError("ORACLE_PRIVATE_ALIAS_ALREADY_PRESENT")
        module = types.ModuleType("_eits_b11_oracle_" + name[:-3])
        module.__file__ = str(ROOT / "scripts" / name)
        with patch.dict(sys.modules, aliases):
            exec(compile(sources[name], module.__file__, "exec", dont_inherit=True), module.__dict__)
        module.EITS_SOURCE_SHA256 = hashlib.sha256(sources[name]).hexdigest()
        modules[name] = module
        return module

    for name in SCRIPTS:
        load(name)
    return modules


def _conv_window(x: np.ndarray, weights: np.ndarray, node: Mapping[str, Any], co: int, yo: int, xo: int
                 ) -> tuple[tuple[tuple[int, ...], ...], tuple[tuple[int, ...], ...], int]:
    cout, ci_group, kh, kw = weights.shape
    _, height, width = x.shape
    pt, _, pl, _ = node["padding_tblr"]
    sh, sw = node["stride_hw"]
    base = co // (cout // node["groups"]) * ci_group
    terms = ci_group * kh * kw
    padded = (terms + 15) // 16 * 16
    activations = []
    for ci in range(ci_group):
        for ky in range(kh):
            for kx in range(kw):
                iy, ix = yo * sh + ky - pt, xo * sw + kx - pl
                activations.append(int(x[base + ci, iy, ix]) if 0 <= iy < height and 0 <= ix < width else 0)
    activations.extend([0] * (padded - terms))
    w = [int(v) for v in weights[co].reshape(-1)] + [0] * (padded - terms)
    return (tuple(tuple(activations[i:i + 16]) for i in range(0, padded, 16)),
            tuple(tuple(w[i:i + 16]) for i in range(0, padded, 16)), terms)


def _picks(rng: np.random.Generator, shape: tuple[int, ...], samples: int) -> list[tuple[int, ...]]:
    """``min(samples, elements)`` distinct element indices of ``shape`` (sampling without replacement), in flat order."""
    size = int(np.prod(shape, dtype=np.int64))
    flat = np.sort(rng.choice(size, size=min(samples, size), replace=False))
    return [tuple(int(v) for v in np.unravel_index(int(i), shape)) for i in flat]


def spot_check(graph: Mapping[str, Any], layers: Mapping[str, Mapping[str, np.ndarray]], codes: np.ndarray,
               result: Mapping[str, Any], oracles: Mapping[str, types.ModuleType], *, samples: int = 24, seed: int = 0,
               old_state: np.ndarray | None = None) -> dict[str, Any]:
    """Compare ``samples`` distinct elements of every node of a traced ``IntegerExecutor`` result with the scalar
    reference models. A stateful graph needs ``old_state`` exactly when the result is a warm forward
    (``result['stats']['cold_start']`` False); a disagreement raises ``ValueError``.

    Report: per node ``op``, ``method``, ``kind`` ('oracle' or 'copy_rule'), ``checked`` and ``mismatches``; totals
    ``checked`` = ``oracle_points`` + ``copy_rule_points``, ``mismatches``, ``cold_start`` (None for a stateless graph),
    ``scope``, ``sampling``, the ``seed`` and ``samples`` that the draw used (second pass of the audit fix, so that a
    record can be replayed) and ``oracle_scripts``: the SHA-256 of the bytes that ``load_rtl_oracles`` executed (the
    digest the module carries); ``None`` for a module that did not come from it, whose bytes are unknown (the first
    version hashed the file on disk, which need not be what ran)."""
    if not isinstance(samples, (int, np.integer)) or isinstance(samples, bool) or samples < 1:
        raise ValueError("SAMPLES_RANGE")
    has_state = any(node["op"] == "recurrent_lif" for node in graph["layers"])
    cold_start = None
    if has_state:
        stats = result.get("stats") or {}
        if "cold_start" not in stats:
            raise ValueError("RESULT_WITHOUT_STATE_STATS")
        cold_start = bool(stats["cold_start"])
        if cold_start != (old_state is None):
            raise ValueError("OLD_STATE_DISAGREES_WITH_RESULT")
    elif old_state is not None:
        raise ValueError("STATELESS_GRAPH_OLD_STATE")
    requant = oracles["requant_scalar_reference.py"].requant_s8
    add = oracles["add_aligned_reference.py"].add_aligned_s8
    mac = oracles["conv_mac_reference.py"].conv_mac_s32
    mean = oracles["fixed_mean_reference.py"]
    upsample = oracles["nearest_upsample_reference.py"].nearest2x_s8
    lif = oracles["lif_current_reference.py"].lif_current_s8_step
    values = {graph["input"]["id"]: codes, **result["nodes"]}
    report: dict[str, Any] = {}
    for number, node in enumerate(graph["layers"]):
        rng = np.random.default_rng([seed, number])
        op, name = node["op"], node["name"]
        out = result["nodes"][node["output"]]
        shape = out.shape
        picks = _picks(rng, shape, samples)
        checked, mismatches, method, kind = 0, 0, op, "oracle"
        params = layers.get(name, {})
        if op in ("conv2d", "conv2d_spike_accumulate"):
            x = values[node["inputs"][0]]
            raw = result["accumulators"][node["output"]]
            bias = params["bias"] if node["bias"] else np.zeros(shape[0], dtype=np.int32)
            for co, yo, xo in picks:
                a, w, terms = _conv_window(x, params["weights"], node, co, yo, xo)
                acc = mac(a, w, int(bias[co]), activation_kind="S1" if op == "conv2d_spike_accumulate" else "S8",
                          term_count=terms)[0]
                ok = acc == int(raw[co, yo, xo])
                if node["requant"]:
                    ok = ok and requant(acc, int(params["multipliers"][co]), int(params["shifts"][co]),
                                        relu=node["activation"] == "relu") == int(out[co, yo, xo])
                else:                                                      # raw S32 head: the node output is the accumulator
                    ok = ok and acc == int(out[co, yo, xo])
                checked, mismatches = checked + 1, mismatches + (not ok)
            method = "conv_mac_s32" + (" + requant_s8" if node["requant"] else "")
        elif op == "add_requant_align":
            left, right = values[node["inputs"][0]], values[node["inputs"][1]]
            for c, y, x in picks:
                got = add(int(left[c, y, x]), int(right[c, y, x]), left_multiplier=int(params["left_multipliers"][c]),
                          left_shift=int(params["left_shifts"][c]), right_multiplier=int(params["right_multipliers"][c]),
                          right_shift=int(params["right_shifts"][c]))
                got = got[0] if isinstance(got, tuple) else got
                checked, mismatches = checked + 1, mismatches + (int(got) != int(out[c, y, x]))
            method = "add_aligned_s8"
        elif op == "recurrent_lif":
            current = values[node["inputs"][0]]
            state = result["state"]
            previous = np.zeros(shape, dtype=np.int16) if old_state is None else old_state
            for c, y, x in picks:
                new_state, spike, _ = lif(int(previous[c, y, x]), int(current[c, y, x]), int(params["thresholds"][c]),
                                          state_valid=old_state is not None, multiplier=int(params["current_multipliers"][c]),
                                          shift=int(params["current_shifts"][c]))
                ok = int(new_state) == int(state[c, y, x]) and int(bool(spike)) == int(out[c, y, x])
                checked, mismatches = checked + 1, mismatches + (not ok)
            method = "lif_current_s8_step"
        elif op == "mean_fixed_6x6":
            x = values[node["inputs"][0]]
            for c, _, _ in picks:
                got = mean.fixed_mean6x6(tuple(tuple(int(v) for v in row) for row in x[c]))
                checked, mismatches = checked + 1, mismatches + (int(got) != int(out[c, 0, 0]))
            method = "fixed_mean6x6"
        elif op == "height_mean_fixed2":
            x = values[node["inputs"][0]]
            for c, _, w in picks:
                got = mean.fixed_mean2(int(x[c, 0, w]), int(x[c, 1, w]))
                checked, mismatches = checked + 1, mismatches + (int(got) != int(out[c, 0, w]))
            method = "fixed_mean2"
        elif op == "nearest_upsample2x":
            x = values[node["inputs"][0]]
            if tuple(x.shape) in UPSAMPLE_ORACLE_SHAPES:
                full = np.asarray(upsample(tuple(tuple(tuple(int(v) for v in row) for row in plane) for plane in x)),
                                  dtype=np.int64)
                mismatches, checked = int((full != out.astype(np.int64)).sum()), int(out.size)
                method = "nearest2x_s8 (whole map)"
            else:
                for c, y, xx in picks:
                    checked, mismatches = checked + 1, mismatches + (int(out[c, y, xx]) != int(x[c, y // 2, xx // 2]))
                method, kind = "copy rule (shape outside the oracle's two admitted shapes)", "copy_rule"
        report[name] = {"op": op, "method": method, "kind": kind, "checked": checked, "mismatches": mismatches}
    copy_rule = sum(r["checked"] for r in report.values() if r["kind"] == "copy_rule")
    total = sum(r["checked"] for r in report.values())
    digests = {name: getattr(oracles[name], "EITS_SOURCE_SHA256", None) for name in SCRIPTS}
    return {"nodes": report, "scope": ORACLE_SCOPE, "sampling": SAMPLING, "seed": int(seed), "samples": int(samples),
            "cold_start": cold_start, "checked": total, "oracle_points": total - copy_rule, "copy_rule_points": copy_rule,
            "mismatches": sum(r["mismatches"] for r in report.values()), "oracle_scripts": digests}


__all__ = ["collect_pins", "load_rtl_oracles", "oracle_pins", "spot_check"]
