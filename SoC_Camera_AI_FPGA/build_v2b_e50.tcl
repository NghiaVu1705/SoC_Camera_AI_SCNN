# build_v2b_e50.tcl — Gowin build of the EyeInTheSky V2B SoC image.
# Profile: V2B (HAS_ENGINE=1), DDR3 sequencer SHELL, camera PMOD, engine 50 MHz,
# place_option 2 / route_option 0 (the carried eits_soc_v2b_shell_e50 image recipe).
# Device: GW5AST-LV138FPG676AC1/I0, device version B (Tang Mega 138K Pro Dock).
# Sources: src/build_src (the exact flat set produced by hardware/fpga/soc/flow/run_soc.sh
# with EITS_PROFILE=v2 EITS_HAS_ENGINE=1 EITS_DDR_SEQ=shell EITS_CAM_PORT=pmod
# EITS_DOT16_FILE=rtl_variants/eits_dot16_ns.v
# EITS_REQUANT_FILE=rtl_variants/eits_requant_lane_ar4_ns.v).
# Constraints: src/build_src/eits_soc.cst and src/build_src/eits_soc.sdc (expanded flow copies).

set here   [file normalize [file dirname [info script]]]
# Keep the legacy build reproducible without recreating the live P10c
# workspace project or writing its impl directory. create_project creates
# the unique project leaf below this private parent.
set parent [file join /tmp eits_v2b_build [clock seconds]_[pid]]
file mkdir $parent
set name   SoC_Camera_AI_FPGA_v2b

create_project -name $name -dir $parent -pn GW5AST-LV138FPG676AC1/I0 -device_version B
puts "V2B build project: [file join $parent $name]"
set_device -device_version B GW5AST-LV138FPG676AC1/I0

foreach f [lsort [glob -nocomplain $here/src/build_src/*.v]]   { add_file -type verilog $f }
foreach f [lsort [glob -nocomplain $here/src/build_src/*.cst]] { add_file -type cst $f }
foreach f [lsort [glob -nocomplain $here/src/build_src/*.sdc]] { add_file -type sdc $f }

set_option -synthesis_tool gowinsynthesis
set_option -top_module eits_soc_top_v2
set_option -output_base_name eits_soc
set_option -verilog_std sysv2017
set_option -global_freq 50
set_option -print_all_synthesis_warning 1
set_option -use_cpu_as_gpio 1
set_option -use_mspi_as_gpio 1
set_option -use_sspi_as_gpio 1
set_option -gen_text_timing_rpt 1
set_option -timing_driven 1
set_option -correct_hold_violation 1
set_option -bit_crc_check 1
set_option -bit_compress 1
set_option -cst_warn_to_error 1
set_option -place_option 2
set_option -route_option 0

run all
exit
