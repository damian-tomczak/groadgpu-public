# Test the real gate with mocked Vivado queries, without opening a checkpoint.
package require tcltest 2
namespace import ::tcltest::*
configure -tmpdir /tmp
set test_dir [makeDirectory fury-preflight-[pid]]
set script_dir [file dirname [file normalize [info script]]]
source [file join $script_dir fury_preflight_core.tcl]

# Suppress progress messages, but retain report file writes.
proc ::fury_preflight::puts {args} {
    if {[llength $args] != 1} {
        uplevel 1 [linsert $args 0 ::puts]
    }
}

proc reset_fixture {} {
    foreach name [array names ::env FURY_PREFLIGHT_*] {
        unset ::env($name)
    }
    set ::clocks [dict create \
        gpu clk_out1_design_1_gpu_clk_wiz_0 \
        tmu clk_out1_design_1_tmu_clk_wiz_0 \
        pcie pcie/TXOUTCLK ddr mmcm_clkout0]
    set ::periods [dict create gpu 2.500 tmu 2.083 pcie 4.000 ddr 3.000]
    set ::clock_sources [dict create]
    # Actual positive setup results rejected by the old 009c build gate.
    set ::slacks [dict create gpu 0.038 tmu 0.037 pcie 0.649 ddr 0.130]
    set ::missing_clock ""
    set ::missing_path ""
    set ::timing_report_error ""
    set ::congestion_report_error 0
    set ::congestion_missing_file 0
    set ::global_level 5
    set ::short_level 5
}

proc get_clocks {args} {
    set result [list]
    dict for {label clock} $::clocks {
        if {$label ne $::missing_clock &&
            ([llength $args] == 1 || [lindex $args end] eq $clock)} {
            lappend result $clock
        }
    }
    return $result
}

proc argument {args flag} {
    set index [lsearch -exact $args $flag]
    if {$index < 0} { error "missing query flag $flag" }
    return [lindex $args [expr {$index + 1}]]
}

proc clock_label {clock} {
    dict for {label name} $::clocks {
        if {$name eq $clock} { return $label }
    }
    error "unknown clock $clock"
}

proc get_timing_paths {args} {
    if {[argument $args -delay_type] ne "max"} {
        error "pre-route gate must not require placed hold closure"
    }
    set label [clock_label [argument $args -from]]
    if {$label eq $::missing_path} { return [list] }
    return [list path:$label]
}

proc get_property {property object} {
    if {[string match path:* $object]} {
        set label [string range $object 5 end]
        switch -- $property {
            SLACK { return [dict get $::slacks $label] }
            STARTPOINT_PIN { return $label/source/C }
            ENDPOINT_PIN { return $label/destination/D }
        }
    } else {
        switch -- $property {
            NAME { return $object }
            PERIOD { return [dict get $::periods [clock_label $object]] }
            SOURCE_PINS {
                set label [clock_label $object]
                if {[dict exists $::clock_sources $label]} {
                    return [dict get $::clock_sources $label]
                }
                return [list]
            }
        }
    }
    error "unexpected property $property on $object"
}

proc report_timing {args} {
    set label [clock_label [argument $args -from]]
    if {$label eq $::timing_report_error} { error "mock timing report failure" }
    ::fury_preflight::write_text_file [argument $args -file] "mock $label setup report\n"
}

proc report_design_analysis {args} {
    if {$::congestion_report_error} { error "mock congestion report failure" }
    if {$::congestion_missing_file} { return }
    ::fury_preflight::write_text_file [argument $args -file] \
        "| North | Global | $::global_level |\n| South | Short | $::short_level |\n"
}

proc run_gate {} {
    set ok [::fury_preflight::run $::test_dir]
    set fp [open [file join $::test_dir fury_preflight_summary.txt] r]
    set text [read $fp]
    close $fp
    set ::summary [dict create]
    foreach line [split $text \n] {
        if {[regexp {^([^=]+)=(.*)$} $line -> name value]} {
            dict set ::summary $name $value
        }
    }
    return $ok
}

