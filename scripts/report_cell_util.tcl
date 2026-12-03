set checkpoint [lindex $argv 0]
if {$checkpoint eq ""} {
    set checkpoint [file join [pwd] build vivado ku5p_xdma_ddr4_linux \
        ku5p_xdma_ddr4_linux.runs impl_1 design_1_wrapper_routed.dcp]
}

set cell_pattern [lindex $argv 1]
if {$cell_pattern eq ""} {
    set cell_pattern "*raster_core_0*"
}

set report_file [lindex $argv 2]
if {$report_file eq ""} {
    set safe_pattern [string map {"*" "" "/" "_" " " "_"} $cell_pattern]
    set report_file [file join [pwd] "cell_util_${safe_pattern}.rpt"]
}

open_checkpoint $checkpoint

set cells [get_cells -quiet -hierarchical -filter "NAME =~ $cell_pattern"]
puts "Checkpoint: $checkpoint"
puts "Cell pattern: $cell_pattern"
puts "Cells: [llength $cells]"
puts "Report: $report_file"

if {[llength $cells] == 0} {
    error "No cells matched pattern: $cell_pattern"
}

report_utilization -cells $cells -file $report_file
