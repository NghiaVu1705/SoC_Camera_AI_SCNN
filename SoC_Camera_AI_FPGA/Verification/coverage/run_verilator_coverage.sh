#!/bin/zsh
# V0-12 / VW-01 / VW-02 / VW-04 / VW-05: Verilator functional + code coverage closure runner for P10.
# Usage: run_verilator_coverage.sh <OUTDIR> [--quick]
# EITS_COV_PRE_TIMEOUT overrides the 240-second per-shard wall limit on a loaded host.
set -u
export PYTHONDONTWRITEBYTECODE=1
SELF=${0:a}
HERE=${SELF:h}
VER=${HERE:h}
PKG=${VER:h}
# Use blank-free symlink if repo path contains spaces
if [[ "$PKG" == *" "* ]]; then
  ALIAS=/tmp/eits_fpga_cov_link_$$
  ln -s "$PKG" "$ALIAS"
  PKG=$ALIAS
  VER=$PKG/Verification
  HERE=$VER/coverage
  trap 'rm -f "$ALIAS"' EXIT
fi
SRC=$PKG/src
R=$SRC/rtl_p10
C=$SRC/rtl_canonical
S=$SRC/rtl_soc
T=$R/tb
E=$VER/engine
M=$VER/soc_sim/models
PRIM=${PRIM:-/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE/simlib/gw5a/prim_sim.v}
VLT=$HERE/p10_cov.vlt
FCOV=$HERE/p10_func_cov.sv
WAIV=$HERE/p10_cov_waivers.json

QUICK=0
OUT=""
while (( $# )); do
  case $1 in
    --quick) QUICK=1 ;;
    *) OUT=$1 ;;
  esac
  shift
done
OUT=${OUT:-/tmp/eits_verilator_cov}
mkdir -p "$OUT"/{dat,logs,obj,vec,bundle,pre,nc_vec,lif_vec,annotate} || exit 2
[[ -r $PRIM ]] || { echo "BLOCKED: missing $PRIM"; exit 3; }
command -v verilator >/dev/null 2>&1 || { echo "BLOCKED: verilator missing"; exit 3; }

VFLAGS=(--binary --timing --coverage-line --coverage-toggle --coverage-user --coverage-max-width 32 -MAKEFLAGS "OPT_FAST=-O2 OPT_SLOW=-O0" -j 4 -Wno-fatal -Wno-lint -Wno-style -Wno-TIMESCALEMOD -Wno-DEFPARAM -Wno-BLKSEQ -Wno-INITIALDLY)

awk '/^module (SP|DPB|SDPB|GSR)[ (]/{f=1} f{print} /^endmodule/{f=0}' "$PRIM" > "$OUT/bsram.v"
rc_all=0
pass_dats=()

coverage_verdict() {
  grep -E '^TB_P10_[[:alnum:]_]+:[[:blank:]]+(PASS|FAIL)([[:blank:]]|$)' "$1" | tail -n 1
}

# A testbench can print FAIL and still exit successfully via $finish.
coverage_accepts() {
  local sim_rc=$1 log=$2 dat=$3 verdict
  [[ $sim_rc == 0 && -s "$dat" ]] || return 1
  verdict=$(coverage_verdict "$log")
  [[ $verdict =~ '^TB_P10_[[:alnum:]_]+:[[:blank:]]+PASS[[:blank:]]+checks=[1-9][[:digit:]]*[[:blank:]]+errors=0([[:blank:]]|$)' ]] || return 1
  ! grep -Eq '^TB_P10_[[:alnum:]_]+:[[:blank:]]+FAIL([[:blank:]]|$)' "$log"
}

run_comp_sim() {
  local name=$1 top=$2 to=$3 plusargs=$4; shift 4
  verilator ${VFLAGS[@]} --top-module "$top" -Mdir "$OUT/obj/$name" -o "$OUT/$name.vl" "$VLT" "$@" > "$OUT/logs/${name}_comp.log" 2>&1 || {
    echo "COV_TB $name: COMPILE_FAIL (see $OUT/logs/${name}_comp.log)"; rc_all=1; return 1
  }
  ( cd "$OUT" && timeout "$to" "$OUT/$name.vl" ${=plusargs} +verilator+coverage+file+"$OUT/dat/$name.dat" ) > "$OUT/logs/$name.log" 2>&1
  local rc=$?
  local v=$(coverage_verdict "$OUT/logs/$name.log")
  echo "COV_TB $name: rc=$rc ${v:-NO_VERDICT}"
  if coverage_accepts "$rc" "$OUT/logs/$name.log" "$OUT/dat/$name.dat"; then
    pass_dats+=("$OUT/dat/$name.dat")
  else
    rc_all=1
  fi
}

