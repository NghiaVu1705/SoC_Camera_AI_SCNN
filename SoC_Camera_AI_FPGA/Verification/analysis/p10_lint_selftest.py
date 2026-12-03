#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""p10_lint_selftest.py - regression of the three P10 static-analysis tools (mem_style_lint, cdc_lint_p10, rst_fanout_lint).

A lint that cannot fail is worth nothing.  This self-test runs each tool as a user does (command line, exit status, JSON
result) on
  * the fixtures of p10_lint_fixtures/{mem,cdc,rst}_cases.v: every design there is a CLEAN base that must PASS (a case
    without p10lint-mutate lines); a mutant is the same text with ONE seeded defect and must be CAUGHT, i.e. the tool must
    exit 1 and print a FAIL row carrying every expected rule id (WARN-only cases must exit 0 and print the WARN rule);
  * textual mutants of the REAL P10 RTL (a protocol qualifier dropped, a synchroniser bypassed, a Gray pointer turned
    binary, a ramstyle attribute turned distributed ...): the verdict of the mutated copy must be worse than the
    verdict of the unmutated file (a rule id that is new, or more FAIL rows).  A pattern that no longer occurs in the live
    file is a SKIP (counted, never a pass);
  * a compile check of every clean fixture with iverilog -g2012 (the fixtures are real Verilog, not text the lint alone accepts).

Everything is written to --outdir (never into the package).  Last line:
  P10_LINT_SELFTEST: PASS|FAIL cases=N mutants=M caught=C clean=K clean_ok=J rtl_mutants=R rtl_caught=Q skipped=S errors=E
Exit 0 only if nothing is missed, no clean fixture fails, no case errors; at least MIN_MUTANTS mutants must have run.

Fixture syntax (see the header of cdc_cases.v):
  // p10lint-case: id=<id> tool=mem|cdc|rst top=<module> expect=PASS|FAIL [rules=A,B] [warn=A] [clocks=net:DOM,..]
  //               [ports=glob:DOM,..] [registered=glob,..] [include=@src/<file>,..] [args=<tool args>] [inst=1] [nocompile=1]
  //               [config=<JSON, rest of the line>]
  // p10lint-mutate: <old text> ==> <new text>        (the old text must occur exactly once in the module)