test positive-009c {Small positive slack and global congestion 5 allow routing} -setup {
    reset_fixture
} -body {
    set ok [run_gate]
    list $ok [dict get $::summary status] [dict get $::summary congestion_status] \
        [dict get $::summary gpu_required_wns_ns] \
        [dict exists $::summary warning_1] [dict exists $::summary failure_1]
} -result {1 PASS WARN 0.000 1 0}

test zero {Exactly zero setup slack meets the requirement} -setup {
    reset_fixture
    foreach label {gpu tmu pcie ddr} { dict set ::slacks $label 0.0 }
} -body { run_gate } -result 1

test tiny-positive {No extra margin, including below display precision} -setup {
    reset_fixture
    foreach label {gpu tmu pcie ddr} { dict set ::slacks $label 0.00001 }
} -body { run_gate } -result 1

proc use_divided_pcie_clocks {} {
    dict set ::clocks pcie xdma_0_axi_aclk
    dict set ::clocks pipe pipe_clk
    dict set ::clocks gt {GTYE4_CHANNEL_TXOUTCLK[3]}
    dict set ::periods pipe 4.000
    dict set ::periods gt 2.000
    dict set ::slacks pipe 0.800
    dict set ::clock_sources pcie [list \
        design_1_i/xdma_0/inst/pcie4_ip_i/inst/gt_top/phy_clk_i/bufg_gt_coreclk/O]
    dict set ::clock_sources pipe [list \
        design_1_i/xdma_0/inst/pcie4_ip_i/inst/gt_top/phy_clk_i/bufg_gt_pclk/O]
}

test divided-pcie-clocks {Both physical 250 MHz clocks are found after 500 MHz TXOUTCLK} -setup {
    reset_fixture
    use_divided_pcie_clocks
} -body {
    list [::fury_preflight::find_clocks pcie 4.000] [run_gate] \
        [dict get $::summary pcie_clock] [dict get $::summary pcie_period_ns]
} -result {{xdma_0_axi_aclk pipe_clk} 1 xdma_0_axi_aclk 4.000}

foreach label {pcie pipe} {
    test divided-negative-$label {A violation on either divided PCIe clock rejects routing} -setup {
        reset_fixture
        use_divided_pcie_clocks
        dict set ::slacks $label -0.001
    } -body {
        list [run_gate] [dict get $::summary pcie_status] \
            [dict get $::summary pcie_wns_ns]
    } -result {0 FAIL -0.001}
}

test unrelated-four-ns-clock {A 250 MHz clock outside XDMA cannot stand in for PCIe} -setup {
    reset_fixture
    dict set ::clocks pcie unrelated_clock
    dict set ::clock_sources pcie [list \
        design_1_i/other/inst/phy_clk_i/bufg_gt_coreclk/O]
} -body {
    list [run_gate] [dict get $::summary pcie_reason]
} -result {0 {clock not found}}

test divided-pcie-name-only {A familiar clock name without a PCIe source is insufficient} -setup {
    reset_fixture
    dict set ::clocks pcie xdma_0_axi_aclk
} -body { run_gate } -result 0

test divided-pcie-wrong-period {The physical source does not exempt the period check} -setup {
    reset_fixture
    use_divided_pcie_clocks
    dict set ::periods pcie 8.000
    dict set ::periods pipe 8.000
} -body { run_gate } -result 0

test divided-pcie-missing-path {A recognized clock still needs measured setup evidence} -setup {
    reset_fixture
    use_divided_pcie_clocks
    dict unset ::clocks pipe
    set ::missing_path pcie
} -body {
    list [run_gate] [dict get $::summary pcie_reason]
} -result {0 {no same-clock setup path}}

