# Exercise the actual recovery script with mocked Vivado commands. No physical
# build, timing measurement or bitstream generation is performed by this test.
package require tcltest 2
namespace import ::tcltest::*
configure -tmpdir /tmp
set test_dir [makeDirectory timing-recovery-[pid]]
set script_dir [file dirname [file normalize [info script]]]
set checkpoint [makeFile "mock checkpoint" [file join $test_dir input.dcp]]

proc reset_fixture {states} {
    set ::states $states
    set ::step 0
    set ::phys_calls {}
    set ::written {}
    set ::reports {}
    set ::query_count 1
    set ::query_fault_type ""
    set ::command_error ""
    set ::failure ""
    set ::argc 4
    set ::argv [list $::checkpoint [file join $::test_dir recovered.dcp] \
        [file join $::test_dir recovered.bit] $::test_dir]
}

proc option_value {args flag} {
    set index [lsearch -exact $args $flag]
    if {$index < 0} { error "missing query flag $flag" }
    return [lindex $args [expr {$index + 1}]]
}

proc open_checkpoint {path} {
    if {$path ne $::checkpoint} { error "unexpected checkpoint $path" }
}

proc get_timing_paths {args} {
    set type [option_value $args -delay_type]
    if {$type ni {max min} || [option_value $args -max_paths] != 1 ||
        [option_value $args -nworst] != 1} {
        error "unexpected timing query $args"
    }
    set count [expr {$type eq $::query_fault_type ? $::query_count : 1}]
    return [lrepeat $count $type]
}

proc get_property {property object} {
    if {$property ne "SLACK" || $object ni {max min}} {
        error "unexpected property $property on $object"
    }
    set state [lindex $::states [expr {min($::step, [llength $::states] - 1)}]]
    return [lindex $state [expr {$object eq "max" ? 0 : 1}]]
}

proc phys_opt_design {args} {
    if {$args ni {{-directive AggressiveExplore} {-directive AlternateReplication}
                  -hold_fix -aggressive_hold_fix}} {
        error "unexpected optimization $args"
    }
    lappend ::phys_calls $args
    if {$::command_error eq "phys_opt_design"} { error "mock phys_opt failure" }
    incr ::step
}

proc mock_report {command args} {
    if {$::command_error eq $command} { error "mock $command failure" }
    lappend ::reports [file tail [option_value $args -file]]
}
proc report_timing_summary {args} { mock_report report_timing_summary {*}$args }
proc report_route_status {args} { mock_report report_route_status {*}$args }
proc report_bus_skew {args} { mock_report report_bus_skew {*}$args }
proc write_checkpoint {args} { lappend ::written checkpoint }
proc write_bitstream {args} { lappend ::written bitstream }

proc run_recovery {} {
    return [catch {
        uplevel #0 [list source [file join $::script_dir recover_routed_timing.tcl]]
    } ::failure]
}

test clean {Clean routed timing does not run unnecessary optimizations} -setup {
    reset_fixture {{0.142 0.005}}
} -body {
    list [run_recovery] $::phys_calls $::written \
        [expr {"recovered_bus_skew.rpt" in $::reports}]
} -result {0 {} {checkpoint bitstream} 1}

test zero-slack {No added margin requirement} -setup {
    reset_fixture {{0.0 0.0}}
} -body {
    list [run_recovery] $::phys_calls $::written
} -result {0 {} {checkpoint bitstream}}

test debug-pin1-hold {Reported PIN1 failure selects hold repair, not setup exploration} -setup {
    reset_fixture {{0.142 -0.028} {0.142 0.005}}
} -body {
    list [run_recovery] $::phys_calls $::written
} -result {0 -hold_fix {checkpoint bitstream}}

test aggressive-hold {Remaining hold gets one bounded aggressive attempt} -setup {
    reset_fixture {{0.142 -0.028} {0.142 -0.009} {0.142 0.005}}
} -body {
    list [run_recovery] $::phys_calls $::written
} -result {0 {-hold_fix -aggressive_hold_fix} {checkpoint bitstream}}

