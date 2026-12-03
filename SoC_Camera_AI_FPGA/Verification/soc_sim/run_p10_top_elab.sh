#!/bin/zsh
# run_p10_top_elab.sh - elaboration / hierarchy / parity runner of eits_soc_top_p10 (P10 contract S8.1, WP-TOP acceptance).
#
# Usage: run_p10_top_elab.sh <p10a|p10b|p10c|negative> <OUTDIR> [row ...]
#        run_p10_top_elab.sh --list <p10a|p10b|p10c>        print the resolved file closure (TAG<TAB>path, TAG = R real RTL, M sim model, S scratch shell)
#   p10a = HAS_ENGINE 0, HUB_BYPASS 1, SNAP_AW 13   (VI-14a: the unmodified V2 rows must reproduce V2)
#   p10b = HAS_ENGINE 0, HUB_BYPASS 0, SNAP_AW 13   (VI-14b: hub in the path; failing checks are reported individually)
#   p10c = HAS_ENGINE 1, HUB_BYPASS 0, SNAP_AW 4    (product: elaboration only; V2 rows that need the V2 engine slot are not meaningful)
#   negative: the illegal parameter sets must stop iverilog, Verilator and Yosys at elaboration
#   rows (optional): glue boot loop loop4 fault perf nordy calib_timeout lock_timeout faults stall csr reset pll_real hostile cam   (the v2a_min rows of
#        run_v2_sim.sh, same parameters, geometry SMALL = 1 unless SMALL=0; the testbench is the UNMODIFIED Verification/soc_sim/tb_soc_top_v2.v:
#        a copy is made in OUTDIR with the DUT module name and the P10 parameters substituted by sed)
#        glue = the boot row run together with a generated glue testbench (tb_p10_glue, in OUTDIR): checks the top-level wiring that elaboration cannot show
#        (plic_irq -> EXT_INT bit order and 2-FF path, hub status and cal_ok crossings, guard window-error counter) by forcing nets of the design; verdict line
#        TB_P10_GLUE[...]; the verdict of the V2 testbench itself is not used for this row (HAS_ENGINE = 1 fails its V2 engine-slot checks by design)
# Gates (each prints one line; the verdict line is the LAST line): diffgate (cam copies differ from the originals only by SNAP_AW), closure (the top is in the
#   file closure; scratch shells from EITS_P10_SHELLDIR are listed, and REQUIRE_NO_SHELLS=1 makes any shell a failure: the acceptance run), hubcommon (the two g_hub variants share their common text), iverilog (elaboration of the V2
#   testbench against the top), names (instance paths of contract S1.2 resolve in this configuration), yosys (hierarchy -check -top eits_soc_top_p10),
#   then the rows. Exit status 0 iff every gate passes and (p10a, or ROWS_GATE=1) every requested row passes.
# Environment: EITS_SRC (src tree, default <package>/src), EITS_P10_SHELLDIR (directory of scratch shells for glue modules that do not exist yet; a real file
#   always wins; modules listed in EITS_P10_FORCE_SHELL are taken from the shell directory even if a real file exists), SMALL (default 1), RUN_TIMEOUT (wall s per
#   row, default 6000), ROWS_GATE (1: rows gate the exit status), REQUIRE_NO_SHELLS (1: a scratch shell in the closure fails the closure gate), KEEP_VVP, MUTDIR (directory OUTSIDE the package with mutated copies: a file with the same
#   basename replaces the file in the closure and in the diffgate / hubcommon gates; used to prove that the gates and the glue row catch a defect).
# All outputs go below OUTDIR (must be under /tmp or /private/tmp). Nothing is written into the package. No hardware, no installs.
set -u
HERE=${0:a:h}
V=${HERE:h}
PKG=${V:h}
SRC=${EITS_SRC:-$PKG/src}
MOD=$HERE/models
SHELLDIR=${EITS_P10_SHELLDIR:-}
MUTDIR=${MUTDIR:-}
mutf() { if [[ -n $MUTDIR && -f $MUTDIR/${1:t} ]]; then print -r -- "$MUTDIR/${1:t}"; else print -r -- "$1"; fi; }
RTLSOC=$SRC/rtl_soc
TBV2=$HERE/tb_soc_top_v2.v

# ------------------------------------------------------------------------------------------------ argument handling
LISTONLY=0
if [[ ${1:-} == --list ]]; then LISTONLY=1; shift; fi
CFG=${1:-}; OUT=${2:-}
case $CFG in
  p10a) HE=0; HB=1; SNAP=13; ENGMHZ=25;;
  p10b) HE=0; HB=0; SNAP=13; ENGMHZ=25;;
  p10c) HE=1; HB=0; SNAP=4;  ENGMHZ=50;;
  negative) HE=0; HB=1; SNAP=13; ENGMHZ=25;;
  *) print -u2 "usage: $0 <p10a|p10b|p10c|negative> <OUTDIR> [row ...]   |   $0 --list <p10a|p10b|p10c>"; exit 2;;
