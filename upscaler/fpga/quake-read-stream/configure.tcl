# Configuration only; the archived vendor build.tcl is not this entry point.
set root [file dirname [file normalize [info script]]]
open_project [file join $root quake_taau_1d35.gprj]
set_csr [file join $root vendor pcie {pcie_gen2(5G)} src serdes serdes.csr]
set_option -top_module top
set_option -include_path [list [file join $root generated]]
set_option -output_base_name quake_taau_1d35
set_option -verilog_std sysv2017
set_option -loading_rate 210/3
set_option -inc_place 0
set_option -inc_pnr 0
puts "Configured independent PCIe/DDR sources; no physical stage executed."
