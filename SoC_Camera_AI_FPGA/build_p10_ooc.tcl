# build_p10_ooc.tcl - out-of-context GowinSynthesis of one P10 module closure (no P&R, no constraints).
# Usage: gw_sh build_p10_ooc.tcl <top> <outdir> <global_freq_MHz> <file1.v> <file2.v> ...
# Part, device version and options follow build_v2b_e50.tcl (GW5AST-LV138FPG676AC1/I0, device version B, sysv2017).
# Run from any directory; outputs go to <outdir> (keep it OUTSIDE the package, e.g. /tmp/eits_p10_build/<stamp>/ooc_<top>).
set top   [lindex $argv 0]
set out   [lindex $argv 1]
set freq  [lindex $argv 2]
set files [lrange $argv 3 end]
file mkdir $out
create_project -force -name ${top}_ooc -dir $out -pn GW5AST-LV138FPG676AC1/I0 -device_version B
set_device -device_version B GW5AST-LV138FPG676AC1/I0
foreach f $files { add_file -type verilog $f }
set_option -synthesis_tool gowinsynthesis
set_option -top_module $top
set_option -output_base_name $top
set_option -verilog_std sysv2017
set_option -print_all_synthesis_warning 1
set_option -global_freq $freq
run syn
exit