# 1. Generate vectors + SoC bundles
python3 -B "$PKG/firmware/target/ae350_smoke/tools/gen_p10_program.py" --repo-root "$PKG" --out "$OUT/bundle/program.bundle" --map "$OUT/bundle/program.map.json" --hex-dir "$OUT/bundle/hex" > "$OUT/logs/gen_prog.log" 2>&1 || { cat "$OUT/logs/gen_prog.log"; exit 2; }
python3 -B "$R/tools/gen_p10_records.py" --repo-root "$PKG" --program-bundle "$OUT/bundle/program.bundle" --out "$OUT/bundle/records.bundle" --map "$OUT/bundle/records.map.json" --hex-dir "$OUT/bundle/hex" --commands-hex "$OUT/bundle/hex" > "$OUT/logs/gen_rec.log" 2>&1 || { cat "$OUT/logs/gen_rec.log"; exit 2; }
python3 -B "$R/tools/gen_engine_vectors.py" --program-bundle "$OUT/bundle/program.bundle" --records-bundle "$OUT/bundle/records.bundle" --out "$OUT/vec" > "$OUT/logs/gen_eng.log" 2>&1 || { cat "$OUT/logs/gen_eng.log"; exit 2; }
python3 -B "$VER/p10/p10_preproc_ref.py" gen "$OUT/pre" --level quick --seed 20261111 > "$OUT/logs/gen_pre.log" 2>&1 || { cat "$OUT/logs/gen_pre.log"; exit 2; }
python3 -B "$VER/oracle/ddr_replay_ref.py" --job coarse --layout chw --coalesce run --rq-max 8 --out "$OUT/rep_coarse.trace" --json "$OUT/rep_coarse.json" > "$OUT/logs/gen_rep.log" 2>&1 || { cat "$OUT/logs/gen_rep.log"; exit 2; }
TW=$(grep -o "([0-9]* words)" "$OUT/logs/gen_rep.log" | tr -dc '0-9')

# 2. Engine coverage binary + shards
grep -E '\.v$' "$R/rtl.f" | grep -v '^#' | sed "s|^|$R/|" > "$OUT/eng_files.f"
verilator ${VFLAGS[@]} --output-split-cfuncs 2000 -MAKEFLAGS "OPT_FAST=-O1 OPT_SLOW=-O0" -DP10_BIND_FUNC_COV --top-module tb_eits_p10_engine -Mdir "$OUT/obj/eng" -o "$OUT/eng.vl" "$VLT" "$FCOV" "$T/tb_eits_p10_engine.v" $(cat "$OUT/eng_files.f") "$OUT/bsram.v" > "$OUT/logs/eng_comp.log" 2>&1 || {
  echo "COV_TB eng: COMPILE_FAIL"; tail -n 20 "$OUT/logs/eng_comp.log"; exit 1
}

eng_jobs=(smoke chain faults wb dense spike head46 head59 drain longw early)
for c in 1 2 3 4 5 8 9 10 11 12 13 14 15 16 17 18; do eng_jobs+=("fault_c$c"); done
(( ! QUICK )) && eng_jobs+=(full84)

: > "$OUT/eng_jobs.txt"
for j in $eng_jobs; do
  if [[ $j == fault_c* ]]; then
    echo "$j|+ONLY=fault +FCASE=${j#fault_c}" >> "$OUT/eng_jobs.txt"
  elif [[ $j == full84 ]]; then
    echo "$j|+FULL84" >> "$OUT/eng_jobs.txt"
  else
    echo "$j|+ONLY=$j" >> "$OUT/eng_jobs.txt"
  fi
