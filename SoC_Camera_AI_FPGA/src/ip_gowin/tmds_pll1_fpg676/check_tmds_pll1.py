#!/usr/bin/env python3
"""check_tmds_pll1.py - recompute the frequencies of the single TMDS PLL (EITS_TMDS_PLL1) from the generated files and
compare them with the property file, the .ipc / .mod metadata and the SDC template of the V2 images. No Gowin tool is run.

usage: python3 -B check_tmds_pll1.py [--sdc FILE] [--main-pll-mod FILE]

Checks (exit code 0 = all pass, 1 = a check failed, 2 = input error)
  1  9 of the 22 properties of tmds_pll1_50_to_371_74.props are read from the file and compared with the generated eits_tmds_pll1_mod.v /
     .ipc / .mod: CLKIN_FREQ, CLKIN_DIV_VALUE, CLKFB_DIV_STATIC_VALUE, CLKFBOUT_DIV_STATIC_INT_VALUE / _FRAC_VALUE, CLKOUT0_DIV_STATIC_INT_VALUE,
     CLKOUT1_DIV_STATIC_VALUE, CLKOUT1_EN, Adcanced_Mode. General_Mode, LOCK_EN, PLL_Reset and the five *_DIV_DYN flags are checked only against
     fixed expectations of this script (not read from the .props); the five *_DIV_STATIC flags are not checked at all
  2  PFD, VCO, CLKOUT0, CLKOUT1 from the PLL generics (exact fractions), the 5:1 ratio, and the device limits
  3  the pixel clock gives the frame rate of the 1650 x 750 timing; the TMDS lane rate is 10 x the pixel clock
  4  PLL_INIT helper generics (CLK_PERIOD of the 50 MHz init clock, MULTI_FAC = FBDIV x integer MDIV), instance names u_pll / PLL_inst
  5  the create_generated_clock lines of the SDC template (-multiply_by / -divide_by on the pins of u_tmds_pll and of the main PLL
     u_eits_ddr3_shell/u_main_pll) give exactly the frequencies computed from the generics

Limits: VCO 650..1300 MHz and CLKIN 19..800 MHz for the 138K device [UG306-1.0.7E section 2.3, installed manual]; PFD 19..81.25 MHz
[DS1239-1.0.3E Table 3-18 as quoted in ../tmds_pll_60hz_fpg676/README.md; the datasheet itself was not re-read]. IDIV and FBDIV 1..64,
MDIV 2..128 in steps of 1/8 [UG306 section 5.1]. Frequency formulas [UG306 section 5.1]: Fpfd = Fin / IDIV, Fvco = Fpfd * FBDIV * MDIV,
Fclkout = Fvco / ODIV (internal feedback, VCO mode).
"""
import os
import re
import sys
from fractions import Fraction

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_SDC = os.path.normpath(os.path.join(HERE, "..", "..", "..", "soc", "constraints", "eits_soc_v2.sdc.tmpl"))
DEFAULT_MAIN = os.path.normpath(os.path.join(HERE, "..", "main_pll_24_40_400_fpg676", "gowin_pll_400M_mod.v"))
VCO_MIN, VCO_MAX = Fraction(650), Fraction(1300)
PFD_MIN, PFD_MAX = Fraction(19), Fraction(81, 1) + Fraction(1, 4)
IN_MIN, IN_MAX = Fraction(19), Fraction(800)
fails = []


def rd(name):
    with open(os.path.join(HERE, name) if not os.path.isabs(name) else name, encoding="ascii") as f:
        return f.read()


def check(ok, msg):
    print("  %s  %s" % ("OK  " if ok else "FAIL", msg))
    if not ok:
        fails.append(msg)


def defparams(text, inst):
    """defparam <inst>.<NAME> = <value>;  ->  {NAME: value} (strings, quotes stripped)"""
    d = {}
    for m in re.finditer(r"defparam\s+%s\.(\w+)\s*=\s*([^;]+);" % re.escape(inst), text):
        d[m.group(1)] = m.group(2).strip().strip('"')
    return d


