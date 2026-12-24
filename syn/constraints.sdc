# ============================================================================
# File: constraints.sdc
# Project: rv32im_3d_quadcore
# Note: Default period targets Sky130 (100 MHz = 10 ns).
#       For GF180 try ~20-40 ns (25-50 MHz).
#       A 3.2 GHz (0.3125 ns) target requires an advanced FinFET/GAA PDK.
# ============================================================================

create_clock -name clk -period 10.0 [get_ports clk]
set_input_delay  2.0 -clock clk [all_inputs]
set_output_delay 2.0 -clock clk [all_outputs]
set_false_path -from [get_ports rst_n]
