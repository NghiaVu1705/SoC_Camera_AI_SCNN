# =============================================================================
# constraint.sdc - tier2_numeric (eits_shared_numeric_domain) on ASAP7
#
# UNIT: the ASAP7 NLDM liberty files declare  time_unit : "1ps", so OpenSTA
# works in picoseconds and EVERY time value in this file is in ps.
# (The old ALU SDC wrote  -period 1.0  believing it was 1 ns; it was read as
#  1 ps, which is exactly why its report paired "WNS -193 ps" with "1 GHz".)
#
# __CLK_PERIOD_PS__ is substituted by the Makefile (designs/<tier>/config.mk
# CLK_PERIOD_PS, or PERIOD=<ps> on the make command line), so one SDC source
# serves every clock sweep.
#
# One clock, 20% of the period as I/O delay, asynchronous active-low reset.
# =============================================================================
set clk_name   core_clk
set clk_port   clk
set clk_period __CLK_PERIOD_PS__          ;# ps
set clk_io_pct 0.20

create_clock -name $clk_name -period $clk_period [get_ports $clk_port]

set non_clk_inputs [all_inputs -no_clocks]
set_input_delay  [expr $clk_period * $clk_io_pct] -clock $clk_name $non_clk_inputs
set_output_delay [expr $clk_period * $clk_io_pct] -clock $clk_name [all_outputs]

# asynchronous reset: not a timed path
set_false_path -from [get_ports rst_n]