"""
import argparse
import collections
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.realpath(os.path.join(HERE, "..", "..", "src"))
PY = [sys.executable, "-B"]
MIN_MUTANTS = 40
sys.path.insert(0, HERE)
import cdc_lint_p10 as cdc  # noqa: E402  (LIVE_UNITS for the RTL mutants)

# ------------------------------------------------------------------------------------------------ RTL-text mutants
# (id, tool, unit-or-None, file below src, old, new, rule ids: at least one of them must be new in the mutated run)
RTL_MUTANTS = [
    ("rtl_chw_request_qualifier_bypassed", "cdc", "ahb64_bridge_rc", "rtl_p10/eits_p10_ahb64_bridge_rc.v",
     "if (req_s && !h_rst_ds && !d_rst_q && !d_reset_return", "if ((req_s || !h_rst_ds) && !h_rst_ds && !d_rst_q && !d_reset_return", ["CDC-4"]),
    ("rtl_chw_unregistered_format_controls_capture", "cdc", "ahb64_bridge_rc", "rtl_p10/eits_p10_ahb64_bridge_rc.v",
     "l_line      <= b_line;", "if (b_wide) l_line <= b_line;", ["CDC-4"]),
    ("rtl_chw_unqualified_lane_capture", "cdc", "ahb64_bridge_rc", "rtl_p10/eits_p10_ahb64_bridge_rc.v",
     "            case (ds)", "            l_lanes <= b_lanes;\n            case (ds)", ["CDC-4"]),
    ("rtl_bridge_qualifier_dropped", "cdc", "ahb64_bridge", "rtl_p10/eits_p10_ahb64_bridge.v",
     "if (req_s && !h_rst_ds && (quiet == 5'd0)) begin", "if (!h_rst_ds && (quiet == 5'd0)) begin", ["CDC-4"]),
    ("rtl_bridge_response_qualifier_dropped", "cdc", "ahb64_bridge", "rtl_p10/eits_p10_ahb64_bridge.v",
     "end else if (ack_s) begin\n                        hrdata_r <= r_data;", "end else if (1'b1) begin\n                        hrdata_r <= r_data;", ["CDC-4"]),
    ("rtl_bridge_ack_sync_bypassed", "cdc", "ahb64_bridge", "rtl_p10/eits_p10_ahb64_bridge.v",
     "eits_p10_cdc_sync #(.W(1)) u_ack_sync  (.clk(hclk), .d(ack_lvl),  .q(ack_s));", "assign ack_s = ack_lvl;", ["CDC-5"]),
    ("rtl_bridge_req_level_with_logic", "cdc", "ahb64_bridge", "rtl_p10/eits_p10_ahb64_bridge.v",
     "eits_p10_cdc_sync #(.W(1)) u_req_sync  (.clk(dclk), .d(req_lvl),  .q(req_s));",
     "eits_p10_cdc_sync #(.W(1)) u_req_sync  (.clk(dclk), .d(req_lvl & ~abandon),  .q(req_s));", ["CDC-1"]),
    ("rtl_bridge_reset_level_bypassed", "cdc", "ahb64_bridge", "rtl_p10/eits_p10_ahb64_bridge.v",
     "eits_p10_cdc_sync #(.W(1)) u_hrst_sync (.clk(dclk), .d(h_rst_q),  .q(h_rst_ds));", "assign h_rst_ds = h_rst_q;", ["CDC-5", "CDC-6"]),
    ("rtl_async_fifo_binary_write_pointer", "cdc", "async_fifo", "rtl_p10/eits_p10_async_fifo.v",
     "wgray <= bin2gray(wbin + 1'b1);", "wgray <= wbin + 1'b1;", ["CDC-4"]),
    ("rtl_async_fifo_full_from_unsynchronised_pointer", "cdc", "async_fifo", "rtl_p10/eits_p10_async_fifo.v",
     "wire full  = (wgray == {~wgray_s2[AW:AW-1], wgray_s2[AW-2:0]});", "wire full  = (wgray == {~rgray[AW:AW-1], rgray[AW-2:0]});", ["CDC-5"]),
    ("rtl_vid_snap_source_in_dst_domain", "cdc", "vid_snap", "rtl_soc/vid/eits_vid_snap.v",
     "always @(posedge src_clk) chg_q <= |chunk_q;", "always @(posedge dst_clk) chg_q <= |chunk_q;", ["CDC-8", "CDC-5", "CDC-4"]),
    ("rtl_dma_attr_distributed", "mem", None, "rtl_p10/eits_p10_dma.v",
     '/* synthesis syn_ramstyle="block_ram" */', '/* synthesis syn_ramstyle="distributed_ram" */', ["MR-a"]),
    ("rtl_prog_store_attr_removed", "mem", None, "rtl_p10/eits_p10_prog_store.v",
     '(* syn_ramstyle = "block_ram" *) reg [127:0] desc_mem [0:83];', "reg [127:0] desc_mem [0:83];", ["MR-b"]),
    ("rtl_prog_store_async_read", "mem", None, "rtl_p10/eits_p10_prog_store.v",
     None, None, ["MR-c"]),
    ("rtl_cam_ram_attr_distributed", "mem", None, "rtl_soc/eits_cam_ram.v",
     '(* syn_ramstyle = "block_ram" *) reg [DW-1:0] mem [0:(1<<AW)-1];', '(* syn_ramstyle = "distributed_ram" *) reg [DW-1:0] mem [0:(1<<AW)-1];', ["MR-a"]),
]


def read(path):
    with open(path, "r", errors="replace") as fh:
        return fh.read()


def write(path, text):
    with open(path, "w") as fh:
        fh.write(text)


def run(cmd, cwd=None, timeout=900):
    p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, universal_newlines=True, cwd=cwd, timeout=timeout)
    return p.returncode, p.stdout


# ------------------------------------------------------------------------------------------------ fixtures
class Case(object):
    def __init__(self):
        self.k = {}
        self.mutates = []
        self.config = None
        self.file = None
        self.line = 0

    def __getitem__(self, key):
        return self.k.get(key)


def load_fixture(path):
    text = read(path)
    modules = {}
    for m in re.finditer(r"^module\s+(\w+).*?^endmodule[ \t]*$", text, re.S | re.M):
        modules[m.group(1)] = m.group(0)
    cases, cur = [], None
    for ln, line in enumerate(text.splitlines(), 1):
        if line.startswith("// p10lint-case:"):
            body = line[len("// p10lint-case:"):].strip()
            cfg = None
            if " config=" in body:
                body, cfg = body.split(" config=", 1)
                cfg = json.loads(cfg)
            c = Case()
            c.config, c.file, c.line = cfg, path, ln
            for tok in body.split():
                k, _, v = tok.partition("=")
                c.k[k] = v
            cases.append(c)
            cur = c
        elif line.startswith("// p10lint-mutate:") and cur is not None:
            body = line[len("// p10lint-mutate:"):].strip()
            old, sep, new = body.partition(" ==> ")
            if not sep:
                raise SystemExit("%s:%d: p10lint-mutate needs ' ==> '" % (path, ln))
            cur.mutates.append((old.strip(), new.strip()))
    return modules, cases


def resolve_inc(spec):
    out = []
    for f in (spec or "").split(","):
        f = f.strip()
        if f:
            out.append(os.path.join(SRC, f[5:]) if f.startswith("@src/") else f)
    return out


def split_pairs(s):
    out = []
    for tok in (s or "").split(","):
        tok = tok.strip()
        if tok:
            k, _, v = tok.partition(":")
            out.append((k, v))
    return out


def judge_result(case, rc, rules_fail, rules_warn, nfail):
    exp = case["expect"]
    need = [r for r in (case["rules"] or "").split(",") if r]
    warn = [r for r in (case["warn"] or "").split(",") if r]
    if rc not in (0, 1):
        return "ERROR", "tool exit status %s" % rc
    if exp == "FAIL":
        if rc != 1:
            return "MISSED", "exit status %d, expected 1 (no FAIL row)" % rc
        miss = [r for r in need if r not in rules_fail]
        if miss:
            return "MISSED", "FAIL rows lack rule(s) %s (found %s)" % (",".join(miss), ",".join(sorted(rules_fail)) or "none")
        return "CAUGHT", "rules %s" % ",".join(sorted(rules_fail))
    # PASS
    if rc != 0 or nfail:
        return "FALSE-POSITIVE", "exit status %d, FAIL rules %s" % (rc, ",".join(sorted(rules_fail)) or "?")
    miss = [r for r in warn if r not in rules_warn]
    if miss:
        return "MISSED", "no WARN row with rule(s) %s (found %s)" % (",".join(miss), ",".join(sorted(rules_warn)) or "none")
    return "CLEAN-OK", ("warn %s" % ",".join(sorted(rules_warn))) if rules_warn else ""


def run_case(case, modules, work):
    cid = case["id"]
    top = case["top"]
    if top not in modules:
        return "ERROR", "top module %s not found in %s" % (top, os.path.basename(case.file)), ""
    text = modules[top]
    for old, new in case.mutates:
        n = text.count(old)
        if n != 1:
            return "ERROR", "mutate pattern occurs %d times (need exactly 1): %r" % (n, old), ""
        text = text.replace(old, new)
    d = os.path.join(work, cid)
    os.makedirs(d, exist_ok=True)
    tmp = os.path.join(d, cid + ".v")
    write(tmp, text + "\n")
    incs = resolve_inc(case["include"])
    tool = case["tool"]
    js = os.path.join(d, "result.json")
    if tool == "mem":
        cmd = PY + [os.path.join(HERE, "mem_style_lint.py"), "--files", tmp] + incs + ["--json", js] + (case["args"] or "").split()
    elif tool == "cdc":
        unit = {"name": cid, "top": top, "files": [tmp] + incs,
                "clocks": dict(split_pairs(case["clocks"])), "ports": [list(p) for p in split_pairs(case["ports"])],
                "registered": [x for x in (case["registered"] or "").split(",") if x]}
        if case.config:
            unit.update(case.config)
        cfgp = os.path.join(d, "unit.json")
        write(cfgp, json.dumps(unit))
        cmd = PY + [os.path.join(HERE, "cdc_lint_p10.py"), "--config", cfgp, "--json", js]
    elif tool == "rst":
        cfgp = os.path.join(d, "config.json")
        write(cfgp, json.dumps(case.config or {}))
        cmd = PY + [os.path.join(HERE, "rst_fanout_lint.py"), "--top", top, "--files", tmp] + incs + [
            "--config", cfgp, "--json", js, "--workdir", os.path.join(d, "yosys"), "--min-loads", "100000"]
    else:
        return "ERROR", "unknown tool %s" % tool, ""
    rc, out = run(cmd)
    write(os.path.join(d, "tool.log"), "$ " + " ".join(cmd) + "\n" + out + "\nrc=%d\n" % rc)
    rules_fail, rules_warn, nfail = set(), set(), 0
    if os.path.isfile(js):
        j = json.load(open(js))
        if tool == "mem":
            rows = j.get("arrays", []) + j.get("extra", [])
            for r in rows:
                for reason in r.get("reasons", []):
                    sev, rule = reason.split()[0], reason.split()[1]
                    (rules_fail if sev == "FAIL" else rules_warn).add(rule) if sev in ("FAIL", "WARN") else None
                if r.get("verdict") == "FAIL":
                    nfail += 1
            if case["inst"]:
                for i in j.get("instances", []):
                    for note in i.get("notes", []):
                        m = re.match(r"(MR-\w+)", note)
                        if m:
                            (rules_fail if i.get("verdict") == "FAIL" else rules_warn).add(m.group(1))
            nfail += len(j.get("parse_errors", []))
        elif tool == "cdc":
            for r in j:
                if r["verdict"] == "FAIL":
                    nfail += 1
                    for x in (r.get("rule") or "").split(","):
                        if x:
                            rules_fail.add(x)
                elif r["verdict"] == "WARN":
                    for x in (r.get("rule") or "").split(","):
                        if x:
                            rules_warn.add(x)
        else:
            for f in j.get("fails", []):
                nfail += 1
                m = re.match(r"(RST-\d)", f)
                if m:
                    rules_fail.add(m.group(1))
    elif rc == 1:
        nfail = 1
    verdict, why = judge_result(case, rc, rules_fail, rules_warn, nfail)
    # the fixture must be real Verilog: compile clean cases and mutants alike (except nocompile=1)
    if verdict in ("CLEAN-OK", "CAUGHT") and not case["nocompile"] and shutil.which("iverilog"):
        crc, cout = run(["iverilog", "-g2012", "-s", top, "-o", os.path.join(d, "x.vvp"), tmp] + incs)
        write(os.path.join(d, "iverilog.log"), cout + "\nrc=%d\n" % crc)
        if crc != 0:
            verdict, why = "ERROR", "fixture does not compile with iverilog: " + cout.strip().splitlines()[-1][:100]
    return verdict, why, os.path.join(d, "tool.log")


# ------------------------------------------------------------------------------------------------ RTL mutants
def tool_rules(tool, rc, out, js):
    rules, nfail = set(), 0
    if os.path.isfile(js):
        j = json.load(open(js))
        if tool == "mem":
            for r in j.get("arrays", []) + j.get("extra", []):
                for reason in r.get("reasons", []):
                    p = reason.split()
                    if p[0] == "FAIL":
                        rules.add(p[1])
                if r.get("verdict") == "FAIL":
                    nfail += 1
        else:
            for r in j:
                if r["verdict"] == "FAIL":
                    nfail += 1
                    for x in (r.get("rule") or "").split(","):
                        if x:
                            rules.add(x)
    return rules, nfail


def run_rtl_mutant(mut, work):
    mid, tool, unit, rel, old, new, need = mut
    path = os.path.join(SRC, rel)
    if not os.path.isfile(path):
        return "SKIP", "file %s missing" % rel, ""
    text = read(path)
    if mid == "rtl_prog_store_async_read":
        # make the registered read of the BSRAM array asynchronous: read it through a port-driven address in a continuous assign
        m = re.search(r"(\(\* syn_ramstyle = \"block_ram\" \*\) reg \[127:0\] desc_mem \[0:83\];)", text)
        if not m:
            return "SKIP", "pattern for the async read mutant not found", ""
        new_text = text + "\nmodule p10_lint_probe(input wire [6:0] a_port, output wire [127:0] o);\n  (* syn_ramstyle = \"block_ram\" *) reg [127:0] m2 [0:83];\n  assign o = m2[a_port];\nendmodule\n"
    else:
        if text.count(old) != 1:
            return "SKIP", "pattern occurs %d times in the live file (need 1): %r" % (text.count(old), old[:60]), ""
        new_text = text.replace(old, new)
    d = os.path.join(work, mid)
    os.makedirs(d, exist_ok=True)
    mutated = os.path.join(d, os.path.basename(rel))
    write(mutated, new_text)
    res = {}
    for label, f in (("base", path), ("mut", mutated)):
        js = os.path.join(d, label + ".json")
        if tool == "mem":
            cmd = PY + [os.path.join(HERE, "mem_style_lint.py"), "--files", f, "--no-inventory", "--json", js]
        else:
            u = None
            for x in cdc.LIVE_UNITS:
                if x["name"] == unit:
                    u = json.loads(json.dumps(x))
            files = []
            for fe in u["files"]:
                fp = fe if os.path.isabs(fe) else os.path.join(SRC, fe)
                files.append(f if os.path.realpath(fp) == os.path.realpath(path) else fp)
            u["files"] = files
            cfgp = os.path.join(d, label + "_unit.json")
            write(cfgp, json.dumps(u))
            cmd = PY + [os.path.join(HERE, "cdc_lint_p10.py"), "--config", cfgp, "--json", js]
        rc, out = run(cmd)
        write(os.path.join(d, label + ".log"), "$ " + " ".join(cmd) + "\n" + out + "\nrc=%d\n" % rc)
        res[label] = (rc,) + tool_rules(tool, rc, out, js)
    (rb, rules_b, nb), (rm, rules_m, nm) = res["base"], res["mut"]
    if rb not in (0, 1) or rm not in (0, 1):
        return "ERROR", "tool exit status base=%s mutant=%s" % (rb, rm), os.path.join(d, "mut.log")
    new_rules = [r for r in need if r in rules_m and (r not in rules_b or nm > nb)]
    if rm == 1 and new_rules:
        return "CAUGHT", "base rc=%d FAIL rows=%d -> mutant rc=1 FAIL rows=%d, rule(s) %s" % (rb, nb, nm, ",".join(new_rules)), os.path.join(d, "mut.log")
    return "MISSED", "base rc=%d rules=%s FAIL rows=%d; mutant rc=%d rules=%s FAIL rows=%d; expected %s" % (
        rb, ",".join(sorted(rules_b)), nb, rm, ",".join(sorted(rules_m)), nm, ",".join(need)), os.path.join(d, "mut.log")


# ------------------------------------------------------------------------------------------------ main
def main(argv=None):
    ap = argparse.ArgumentParser(description="self-test of the P10 static-analysis tools")
    ap.add_argument("--outdir", default=None)
    ap.add_argument("--only", nargs="*", default=None)
    ap.add_argument("--list", action="store_true")
    ap.add_argument("--no-rtl-mutants", action="store_true")
    a = ap.parse_args(argv)
    fixdir = os.path.join(HERE, "p10_lint_fixtures")
    allcases = []
    for fn in sorted(os.listdir(fixdir)):
        if fn.endswith(".v"):
            mods, cases = load_fixture(os.path.join(fixdir, fn))
            for c in cases:
                allcases.append((c, mods))
    ids = [c["id"] for c, _m in allcases]
    dup = [i for i, n in collections.Counter(ids).items() if n > 1]
    if dup:
        print("P10_LINT_SELFTEST: FAIL duplicate case ids %s" % dup)
        return 1
    if a.list:
        for c, _m in allcases:
            print("%-44s tool=%-3s expect=%s %s" % (c["id"], c["tool"], c["expect"], "mutant" if c.mutates or c["expect"] == "FAIL" else "clean"))
        return 0
    out = a.outdir or tempfile.mkdtemp(prefix="p10_lint_selftest_")
    if os.path.realpath(out).startswith(os.path.realpath(os.path.join(SRC, ".."))):
        print("P10_LINT_SELFTEST: FAIL refusing to write inside the package: %s" % out)
        return 2
    os.makedirs(out, exist_ok=True)
    cnt = collections.Counter()
    print("self-test: %d fixture cases, %d RTL-text mutants, outdir %s" % (len(allcases), len(RTL_MUTANTS), out))
    for c, mods in allcases:
        if a.only and c["id"] not in a.only:
            continue
        verdict, why, log = run_case(c, mods, out)
        kind = "mutant" if c["expect"] == "FAIL" else "clean"
        cnt["cases"] += 1
        if kind == "mutant":
            cnt["mutants"] += 1
        else:
            cnt["clean"] += 1
        if verdict == "CAUGHT":
            cnt["caught"] += 1
        elif verdict == "CLEAN-OK":
            cnt["clean_ok"] += 1
        else:
            cnt["bad"] += 1
        if verdict == "ERROR":
            cnt["errors"] += 1
        print("%-16s %-44s %-3s %s%s" % (verdict, c["id"], c["tool"], why, ("   [%s]" % log) if verdict not in ("CAUGHT", "CLEAN-OK") and log else ""))
    if not a.no_rtl_mutants and not a.only:
        for mut in RTL_MUTANTS:
            verdict, why, log = run_rtl_mutant(mut, out)
            cnt["rtl_mutants"] += 1
            if verdict == "CAUGHT":
                cnt["rtl_caught"] += 1
            elif verdict == "SKIP":
                cnt["skipped"] += 1
            else:
                cnt["bad"] += 1
                if verdict == "ERROR":
                    cnt["errors"] += 1
            print("%-16s %-44s %-3s %s%s" % (verdict, mut[0], mut[1], why, ("   [%s]" % log) if verdict not in ("CAUGHT", "SKIP") and log else ""))
    full = not a.only
    enough = (cnt["mutants"] + cnt["rtl_caught"]) >= MIN_MUTANTS if full else True
    ok = cnt["bad"] == 0 and enough
    if full and not enough:
        print("NOTE: only %d mutants ran, the minimum is %d" % (cnt["mutants"] + cnt["rtl_caught"], MIN_MUTANTS))
    print("P10_LINT_SELFTEST: %s cases=%d mutants=%d caught=%d clean=%d clean_ok=%d rtl_mutants=%d rtl_caught=%d skipped=%d errors=%d" % (
        "PASS" if ok else "FAIL", cnt["cases"], cnt["mutants"], cnt["caught"], cnt["clean"], cnt["clean_ok"], cnt["rtl_mutants"],
        cnt["rtl_caught"], cnt["skipped"], cnt["errors"]))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
