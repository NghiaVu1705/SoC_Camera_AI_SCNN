# =============================================================================
# fmax_sweep.tcl - one STA point of the Fmax sweep (called once per period by
# scripts/fmax_sweep.sh; OpenROAD cannot reload a database, so each point gets
# its own process).
#
# Environment:
#   ODB_FILE    results/<platform>/<top>/<variant>/6_final.odb
#   SPEF_FILE   optional 6_final.spef (read when it exists)
#   SDC_FILE    designs/<tier>/constraint.sdc (contains __CLK_PERIOD_PS__)
#   LIB_FILES   space separated liberty files, exactly as the flow read them
#   PERIOD_PS   clock period for this point, in ps
#
# Prints:  FMAX_SWEEP period_ps=<p> wns_ps=<x> tns_ps=<y>
# =============================================================================
proc read_text {f} {
  set fp [open $f r]
  set d [read $fp]
  close $fp
  return $d
}

foreach lib $::env(LIB_FILES) {
  read_liberty $lib
}
read_db $::env(ODB_FILE)
set odb_dir [file dirname $::env(ODB_FILE)]
if { [info exists ::env(SPEF_FILE)] && [file exists $::env(SPEF_FILE)] } {
  read_spef $::env(SPEF_FILE)
} elseif { [file exists [file join $odb_dir route.guide]] } {
  puts "FMAX_SWEEP_NOTE parasitics: estimate_parasitics -global_routing"
  estimate_parasitics -global_routing
} else {
  # floorplan/cts database: no global route yet, use the placement estimate
  puts "FMAX_SWEEP_NOTE parasitics: estimate_parasitics -placement (no SPEF/route.guide)"
  estimate_parasitics -placement
}

set period $::env(PERIOD_PS)
set txt [string map [list __CLK_PERIOD_PS__ $period] [read_text $::env(SDC_FILE)]]
set tmp "/tmp/fmax_sweep_[pid]_${period}ps.sdc"
set fp [open $tmp w]
puts $fp $txt
close $fp
read_sdc $tmp
file delete $tmp
set_propagated_clock [all_clocks]
sta::find_timing
set wns [sta::worst_slack]
set tns [sta::total_negative_slack]
puts [format "FMAX_SWEEP period_ps=%s wns_ps=%.3f tns_ps=%.3f" $period $wns $tns]