done
cat > "$OUT/run_eng_one.zsh" <<INNER
#!/bin/zsh
tag=\${1%%|*}; args=\${1#*|}
timeout 600 "$OUT/eng.vl" +VECDIR="$OUT/vec" \${=args} +verilator+coverage+file+"$OUT/dat/eng_\$tag.dat" > "$OUT/logs/eng_\$tag.log" 2>&1
rc=\$?
print -r -- "\$rc" > "$OUT/logs/eng_\$tag.rc"
v=\$(grep -E '^TB_P10_ENGINE:[[:blank:]]+(PASS|FAIL)([[:blank:]]|$)' "$OUT/logs/eng_\$tag.log" | tail -1)
echo "eng_\$tag rc=\$rc \${v:-NO_VERDICT}" >> "$OUT/eng_summary.txt"
exit \$rc
INNER
chmod +x "$OUT/run_eng_one.zsh"
: > "$OUT/eng_summary.txt"
xargs -P 6 -I{} "$OUT/run_eng_one.zsh" {} < "$OUT/eng_jobs.txt" || rc_all=1
cat "$OUT/eng_summary.txt" | sort
for j in $eng_jobs; do
  rc=$(cat "$OUT/logs/eng_$j.rc" 2>/dev/null || print 255)
  coverage_accepts "$rc" "$OUT/logs/eng_$j.log" "$OUT/dat/eng_$j.dat" && pass_dats+=("$OUT/dat/eng_$j.dat") || rc_all=1
done

# 3. SoC targets (with functional coverage binds)
zsh "$VER/soc_sim/run_p10_top_elab.sh" --list p10c > "$OUT/p10c_files.txt" || exit 2
soc_files=("$M/eits_cam_dvp_model.v" "$M/eits_cam_sccb_model.v")
fw_files=()
while IFS=$'\t' read -r tg p; do
  case "${p:t}" in
    ae350_stub.v)         soc_files+=("$M/ae350_p10_stub.v"); fw_files+=("$M/ae350_p10_stub.v") ;;
    ddr3_native_model.v)  soc_files+=("$M/ddr3_p10_full_model.v"); fw_files+=("$M/ddr3_p10_full_model.v") ;;
    *)                    soc_files+=("$p"); fw_files+=("$p") ;;
  esac
done < "$OUT/p10c_files.txt"

FW=$PKG/firmware/target/ae350_smoke
cc -std=c11 -O1 -DHOST_TEST -DEITS_P10_FW=1 -DEITS_P10_BUS_TRACE=1 -I"$FW/src" -I"$FW/bsp" -I"$FW/tests" "$FW/tests/host_p10_rtl_trace.c" "$FW/src/eits_engine.c" "$FW/src/eits_p10_jobs.c" "$FW/src/eits_p10_pre.c" "$FW/src/eits_hostload.c" "$FW/src/eits_p10_bustrace.c" "$FW/src/eits_program.c" "$FW/src/eits_head.c" "$FW/src/eits_crc.c" "$FW/src/eits_sha256.c" "$FW/src/eits_p10_mem.c" -lm -o "$OUT/host_p10_rtl_trace" && "$OUT/host_p10_rtl_trace" emit "$OUT/bundle/program.bundle" "$OUT/fw_bustrace.txt" > "$OUT/logs/fw_emit.log" 2>&1 || rc_all=1

run_comp_sim soc_top tb_p10_soc_top 300 "+HEXDIR=$OUT/bundle/hex" -DP10_BIND_FUNC_COV -DP10_BIND_SOC_FUNC_COV -DP10_BIND_PRE_FUNC_COV -I"$S/cam" -DEITS_SEQ_MIN "$FCOV" "$VER/soc_sim/tb_p10_soc_top.v" "${soc_files[@]}"
run_comp_sim rdc_reset tb_p10_rdc_reset 300 "+HEXDIR=$OUT/bundle/hex" -DP10_BIND_FUNC_COV -DP10_BIND_SOC_FUNC_COV -I"$S/cam" -DEITS_SEQ_MIN "$FCOV" "$VER/soc_sim/tb_p10_rdc_reset.v" "${soc_files[@]}"
run_comp_sim fw_trace tb_p10_fw_trace 300 "+HEXDIR=$OUT/bundle/hex +TRACE=$OUT/fw_bustrace.txt +OUTBIN=$OUT/rtl_head.bin" -DP10_BIND_FUNC_COV -DP10_BIND_SOC_FUNC_COV -I"$S/cam" -DEITS_SEQ_MIN "$FCOV" "$VER/soc_sim/tb_p10_fw_trace.v" "${fw_files[@]}"
run_comp_sim cam720p tb_p10_cam720p_top 300 "" -DP10_BIND_SOC_FUNC_COV -DP10_BIND_PRE_FUNC_COV -I"$S/cam" -DEITS_SEQ_MIN "$FCOV" "$VER/soc_sim/tb_p10_cam720p_top.v" "${soc_files[@]}"

