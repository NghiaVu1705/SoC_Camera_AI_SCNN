"""Fixture tests of the D1 report gate. Generated tables are not hardware timing evidence."""
import contextlib
import io
import sys
import tempfile
import unittest
from hashlib import sha256
from pathlib import Path
from unittest.mock import patch

import check_p10_route as gate

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "soc_flow"))
import p10_clock_contract as contract

CLEAN_LOG = "Placement and routing completed\nBitstream generation completed\n"


def timing_fixture(shared=False, neural=50.0, ui=100.0):
    lines = [
        "<Part Number>: GW5AST-LV138FPG676AC1/I0", "<Device Version>: B",
        "<Numbers of Setup Violated Endpoints>: 0", "<Numbers of Hold Violated Endpoints>: 0",
        "<Numbers of Endpoints Analyzed>: 100",
    ]
    for i, (name, period) in enumerate(gate.D1_PERIOD_NS.items(), 1):
        if shared and name == "exts_hclk":
            continue
        source = {
            "neural_clk": "clk clk u_clk_rst/" + ("u_pll_ae350/u_pll/PLL_inst/CLKOUT2" if shared else
                                                   "u_pll_neural/u_pll/PLL_inst/CLKOUT1"),
            "clk_x1": ("u_eits_ddr3_shell/u_main_pll/u_pll/PLL_inst/CLKOUT2 mem_clk "
                       "u_eits_ddr3_shell/u_ddr3_exact/gw3_top/u_ddr_phy_top/fclkdiv/CLKOUT"),
        }.get(name)
        freq = 1000 / period
        kind = "Generated" if source else "Base"
        lines.append(f" {i} {name} {kind} {period:.3f} {freq:.3f}MHz 0.000 {period/2:.3f} {source or name}")
        if name in gate.REQUIRED_FMAX:
            actual = {"neural_clk": neural, "clk_x1": ui}.get(name, freq)
            lines.append(f" {i} {name} {freq:.3f}(MHz) {actual:.3f}(MHz)")
        lines.extend([f"  {name} setup 0.000 0", f"  {name} hold 0.000 0"])
    return "\n".join(lines)


def netlist_fixture(shared):
    generator = "eits_p10_clk_rst" if shared else "eits_clk_rst"
    engine = "bus" if shared else "neural"
    # Deliberately use different internal names at every hierarchy boundary.
    def mod(name, instances):
        blocks = [f"module {name} ();"]
        for typ, inst, pins in instances:
            blocks += [f"  {typ} {inst} (", ",\n".join(f"    .{k}({v})" for k, v in pins.items()), ");"]
        return "\n".join(blocks + ["endmodule\n"])
    top = mod("eits_soc_top_p10", [
        (generator, "u_clk_rst", dict(ddrout="ddr", ahbout="bus", coreout="core", neuout="neural")),
        ("eits_p10_engine_island", r"\g_p10.u_isl", dict(neural_clk=engine)),
        ("eits_exts_ahb_slave", "u_exts", dict(exts_hclk="bus")),
        ("eits_p10_ddr_h_guard", r"\g_hub.u_ddrh_guard", dict(ddr_hclk="ddr")),
        ("RiscV_AE350_SOC_Top", "u_ae350", dict(exts_hclk="bus", ddr_hclk="ddr", ae_core_clk="core")),
    ])
    reset = mod(generator, [
        ("AE", "u_pll_ae350", dict(w0="ddrout", w1="coreout", w2="ahbout")),
        ("NEU", "u_pll_neural", dict(wn="neuout")),
    ])
    return top + reset + mod("AE", [("AE_MOD", "u_pll", dict(a0="w0", a1="w1", a2="w2"))]) + mod(
        "AE_MOD", [("PLL", "PLL_inst", dict(CLKOUT0="a0", CLKOUT1="a1", CLKOUT2="a2"))]
    ) + mod("NEU", [("NEU_MOD", "u_pll", dict(an="wn"))]) + mod(
        "NEU_MOD", [("PLL", "PLL_inst", dict(CLKOUT1="an"))]
    )


