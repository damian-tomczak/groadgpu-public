if {$argc != 2 && $argc != 3} {
    error "usage: report_routed_gpu_timing.tcl <routed.dcp> <output_dir> ?strict_one_cycle?"
}

set checkpoint [file normalize [lindex $argv 0]]
set output_dir [file normalize [lindex $argv 1]]
set strict_one_cycle 0
if {$argc == 3} {
    set strict_one_cycle [lindex $argv 2]
}
file mkdir $output_dir

open_checkpoint $checkpoint

report_timing_summary \
    -delay_type min_max \
    -max_paths 50 \
    -file [file join $output_dir routed_timing_summary.rpt]

if {$strict_one_cycle} {
    foreach clock_name {
        clk_out1_design_1_gpu_clk_wiz_0
        clk_out1_design_1_tmu_clk_wiz_0
    } {
        set clock [get_clocks -quiet $clock_name]
        if {[llength $clock] == 0} {
            puts "WARN: strict timing clock is absent in this checkpoint: $clock_name"
            continue
        }
        if {[llength $clock] != 1} {
            error "expected at most one clock named $clock_name, got [llength $clock]"
        }
        set_multicycle_path 1 -setup -reset_path -from $clock -to $clock
    }
    report_timing_summary \
        -delay_type min_max \
        -max_paths 50 \
        -file [file join $output_dir strict_one_cycle_timing_summary.rpt]
}

foreach {label clock_name} {
    gpu clk_out1_design_1_gpu_clk_wiz_0
    tmu clk_out1_design_1_tmu_clk_wiz_0
} {
    set clock [get_clocks -quiet $clock_name]
    if {[llength $clock] == 0} {
        puts "WARN: timing clock is absent in this checkpoint: $clock_name"
        continue
    }
    if {[llength $clock] != 1} {
        error "expected at most one clock named $clock_name, got [llength $clock]"
    }
    report_timing \
        -delay_type max \
        -to $clock \
        -max_paths 50 \
        -nworst 1 \
        -path_type full_clock_expanded \
        -file [file join $output_dir ${label}_worst_paths.rpt]
}

puts "Routed GPU timing reports: $output_dir"