def freqs(g, fin):
    """exact frequencies in MHz from the PLL generics g (strings)."""
    idiv, fbdiv = int(g["IDIV_SEL"]), int(g["FBDIV_SEL"])
    mdiv = Fraction(int(g["MDIV_SEL"])) + Fraction(int(g["MDIV_FRAC_SEL"]), 8)
    pfd = fin / idiv
    vco = pfd * fbdiv * mdiv
    out = {}
    for k in range(7):
        if g.get("CLKOUT%d_EN" % k, "FALSE") == "TRUE":
            odiv = Fraction(int(g["ODIV%d_SEL" % k]))
            if k == 0:
                odiv += Fraction(int(g["ODIV0_FRAC_SEL"]), 8)
            out[k] = vco / odiv
    return pfd, vco, mdiv, out


def sdc_clocks(text):
    """create_generated_clock lines -> {name: (pin, divide, multiply)}"""
    res = {}
    for ln in text.split("\n"):
        if not ln.startswith("create_generated_clock"):
            continue
        name = re.search(r"-name\s+(\S+)", ln).group(1)
        pin = re.search(r"\[get_pins\s+\{([^}]+)\}\]", ln)
        dv = re.search(r"-divide_by\s+(\d+)", ln)
        mu = re.search(r"-multiply_by\s+(\d+)", ln)
        if pin and dv and mu:
            res[name] = (pin.group(1), int(dv.group(1)), int(mu.group(1)))
    return res