# 4. Preproc 4 shards
verilator ${VFLAGS[@]} -DP10_BIND_PRE_FUNC_COV --top-module tb_p10_preproc -Mdir "$OUT/obj/pre" -o "$OUT/pre.vl" "$VLT" "$FCOV" "$VER/p10/tb_p10_preproc.v" "$R/eits_p10_preprocess.v" > "$OUT/logs/pre_comp.log" 2>&1 || rc_all=1
pre_pids=()
for k in 0 1 2 3; do
  (
    timeout "${EITS_COV_PRE_TIMEOUT:-240}" "$OUT/pre.vl" +VECDIR="$OUT/pre" +SHARD=$k +NSHARD=4 +verilator+coverage+file+"$OUT/dat/pre_$k.dat" > "$OUT/logs/pre_$k.log" 2>&1
    rc=$?
    print -r -- "$rc" > "$OUT/logs/pre_$k.rc"
    exit "$rc"
  ) &
  pre_pids+=($!)
done
for pid in $pre_pids; do
  wait "$pid" || rc_all=1
done
for k in 0 1 2 3; do
  rc=$(cat "$OUT/logs/pre_$k.rc" 2>/dev/null || print 255)
  v=$(coverage_verdict "$OUT/logs/pre_$k.log")
  echo "COV_TB pre_$k: rc=$rc ${v:-NO_VERDICT}"
  coverage_accepts "$rc" "$OUT/logs/pre_$k.log" "$OUT/dat/pre_$k.dat" && pass_dats+=("$OUT/dat/pre_$k.dat") || rc_all=1
done

