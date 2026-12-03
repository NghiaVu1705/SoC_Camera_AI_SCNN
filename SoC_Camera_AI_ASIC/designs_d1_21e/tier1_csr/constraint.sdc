# ASAP7 SDC (time_unit = 1 ps)
set clk_name   core_clk
set clk_port   clk
set clk_period 2000
set clk_io_pct 0.20

create_clock -name $clk_name -period $clk_period [get_ports $clk_port]
set non_clk_inputs [all_inputs -no_clocks]
set_input_delay  [expr $clk_period * $clk_io_pct] -clock $clk_name $non_clk_inputs
set_output_delay [expr $clk_period * $clk_io_pct] -clock $clk_name [all_outputs]
set_false_path -from [get_ports rst_n]
