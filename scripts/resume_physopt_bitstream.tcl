if {$argc != 3} {
    puts stderr "usage: resume_physopt_bitstream.tcl PHYSOPT_DCP ROUTED_DCP BIT_FILE"
    exit 2
}

set physopt_dcp [file normalize [lindex $argv 0]]
set routed_dcp [file normalize [lindex $argv 1]]
set bit_file [file normalize [lindex $argv 2]]
set output_dir [file dirname $bit_file]
set route_report [file join $output_dir design_1_wrapper_route_status.rpt]
set timing_report [file join $output_dir design_1_wrapper_timing_summary_routed.rpt]
set bus_skew_report [file join $output_dir design_1_wrapper_bus_skew_routed.rpt]
set utilization_report [file join $output_dir design_1_wrapper_utilization_routed.rpt]
set clock_report [file join $output_dir design_1_wrapper_clock_utilization_routed.rpt]
set drc_report [file join $output_dir design_1_wrapper_drc_routed.rpt]

if {![file exists $physopt_dcp]} {
    error "Post-physopt checkpoint not found: $physopt_dcp"
}

file mkdir $output_dir
puts "Resuming Fury implementation from: $physopt_dcp"
open_checkpoint $physopt_dcp

puts "Routing placed and physically optimized design..."
route_design -directive AlternateCLBRouting

write_checkpoint -force $routed_dcp
report_route_status -file $route_report
report_timing_summary -max_paths 20 -warn_on_violation -file $timing_report
report_bus_skew -warn_on_violation -file $bus_skew_report
report_utilization -file $utilization_report
report_clock_utilization -file $clock_report
report_drc -file $drc_report

set setup_paths [get_timing_paths -setup -max_paths 1]
set hold_paths [get_timing_paths -hold -max_paths 1]
if {[llength $setup_paths] == 0 || [llength $hold_paths] == 0} {
    error "Timing signoff could not find both setup and hold paths"
}

set setup_slack [get_property SLACK $setup_paths]
set hold_slack [get_property SLACK $hold_paths]
puts [format "Routed timing: WNS=%.3f ns WHS=%.3f ns" $setup_slack $hold_slack]
if {$setup_slack < 0.0 || $hold_slack < 0.0} {
    error "Refusing to write a bitstream with timing violations; routed checkpoint was preserved"
}

set_property BITSTREAM.CONFIG.SPI_BUSWIDTH 4 [current_design]
set_property BITSTREAM.CONFIG.CONFIGRATE 85.0 [current_design]
write_bitstream -force $bit_file

puts "BITSTREAM: $bit_file"
puts "ROUTED CHECKPOINT: $routed_dcp"
puts "ROUTE REPORT: $route_report"
puts "TIMING REPORT: $timing_report"
puts "BUS SKEW REPORT: $bus_skew_report"
puts "UTILIZATION REPORT: $utilization_report"
puts "CLOCK REPORT: $clock_report"
puts "DRC REPORT: $drc_report"
close_design
