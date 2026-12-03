if {$argc != 2} {
    error "usage: report_hier_utilization.tcl <routed.dcp> <report.rpt>"
}

set checkpoint [file normalize [lindex $argv 0]]
set report_file [file normalize [lindex $argv 1]]

open_checkpoint $checkpoint
report_utilization \
    -hierarchical \
    -hierarchical_depth 8 \
    -file $report_file
puts "Hierarchical utilization report: $report_file"
