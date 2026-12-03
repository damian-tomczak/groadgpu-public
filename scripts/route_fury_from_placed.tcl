if {$argc != 2} {
    puts stderr "usage: route_fury_from_placed.tcl PLACED_DCP OUTPUT_DIR"
    exit 2
}

set placed_dcp [file normalize [lindex $argv 0]]
set output_dir [file normalize [lindex $argv 1]]
set routed_dcp [file join $output_dir design_1_wrapper_routed.dcp]

if {![file exists $placed_dcp]} {
    error "Placed checkpoint not found: $placed_dcp"
}

file mkdir $output_dir
set_param general.maxThreads 8

puts "Opening Fury placed checkpoint: $placed_dcp"
open_checkpoint $placed_dcp

report_timing_summary -delay_type min_max -max_paths 20 \
    -file [file join $output_dir design_1_wrapper_timing_summary_placed_route_run.rpt]

puts "Routing Fury design for legality before timing recovery..."
puts "Pre-route phys_opt is intentionally skipped so hold buffers do not consume routing whitespace."
route_design -directive Explore
write_checkpoint -force $routed_dcp

report_route_status \
    -file [file join $output_dir design_1_wrapper_route_status.rpt]
report_timing_summary -delay_type min_max -max_paths 50 -warn_on_violation \
    -file [file join $output_dir design_1_wrapper_timing_summary_routed.rpt]
report_bus_skew -warn_on_violation \
    -file [file join $output_dir design_1_wrapper_bus_skew_routed.rpt]
report_utilization \
    -file [file join $output_dir design_1_wrapper_utilization_routed.rpt]
report_clock_utilization \
    -file [file join $output_dir design_1_wrapper_clock_utilization_routed.rpt]
report_drc \
    -file [file join $output_dir design_1_wrapper_drc_routed.rpt]

set setup_paths [get_timing_paths -quiet -delay_type max -max_paths 1 -nworst 1]
set hold_paths [get_timing_paths -quiet -delay_type min -max_paths 1 -nworst 1]
if {[llength $setup_paths] == 1 && [llength $hold_paths] == 1} {
    puts [format "ROUTED TIMING: WNS=%0.3f ns WHS=%0.3f ns" \
        [get_property SLACK [lindex $setup_paths 0]] \
        [get_property SLACK [lindex $hold_paths 0]]]
}

puts "ROUTED CHECKPOINT: $routed_dcp"
puts "ROUTE REPORT: [file join $output_dir design_1_wrapper_route_status.rpt]"
puts "TIMING REPORT: [file join $output_dir design_1_wrapper_timing_summary_routed.rpt]"
close_design