# 5. Subsystem + P10 equivalence coverage targets
DDRF=( "$R/eits_p10_ddr_subsys.v" "$R/eits_p10_ddr_arb.v" "$R/eits_p10_ddr_ctx.v" "$R/eits_p10_ddr_dataq.v" "$R/eits_p10_ddr_wstage.v" "$R/eits_p10_dma.v" "$R/eits_p10_fifo.v" "$R/eits_p10_ahb64_bridge.v" "$R/eits_p10_cdc_sync.v" "$M/ddr3_native_model.v" "$M/vfb_behav_model.v" "$S/vid/eits_vid_ddr_mon.v" )
run_comp_sim ahb64 tb_p10_ahb64 180 "" "$VER/p10/tb_p10_ahb64.v" "${DDRF[@]}"
run_comp_sim ddr_replay tb_p10_ddr_replay 180 "+TRACE=$OUT/rep_coarse.trace +TRWORDS=$TW +LAT=16 +VIDEO=74 +CPUPER=400 +TSTART=30000 +MAXCYC=60000000 +PACE=1 +ENGDIV=2" "$VER/p10/tb_p10_ddr_replay.v" "${DDRF[@]}"
run_comp_sim ahbrc tb_eits_p10_ahb64_rc 120 "" -y "$R" -y "$C" "$T/tb_eits_p10_ahb64_rc.v" "$M/ddr3_native_model.v"
run_comp_sim camr tb_eits_p10_camring 120 "" "$T/tb_eits_p10_camring.v" "$R/eits_p10_camring.v" "$R/eits_p10_cam_cdc_bridge.v" "$R/eits_p10_cam_ring_writer.v" "$R/eits_p10_async_fifo.v" "$R/eits_p10_xfifo_a.v" "$R/eits_p10_cdc_sync.v" "$S/vid/eits_vid_snap.v" "$S/vid/snn_reset_sync.v" "$S/vid/eits_vid_sync1.v"
run_comp_sim regs_camr tb_eits_p10_regs_camr 120 "" "$T/tb_eits_p10_regs_camr.v" "$R/eits_p10_regs_camr.v"
run_comp_sim guard tb_eits_p10_ddr_h_guard 120 "" -y "$R" "$T/tb_eits_p10_ddr_h_guard.v" "$M/ddr3_native_model.v"
run_comp_sim dprst tb_eits_p10_dp_reset 120 "" "$T/tb_eits_p10_dp_reset.v" "$R/eits_p10_dp_reset.v"
run_comp_sim afifo tb_eits_p10_async_fifo 120 "" "$T/tb_eits_p10_async_fifo.v" "$R/eits_p10_async_fifo.v"
run_comp_sim trafcov tb_p10_traffic_cov 120 "" "$HERE/tb_p10_traffic_cov.v" "$R/eits_p10_regs_traf.v" "$R/eits_p10_traffic.v"
run_comp_sim evt tb_p10_event 120 "" "$VER/p10/tb_p10_event.v" "$R/eits_p10_event_spool.v"
run_comp_sim os_eq tb_p10_output_store_equiv 120 "" "$E/tb_p10_output_store_equiv.v" "$C/eits_output_store.v" "$C/eits_output_store_core.v" "$C/eits_output_store_guarded_screen.v" "$R/eits_p10_output_store.v" "$R/eits_p10_output_store_core.v" "$PRIM"
run_comp_sim spk_eq tb_p10_spike_store_equiv 120 "" "$E/tb_p10_spike_store_equiv.v" "$C/eits_spike_store.v" "$C/eits_spike_store_core.v" "$C/eits_spike_store_guarded_screen.v" "$R/eits_p10_spike_store.v" "$PRIM"
run_comp_sim wb_eq tb_p10_weight_bank_core_guarded_equiv 120 "" "$E/tb_p10_weight_bank_core_guarded_equiv.v" "$C/eits_weight_bank_core_guarded.v" "$C/eits_weight_bank.v" "$C/eits_weight_bank_guarded_screen.v" "$R/eits_p10_weight_bank.v" "$PRIM"
run_comp_sim rqs_eq tb_p10_rq_transaction_shim_equiv 120 "" "$E/tb_p10_rq_transaction_shim_equiv.v" "$C/eits_rq_transaction_shim.v" "$C/eits_rq_transaction_shim_guarded_screen.v" "$R/eits_p10_rq_transaction_shim.v"
run_comp_sim svr_eq tb_p10_source_vector_reader_equiv 120 "" "$E/tb_p10_source_vector_reader_equiv.v" "$C/eits_source_pool.v" "$C/eits_source_vector_reader.v" "$R/eits_p10_source_vector_reader.v" "$PRIM"
run_comp_sim snd_eq tb_p10_shared_numeric_domain_equiv 120 "" "$E/tb_p10_shared_numeric_domain_equiv.v" "$C/eits_shared_numeric_domain.v" "$C/eits_numeric_boundary.v" "$C/eits_numeric_resource_scan.v" "$C/eits_requant_lane.v" "$C/eits_rq_transaction_shim.v" "$C/eits_rq_transaction_shim_guarded_screen.v" "$C/eits_compute_array.v" "$C/eits_dot16.v" "$C/eits_mac_pe.v" "$R/eits_p10_shared_numeric_domain.v" "$R/eits_p10_requant_lane.v" "$R/eits_p10_rq_transaction_shim.v" "$R/eits_p10_compute_array.v" "$R/eits_p10_dot16.v" "$R/eits_p10_mac_pe.v"
run_comp_sim tc_eq tb_p10_conv_tile_controller_equiv 120 "" "$E/tb_p10_conv_tile_controller_equiv.v" "$C/eits_conv_tile_controller.v" "$R/eits_p10_conv_tile_controller.v"

# 6. Merge + Annotate + Closure Report
(( ${#pass_dats} )) || { echo "COVERAGE_SUITE: FAIL no accepted datasets"; exit 1; }
verilator_coverage --write "$OUT/merged.dat" "${pass_dats[@]}" > "$OUT/logs/merge.log" 2>&1 || { echo "COVERAGE MERGE FAIL"; exit 1; }
verilator_coverage --annotate "$OUT/annotate" "$OUT/merged.dat" > "$OUT/logs/annotate.log" 2>&1 || true
python3 -B "$VER/analysis/coverage_report.py" --dat "$OUT/merged.dat" --waivers "$WAIV" \
  --md "$OUT/coverage_closure_report.md" --json "$OUT/coverage_closure_report.json" | tee "$OUT/coverage_report.log"
cov_rc=${pipestatus[1]}
if (( rc_all || cov_rc )); then
  echo "COVERAGE_SUITE: FAIL datasets=${#pass_dats} test_error=$rc_all coverage_rc=$cov_rc"
  exit 1
fi
echo "COVERAGE_SUITE: PASS datasets=${#pass_dats}"