foreach label {gpu tmu pcie ddr} {
    test negative-$label {Negative setup is rejected without rounding to zero} -setup {
        reset_fixture
        dict set ::slacks $label -0.00001
    } -body {
        list [run_gate] [dict get $::summary ${label}_status]
    } -result {0 FAIL}

    test missing-clock-$label {A missing clock is not accepted as timing closure} -setup {
        reset_fixture
        set ::missing_clock $label
    } -body { run_gate } -result 0

    test missing-path-$label {A missing setup path is a failure} -setup {
        reset_fixture
        set ::missing_path $label
    } -body { run_gate } -result 0

    test wrong-period-$label {Wrong clock profile is rejected} -setup {
        reset_fixture
        dict set ::periods $label 10.0
    } -body { run_gate } -result 0
}

foreach value {NaN Inf -Inf unknown {}} {
    test invalid-slack-$value {A nonfinite or invalid slack is not a pass} -setup {
        reset_fixture
        dict set ::slacks gpu $value
    } -body { run_gate } -result 0

    test invalid-period-$value {Invalid period is not a pass} -setup {
        reset_fixture
        dict set ::periods tmu $value
    } -body { run_gate } -result 0
}

test timing-report-failed {Failure to generate timing evidence blocks routing} -setup {
    reset_fixture
    set ::timing_report_error ddr
} -body { run_gate } -result 0

test retired-margin-options {Old environment settings cannot restore margin gates} -setup {
    reset_fixture
    foreach label {GPU TMU PCIE DDR} {
        set ::env(FURY_PREFLIGHT_${label}_WNS_NS) 100.0
    }
} -body { run_gate } -result 1

test retired-warn-mode {Old warn mode cannot bypass a negative setup failure} -setup {
    reset_fixture
    set ::env(FURY_PREFLIGHT_MODE) warn
    dict set ::slacks gpu -0.1
} -body {
    list [run_gate] [dict get $::summary status]
} -result {0 FAIL}

test congestion-only {Both congestion classes above the thresholds stay advisory} -setup {
    reset_fixture
    set ::global_level 8
    set ::short_level 9
} -body {
    list [run_gate] [dict get $::summary status] \
        [dict get $::summary congestion_status] [dict exists $::summary warning_2]
} -result {1 PASS WARN 1}

test congestion-at-threshold {Congestion exactly at thresholds has no warning} -setup {
    reset_fixture
    set ::global_level 4
} -body {
    list [run_gate] [dict get $::summary congestion_status] \
        [dict exists $::summary warning_1]
} -result {1 PASS 0}

test congestion-report-failed {Unavailable advisory report does not hide valid setup} -setup {
    reset_fixture
    set ::congestion_report_error 1
} -body {
    list [run_gate] [dict get $::summary congestion_status]
} -result {1 WARN}

test congestion-report-missing {Missing advisory output is also a warning} -setup {
    reset_fixture
    set ::congestion_missing_file 1
} -body {
    list [run_gate] [dict get $::summary congestion_status]
} -result {1 WARN}

test invalid-warning-threshold {Malformed configuration still reports an error} -setup {
    reset_fixture
    set ::env(FURY_PREFLIGHT_MAX_GLOBAL_CONGESTION_LEVEL) nope
} -body { run_gate } -returnCodes error -match glob \
    -result {FURY_PREFLIGHT_MAX_GLOBAL_CONGESTION_LEVEL must be an integer*}

test pre-route-hook-pass {The actual route hook accepts positive setup with warnings} -setup {
    reset_fixture
    set ::env(FURY_PREFLIGHT_REPORT_DIR) $test_dir
} -body {
    source [file join $::script_dir validate_fury_preflight.tcl]
    set result PASS
} -result PASS

test pre-route-hook-fail {The actual route hook still stops on negative setup} -setup {
    reset_fixture
    set ::env(FURY_PREFLIGHT_REPORT_DIR) $test_dir
    dict set ::slacks tmu -0.001
} -body {
    source [file join $::script_dir validate_fury_preflight.tcl]
} -returnCodes error \
    -result {Fury pre-route preflight rejected this placement; routing was not started}

removeDirectory $test_dir
set failed $::tcltest::numTests(Failed)
cleanupTests
exit [expr {$failed != 0}]
