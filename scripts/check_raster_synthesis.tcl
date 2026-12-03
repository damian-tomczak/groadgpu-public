if {$argc < 1 || $argc > 5} {
    error "usage: check_raster_synthesis.tcl <output_dir> ?gpu_period_ns? ?tmu_period_ns? ?strict? ?architecture?"
}

set script_dir [file dirname [file normalize [info script]]]
set repo_dir [file dirname $script_dir]
set output_dir [file normalize [lindex $argv 0]]
set gpu_period_ns 8.000
set tmu_period_ns 6.667
set strict 0
set raster_architecture standard

if {$argc >= 2} {
    set gpu_period_ns [lindex $argv 1]
}
if {$argc >= 3} {
    set tmu_period_ns [lindex $argv 2]
}
if {$argc >= 4} {
    set strict [lindex $argv 3]
}
if {$argc >= 5} {
    set raster_architecture [lindex $argv 4]
}
if {$raster_architecture ni {standard fury}} {
    error "raster architecture must be standard or fury"
}
if {![string is double -strict $gpu_period_ns] || $gpu_period_ns <= 0.0} {
    error "gpu_period_ns must be a positive number, got '$gpu_period_ns'"
}
if {![string is double -strict $tmu_period_ns] || $tmu_period_ns <= 0.0} {
    error "tmu_period_ns must be a positive number, got '$tmu_period_ns'"
}
if {![string is boolean -strict $strict]} {
    error "strict must be a boolean, got '$strict'"
}

# Architecture is explicit, not inferred from frequency. Round to whole MHz so the
# 2.083 ns TMU target maps to the intended exact 480 MHz parameter value.
set gpu_clock_hz [expr {int(round(1000.0 / $gpu_period_ns)) * 1000000}]
set tmu_clock_hz [expr {int(round(1000.0 / $tmu_period_ns)) * 1000000}]
set synth_generics [list \
    [format "GPU_CLOCK_HZ=%d" $gpu_clock_hz] \
    [format "TMU_CLOCK_HZ=%d" $tmu_clock_hz] \
    [format "FURY_PROFILE=%d" [expr {$raster_architecture eq "fury"}]]]

file mkdir $output_dir

create_project -in_memory -part xcku5p-ffvb676-2-i
set rtl_files [glob -nocomplain [file join $repo_dir rtl *.v]]
if {[llength $rtl_files] == 0} {
    error "no Verilog sources found in [file join $repo_dir rtl]"
}

read_verilog $rtl_files

# Keep the timing goals active during synthesis. Applying create_clock only to
# the synthesized netlist measures timing, but does not make synthesis optimize
# the RTL for the requested frequencies.
set timing_xdc [file join $output_dir raster_synth_clocks.xdc]
set xdc [open $timing_xdc w]
puts $xdc "create_clock -name control_clk -period 4.000 \[get_ports s_axi_aclk\]"
puts $xdc "create_clock -name gpu_clk -period $gpu_period_ns \[get_ports gpu_clk\]"
puts $xdc "create_clock -name tmu_clk -period $tmu_period_ns \[get_ports tmu_clk\]"
puts $xdc "set_clock_groups -asynchronous -group \[get_clocks control_clk\] -group \[get_clocks gpu_clk\] -group \[get_clocks tmu_clk\]"
close $xdc
add_files -fileset constrs_1 $timing_xdc

puts [format "OOC timing goals: GPU %.3f ns (%.1f MHz), TMU %.3f ns (%.1f MHz)" \
    $gpu_period_ns [expr {1000.0 / $gpu_period_ns}] \
    $tmu_period_ns [expr {1000.0 / $tmu_period_ns}]]
puts [format "OOC raster parameters: GPU_CLOCK_HZ=%d, TMU_CLOCK_HZ=%d" \
    $gpu_clock_hz $tmu_clock_hz]
