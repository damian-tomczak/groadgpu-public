if {$argc != 4} {
    error "usage: recover_routed_timing.tcl <routed.dcp> <recovered.dcp> <recovered.bit> <report_dir>"
}

set input_checkpoint [file normalize [lindex $argv 0]]
set output_checkpoint [file normalize [lindex $argv 1]]
set output_bitstream [file normalize [lindex $argv 2]]
set report_dir [file normalize [lindex $argv 3]]

proc worst_slack {delay_type} {
    set paths [get_timing_paths -quiet -delay_type $delay_type -max_paths 1 -nworst 1]
    if {[llength $paths] != 1} {
        error "expected one $delay_type timing path, got [llength $paths]"
    }
    set slack [get_property SLACK [lindex $paths 0]]
    if {[catch {expr {abs(double($slack)) < Inf}} finite] || !$finite} {
        error "invalid $delay_type timing slack: '$slack'"
    }
    return $slack
}

proc report_recovery_state {label report_dir} {
    set setup_slack [worst_slack max]
    set hold_slack [worst_slack min]
    puts [format "TIMING_RECOVERY %s setup=%0.3fns hold=%0.3fns" \
        $label $setup_slack $hold_slack]
    report_timing_summary \
        -delay_type min_max \
        -max_paths 50 \
        -file [file join $report_dir ${label}_timing_summary.rpt]
    report_route_status \
        -file [file join $report_dir ${label}_route_status.rpt]
    return [list $setup_slack $hold_slack]
}

if {![file exists $input_checkpoint]} {
    error "routed checkpoint does not exist: $input_checkpoint"
}

file mkdir $report_dir
open_checkpoint $input_checkpoint

set slacks [report_recovery_state initial $report_dir]
set setup_slack [lindex $slacks 0]
set hold_slack [lindex $slacks 1]

set setup_directives {
    AggressiveExplore
    AlternateReplication
    AggressiveExplore
}
set hold_options {-hold_fix -aggressive_hold_fix}
set setup_pass_index 0
set hold_pass_index 0
set pass_index 0
while {$setup_slack < 0.0 || $hold_slack < 0.0} {
    # Vivado 2020.1 requires an explicit hold-fix option. Setup-oriented
    # directives alone can leave short FF/FF and DSP/SRL paths unchanged.
    if {$setup_slack < 0.0} {
        if {$setup_pass_index >= [llength $setup_directives]} { break }
        set optimization [list -directive \
            [lindex $setup_directives $setup_pass_index]]
        incr setup_pass_index
    } else {
        if {$hold_pass_index >= [llength $hold_options]} { break }
        set optimization [list [lindex $hold_options $hold_pass_index]]
        incr hold_pass_index
    }

    incr pass_index
    puts "TIMING_RECOVERY pass=$pass_index options=$optimization"
    phys_opt_design {*}$optimization
    set slacks [report_recovery_state pass${pass_index} $report_dir]
    set setup_slack [lindex $slacks 0]
    set hold_slack [lindex $slacks 1]
}

set final_slacks [report_recovery_state recovered $report_dir]
set setup_slack [lindex $final_slacks 0]
set hold_slack [lindex $final_slacks 1]
report_bus_skew -warn_on_violation \
    -file [file join $report_dir recovered_bus_skew.rpt]

if {$setup_slack < 0.0 || $hold_slack < 0.0} {
    error [format \
        "post-route timing recovery failed: setup=%0.3fns hold=%0.3fns" \
        $setup_slack $hold_slack]
}

write_checkpoint -force $output_checkpoint
write_bitstream -force $output_bitstream
puts [format \
    "TIMING_RECOVERY PASS setup=%0.3fns hold=%0.3fns checkpoint=%s bitstream=%s" \
    $setup_slack $hold_slack $output_checkpoint $output_bitstream]