esac
if (( LISTONLY == 0 )); then
  case $OUT in /private/tmp/*|/tmp/*) ;; *) print -u2 "run_p10_top_elab: OUTDIR must be under /tmp or /private/tmp (got '$OUT')"; exit 2;; esac
  mkdir -p "$OUT" || exit 2
  shift 2
fi
ROWS=($@)
SMALL=${SMALL:-1}
RUN_TIMEOUT=${RUN_TIMEOUT:-6000}
ROWS_GATE=${ROWS_GATE:-$([[ $CFG == p10a ]] && echo 1 || echo 0)}

# ------------------------------------------------------------------------------------------------ file closure of eits_soc_top_p10 (python3 stdlib)
# Search order (first definition of a module name wins): the P10 source dirs, the V1/V2 RTL, the sim models of the V2 testbench (vendor IP stand-ins),
# the canonical RTL, then the scratch shells. DDR3 sequencer MIN of V2 (rtl_soc/vid/seq_min) is used (V2A rows); seq_shell is never mixed in.
resolve() {   # resolve <root.v ...>  -> TAG<TAB>path lines
  python3 -B - "$SRC" "$MOD" "${SHELLDIR}" "${EITS_P10_FORCE_SHELL:-}" "$@" <<'PY'
import os, re, sys
src, mod, shelldir, force = sys.argv[1:5]
roots = sys.argv[5:]
force = set(force.split())
def strip(t):
    t = re.sub(r'/\*.*?\*/', '', t, flags=re.S)
    return re.sub(r'//[^\n]*', '', t)
excl_rtl = {'eits_soc_top_v1.v', 'eits_soc_top.v', 'eits_soc_top_v2.v', 'eits_neural_pll.v', 'eits_neural_pll_mod.v', 'eits_engine_top.v',
            'eits_cam_sub.v', 'eits_cam_cap.v'}
v2_models = ['ae350_stub.v', 'eits_cam_dvp_model.v', 'eits_cam_sccb_model.v', 'ddr3_native_model.v', 'ddr3_ip_stub.v', 'vfb_behav_model.v',
             'dvi_tx_stub.v', 'tmds_pll_stub.v', 'v2_pll_stubs.v', 'v2_camera_line_sdp.v']
srcs = []     # (tag, path) in priority order
def add_dir(tag, d, only=None, skip=()):
    if not os.path.isdir(d): return
    for f in sorted(os.listdir(d)):
        if f.endswith('.v') and f not in skip and (only is None or f in only):
            srcs.append((tag, os.path.join(d, f)))
real_p10 = [os.path.join(src, 'rtl_soc'), os.path.join(src, 'rtl_p10')]
add_dir('R', os.path.join(src, 'rtl_soc'), skip=excl_rtl)
add_dir('R', os.path.join(src, 'rtl_soc', 'cam'))
add_dir('R', os.path.join(src, 'rtl_soc', 'vid'))
add_dir('R', os.path.join(src, 'rtl_soc', 'vid', 'seq_min'))
add_dir('R', os.path.join(src, 'rtl_p10'))
add_dir('R', os.path.join(src, 'rtl_canonical'))
add_dir('R', os.path.join(src, 'rtl_bisect'), only={'eits_engine_stub.v'})
add_dir('M', mod, only=set(v2_models))
if shelldir: add_dir('S', shelldir)
modfile = {}            # module name -> (tag, path)
defs = {}               # path -> [names]
for tag, p in srcs:
    names = re.findall(r'^\s*module\s+([A-Za-z_][A-Za-z0-9_$]*)', strip(open(p).read()), flags=re.M)
    defs[p] = names
    for n in names:
        if n in force and tag != 'S': continue
        if n not in modfile: modfile[n] = (tag, p)
# a forced name must exist in the shell directory
for n in force:
    if n not in modfile or modfile[n][0] != 'S':
        sys.stderr.write("EITS_P10_FORCE_SHELL: no shell for %s\n" % n)
seen_files = {}
todo = list(roots)
rootset = set(os.path.abspath(r) for r in roots)
texts = {}
while todo:
    f = todo.pop()
    t = texts.get(f)
    if t is None:
        t = set(re.findall(r'[A-Za-z_][A-Za-z0-9_$]*', strip(open(f).read())))
        texts[f] = t
    own = set(defs.get(f, []))
    for ident in t:
        if ident in modfile and ident not in own:
            tag, p = modfile[ident]
            if p not in seen_files and os.path.abspath(p) not in rootset:
                seen_files[p] = tag
                todo.append(p)
for p in sorted(seen_files, key=lambda x: (seen_files[x], x)):
    print("%s\t%s" % (seen_files[p], p))
PY
}

# ------------------------------------------------------------------------------------------------ list mode
if (( LISTONLY )); then
  resolve "$RTLSOC/eits_soc_top_p10.v"
  print "R\t$RTLSOC/eits_soc_top_p10.v"
  exit 0
fi

# ------------------------------------------------------------------------------------------------ logging helpers
GATES=0; FAILS=0
LOG=$OUT/${CFG}_gates.log
: > "$LOG"
gate() {   # gate <name> <rc> <detail>
  GATES=$((GATES + 1))
  if (( $2 == 0 )); then print "GATE $1: PASS $3" | tee -a "$LOG"
  else FAILS=$((FAILS + 1)); print "GATE $1: FAIL $3" | tee -a "$LOG"; fi
}

# Black-box headers (names, parameters, port directions and widths) of the sim models: Yosys cannot parse their behavioural tasks, hierarchy -check only needs the ports.
gen_bb() {   # gen_bb <out.v> <model.v ...>
  python3 -B - "$@" <<'PY'
import re, sys
def strip(t):
    t = re.sub(r'/\*.*?\*/', '', t, flags=re.S)
    return re.sub(r'//[^\n]*', '', t)
def match(t, i):
    d = 0
    for j in range(i, len(t)):
        if t[j] == '(': d += 1
        elif t[j] == ')':
            d -= 1
            if d == 0: return j
    raise SystemExit("unbalanced parentheses in a model header")
out = []
for f in sys.argv[2:]:
    t = strip(open(f).read())
    for m in re.finditer(r'\bmodule\s+([A-Za-z_][A-Za-z0-9_$]*)\s*', t):
        i = m.end(); hdr = ""
        if t[i] == '#':
            i = t.index('(', i); j = match(t, i); hdr += "#" + t[i:j+1] + " "; i = j + 1
            while t[i].isspace(): i += 1
        if t[i] == '(':
            j = match(t, i); hdr += t[i:j+1]
        out.append("(* blackbox *) module %s %s;\nendmodule\n" % (m.group(1), hdr))
open(sys.argv[1], 'w').write("".join(out))
PY
}

