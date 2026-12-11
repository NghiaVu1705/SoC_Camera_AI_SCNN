#!/bin/zsh
# Verilator lint of every P10 Phase-1 TB together with its DUT closure.
# Icarus -Wall already compiles each TB in bin/eits_dv unit; this second pass
# catches Verilator-visible width/port problems in the TB itself.
# Usage: analysis/lint_p10_tbs.sh [OUTDIR]
set -u
HERE=${0:A:h}
V=${HERE:h}
SRC=${V:h}/src
OUT=${1:-/tmp/eits_dv_tblint}
PRIM=/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE/simlib/gw5a/prim_sim.v
mkdir -p "$OUT"; rc_all=0
lint() {
  local m=$1; shift
  local tb=$V/unit/$m/tb_$m.v
  verilator --lint-only --timing -Wno-fatal --top-module tb_$m -o /dev/null \
    "$tb" "$@" > "$OUT/$m.log" 2>&1
  local rc=$?
  local errs=$(grep -c '%Error' "$OUT/$m.log")
  local warns=$(grep -c '%Warning' "$OUT/$m.log")
  echo "$m rc=$rc errors=$errs warnings=$warns" | tee -a "$OUT/summary.txt"
  [[ $rc -eq 0 && $errs -eq 0 ]] || rc_all=1
}
: > "$OUT/summary.txt"
lint eits_dot16_ns "$SRC/rtl_variants/eits_dot16_ns.v"
lint eits_requant_ar4_ns "$SRC/rtl_variants/eits_requant_lane_ar4_ns.v"
lint eits_conv_tile_controller "$SRC/rtl_canonical/eits_conv_tile_controller.v"
lint eits_conv_parent_adapter "$SRC/rtl_canonical/eits_conv_parent_adapter.v"
lint eits_add_pair_controller "$SRC/rtl_canonical/eits_add_pair_controller.v" \
     "$SRC/rtl_canonical/eits_add_vector.v"
lint eits_mean96_service_frontend "$SRC/rtl_canonical/eits_mean96_service_frontend.v"
lint eits_mean96_adapter "$SRC/rtl_canonical/eits_mean96_adapter.v" \
     "$SRC/rtl_canonical/eits_mean96_service_frontend.v"
lint eits_lif_serial_join_guarded_screen \
     "$SRC/rtl_canonical/eits_lif_serial_join_guarded_screen.v" \
     "$SRC/rtl_canonical/eits_lif_serial_join.v"
lint eits_lif_state_store_guarded_screen \
     "$SRC/rtl_canonical/eits_lif_state_store_guarded_screen.v" \
     "$SRC/rtl_canonical/eits_lif_state_store.v" "$PRIM"
lint eits_output_store_guarded_screen \
     "$SRC/rtl_canonical/eits_output_store_guarded_screen.v" \
     "$SRC/rtl_canonical/eits_output_store.v" \
     "$SRC/rtl_canonical/eits_output_store_core.v" "$PRIM"
lint eits_source_hub_guarded_screen \
     "$SRC/rtl_canonical/eits_source_hub_guarded_screen.v" \
     "$SRC/rtl_canonical/eits_source_hub.v" "$SRC/rtl_canonical/eits_source_pool.v" \
     "$SRC/rtl_canonical/eits_source_vector_reader.v" \
     "$SRC/rtl_canonical/eits_stem_row_formatter.v" \
     "$SRC/rtl_canonical/eits_dw_row_formatter.v" \
     "$SRC/rtl_canonical/eits_ocr_chunk_formatter.v" "$PRIM"
lint eits_spike_store_guarded_screen \
     "$SRC/rtl_canonical/eits_spike_store_guarded_screen.v" \
     "$SRC/rtl_canonical/eits_spike_store.v" \
     "$SRC/rtl_canonical/eits_spike_store_core.v" "$PRIM"
lint eits_weight_bank_guarded_screen \
     "$SRC/rtl_canonical/eits_weight_bank_guarded_screen.v" \
     "$SRC/rtl_canonical/eits_weight_bank_core_guarded.v" "$PRIM"
echo "P10 TB lint: $([[ $rc_all == 0 ]] && echo PASS || echo FAIL) (out=$OUT)"
exit $rc_all