class ClockGateTests(unittest.TestCase):
    def issues(self, timing, shared=False):
        with contextlib.redirect_stdout(io.StringIO()):
            return gate.analyze(CLEAN_LOG, timing, True, shared)

    def test_boundary_frequencies(self):
        self.assertEqual(self.issues(timing_fixture()), [])
        self.assertEqual(self.issues(timing_fixture(shared=True), shared=True), [])

    def test_fmax_overrides_zero_endpoints(self):
        for shared in (False, True):
            for clock, actual in (("neural_clk", (49.999, 100)), ("clk_x1", (50, 99.999))):
                errors = self.issues(timing_fixture(shared, *actual), shared)
                self.assertEqual(len(errors), 1)
                self.assertIn(clock + ": Fmax=", errors[0])

    def test_wrong_source_and_missing_clock(self):
        shared = timing_fixture(shared=True)
        for source, wrong in (("PLL_inst/CLKOUT2", "PLL_inst/CLKOUT0"), ("fclkdiv/CLKOUT", "wrong/CLKOUT")):
            with self.subTest(source=source):
                self.assertTrue(self.issues(shared.replace(source, wrong), shared=True))
        self.assertTrue(self.issues(shared, shared=False))
        self.assertTrue(self.issues(timing_fixture(), shared=True))

    def test_stage_and_consumer_provenance(self):
        with tempfile.TemporaryDirectory() as scratch:
            stage = Path(scratch)
            src = stage / "src"
            src.mkdir()
            vg = stage / "synth.vg"
            for shared in (False, True):
                generator = "eits_p10_clk_rst" if shared else "eits_clk_rst"
                values = {
                    "eits_soc_top_p10.v": f"{generator} #(.ENGINE_MHZ(50)) u_clk_rst ();",
                    generator + ".v": f"module {generator}(); endmodule",
                    "eits_soc_p10.sdc": "fixture clock source",
                    "eits_soc_p10.cst": "fixture cst",
                }
                hashes = {name: sha256(data.encode()).hexdigest() for name, data in values.items()}
                for name, data in values.items():
                    (src / name).write_text(data)
                (stage / "inputs.sha256").write_text("".join(f"{v}  src/{n}\n" for n, v in hashes.items()))
                vg.write_text(netlist_fixture(shared))
                # Only fixture digests are substituted; production never accepts these inputs.
                with patch.object(contract, "SHARED_INPUTS", hashes), contextlib.redirect_stdout(io.StringIO()):
                    self.assertEqual(contract.verify_stage(stage, vg), shared)
                    actual = vg.read_text()
                    vg.write_text(actual.replace(".exts_hclk(bus)", ".exts_hclk(ddr)", 1))
                    with self.assertRaisesRegex(ValueError, "incorrect D1 clock connectivity"):
                        contract.verify_stage(stage, vg)
                    vg.write_text(actual.replace(".CLKOUT2(a2)", ".CLKOUT2(a0)"))
                    with self.assertRaisesRegex(ValueError, "incorrect D1 clock connectivity"):
                        contract.verify_stage(stage, vg)
                    vg.write_text(actual)
                    (src / "eits_soc_p10.sdc").write_text("untracked change")
                    with self.assertRaisesRegex(ValueError, "stage input manifest failed"):
                        contract.verify_stage(stage, vg)
                    if shared:
                        (src / "eits_soc_p10.sdc").write_text(values["eits_soc_p10.sdc"])
                        with patch.dict(contract.SHARED_INPUTS, {"eits_soc_p10.sdc": "0" * 64}):
                            with self.assertRaisesRegex(ValueError, "shared D1 provenance mismatch"):
                                contract.verify_stage(stage, vg)


if __name__ == "__main__":
    unittest.main()
