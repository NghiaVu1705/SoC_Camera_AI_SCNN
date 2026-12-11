"""Provenance and physical source checks for the two approved P10c D1 clock layouts."""
import gzip
import hashlib
import re
from pathlib import Path
import subprocess

# D1 shared-AHB configuration validated with full-top RDC, lock-loss tests and
# whole-chip synthesis. Other RTL (engine, bridge, etc.) may change independently.
# Updated 2026-12-02 for d1_21b (matches d1_19 eits_soc_top_p10.v plus explicit .TRIM_DIAG(HAS_ENGINE != 0)
# parameter on u_vid_csr; clock/PLL wiring and SDC byte-identical to shared D1, verified by top_elab and rdc_reset).
SHARED_INPUTS = {
    "eits_soc_top_p10.v": "6c91811a62631d2369f3bc1007ef878434725bf0c6c822979bf2db338445c203",
    "eits_p10_clk_rst.v": "341c8f3628fa1ae7bcb5e5a1d49dbf07b0ab84bdc44f7b7f9f79fb7cd7142652",
    "eits_soc_p10.sdc": "ae67eef2fef6fe9dcb4f9beec9ff46348249efd3ea4922cdf654ad17c9202b79",
}


def uses_shared_clock(top):
    code = re.sub(r"/\*.*?\*/|//[^\n]*", "", top, flags=re.S)
    return re.search(r"\beits_p10_clk_rst\s*#", code) is not None


def check_shared_input(name, data):
    if hashlib.sha256(data).hexdigest() != SHARED_INPUTS[name]:
        raise ValueError(f"shared D1 provenance mismatch: {name}")


def module_body(text, name):
    m = re.search(r"^module\s+" + re.escape(name) + r"\s*\(.*?^endmodule\b", text, re.M | re.S)
    if not m:
        raise ValueError(f"missing synthesized module {name}")
    return m[0]


def cell(body, instance):
    m = re.search(r"^[ \t]*(\S+)[ \t]+\\?" + re.escape(instance) +
                  r"[ \t]*\([ \t]*\n(.*?)\n\s*\);", body, re.M | re.S)
    if not m:
        raise ValueError(f"missing synthesized instance {instance}")
    return m[1], dict(re.findall(r"\.(\w+)\s*\(\s*([^()\s]+)\s*\)", m[2]))


def pll_output(text, clock_module, tree_pins, pll_name, output):
    # Follow the actual port bindings back to the top. Identically named nets
    # in two different modules do not establish a physical connection.
    wrapper, wave_pins = cell(clock_module, pll_name)
    primitive_wrapper, wrapper_pins = cell(module_body(text, wrapper), "u_pll")
    primitive, pins = cell(module_body(text, primitive_wrapper), "PLL_inst")
    if primitive != "PLL":
        raise ValueError(f"{pll_name} does not contain the expected PLL primitive")
    try:
        return tree_pins[wave_pins[wrapper_pins[pins[output]]]]
    except KeyError as exc:
        raise ValueError(f"{pll_name}/{output} is not propagated to the top") from exc


def sink(body, instance, module, clock_pins):
    typ, pins = cell(body, instance)
    nets = {pins[p] for p in clock_pins if p in pins}
    if typ != module or len(nets) != 1:
        raise ValueError(f"cannot establish clock of {instance} ({typ}, {nets})")
    return nets.pop()


def verify_stage(stage, netlist=None):
    stage = Path(stage)
    manifest = stage / "inputs.sha256"
    check = subprocess.run(["shasum", "-a", "256", "--status", "-c", manifest.name],
                           cwd=stage, capture_output=True, text=True)
    if check.returncode:
        raise ValueError(f"stage input manifest failed: {manifest}")
    source = stage / "src"
    top_source = (source / "eits_soc_top_p10.v").read_bytes()
    shared = uses_shared_clock(top_source.decode())
    pinned = {line.split(maxsplit=1)[1].strip() for line in manifest.read_text().splitlines() if len(line.split(maxsplit=1)) == 2}
    generator = "eits_p10_clk_rst" if shared else "eits_clk_rst"
    for name in ("eits_soc_top_p10.v", generator + ".v", "eits_soc_p10.sdc", "eits_soc_p10.cst"):
        if "src/" + name not in pinned:
            raise ValueError(f"clock input missing from stage manifest: {name}")
    if shared:
        for name in SHARED_INPUTS:
            check_shared_input(name, (source / name).read_bytes())
    if netlist is None:
        netlist = stage / "proj/eits_soc_top_p10_p10/impl/gwsynthesis/eits_soc_top_p10.vg"
    with (gzip.open if netlist.suffix == ".gz" else open)(netlist, "rt") as stream:
        text = stream.read()
    top = module_body(text, "eits_soc_top_p10")
    clock_type, tree_pins = cell(top, "u_clk_rst")
    if clock_type != generator:
        raise ValueError(f"stage and netlist disagree on clock generator {clock_type}")
    clocks = module_body(text, clock_type)
    ahb = pll_output(text, clocks, tree_pins, "u_pll_ae350", "CLKOUT2")
    ddr = pll_output(text, clocks, tree_pins, "u_pll_ae350", "CLKOUT0")
    core = pll_output(text, clocks, tree_pins, "u_pll_ae350", "CLKOUT1")
    engine = ahb if shared else pll_output(text, clocks, tree_pins, "u_pll_neural", "CLKOUT1")
    expected_sources = 3 if shared else 4
    actual_sinks = (
        sink(top, "g_p10.u_isl", "eits_p10_engine_island", ("neural_clk", "exts_hclk", "clk")),
        sink(top, "u_exts", "eits_exts_ahb_slave", ("exts_hclk", "hclk")),
        sink(top, "g_hub.u_ddrh_guard", "eits_p10_ddr_h_guard", ("ddr_hclk", "hclk")),
    )
    ae_type, ae_pins = cell(top, "u_ae350")
    if (len({ahb, ddr, core, engine}) != expected_sources or actual_sinks != (engine, ahb, ddr) or
            ae_type != "RiscV_AE350_SOC_Top" or
            tuple(ae_pins.get(p) for p in ("exts_hclk", "ddr_hclk", "ae_core_clk")) != (ahb, ddr, core)):
        raise ValueError(f"incorrect D1 clock connectivity: PLL engine/EXTS/DDR {engine, ahb, ddr}, sinks {actual_sinks}")
    print(f"D1 topology={'shared' if shared else 'dedicated'} engine={engine} EXTS={ahb} DDR={ddr} core={core}")
    print(f"D1 netlist={netlist} SHA256={hashlib.sha256(text.encode()).hexdigest()}")
    return shared
