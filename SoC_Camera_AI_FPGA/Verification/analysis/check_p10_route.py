#!/usr/bin/env python3
"""Summarize completed Gowin P10c P&R and check the D1 timing constraints."""

import argparse
import re
import sys
from pathlib import Path


D1_PERIOD_NS = {
    "clk": 20.000,
    "exts_hclk": 20.000,
    "ddr_hclk": 20.000,
    "flash_spi_pad": 20.000,
    "flash_spi_clk": 20.000,
    "rtc_clk_32k": 30517.578,
    "cmos_pclk": 11.900,
    "ae_core": 1.250,
    "neural_clk": 20.000,
    "cam_xclk": 41.667,
    "mem_clk": 2.500,
    "clk_x1": 10.000,
    "clk_tmds_5x": 2.697,
    "clk_pix": 13.483,
}

REQUIRED_FMAX = {
    "clk", "exts_hclk", "ddr_hclk", "cmos_pclk", "neural_clk", "mem_clk",
    "clk_x1", "clk_pix",
}


def analyze(log, timing, bitstream, shared_neural=False):
    messages = []
    route_counts = re.findall(r"(\d+)\s+unrouted nets", log, re.IGNORECASE)
    routed = "Placement and routing completed" in log
    if route_counts:
        unrouted = max(map(int, route_counts))
    else:
        unrouted = 0 if routed else None
    print(f"unrouted_nets={unrouted if unrouted is not None else 'unknown'}")
    if not routed or unrouted != 0 or re.search(r"^ERROR\b", log, re.MULTILINE):
        messages.append("Gowin did not complete a clean route")
    if "Bitstream generation completed" not in log or not bitstream:
        messages.append("bitstream generation unverified")
    if not timing:
        return messages + ["post-route text STA report missing"]

    if not re.search(r"^<Part Number>:\s*GW5AST-LV138FPG676AC1/I0\s*$", timing, re.MULTILINE):
        messages.append("expected GW5AST-LV138FPG676AC1/I0 timing report")
    if not re.search(r"^<Device Version>:\s*B\s*$", timing, re.MULTILINE):
        messages.append("expected device version B in timing report")
    for label in ("Setup", "Hold"):
        match = re.search(rf"<Numbers of {label} Violated Endpoints>:\s*(\d+)", timing)
        if not match or int(match[1]):
            messages.append(f"global {label.lower()} violated endpoints: {match[1] if match else 'unknown'}")
    match = re.search(r"<Numbers of Endpoints Analyzed>:\s*(\d+)", timing)
    if not match or not int(match[1]):
        messages.append("no evidence of analyzed endpoints")

    periods = {name: float(period) for name, period in re.findall(
        r"^\s*\d+\s+(\w+)\s+(?:Base|Generated)\s+([\d.]+)\s+[\d.]+MHz", timing, re.MULTILINE
    )}
    if shared_neural and "exts_hclk" in periods:
        messages.append("unexpected independent EXTS clock in shared D1 report")
    pll = "u_clk_rst/u_pll_ae350/u_pll/PLL_inst/CLKOUT2" if shared_neural else "u_clk_rst/u_pll_neural/u_pll/PLL_inst/CLKOUT1"
    clock_sources = {
        "neural_clk": ["clk", "clk", pll],
        "clk_x1": ["u_eits_ddr3_shell/u_main_pll/u_pll/PLL_inst/CLKOUT2", "mem_clk",
                   "u_eits_ddr3_shell/u_ddr3_exact/gw3_top/u_ddr_phy_top/fclkdiv/CLKOUT"],
    }
    for name, expected_source in clock_sources.items():
        rows = re.findall(r"^[ \t]*\d+[ \t]+" + name + r"[ \t]+(Base|Generated)[ \t]+([^\n]+)$", timing, re.M)
        if len(rows) != 1 or rows[0][0] != "Generated" or rows[0][1].split()[4:] != expected_source:
            messages.append(f"{name}: generated clock source/master/object mismatch, expected {expected_source}")
    fmax_rows = re.findall(
        r"^\s*\d+\s+(\w+)\s+[\d.]+\(MHz\)\s+([\d.]+)\(MHz\)", timing, re.MULTILINE
    )
    fmax = dict(fmax_rows)
    counts = {(clock, mode): (float(tns), int(count)) for clock, mode, tns, count in re.findall(
        r"^\s+(\w+)\s+(setup|hold)\s+(-?[\d.]+)\s+(\d+)\s*$", timing, re.MULTILINE
    )}
    section = timing.partition("Note:Core Timing Report")[2].partition("3.1 Path Slacks Table")[2]
    section = section.partition("3.1.3 Recovery Paths Table")[0]
    setup, _, hold = section.partition("3.1.2 Hold Paths Table")
    displayed_slack = {}
    for mode, paths in (("setup", setup), ("hold", hold)):
        for slack, clock in re.findall(
            r"^\s*\d+\s+(-?[\d.]+)\s+\S+\s+\S+\s+\w+:\[[RF]\]\s+(\w+):\[[RF]\]",
            paths, re.MULTILINE,
        ):
            key = (clock, mode)
            value = float(slack)
            displayed_slack[key] = min(displayed_slack.get(key, value), value)

    print("clock\tperiod_ns\tfmax_mhz\tsetup_min_shown_ns\tsetup_tns_ns\tsetup_eps"
          "\thold_min_shown_ns\thold_tns_ns\thold_eps")
    for clock, expected in D1_PERIOD_NS.items():
        if clock == "exts_hclk" and shared_neural:
            continue
        actual = periods.get(clock)
        if actual is None or abs(actual - expected) > 0.002:
            messages.append(f"{clock}: expected {expected} ns, observed {actual}")
        if clock in REQUIRED_FMAX and clock not in fmax:
            messages.append(f"{clock}: no Fmax reported for required logic clock")
        if clock in ("neural_clk", "clk_x1") and clock in fmax:
            target = 1000.0 / expected
            if sum(name == clock for name, _ in fmax_rows) != 1:
                messages.append(f"{clock}: ambiguous Fmax in post-route summary")
            if float(fmax[clock]) < target:
                messages.append(f"{clock}: Fmax={fmax[clock]} MHz below D1 {target:g} MHz")
        row = [clock, actual, fmax.get(clock)]
        for mode in ("setup", "hold"):
            tns, eps = counts.get((clock, mode), (None, None))
            if tns != 0 or eps != 0:
                messages.append(f"{clock} {mode}: TNS={tns} ns, violated endpoints={eps}")
            elif displayed_slack.get((clock, mode), 0.0) < 0:
                messages.append(f"{clock} {mode}: negative displayed slack despite zero reported violations")
            row.extend((displayed_slack.get((clock, mode)), tns, eps))
        print("\t".join("unreported" if value is None else str(value) for value in row))
    return messages


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", type=Path)
    parser.add_argument("timing", type=Path)
    parser.add_argument("bitstream", type=Path)
    parser.add_argument("--stage", type=Path, help="prepared run_build_p10 directory with input manifest and synthesized netlist")
    parser.add_argument("--netlist", type=Path, help="explicit synthesis netlist (.vg or .vg.gz) for an archived --stage")
    args = parser.parse_args()
    if args.netlist and not args.stage:
        parser.error("--netlist requires --stage")
    shared = False
    provenance = []
    if args.stage:
        # In a prepared build the helper is next to this script. In the source
        # tree, it is shared with pin_check.py under Verification/soc_flow.
        here = Path(__file__).resolve().parent
        if not (here / "p10_clock_contract.py").is_file():
            sys.path.insert(0, str(here.parent / "soc_flow"))
        try:
            from p10_clock_contract import verify_stage
            shared = verify_stage(args.stage, args.netlist)
        except (ImportError, OSError, ValueError) as error:
            provenance.append(f"clock topology verification failed: {error}")
    timing = args.timing.read_text(errors="replace") if args.timing.is_file() else ""
    bitstream = args.bitstream.is_file() and args.bitstream.stat().st_size > 0
    messages = provenance + analyze(args.log.read_text(errors="replace"), timing, bitstream, shared)
    if messages:
        for message in messages:
            print(f"D1: {message}")
        print("ROUTE_STA_D1: FAIL")
        return 1
    print("ROUTE_STA_D1: PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
