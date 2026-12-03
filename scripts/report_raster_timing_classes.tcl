if {$argc != 2} {
    error "usage: report_raster_timing_classes.tcl <checkpoint> <output_dir>"
}

set checkpoint [file normalize [lindex $argv 0]]
set output_dir [file normalize [lindex $argv 1]]

if {![file exists $checkpoint]} {
    error "checkpoint does not exist: $checkpoint"
}

file mkdir $output_dir
open_checkpoint $checkpoint

set gpu_clock [get_clocks -quiet gpu_clk]
if {[llength $gpu_clock] == 0} {
    set gpu_clock [get_clocks -quiet clk_out1_design_1_gpu_clk_wiz_0]
}
if {[llength $gpu_clock] != 1} {
    error "expected one GPU clock, got [llength $gpu_clock]"
}

set gpu_registers [all_registers -clock $gpu_clock]
# Vivado 2020.1 does not expose the newer all_registers -data_pins and
# -enable_pins switches. Derive the FD data/control pins from the same-domain
# register collection instead.
set gpu_data_pins [get_pins -quiet -of_objects $gpu_registers -filter {
    REF_PIN_NAME == "D"
}]
set gpu_enable_pins [get_pins -quiet -of_objects $gpu_registers -filter {
    REF_PIN_NAME == "CE"
}]
set gpu_enable_without_araddr [filter $gpu_enable_pins {
    NAME !~ "*m_axi_araddr_reg*"
}]

report_timing \
    -delay_type max \
    -from $gpu_clock \
    -to $gpu_data_pins \
    -max_paths 100 \
    -nworst 5 \
    -path_type full_clock_expanded \
    -file [file join $output_dir gpu_data_worst_paths.rpt]

report_timing \
    -delay_type max \
    -from $gpu_clock \
    -to $gpu_enable_without_araddr \
    -max_paths 100 \
    -nworst 5 \
    -path_type full_clock_expanded \
    -file [file join $output_dir gpu_enable_without_araddr_worst_paths.rpt]

puts "Raster timing-class reports: $output_dir"
