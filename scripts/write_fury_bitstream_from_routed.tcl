if {$argc != 2} {
    puts stderr "usage: write_fury_bitstream_from_routed.tcl ROUTED_DCP BIT_FILE"
    exit 2
}

set routed_dcp [file normalize [lindex $argv 0]]
set bit_file [file normalize [lindex $argv 1]]
set report_dir [file dirname $bit_file]

if {![file exists $routed_dcp]} {
    error "Routed checkpoint not found: $routed_dcp"
}

file mkdir [file dirname $bit_file]
puts "Opening routed Fury checkpoint: $routed_dcp"
open_checkpoint $routed_dcp

report_route_status -file [file join $report_dir design_1_wrapper_route_status_bitstream.rpt]
report_timing_summary -delay_type min_max -max_paths 50 -warn_on_violation \
    -file [file join $report_dir design_1_wrapper_timing_summary_bitstream.rpt]
report_bus_skew -warn_on_violation \
    -file [file join $report_dir design_1_wrapper_bus_skew_bitstream.rpt]
report_drc -file [file join $report_dir design_1_wrapper_drc_bitstream.rpt]

set setup_paths [get_timing_paths -quiet -delay_type max -max_paths 1 -nworst 1]
set hold_paths [get_timing_paths -quiet -delay_type min -max_paths 1 -nworst 1]
if {[llength $setup_paths] != 1 || [llength $hold_paths] != 1} {
    error "Timing signoff could not find both setup and hold paths"
}

set setup_slack [get_property SLACK [lindex $setup_paths 0]]
set hold_slack [get_property SLACK [lindex $hold_paths 0]]
puts [format "Bitstream timing signoff: WNS=%0.3f ns WHS=%0.3f ns" \
    $setup_slack $hold_slack]
if {$setup_slack < 0.0 || $hold_slack < 0.0} {
    error "Refusing to write a Fury bitstream with timing violations"
}

set_property BITSTREAM.CONFIG.SPI_BUSWIDTH 4 [current_design]
set_property BITSTREAM.CONFIG.CONFIGRATE 85.0 [current_design]
write_bitstream -force $bit_file

puts "BITSTREAM: $bit_file"
close_design
