//Copyright (C)2014-2022 GOWIN Semiconductor Corporation.
//All rights reserved.
//File Title: Timing Constraints file
//GOWIN Version: 1.9.9 Beta1-1
//Created Time: 2022-12-15 10:24:07
create_clock -name div_clk -period 10 -waveform {0 5} [get_pins {uut_div2/CLKOUT}]
//create_clock -name cfg_clk -period 10 -waveform {0 5} [get_pins {uut_div7/CLKOUT}]
//create_clock -name div_clk -period 20 -waveform {0 10} [get_pins {uut_div2/CLKOUT}]
//create_clock -name cfg_clk -period 20 -waveform {0 10} [get_pins {uut_div7/CLKOUT}]
//set_clock_groups -exclusive -group [get_clocks {div_clk}] -group [get_clocks {cfg_clk}]

# GAO clocks: manufacturer precedent is FIFO_HS/src/FIFO_HS.sdc:2-3;
# jesd204b_demo/src/top.sdc:3,6 also separates external TCK asynchronously.
# TCK is external USB-JTAG; div_clk comes from the board oscillator/PLL.
# 100 MHz is a diagnostic STA assumption, NOT a measured runtime ceiling.
# Actual GAO TCK and duty cycle remain unverified; timing is conditional.
# Scope only these asynchronous domains; keep all same-clock timing checks.
create_clock -name tck_pad_i -period 10 -waveform {0 5} [get_ports {tck_pad_i}]
set_clock_groups -asynchronous -group [get_clocks {div_clk}] -group [get_clocks {tck_pad_i}]

// Appended to the BYTE-EXACT 123A PCIe SDC. No timing qualification is claimed.
// Original PCIe uut_div2/CLKOUT and GAO hierarchy remain at their old paths.
create_clock -name ddr_board_ref -period 20 -waveform {0 10} [get_ports {sys_clk_p}]
create_generated_clock -name ddr_mem -source [get_ports {sys_clk_p}] -master_clock ddr_board_ref -divide_by 1 -multiply_by 8 [get_pins {u_ddr_island/u_ddr_pll/PLL_inst/CLKOUT2}]
create_generated_clock -name ddr_user -source [get_pins {u_ddr_island/u_ddr_pll/PLL_inst/CLKOUT2}] -master_clock ddr_mem -divide_by 4 -multiply_by 1 [get_pins {u_ddr_island/u_ddr3/gw3_top/u_ddr_phy_top/fclkdiv/CLKOUT}]

// There are NO functional PCIe<->DDR crossings in this variant. In particular,
// do not copy vendor blanket asynchronous groups for related DDR PHY/app clocks.
// Keep those paths visible until actual mapped reports justify any exception.
// The two-FF LED status observation and local reset boundaries still require
// mapped selector/CDC/RDC review. Source preparation does not waive them.
report_timing -setup -from [get_clocks {ddr_user}] -to [get_clocks {ddr_user}] -max_paths 25 -max_common_paths 25
report_timing -hold -from [get_clocks {ddr_user}] -to [get_clocks {ddr_user}] -max_paths 25 -max_common_paths 25
report_timing -setup -from [get_clocks {div_clk}] -to [get_clocks {div_clk}] -max_paths 25 -max_common_paths 25
report_timing -hold -from [get_clocks {div_clk}] -to [get_clocks {div_clk}] -max_paths 25 -max_common_paths 25
report_timing -setup -mod_ins {u_ddr_island/u_bist} -max_paths 25 -max_common_paths 1
report_timing -hold -mod_ins {u_ddr_island/u_bist} -max_paths 25 -max_common_paths 1
report_timing -setup -mod_ins {u_ddr_island/u_memory} -max_paths 25 -max_common_paths 1
report_timing -hold -mod_ins {u_ddr_island/u_memory} -max_paths 25 -max_common_paths 1
report_timing -setup -max_paths 25 -max_common_paths 25
report_timing -hold -max_paths 25 -max_common_paths 25
report_timing -recovery -max_paths 25 -max_common_paths 25
report_timing -removal -max_paths 25 -max_common_paths 25

// Passive publication and GAO core1; retain all inherited DDR PHY paths.
report_timing -setup -from [get_clocks {ddr_board_ref}] -to [get_clocks {ddr_board_ref}] -max_paths 25 -max_common_paths 25
report_timing -hold -from [get_clocks {ddr_board_ref}] -to [get_clocks {ddr_board_ref}] -max_paths 25 -max_common_paths 25
report_timing -setup -mod_ins {u_ddr_island/u_diagnostics} -max_paths 25 -max_common_paths 1
report_timing -hold -mod_ins {u_ddr_island/u_diagnostics} -max_paths 25 -max_common_paths 1

// Passive first-mismatch publication only; retain all inherited timing paths.
report_timing -setup -mod_ins {u_ddr_island/u_mismatch} -max_paths 25 -max_common_paths 1
report_timing -hold -mod_ins {u_ddr_island/u_mismatch} -max_paths 25 -max_common_paths 1

// Pair-address terminal publication only; retain all inherited timing paths.
report_timing -setup -mod_ins {u_ddr_island/u_pair_capture} -max_paths 25 -max_common_paths 1
report_timing -hold -mod_ins {u_ddr_island/u_pair_capture} -max_paths 25 -max_common_paths 1