test unchanged-hold {A stuck hold failure never writes a deployable image} -setup {
    reset_fixture {{0.142 -0.028}}
} -body {
    list [run_recovery] $::phys_calls $::written \
        [string match "post-route timing recovery failed:*" $::failure]
} -result {1 {-hold_fix -aggressive_hold_fix} {} 1}

test setup-first {Mixed failure repairs setup first, then rechecks hold} -setup {
    reset_fixture {{-0.1 -0.028} {0.142 -0.009} {0.142 0.005}}
} -body {
    list [run_recovery] $::phys_calls $::written
} -result {0 {{-directive AggressiveExplore} -hold_fix} {checkpoint bitstream}}

test setup-only {Setup-only failure retains setup optimization} -setup {
    reset_fixture {{-0.1 0.005} {-0.05 0.005} {0.01 0.005}}
} -body {
    list [run_recovery] $::phys_calls $::written
} -result {0 {{-directive AggressiveExplore} {-directive AlternateReplication}} {checkpoint bitstream}}

test hold-can-hurt-setup {Hold fix cannot bypass a new setup failure} -setup {
    reset_fixture {{0.142 -0.028} {-0.01 0.005} {0.01 0.005}}
} -body {
    list [run_recovery] $::phys_calls $::written
} -result {0 {-hold_fix {-directive AggressiveExplore}} {checkpoint bitstream}}

test no-unbounded-retry {Oscillating results exhaust separate setup and hold budgets} -setup {
    reset_fixture {{0.142 -0.028} {-0.1 0.005} {0.1 -0.01}
        {-0.1 0.005} {-0.05 0.005} {-0.01 0.005}}
} -body {
    list [run_recovery] [llength $::phys_calls] $::written
} -result {1 5 {}}

test tiny-negative-hold {Negative hold cannot be accepted by display rounding} -setup {
    reset_fixture {{0.142 -0.000001}}
} -body {
    list [run_recovery] $::phys_calls $::written
} -result {1 {-hold_fix -aggressive_hold_fix} {}}

test tiny-negative-setup {Negative setup cannot be accepted by display rounding} -setup {
    reset_fixture {{-0.000001 0.005}}
} -body {
    list [run_recovery] [llength $::phys_calls] $::written
} -result {1 3 {}}

foreach type {min max} {
    foreach count {0 2} {
        test path-count-$type-$count {Missing or ambiguous timing evidence blocks recovery} -setup {
            reset_fixture {{0.142 0.005}}
            set ::query_fault_type $type
            set ::query_count $count
        } -body {
            list [run_recovery] $::phys_calls $::written
        } -result {1 {} {}}
    }
    foreach value {NaN Inf -Inf unknown {}} {
        test invalid-slack-$type-$value {Nonfinite slack must fail closed} -setup {
            set state {0.142 0.005}
            lset state [expr {$type eq "max" ? 0 : 1}] $value
            reset_fixture [list $state]
        } -body {
            list [run_recovery] $::phys_calls $::written
        } -result {1 {} {}}
    }
}

test invalid-after-optimization {Timing evidence must remain valid after physopt} -setup {
    reset_fixture {{0.142 -0.028} {Inf 0.005}}
} -body {
    list [run_recovery] $::phys_calls $::written
} -result {1 -hold_fix {}}

foreach command {phys_opt_design report_timing_summary report_route_status report_bus_skew} {
    test command-failure-$command {A Vivado or reporting error must not publish output} -setup {
        reset_fixture {{0.142 -0.028} {0.142 0.005}}
        set ::command_error $command
    } -body {
        list [run_recovery] $::written [string match "mock*failure" $::failure]
    } -result {1 {} 1}
}

test missing-input {No optimization without a checkpoint} -setup {
    reset_fixture {{0.142 -0.028}}
    lset ::argv 0 [file join $test_dir missing.dcp]
} -body {
    list [run_recovery] $::phys_calls $::written
} -result {1 {} {}}

removeDirectory $test_dir
set failed $::tcltest::numTests(Failed)
cleanupTests
exit [expr {$failed != 0}]