# ------------------------------------------------------------------------------------------------ gate: cam copies differ from the originals only by SNAP_AW
python3 -B - "$RTLSOC" "$OUT/${CFG}_diffgate.log" "$(mutf $RTLSOC/eits_p10_cam_cap.v)" "$(mutf $RTLSOC/eits_p10_cam_sub.v)" <<'PY'
import sys
d, logf, capf, subf = sys.argv[1:5]
def sub(text, old, new, count):
    n = text.count(old)
    if n != count: raise SystemExit("diffgate: expected %d occurrence(s) of %r in the original, found %d" % (count, old, n))
    return text.replace(old, new)
out = []
ok = True
# eits_cam_cap -> eits_p10_cam_cap
t = open(d + '/eits_cam_cap.v').read()
t = sub(t, "module eits_cam_cap (\n", "module eits_p10_cam_cap #(parameter integer SNAP_AW = 4) (   // P10 copy: V1 snapshot RAM address width (13 = V2, product 4, D-14)\n", 1)
t = sub(t, "    eits_cam_ram u_ram_e (\n", "    eits_cam_ram #(.AW(SNAP_AW)) u_ram_e (\n", 1)
t = sub(t, "    eits_cam_ram u_ram_o (\n", "    eits_cam_ram #(.AW(SNAP_AW)) u_ram_o (\n", 1)
t = sub(t, ".wa(w_addr), .wd(w_data),", ".wa(w_addr[SNAP_AW-1:0]), .wd(w_data),", 2)
t = sub(t, ".ra(rd_addr), .rd(", ".ra(rd_addr[SNAP_AW-1:0]), .rd(", 2)
a = open(capf).read()
same = (a == t); ok &= same
out.append("eits_p10_cam_cap.v == eits_cam_cap.v with 7 expected line edits: %s" % ("IDENTICAL" if same else "DIFFERENT"))
# eits_cam_sub -> eits_p10_cam_sub
t = open(d + '/eits_cam_sub.v').read()
t = sub(t, "module eits_cam_sub #(\n", "module eits_p10_cam_sub #(\n", 1)
t = sub(t, "    parameter [2:0]   I2C_SEL  = 3'b101             // TWI mux channel of the Pro dock J17 header\n",
           "    parameter [2:0]   I2C_SEL  = 3'b101,            // TWI mux channel of the Pro dock J17 header\n"
           "    parameter integer SNAP_AW  = 4                  // P10 copy: V1 snapshot RAM address width (13 = V2, product 4, D-14)\n", 1)
t = sub(t, "    eits_cam_cap u_cap (\n", "    eits_p10_cam_cap #(.SNAP_AW(SNAP_AW)) u_cap (\n", 1)
a = open(subf).read()
same = (a == t); ok &= same
out.append("eits_p10_cam_sub.v == eits_cam_sub.v with 3 expected line edits: %s" % ("IDENTICAL" if same else "DIFFERENT"))
open(logf, 'w').write("\n".join(out) + "\n")
print("; ".join(out))
sys.exit(0 if ok else 1)
PY
gate diffgate $? "(edits: module name, SNAP_AW parameter, eits_cam_ram AW override and address slices; log ${CFG}_diffgate.log)"

# ------------------------------------------------------------------------------------------------ gate: the two g_hub variants share the hub-common text
python3 -B - "$(mutf $RTLSOC/eits_soc_top_p10.v)" <<'PY'
import re, sys
t = open(sys.argv[1]).read()
blocks = re.findall(r'// ---- hub-common begin\n(.*?)\n\s*// ---- hub-common end', t, flags=re.S)
if len(blocks) != 2: print("hub-common blocks found: %d (expected 2)" % len(blocks)); sys.exit(1)
same = blocks[0] == blocks[1]
print("hub-common blocks: %d lines, %s" % (blocks[0].count("\n") + 1, "identical" if same else "DIFFERENT"))
sys.exit(0 if same else 1)
PY
gate hubcommon $? "(text between the hub-common markers of the two g_hub variants)"

