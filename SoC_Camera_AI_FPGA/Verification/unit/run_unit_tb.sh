#!/bin/zsh
# Unit-TB runner for hardware/fpga/tb/<module>/. Logs go outside the repo.
# Usage: run_unit_tb.sh <module> <outdir> [extra vvp plusargs]
set -u
HERE=${0:A:h}
REPO=${HERE:h:h:h}
MOD=${1:?module}
OUT=${2:?outdir}
shift 2
RTL=$REPO/hardware/fpga/rtl
TB=$HERE/$MOD/tb_$MOD.v
[[ -f $TB ]] || { echo "missing TB $TB"; exit 2; }
mkdir -p "$OUT"
rc=0
case $MOD in
  eits_dot16)          SRC=($RTL/eits_dot16.v) ;;
  eits_requant_lane)   SRC=($RTL/eits_requant_lane.v) ;;
  eits_lif_lane)       SRC=($RTL/eits_lif_lane.v) ;;
  eits_add_vector)     SRC=($RTL/eits_add_vector.v) ;;
  eits_mean_vector)    SRC=($RTL/eits_mean_vector.v) ;;
  eits_mac_pe)         SRC=($RTL/eits_mac_pe.v $RTL/eits_dot16.v) ;;
  eits_compute_array)  SRC=($RTL/eits_compute_array.v $RTL/eits_mac_pe.v $RTL/eits_dot16.v $RTL/eits_requant_lane.v) ;;
  eits_lif_vector)     SRC=($RTL/eits_lif_vector.v $RTL/eits_lif_lane.v) ;;
  eits_numeric_boundary) SRC=($RTL/eits_numeric_boundary.v $RTL/eits_dot16.v $RTL/eits_mac_pe.v $RTL/eits_requant_lane.v $RTL/eits_lif_lane.v) ;;
  eits_rq_transaction_shim) SRC=($RTL/eits_rq_transaction_shim.v $RTL/eits_rq_transaction_shim_guarded_screen.v) ;;
  eits_global_guard)  SRC=($RTL/eits_global_guard.v) ;;
  eits_shared_numeric_domain) SRC=($RTL/eits_shared_numeric_domain.v $RTL/eits_compute_array.v $RTL/eits_mac_pe.v $RTL/eits_dot16.v $RTL/eits_requant_lane.v $RTL/eits_rq_transaction_shim.v $RTL/eits_rq_transaction_shim_guarded_screen.v) ;;
  eits_source_pool)   SRC=($RTL/eits_source_pool.v /Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE/simlib/gw5a/prim_sim.v) ;;
  eits_weight_bank)   SRC=($RTL/eits_weight_bank.v $RTL/eits_weight_bank_core_guarded.v /Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE/simlib/gw5a/prim_sim.v) ;;
  eits_lif_state_store) SRC=($RTL/eits_lif_state_store.v /Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE/simlib/gw5a/prim_sim.v) ;;
  eits_output_store)  SRC=($RTL/eits_output_store.v $RTL/eits_output_store_core.v /Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE/simlib/gw5a/prim_sim.v) ;;
  eits_spike_store)   SRC=($RTL/eits_spike_store.v $RTL/eits_spike_store_core.v /Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE/simlib/gw5a/prim_sim.v) ;;
  eits_source_vector_reader) SRC=($RTL/eits_source_vector_reader.v $RTL/eits_source_pool.v /Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE/simlib/gw5a/prim_sim.v) ;;
  eits_stem_row_formatter) SRC=($RTL/eits_stem_row_formatter.v $RTL/eits_source_pool.v /Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE/simlib/gw5a/prim_sim.v) ;;
  eits_dw_row_formatter) SRC=($RTL/eits_dw_row_formatter.v $RTL/eits_source_pool.v /Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE/simlib/gw5a/prim_sim.v) ;;
  eits_ocr_chunk_formatter) SRC=($RTL/eits_ocr_chunk_formatter.v $RTL/eits_source_pool.v /Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE/simlib/gw5a/prim_sim.v) ;;
  eits_source_hub) SRC=($RTL/eits_source_hub.v $RTL/eits_source_pool.v $RTL/eits_source_vector_reader.v $RTL/eits_stem_row_formatter.v $RTL/eits_dw_row_formatter.v $RTL/eits_ocr_chunk_formatter.v /Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE/simlib/gw5a/prim_sim.v) ;;
  eits_mean96_authority_ledger) SRC=($RTL/eits_mean96_authority_ledger.v) ;;
  eits_lif_serial_join) SRC=($RTL/eits_lif_serial_join.v) ;;
  eits_numeric_resource_scan) SRC=($RTL/eits_numeric_resource_scan.v $RTL/eits_shared_numeric_domain.v $RTL/eits_compute_array.v $RTL/eits_mac_pe.v $RTL/eits_dot16.v $RTL/eits_requant_lane.v $RTL/eits_rq_transaction_shim.v $RTL/eits_rq_transaction_shim_guarded_screen.v) ;;
  # P10 DV phase 1: controllers
  eits_conv_tile_controller) SRC=($RTL/eits_conv_tile_controller.v) ;;
  eits_conv_parent_adapter) SRC=($RTL/eits_conv_parent_adapter.v) ;;
  eits_add_pair_controller) SRC=($RTL/eits_add_pair_controller.v $RTL/eits_add_vector.v) ;;
  # P10 DV phase 1: controllers / mean96 (no storage primitives)
  eits_mean96_service_frontend) SRC=($RTL/eits_mean96_service_frontend.v) ;;
  eits_mean96_adapter) SRC=($RTL/eits_mean96_adapter.v $RTL/eits_mean96_service_frontend.v) ;;
  # P10 DV phase 1: timing variants (archive, not canonical, not G1)
  eits_dot16_ns) SRC=($REPO/hardware/fpga/soc/rtl_variants/eits_dot16_ns.v) ;;
  eits_requant_ar4_ns) SRC=($REPO/hardware/fpga/soc/rtl_variants/eits_requant_lane_ar4_ns.v) ;;
  # P10 DV phase 1: six guarded-screen wrappers (screen vs direct child)
  eits_lif_serial_join_guarded_screen) SRC=($RTL/eits_lif_serial_join_guarded_screen.v $RTL/eits_lif_serial_join.v) ;;
  eits_lif_state_store_guarded_screen) SRC=($RTL/eits_lif_state_store_guarded_screen.v $RTL/eits_lif_state_store.v /Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE/simlib/gw5a/prim_sim.v) ;;
  eits_output_store_guarded_screen) SRC=($RTL/eits_output_store_guarded_screen.v $RTL/eits_output_store.v $RTL/eits_output_store_core.v /Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE/simlib/gw5a/prim_sim.v) ;;
  eits_source_hub_guarded_screen) SRC=($RTL/eits_source_hub_guarded_screen.v $RTL/eits_source_hub.v $RTL/eits_source_pool.v $RTL/eits_source_vector_reader.v $RTL/eits_stem_row_formatter.v $RTL/eits_dw_row_formatter.v $RTL/eits_ocr_chunk_formatter.v /Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE/simlib/gw5a/prim_sim.v) ;;
  eits_spike_store_guarded_screen) SRC=($RTL/eits_spike_store_guarded_screen.v $RTL/eits_spike_store.v $RTL/eits_spike_store_core.v /Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE/simlib/gw5a/prim_sim.v) ;;
  eits_weight_bank_guarded_screen) SRC=($RTL/eits_weight_bank_guarded_screen.v $RTL/eits_weight_bank_core_guarded.v /Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE/simlib/gw5a/prim_sim.v) ;;
  *) echo "no closure for $MOD"; exit 2 ;;
esac
if [[ -f $HERE/$MOD/gen_vectors.py ]]; then
  ( cd "$REPO" && python3 -B "$HERE/$MOD/gen_vectors.py" "$OUT/vectors.hex" ) | tee "$OUT/gen.log" || rc=2
fi
TB_PDEFS=${TB_PDEFS:-}
iverilog -g2012 -Wall -Wno-timescale -s tb_$MOD ${=TB_PDEFS} -o "$OUT/tb.vvp" "$TB" $SRC > "$OUT/compile.log" 2>&1 || rc=3
if grep -q 'error:' "$OUT/compile.log"; then rc=3; fi
if [[ $rc -eq 0 ]]; then
  ( cd "$OUT" && vvp -n tb.vvp "$@" ) | tee "$OUT/run.log" || rc=4
  grep -q "TB_.*: PASS" "$OUT/run.log" || rc=5
fi
echo "run_unit_tb: module=$MOD out=$OUT rc=$rc"
exit $rc
