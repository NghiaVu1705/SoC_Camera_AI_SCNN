# build_p10_soc.tcl - GowinSynthesis + Place & Route of the P10 SoC image (eits_soc_top_p10).
#
# Usage: gw_sh build_p10_soc.tcl <build_dir> <top> <freq_MHz> <stage>
#   <build_dir>  directory prepared by run_build_p10.sh (no spaces): src/*.v, src/*.cst, src/*.sdc
#   <top>        eits_soc_top_p10
#   <freq_MHz>   global frequency constraint (50 for the D1 commitment)
#   <stage>      syn  = synthesis only (fast iteration)
#                all  = synthesis + place & route (writes the .fs into the build dir)
#
# Part, device version and the option set follow build_v2b_e50.tcl (which must NOT be run: it
# recreates the V2B project over impl/).  This script always creates its project below
# <build_dir>/proj, so nothing in the package is overwritten.
set bd    [lindex $argv 0]
set top   [lindex $argv 1]
set freq  [lindex $argv 2]
set stage [lindex $argv 3]
if {$bd eq "" || $top eq "" || $freq eq "" || $stage eq ""} {
    puts "build_p10_soc: usage: gw_sh build_p10_soc.tcl <build_dir> <top> <freq> <syn|all>"
    exit 2
}

create_project -force -name ${top}_p10 -dir $bd/proj -pn GW5AST-LV138FPG676AC1/I0 -device_version B
set_device -device_version B GW5AST-LV138FPG676AC1/I0

foreach f [lsort [glob -nocomplain $bd/src/*.v]]   { add_file -type verilog $f }
foreach f [lsort [glob -nocomplain $bd/src/*.cst]] { add_file -type cst $f }
foreach f [lsort [glob -nocomplain $bd/src/*.sdc]] { add_file -type sdc $f }

set_option -synthesis_tool gowinsynthesis
set_option -top_module $top
set_option -output_base_name $top
set_option -verilog_std sysv2017
set_option -global_freq $freq
set_option -print_all_synthesis_warning 1
set_option -use_cpu_as_gpio 1
set_option -use_mspi_as_gpio 1
set_option -use_sspi_as_gpio 1
set_option -gen_text_timing_rpt 1
set_option -timing_driven 1
set_option -correct_hold_violation 1
set_option -clock_route_order 1
set_option -bit_crc_check 1
set_option -bit_compress 1
set_option -cst_warn_to_error 1
set_option -ireg_in_iob 1
set_option -oreg_in_iob 0
set_option -ioreg_in_iob 0
set_option -convert_sdp32_36_to_sdp16_18 1
set_option -place_option 4
set_option -route_option 2
set_option -route_maxfan 100

set_option -gen_sdf 1
set_option -gen_verilog_sim_netlist 1

if {$stage eq "syn"} {
    run syn
} else {
    run all
}
exit