set synth_directive [expr {$strict ? "PerformanceOptimized" : "Default"}]
puts "OOC synthesis directive: $synth_directive"
synth_design \
    -top mygpu_raster_core \
    -part xcku5p-ffvb676-2-i \
    -mode out_of_context \
    -flatten_hierarchy rebuilt \
    -directive $synth_directive \
    -generic $synth_generics

report_utilization \
    -hierarchical \
    -hierarchical_depth 5 \
    -file [file join $output_dir raster_synth_utilization.rpt]
report_drc \
    -file [file join $output_dir raster_synth_drc.rpt]
report_timing_summary \
    -delay_type max \
    -max_paths 100 \
    -file [file join $output_dir raster_synth_timing.rpt]

set summary_path [file join $output_dir timing_goal_summary.txt]
set summary [open $summary_path w]
puts $summary "Frequency-driven OOC synthesis timing goals"
puts $summary "part=xcku5p-ffvb676-2-i"
puts $summary [format "gpu_target_period_ns=%.3f gpu_target_mhz=%.3f" \
    $gpu_period_ns [expr {1000.0 / $gpu_period_ns}]]
puts $summary [format "tmu_target_period_ns=%.3f tmu_target_mhz=%.3f" \
    $tmu_period_ns [expr {1000.0 / $tmu_period_ns}]]
puts $summary [format "gpu_parameter_hz=%d" $gpu_clock_hz]
puts $summary [format "tmu_parameter_hz=%d" $tmu_clock_hz]

set timing_failed 0
foreach {label clock_name period_ns} [list \
    gpu gpu_clk $gpu_period_ns \
    tmu tmu_clk $tmu_period_ns] {
    set clock [get_clocks -quiet $clock_name]
    if {[llength $clock] != 1} {
        close $summary
        error "expected one clock named $clock_name, got [llength $clock]"
    }

    report_timing \
        -delay_type max \
        -from $clock \
        -to $clock \
        -max_paths 100 \
        -nworst 5 \
        -path_type full_clock_expanded \
        -file [file join $output_dir ${label}_worst_paths.rpt]

    set paths [get_timing_paths -quiet \
        -delay_type max \
        -from $clock \
        -to $clock \
        -max_paths 1 \
        -nworst 1]
    if {[llength $paths] == 0} {
        puts $summary "${label}_status=no_paths"
        puts "WARNING: no same-domain timing path found for $clock_name"
        continue
    }

    set path [lindex $paths 0]
    set slack [get_property SLACK $path]
    set effective_path_ns [expr {$period_ns - $slack}]
    if {$effective_path_ns > 0.0} {
        set estimated_fmax_mhz [expr {1000.0 / $effective_path_ns}]
    } else {
        set estimated_fmax_mhz 0.0
    }
    set logic_levels [get_property LOGIC_LEVELS $path]
    set startpoint [get_property STARTPOINT_PIN $path]
    set endpoint [get_property ENDPOINT_PIN $path]
    set status [expr {$slack >= 0.0 ? "met" : "failed"}]
    if {$slack < 0.0} {
        set timing_failed 1
    }

    puts $summary [format \
        "%s_status=%s %s_wns_ns=%.3f %s_effective_path_ns=%.3f %s_estimated_fmax_mhz=%.3f %s_logic_levels=%s" \
        $label $status $label $slack $label $effective_path_ns \
        $label $estimated_fmax_mhz $label $logic_levels]
    puts $summary "${label}_startpoint=$startpoint"
    puts $summary "${label}_endpoint=$endpoint"
    puts [format "%s timing: WNS %.3f ns, effective path %.3f ns, estimated Fmax %.1f MHz" \
        [string toupper $label] $slack $effective_path_ns $estimated_fmax_mhz]
}
close $summary

write_checkpoint -force [file join $output_dir raster_synth.dcp]

puts "Raster synthesis reports: $output_dir"
puts "Timing goal summary: $summary_path"

if {$strict && $timing_failed} {
    error "one or more OOC timing goals were not met; see $summary_path"
}