# ------------------------------------------------------------------------------------------------ negative mode
if [[ $CFG == negative ]]; then
  resolve "$RTLSOC/eits_soc_top_p10.v" > "$OUT/negative_files.txt"
  closure=("$RTLSOC/eits_soc_top_p10.v"); while IFS=$'\t' read -r tg p; do closure+=("$p"); done < "$OUT/negative_files.txt"
  typeset -a bad
  bad=("HAS_ENGINE=1 HUB_BYPASS=1" "HAS_ENGINE=0 HUB_BYPASS=1 HAS_DMA=1" "HAS_ENGINE=0 HUB_BYPASS=1 ENGINE_MHZ=80" "HAS_ENGINE=0 HUB_BYPASS=1 SNAP_AW=14" \
       "HAS_ENGINE=0 HUB_BYPASS=1 SNAP_AW=0" "HAS_ENGINE=0 HUB_BYPASS=1 CAM_W=0" "HAS_ENGINE=0 HUB_BYPASS=1 CAM_H=0")
  # a legal reference elaboration must pass (proves that the negative failures come from the parameter set)
  iverilog -g2012 -Wno-timescale -I"$RTLSOC/cam" -s eits_soc_top_p10 -Peits_soc_top_p10.HAS_ENGINE=0 -Peits_soc_top_p10.HUB_BYPASS=1 -Peits_soc_top_p10.SNAP_AW=13 \
    -o "$OUT/neg_ref.vvp" "${closure[@]}" > "$OUT/neg_ref.log" 2>&1
  gate neg-reference-iverilog $? "(legal p10a parameter set elaborates; log neg_ref.log)"
  verilator --lint-only -Wno-lint -Wno-style -Wno-TIMESCALEMOD --top-module eits_soc_top_p10 -GHAS_ENGINE=0 -GHUB_BYPASS=1 -GSNAP_AW=13 -I"$RTLSOC/cam" "${closure[@]}" > "$OUT/neg_ref_vl.log" 2>&1
  gate neg-reference-verilator $? "(legal p10a parameter set passes the Verilator default warnings; log neg_ref_vl.log)"
  k=0
  for kv in $bad; do
    k=$((k + 1))
    popts=(); gopts=(); for q in ${=kv}; do popts+=(-Peits_soc_top_p10.$q); gopts+=(-G$q); done
    iverilog -g2012 -Wno-timescale -I"$RTLSOC/cam" -s eits_soc_top_p10 $popts -o "$OUT/neg.vvp" "${closure[@]}" > "$OUT/neg_iv_$k.log" 2>&1
    rc=$?; grep -q "eits_soc_top_p10: \|illegal_parameter_set" "$OUT/neg_iv_$k.log"; hit=$?
    gate "neg-iverilog[$kv]" $(( ! (rc != 0 && hit == 0) )) "(iverilog rc=$rc, message seen: $((1-hit)); must stop at elaboration)"
    verilator --lint-only -Wno-lint -Wno-style -Wno-TIMESCALEMOD --top-module eits_soc_top_p10 $gopts -I"$RTLSOC/cam" "${closure[@]}" > "$OUT/neg_vl_$k.log" 2>&1
    rc=$?; grep -q "eits_soc_top_p10: \|illegal_parameter_set" "$OUT/neg_vl_$k.log"; hit=$?
    gate "neg-verilator[$kv]" $(( ! (rc != 0 && hit == 0) )) "(verilator rc=$rc, message seen: $((1-hit)); must stop)"
  done
  # Yosys: the first illegal set (engine without hub) must stop hierarchy
  nm=(); for f in "${closure[@]}"; do case $f in */models/*) nm+=("$f");; esac; done
  gen_bb "$OUT/neg_models_bb.v" "${nm[@]}"
  { print "read_verilog -sv \"$OUT/neg_models_bb.v\""
    for f in "${closure[@]}"; do case $f in */models/*) ;; *) print "read_verilog -sv -I \"$RTLSOC/cam\" \"$f\"";; esac; done
    print "chparam -set HAS_ENGINE 1 -set HUB_BYPASS 1 eits_soc_top_p10"; print "hierarchy -check -top eits_soc_top_p10"; } > "$OUT/neg_yosys.ys"
  yosys -q -l "$OUT/neg_yosys.log" "$OUT/neg_yosys.ys" > "$OUT/neg_yosys.out" 2>&1
  rc=$?; grep -q "eits_soc_top_p10: " "$OUT/neg_yosys.log" "$OUT/neg_yosys.out"; hit=$?
  gate "neg-yosys[HAS_ENGINE=1 HUB_BYPASS=1]" $(( ! (rc != 0 && hit == 0) )) "(yosys rc=$rc, message seen: $((1-hit)))"
  print "P10_TOP_ELAB[negative]: $([[ $FAILS == 0 ]] && echo PASS || echo FAIL) gates=$GATES errors=$FAILS"
  exit $(( FAILS != 0 ))
fi

# ------------------------------------------------------------------------------------------------ resolve the closure of top + testbench
TBX=$OUT/${CFG}_tb_soc_top_v2.v
# the unmodified V2 testbench with the DUT module name and the P10 parameters substituted (the original file is not touched)
sed -e 's/eits_soc_top_v2 #(/eits_soc_top_p10 #(.HUB_BYPASS('$HB'), .SNAP_AW('$SNAP'), .CAM_W(H_ACT), .CAM_H(CAM_VACT), /' "$TBV2" > "$TBX"
nsub=$(grep -c 'eits_soc_top_p10 #(' "$TBX")
cmp -s <(sed -e 's/eits_soc_top_p10 #(.HUB_BYPASS('$HB'), .SNAP_AW('$SNAP'), .CAM_W(H_ACT), .CAM_H(CAM_VACT), /eits_soc_top_v2 #(/' "$TBX") "$TBV2"
gate tb-substitution $(( ! ( $? == 0 && nsub == 1 ) )) "(one DUT instantiation rewritten, reversing the sed gives the original testbench byte for byte)"

# names resolved in this configuration (contract S1.2): hierarchical references from a second root module
NAMES=$OUT/${CFG}_tb_p10_names.v
{
  print '`timescale 1ns/1ps'
  print '// generated by run_p10_top_elab.sh: every instance path of contract S1.2 that exists in this configuration must resolve'
  print 'module tb_p10_names;'
  print '    localparam T = "tb_soc_top_v2.dut";'
  print '    wire x_clkrst = ^{1'"'"'b0, tb_soc_top_v2.dut.u_clk_rst.rst_ok, tb_soc_top_v2.dut.u_clk_rst.u_pll_neural.lock_kill};'
  print '    wire x_cam    = ^{1'"'"'b0, tb_soc_top_v2.dut.u_cam.u_cap.rstn_a, tb_soc_top_v2.dut.u_cam.u_cap.u_ram_e.rclk, tb_soc_top_v2.dut.u_cam.u_cap.u_ram_o.rclk};'
  print '    wire x_vid    = ^{1'"'"'b0, tb_soc_top_v2.dut.u_vid_csr.u_vctl.run_v, tb_soc_top_v2.dut.u_tap.arst_n, tb_soc_top_v2.dut.u_camera_vfb_line_bridge.arst_n};'
  print '    wire x_irq    = ^{1'"'"'b0, tb_soc_top_v2.dut.g_irq[7].u_s_irq.sync_s2, tb_soc_top_v2.dut.ext_int};'
  if (( HB == 0 )); then
    print '    wire x_guard  = ^{1'"'"'b0, tb_soc_top_v2.dut.g_hub.u_ddrh_guard.hresetn};'
    print '    wire x_hub    = ^{1'"'"'b0, tb_soc_top_v2.dut.g_hub.u_ddr_hub.rst_n, tb_soc_top_v2.dut.g_hub.u_ddr_hub.rc_en, tb_soc_top_v2.dut.g_hub.u_ddr_hub.rd_ahead};'
    print '    wire x_rep    = ^{1'"'"'b0, tb_soc_top_v2.dut.g_hub.u_rst_rep.arst_n};'
  else
    print '    wire x_term   = ^{1'"'"'b0, tb_soc_top_v2.dut.g_term.u_ddr_h_term.hresetn};'
  fi
  if (( HE != 0 )); then
    print '    wire x_xing   = ^{1'"'"'b0, tb_soc_top_v2.dut.g_hub.u_xing.link_ok};'
    print '    wire x_ring   = ^{1'"'"'b0, tb_soc_top_v2.dut.g_hub.u_camring.cam_be_rst_n, tb_soc_top_v2.dut.g_hub.u_camring.cam_fe_rst_n};'
    print '    wire x_isl    = ^{1'"'"'b0, tb_soc_top_v2.dut.g_p10.u_isl.rst_n};'
  else
    print '    wire x_stub   = ^{1'"'"'b0, tb_soc_top_v2.dut.g_stub.u_eng.rst_n};'
  fi
  print 'endmodule'
} > "$NAMES"

resolve "$TBX" "$NAMES" > "$OUT/${CFG}_files.txt"
nshell=$(grep -c '^S' "$OUT/${CFG}_files.txt")
nreal=$(grep -c '^R' "$OUT/${CFG}_files.txt")
nmodel=$(grep -c '^M' "$OUT/${CFG}_files.txt")
# the top and its P10 copies are part of the closure (the testbench names eits_soc_top_p10); list scratch shells explicitly
print "CLOSURE[$CFG]: $nreal real RTL files, $nmodel sim models, $nshell scratch shells" | tee -a "$LOG"
grep '^S' "$OUT/${CFG}_files.txt" | sed -e 's/^S\t/  SHELL: /' | tee -a "$LOG"
files=(); while IFS=$'\t' read -r tg p; do files+=("$(mutf $p)"); done < "$OUT/${CFG}_files.txt"
rtlfiles=(); while IFS=$'\t' read -r tg p; do [[ $tg != M ]] && rtlfiles+=("$(mutf $p)"); done < "$OUT/${CFG}_files.txt"
modfiles=(); while IFS=$'\t' read -r tg p; do [[ $tg == M ]] && modfiles+=("$(mutf $p)"); done < "$OUT/${CFG}_files.txt"
[[ -n $MUTDIR ]] && print "MUTDIR=$MUTDIR: files replaced: $(for f in $files; do [[ $f == $MUTDIR/* ]] && print -n "${f:t} "; done)" | tee -a "$LOG"
have_top=$(grep -c "eits_soc_top_p10.v$" "$OUT/${CFG}_files.txt")
gate closure $(( ! ( have_top == 1 && ( nshell == 0 || ${REQUIRE_NO_SHELLS:-0} == 0 ) ) )) "(top in the closure: $have_top; shells used: $nshell $([[ $nshell == 0 ]] && echo '= all modules real' || echo '= NOT final, see SHELL lines'))"

# ------------------------------------------------------------------------------------------------ gate: iverilog elaboration of the unmodified V2 testbench against the top
popts=(-Ptb_soc_top_v2.HAS_ENGINE=$HE -Ptb_soc_top_v2.SEQ_MIN=1 -Ptb_soc_top_v2.ENG_MHZ=$ENGMHZ -Ptb_soc_top_v2.TIMEOUT_MS=10)
(( SMALL )) && popts+=(-Ptb_soc_top_v2.SMALL=1 -Ptb_soc_top_v2.CAM_VACT=8)
iverilog -g2012 -Wno-timescale -I"$RTLSOC/cam" -s tb_soc_top_v2 -s tb_p10_names -DEITS_SEQ_MIN $popts -o "$OUT/${CFG}_elab.vvp" "$TBX" "$NAMES" "${files[@]}" > "$OUT/${CFG}_iverilog.log" 2>&1
rc=$?
gate iverilog $rc "(rc=$rc, tb_soc_top_v2 + tb_p10_names elaborate; log ${CFG}_iverilog.log, $(wc -l < "$OUT/${CFG}_iverilog.log") lines)"
gate names $rc "(S1.2 instance paths in $CFG, V2 testbench dut.* references, SNAP_AW and ext_int resolve: same elaboration)"

# ------------------------------------------------------------------------------------------------ gate: Yosys hierarchy -check (vendor IP replaced by the sim models, read as black boxes)
# Yosys cannot parse the behavioural tasks of the models, so their module headers are turned into black boxes (names, parameters, port directions and widths kept).
gen_bb "$OUT/${CFG}_models_bb.v" "${modfiles[@]}"
ys=$OUT/${CFG}_hier.ys
{
  print "read_verilog -sv \"$OUT/${CFG}_models_bb.v\""
  for f in $rtlfiles; do print "read_verilog -sv -I \"$RTLSOC/cam\" \"$f\""; done
  print "chparam -set HAS_ENGINE $HE -set HUB_BYPASS $HB -set SNAP_AW $SNAP -set ENGINE_MHZ $ENGMHZ eits_soc_top_p10"
  print "hierarchy -check -top eits_soc_top_p10"
  print "stat -top eits_soc_top_p10"
} > "$ys"
yosys -q -l "$OUT/${CFG}_yosys.log" "$ys" > "$OUT/${CFG}_yosys.out" 2>&1
rc=$?
nerr=$(cat "$OUT/${CFG}_yosys.log" "$OUT/${CFG}_yosys.out" | grep -c "ERROR")
gate yosys $(( rc != 0 || nerr != 0 )) "(yosys rc=$rc, ERROR lines=$nerr, hierarchy -check -top eits_soc_top_p10 with the models as black boxes; log ${CFG}_yosys.log)"

# ------------------------------------------------------------------------------------------------ glue testbench (generated, second root module next to the V2 testbench)
gen_glue() {   # gen_glue <out.v> <HAS_ENGINE> <HUB_BYPASS> <cfg>
  local o=$1 he=$2 hb=$3 cfg=$4
  {
    print '`timescale 1ns/1ps'
    print '// generated by run_p10_top_elab.sh (row glue): forces nets of tb_soc_top_v2.dut and checks the top-level wiring of eits_soc_top_p10'
    print 'module tb_p10_glue;'
    print '    integer checks = 0, errors = 0;'
    print '    task c(input [8*34-1:0] n, input [31:0] got, input [31:0] exp);'
    print '        begin checks = checks + 1; if (got !== exp) begin errors = errors + 1; $display("GLUE MISMATCH %0s got=%0h exp=%0h t=%0t", n, got, exp, $time); end end'
    print '    endtask'
    print '    // ---- plic_irq -> EXT_INT: one source flop in neural_clk + eits_vid_sync1 per bit on exts_hclk (S5.5); bit order and width'
    print '    initial begin : irq_test'
    print '        #3_000_000;                                           // 3 ms: the PLLs of the models run, the early boot checks of the V2 testbench are done'
    (( he )) && print '        tb_soc_top_v2.dut.u_clk_rst.u_pll_neural.clk_en = 1'"'"'b1;   // freeze_engine of the V2 testbench stops the neural clock in HAS_ENGINE = 1 runs'
    print '        force tb_soc_top_v2.dut.plic_irq = 8'"'"'hA5;'
    print '        repeat (40) @(posedge tb_soc_top_v2.dut.exts_hclk);'
    print '        c("EXT_INT = 00A5 for plic_irq A5", tb_soc_top_v2.dut.u_ae350.EXT_INT, 32'"'"'h0000_00A5);'
    print '        force tb_soc_top_v2.dut.plic_irq = 8'"'"'h5A;'
    print '        repeat (40) @(posedge tb_soc_top_v2.dut.exts_hclk);'
    print '        c("EXT_INT = 005A for plic_irq 5A", tb_soc_top_v2.dut.u_ae350.EXT_INT, 32'"'"'h0000_005A);'
    print '        force tb_soc_top_v2.dut.plic_irq = 8'"'"'h01;'
    print '        repeat (40) @(posedge tb_soc_top_v2.dut.exts_hclk);'
    print '        c("EXT_INT = 0001 for plic_irq 01", tb_soc_top_v2.dut.u_ae350.EXT_INT, 32'"'"'h0000_0001);'
    print '        force tb_soc_top_v2.dut.plic_irq = 8'"'"'h80;'
    print '        repeat (40) @(posedge tb_soc_top_v2.dut.exts_hclk);'
    print '        c("EXT_INT = 0080 for plic_irq 80", tb_soc_top_v2.dut.u_ae350.EXT_INT, 32'"'"'h0000_0080);'
    print '        release tb_soc_top_v2.dut.plic_irq;'
    print '        repeat (40) @(posedge tb_soc_top_v2.dut.exts_hclk);'
    print '        c("EXT_INT follows plic_irq after release", tb_soc_top_v2.dut.u_ae350.EXT_INT, {24'"'"'d0, tb_soc_top_v2.dut.plic_irq});'
    print '        c("EXT_INT[15:8] = 0", tb_soc_top_v2.dut.u_ae350.EXT_INT[15:8], 32'"'"'d0);'
    if (( he )); then
      print '        // ---- guard window-error counter: three events in ddr_hclk -> eits_vid_snap(8) -> win_err_cnt_n'
      print '        repeat (3) begin'
      print '            @(posedge tb_soc_top_v2.dut.ddr_hclk); #1 force tb_soc_top_v2.dut.g_hub.gd_window_err = 1'"'"'b1;'
      print '            @(posedge tb_soc_top_v2.dut.ddr_hclk); #1 force tb_soc_top_v2.dut.g_hub.gd_window_err = 1'"'"'b0;'
      print '            repeat (6) @(posedge tb_soc_top_v2.dut.ddr_hclk);'
      print '        end'
      print '        release tb_soc_top_v2.dut.g_hub.gd_window_err;'
      print '        repeat (200) @(posedge tb_soc_top_v2.dut.neural_clk);'
      print '        c("win_err_cnt_n = 3 events", tb_soc_top_v2.dut.win_err_cnt_n, 32'"'"'d3);'
      print '        // ---- cal_ok before calibration (replica [5] is still in reset)'
      print '        c("cal_ok_n = 0 before calibration", tb_soc_top_v2.dut.cal_ok_n, 32'"'"'d0);'
      print '    end'
      print '    // ---- hub status crossings: hub_busy / hub_err -> dma_clk flop -> eits_vid_sync1 on neural_clk, bit for bit (dma_clk runs from about 4 ms)'
      print '    initial begin : hubst_test'
      print '        #4_500_000;'
      print '        force tb_soc_top_v2.dut.g_hub.hub_busy = 5'"'"'b10101;'
      print '        force tb_soc_top_v2.dut.g_hub.hub_err  = 5'"'"'b01010;'
      print '        repeat (200) @(posedge tb_soc_top_v2.dut.neural_clk);'
      print '        c("hub_busy_n = 10101", tb_soc_top_v2.dut.hub_busy_n, 32'"'"'b10101);'
      print '        c("hub_err_n = 01010", tb_soc_top_v2.dut.hub_err_n, 32'"'"'b01010);'
      print '        force tb_soc_top_v2.dut.g_hub.hub_busy = 5'"'"'b01010;'
      print '        force tb_soc_top_v2.dut.g_hub.hub_err  = 5'"'"'b10101;'
      print '        repeat (200) @(posedge tb_soc_top_v2.dut.neural_clk);'
      print '        c("hub_busy_n = 01010", tb_soc_top_v2.dut.hub_busy_n, 32'"'"'b01010);'
      print '        c("hub_err_n = 10101", tb_soc_top_v2.dut.hub_err_n, 32'"'"'b10101);'
      print '        release tb_soc_top_v2.dut.g_hub.hub_busy;'
      print '        release tb_soc_top_v2.dut.g_hub.hub_err;'
      print '        // ---- cal_ok after calibration: dma reset root released -> replica [5] -> 2-FF in neural_clk'
      print '        wait (tb_soc_top_v2.dut.vfb_rst_a[1] === 1'"'"'b1);'
      print '        repeat (200) @(posedge tb_soc_top_v2.dut.neural_clk);'
      print '        c("cal_ok_n = 1 after calibration", tb_soc_top_v2.dut.cal_ok_n, 32'"'"'d1);'
      print '        c("vid_err_in = vid_err_any_h", tb_soc_top_v2.dut.g_p10.u_isl.vid_err_in, {31'"'"'d0, tb_soc_top_v2.dut.vid_err_any_h});'
      print '        c("hub rc_en follows the island", tb_soc_top_v2.dut.g_hub.u_ddr_hub.rc_en, {31'"'"'d0, tb_soc_top_v2.dut.ddrx_rc_en});'
      print '        c("hub rd_ahead follows the island", tb_soc_top_v2.dut.g_hub.u_ddr_hub.rd_ahead, {31'"'"'d0, tb_soc_top_v2.dut.ddrx_rd_ahead});'
    else
      print '    end'
      print '    initial begin : hubst_test'
      print '        #5_000_000;'
      (( hb == 0 )) && print '        c("hub rc_en = 1 (reset default, no island)", tb_soc_top_v2.dut.g_hub.u_ddr_hub.rc_en, 32'"'"'d1);'
      (( hb == 0 )) && print '        c("hub rd_ahead = 0 (reset default, no island)", tb_soc_top_v2.dut.g_hub.u_ddr_hub.rd_ahead, 32'"'"'d0);'
    fi
    (( he )) || print '        #200_000;'
    print '        if (errors == 0) $display("TB_P10_GLUE['$cfg']: PASS checks=%0d errors=0", checks);'
    print '        else             $display("TB_P10_GLUE['$cfg']: FAIL checks=%0d errors=%0d", checks, errors);'
    print '    end'
    print 'endmodule'
  } > "$o"
}

# ------------------------------------------------------------------------------------------------ rows (parity runs with the UNMODIFIED V2 testbench)
rowdef() {   # rowdef <row> -> sets SCEN P TMO DEFS
  local S=""; (( SMALL )) && S="SMALL=1 CAM_VACT=8 "
  DEFS=-
  case $1 in
    cam)           SCEN=cam;      P="${S}MAIN_LOCK_CYC=1000 TMDS_LOCK_CYC=330000 CALIB_CYC=2500000 CAM_OFF=0"; TMO=140;;
    loop4)         SCEN=loop;     P="${S}MAIN_LOCK_CYC=1000 IGN_FRAMES=4"; TMO=140;;
    boot)          SCEN=boot;     P="${S}MAIN_LOCK_CYC=100000"; TMO=120;;
    glue)          SCEN=boot;     P="${S}MAIN_LOCK_CYC=100000"; TMO=120;;
    loop)          SCEN=loop;     P="${S}MAIN_LOCK_CYC=1000 IGN_FRAMES=2"; TMO=120;;
    fault)         SCEN=fault;    P="${S}MAIN_LOCK_CYC=1000 IGN_FRAMES=2"; TMO=120;;
    perf)          SCEN=perf;     P="${S}MAIN_LOCK_CYC=1000 WIN_LOG2=16"; TMO=60;;
    nordy)         SCEN=nordy;    P="${S}NEVER_READY=1 MAIN_LOCK_CYC=1000"; TMO=80;;
    calib_timeout) SCEN=nordy_to; P="${S}NEVER_READY=1 MAIN_LOCK_CYC=1000"; TMO=40; DEFS=-DEITS_MIN_SCALE;;
    lock_timeout)  SCEN=nordy_to; P="${S}NEVER_READY=1 MAIN_LOCK_CYC=20000"; TMO=40; DEFS=-DEITS_MIN_SCALE;;
    faults)        SCEN=faults;   P="${S}MAIN_LOCK_CYC=1000"; TMO=220;;
    stall)         SCEN=stall;    P="${S}MAIN_LOCK_CYC=1000"; TMO=80;;
    csr)           SCEN=csr;      P="${S}MAIN_LOCK_CYC=1000 CAM_OFF=0"; TMO=60;;
    reset)         SCEN=reset;    P="${S}MAIN_LOCK_CYC=1000"; TMO=60;;
    pll_real)      SCEN=pll_real; P="${S}MAIN_LOCK_CYC=650000 TMDS_LOCK_CYC=789000"; TMO=120;;
    hostile)       SCEN=hostile;  P="${S}MAIN_LOCK_CYC=100000"; TMO=120;;
    *) return 1;;
  esac
}
ROWFAIL=0
typeset -a ROWSUM
for r in $ROWS; do
  if ! rowdef $r; then print "unknown row '$r'"; ROWFAIL=1; continue; fi
  D=$OUT/rows/${CFG}_$r; mkdir -p "$D"
  rp=(-Ptb_soc_top_v2.HAS_ENGINE=$HE -Ptb_soc_top_v2.SEQ_MIN=1 -Ptb_soc_top_v2.ENG_MHZ=$ENGMHZ -Ptb_soc_top_v2.TIMEOUT_MS=$TMO)
  for kv in ${=P}; do rp+=(-Ptb_soc_top_v2.$kv); done
  defs=(-DEITS_SEQ_MIN); [[ $DEFS != - ]] && defs+=(${=DEFS})
  roots=(-s tb_soc_top_v2); extra=(); vtag='TB_SOC_TOP_V2\['
  if [[ $r == glue ]]; then
    gen_glue "$OUT/${CFG}_tb_p10_glue.v" $HE $HB $CFG; roots+=(-s tb_p10_glue); extra=("$OUT/${CFG}_tb_p10_glue.v"); vtag='TB_P10_GLUE\['
  fi
  iverilog -g2012 -Wno-timescale -I"$RTLSOC/cam" $roots $defs $rp -o "$D/tb.vvp" "$TBX" $extra "${files[@]}" > "$D/compile.log" 2>&1
  if (( $? != 0 )); then ROWSUM+=("$r: COMPILE-FAIL (see $D/compile.log)"); ROWFAIL=1; continue; fi
  t0=$SECONDS
  ( cd "$D" && TIMEFMT='cpu_user=%U cpu_sys=%S wall=%E' && time perl -e 'alarm shift; exec @ARGV' $RUN_TIMEOUT vvp -n tb.vvp +SCEN=$SCEN ) > "$D/run.log" 2> "$D/time.log"
  rrc=$?
  t1=$((SECONDS - t0))
  line=$(grep -h "$vtag" "$D/run.log" | tail -1)
  [[ ${KEEP_VVP:-0} == 1 ]] || rm -f "$D/tb.vvp"
  if [[ -z $line ]]; then
    ROWSUM+=("$r: NO VERDICT (rc=$rrc, ${t1} s wall; timeout=$RUN_TIMEOUT s)"); ROWFAIL=1
  else
    print -r -- "$line | ${t1} s wall | $(tail -1 "$D/time.log")" > "$D/result.txt"
    cnt=${${line##*checks=}%% *}; er=${line##*errors=}
    ROWSUM+=("$r: $([[ $er == 0 ]] && echo PASS || echo FAIL) $((cnt - er))/$cnt  ($line, ${t1} s wall)")
    [[ $er == 0 ]] || ROWFAIL=1
    if [[ $er != 0 ]]; then
      print "ROW $r: failing checks, one per line (cause analysis is in the report):" | tee -a "$LOG"
      grep -h '^MISMATCH\|^GLUE MISMATCH' "$D/run.log" | sed -e 's/^/  /' | tee -a "$LOG"
    fi
  fi
done
(( ${#ROWSUM} )) && { print "ROWS[$CFG]:" | tee -a "$LOG"; for s in $ROWSUM; do print "  $s" | tee -a "$LOG"; done; }

# ------------------------------------------------------------------------------------------------ verdict
bad=$FAILS
(( ROWFAIL && ROWS_GATE )) && bad=$((bad + 1))
rowtxt=""; (( ${#ROWSUM} )) && rowtxt=" rows=${#ROWSUM} rowfail=$ROWFAIL(rows gate: $ROWS_GATE)"
print "P10_TOP_ELAB[$CFG]: $([[ $bad == 0 ]] && echo PASS || echo FAIL) gates=$GATES errors=$FAILS$rowtxt shells=$nshell" | tee -a "$LOG"
exit $(( bad != 0 ))