def main(argv):
    sdc_path, main_path = DEFAULT_SDC, DEFAULT_MAIN
    i = 0
    while i < len(argv):
        if argv[i] == "--sdc":
            sdc_path = argv[i + 1]; i += 2
        elif argv[i] == "--main-pll-mod":
            main_path = argv[i + 1]; i += 2
        else:
            print(__doc__); return 2
    try:
        props = {}
        for ln in rd("tmds_pll1_50_to_371_74.props").split("\n"):
            ln = ln.split("#", 1)[0].strip()
            if ln:
                k, v = ln.split("=", 1)
                props[k.strip()] = v.strip()
        mod, wrap, ipc, modfile = rd("eits_tmds_pll1_mod.v"), rd("eits_tmds_pll1.v"), rd("eits_tmds_pll1.ipc"), rd("eits_tmds_pll1.mod")
        sdc = rd(sdc_path)
        mainmod = rd(main_path)
    except (OSError, ValueError) as e:
        print("check_tmds_pll1: %s" % e, file=sys.stderr)
        return 2
    g = defparams(mod, "PLL_inst")
    ipc_cfg = dict(re.findall(r"^(\w+)=(.*)$", ipc.split("[Config]", 1)[1], re.M))
    modkv = {}
    for ln in modfile.split("\n"):
        mm = re.match(r"^-(\w+)\s+(\S+)", ln)
        if mm:
            modkv.setdefault(mm.group(1), mm.group(2))

    print("== 1  property file against the generated files")
    pmap = [   # props name -> (generic in _mod.v, ipc key, .mod key)
        ("CLKIN_FREQ", "FCLKIN", "ClkinClockFrequency", "fclkin"),
        ("CLKIN_DIV_VALUE", "IDIV_SEL", "ClkinDividerFactorStaticValue", "idiv_sel"),
        ("CLKFB_DIV_STATIC_VALUE", "FBDIV_SEL", "ClkfbDivideFactorStaticValue", "fbdiv_sel"),
        ("CLKFBOUT_DIV_STATIC_INT_VALUE", "MDIV_SEL", "ClkfboutVCODivideFactorStaticValue", "mdiv_sel"),
        ("CLKFBOUT_DIV_STATIC_FRAC_VALUE", "MDIV_FRAC_SEL", "ClkfboutVCOFractionalDivideFactorStaticValue", "mdiv_frac_sel"),
        ("CLKOUT0_DIV_STATIC_INT_VALUE", "ODIV0_SEL", "Clkout0VCODivideFactorStaticValue", "odiv0_sel"),
        ("CLKOUT1_DIV_STATIC_VALUE", "ODIV1_SEL", "Clkout1VCODivideFactorStaticValue", "odiv1_sel"),
    ]
    for pname, gen, ipk, modk in pmap:
        want = props[pname]
        check(g.get(gen) == want and ipc_cfg.get(ipk) == want and modkv.get(modk) == want,
              "%s=%s : _mod.v %s=%s, .ipc %s=%s, .mod -%s %s" % (pname, want, gen, g.get(gen), ipk, ipc_cfg.get(ipk), modk, modkv.get(modk)))
    check(g.get("CLKOUT1_EN") == "TRUE" and props["CLKOUT1_EN"] == "true" and ipc_cfg.get("EnableClkout1") == "true",
          "CLKOUT1_EN=true : _mod.v CLKOUT1_EN=%s, .ipc EnableClkout1=%s" % (g.get("CLKOUT1_EN"), ipc_cfg.get("EnableClkout1")))
    others_off = all(g.get("CLKOUT%d_EN" % k) == "FALSE" for k in range(2, 7))
    check(others_off and ipc_cfg.get("EnableClkfbout") == "false", "CLKOUT2..6 and CLKFBOUT stay disabled")
    check(props["Adcanced_Mode"] == "true" and ipc_cfg.get("AdvancedMode") == "true" and ipc_cfg.get("GeneralMode") == "false",
          "advanced mode (static dividers), general mode off")
    check(g.get("DYN_IDIV_SEL") == g.get("DYN_FBDIV_SEL") == g.get("DYN_MDIV_SEL") == g.get("DYN_ODIV0_SEL") == g.get("DYN_ODIV1_SEL") == "FALSE",
          "all dividers static (DYN_*_SEL = FALSE)")
    check(modkv.get("en_lock") == "true" and modkv.get("rst") == "true", "lock and reset ports enabled (.mod -en_lock / -rst)")

    print("== 2  frequencies from the generics (exact)")
    fin = Fraction(g["FCLKIN"])
    pfd, vco, mdiv, out = freqs(g, fin)
    f0, f1 = out[0], out[1]
    print("       Fin %s MHz  IDIV %s  FBDIV %s  MDIV %s (= %s)  ODIV0 %s  ODIV1 %s" % (
        fin, g["IDIV_SEL"], g["FBDIV_SEL"], g["MDIV_SEL"] + " + " + g["MDIV_FRAC_SEL"] + "/8", mdiv, g["ODIV0_SEL"], g["ODIV1_SEL"]))
    print("       PFD %s MHz   VCO %s MHz = %.4f   CLKOUT0 %s = %.6f MHz   CLKOUT1 %s = %.6f MHz" % (
        pfd, vco, float(vco), f0, float(f0), f1, float(f1)))
    check(IN_MIN <= fin <= IN_MAX, "CLKIN %s MHz inside %s..%s MHz" % (fin, IN_MIN, IN_MAX))
    check(PFD_MIN <= pfd <= PFD_MAX, "PFD %s MHz inside %s..%s MHz" % (pfd, PFD_MIN, PFD_MAX))
    check(VCO_MIN <= vco <= VCO_MAX, "VCO %s MHz inside %s..%s MHz" % (float(vco), VCO_MIN, VCO_MAX))
    check(f0 == 5 * f1, "CLKOUT0 / CLKOUT1 = %s (exactly 5, 10 bits per pixel through the 5x DDR serialiser)" % (f0 / f1))
    check(f1 == Fraction(50) * 89 / 60 and f0 == Fraction(50) * 89 / 12, "CLKOUT0 = 50 x 89 / 12 MHz, CLKOUT1 = 50 x 89 / 60 MHz")

    print("== 3  video timing")
    fps = float(f1) * 1e6 / (1650 * 750)
    print("       1650 x 750 at %.6f MHz: %.4f Hz  (CEA 59.94 Hz: %+.4f %%, 60 Hz: %+.4f %%); %.3f Mb/s per TMDS lane (vendor note: 800 Mb/s recommended)" % (
        float(f1), fps, (fps / (60 / 1.001) - 1) * 100, (fps / 60 - 1) * 100, float(f1) * 10))
    check(abs(fps / (60 / 1.001) - 1) < 2e-4, "frame rate within 0.02 %% of the 59.94 Hz mode (%.4f Hz)" % fps)

    print("== 4  PLL_INIT helper and instance names")
    gi = defparams(wrap, "u_pll_init")
    check(re.search(r"\bmodule\s+EITS_TMDS_PLL1\s*\(", wrap) is not None and re.search(r"\bEITS_TMDS_PLL1_MOD\s+u_pll\s*\(", wrap) is not None
          and re.search(r"\bPLL_INIT\s+u_pll_init\s*\(", wrap) is not None and "PLL PLL_inst" in mod,
          "module EITS_TMDS_PLL1 { EITS_TMDS_PLL1_MOD u_pll { PLL PLL_inst }, PLL_INIT u_pll_init }  -> hierarchy u_tmds_pll/u_pll/PLL_inst")
    check(gi.get("CLK_PERIOD") == "20", "PLL_INIT CLK_PERIOD = %s ns (50 MHz init clock)" % gi.get("CLK_PERIOD"))
    check(int(gi.get("MULTI_FAC", "-1")) == int(g["FBDIV_SEL"]) * int(g["MDIV_SEL"]),
          "PLL_INIT MULTI_FAC = %s = FBDIV %s x integer MDIV %s (generator-emitted, do not edit)" % (gi.get("MULTI_FAC"), g["FBDIV_SEL"], g["MDIV_SEL"]))
    check(re.search(r"input\s+clkin;\s*input\s+init_clk;\s*output\s+clkout0;\s*output\s+clkout1;\s*output\s+lock;\s*input\s+reset;", wrap) is not None,
          "ports: clkin, init_clk, clkout0, clkout1, lock, reset (reset = PLL_INIT I_RST, active high)")

    print("== 5  SDC template lines against the generics")
    clocks = sdc_clocks(sdc)
    tmds_pins = {"clk_tmds_5x": ("u_tmds_pll/u_pll/PLL_inst/CLKOUT0", f0), "clk_pix": ("u_tmds_pll/u_pll/PLL_inst/CLKOUT1", f1)}
    gm = defparams(mainmod, "PLL_inst")
    mp, mv, _mm, mout = freqs(gm, Fraction(gm["FCLKIN"]))
    # the main PLL (Gowin_PLL) generics enable CLKOUT0..2; freqs() only lists enabled outputs
    main_pins = {"cam_xclk": ("u_eits_ddr3_shell/u_main_pll/u_pll/PLL_inst/CLKOUT0", mout.get(0)), "mem_clk": ("u_eits_ddr3_shell/u_main_pll/u_pll/PLL_inst/CLKOUT2", mout.get(2))}
    print("       main PLL (%s): IDIV %s FBDIV %s MDIV %s -> VCO %s MHz, CLKOUT0 %s MHz, CLKOUT2 %s MHz" % (
        os.path.basename(main_path), gm["IDIV_SEL"], gm["FBDIV_SEL"], gm["MDIV_SEL"], mv, mout.get(0), mout.get(2)))
    for name, (pin, want) in list(tmds_pins.items()) + list(main_pins.items()):
        if name not in clocks:
            check(False, "SDC template has no create_generated_clock -name %s" % name)
            continue
        spin, dv, mu = clocks[name]
        got = fin * mu / dv
        check(spin == pin and got == want, "%s: pin %s, x%d / %d of 50 MHz = %.6f MHz, generics give %.6f MHz" % (
            name, spin, mu, dv, float(got), float(want)))
    print("check_tmds_pll1: %s" % ("all checks passed" if not fails else "%d check(s) FAILED" % len(fails)))
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
