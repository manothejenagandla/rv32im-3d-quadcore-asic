# Realistic Sky130 timing constraint for single RV32IM core (~66 MHz = 15 ns)
create_clock -name clk -period 15.0 [get_ports clk]
set_input_delay  3.0 -clock clk [all_inputs]
set_output_delay 3.0 -clock clk [all_outputs]
set_false_path -from [get_ports rst_n]
