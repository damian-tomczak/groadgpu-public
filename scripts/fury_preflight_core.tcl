namespace eval ::fury_preflight {}

proc ::fury_preflight::finite_number {value} {
    if {[catch {expr {abs(double($value)) < Inf}} finite]} {
        return 0
    }
    return $finite
}

proc ::fury_preflight::env_integer {name default_value} {
    if {[info exists ::env($name)] && $::env($name) ne ""} {
        set value $::env($name)
    } else {
        set value $default_value
    }
    if {![string is integer -strict $value]} {
        error "$name must be an integer, got '$value'"
    }
    return $value
}

proc ::fury_preflight::clock_name {clock} {
    return [get_property NAME $clock]
}

proc ::fury_preflight::find_clocks {label expected_period_ns} {
    switch -- $label {
        gpu {
            return [get_clocks -quiet clk_out1_design_1_gpu_clk_wiz_0]
        }
        tmu {
            return [get_clocks -quiet clk_out1_design_1_tmu_clk_wiz_0]
        }
        ddr {
            return [get_clocks -quiet mmcm_clkout0]
        }
        pcie {
            set result [list]
            foreach clock [get_clocks -quiet] {
                set name [clock_name $clock]
                set period [get_property PERIOD $clock]
                if {![finite_number $period] ||
                    abs(double($period) - $expected_period_ns) > 0.010} {
                    continue
                }
                set is_pcie [string match "*/TXOUTCLK" $name]
                # Vivado 2026.1 models TXOUTCLK at 500 MHz and creates
                # separate 250 MHz clocks after the XDMA BUFG_GT dividers.
                # Identify those clocks by their physical source, not by an
                # arbitrary clock name or a matching period alone.
                foreach source [get_property SOURCE_PINS $clock] {
                    if {[string match "*/xdma_0/*/phy_clk_i/bufg_gt_coreclk/O" $source] ||
                        [string match "*/xdma_0/*/phy_clk_i/bufg_gt_pclk/O" $source]} {
                        set is_pcie 1
                    }
                }
                if {$is_pcie} {
                    lappend result $clock
                }
            }
            return $result
        }
        default {
            error "unknown Fury preflight clock domain '$label'"
        }
    }
}

proc ::fury_preflight::measure_domain {label expected_period_ns report_file} {
    set clocks [find_clocks $label $expected_period_ns]
    if {[llength $clocks] == 0} {
        return [dict create ok 0 reason "clock not found"]
    }

    set best_path ""
    set best_clock ""
    set best_slack ""
    foreach clock $clocks {
        set paths [get_timing_paths -quiet \
            -delay_type max \
            -from $clock \
            -to $clock \
            -max_paths 1 \
            -nworst 1]
        if {[llength $paths] == 0} {
            continue
        }
        set path [lindex $paths 0]
        set slack [get_property SLACK $path]
        if {![finite_number $slack]} {
            return [dict create ok 0 reason "setup slack is not finite"]
        }
        if {$best_path eq "" || double($slack) < double($best_slack)} {
            set best_path $path
            set best_clock $clock
            set best_slack $slack
        }
    }

    if {$best_path eq ""} {
        return [dict create ok 0 reason "no same-clock setup path"]
    }

    set period [get_property PERIOD $best_clock]
    if {![finite_number $period]} {
        return [dict create ok 0 reason "clock period is not finite"]
    }

    file delete -force $report_file
    if {[catch {
        report_timing \
            -delay_type max \
            -from $best_clock \
            -to $best_clock \
            -max_paths 20 \
            -nworst 1 \
            -path_type full_clock_expanded \
            -file $report_file
    } report_error]} {
        return [dict create ok 0 reason "report_timing failed: $report_error"]
    }

    return [dict create \
        ok 1 \
        clock [clock_name $best_clock] \
        period_ns [expr {double($period)}] \
        wns_ns [expr {double($best_slack)}] \
        startpoint [get_property STARTPOINT_PIN $best_path] \
        endpoint [get_property ENDPOINT_PIN $best_path]]
}

proc ::fury_preflight::write_text_file {path text} {
    set fp [open $path w]
    puts -nonewline $fp $text
    close $fp
}

proc ::fury_preflight::run {output_dir} {
    set output_dir [file normalize $output_dir]
    file mkdir $output_dir

    set max_global_level [env_integer \
        FURY_PREFLIGHT_MAX_GLOBAL_CONGESTION_LEVEL 4]
    set max_short_level [env_integer \
        FURY_PREFLIGHT_MAX_SHORT_CONGESTION_LEVEL 5]

    set failures [list]
    set warnings [list]
    set summary_lines [list \
        "mode=fail" \
        "policy=nonnegative_setup" \
        "checkpoint_stage=pre_route"]

    puts ""
    puts "Fury 400/480 pre-route preflight"
    puts "--------------------------------"
    foreach domain [list \
        [list gpu 2.500] \
        [list tmu 2.083] \
        [list pcie 4.000] \
        [list ddr 3.000]] {
        lassign $domain label expected_period
        set report_file [file join $output_dir ${label}_placed_worst_paths.rpt]
        set result [measure_domain $label $expected_period $report_file]
        if {![dict get $result ok]} {
            set reason [dict get $result reason]
            lappend failures "$label: $reason"
            lappend summary_lines "${label}_status=FAIL" \
                "${label}_reason=$reason" \
                "${label}_required_wns_ns=0.000"
            puts [format "%-5s FAIL  %s" [string toupper $label] $reason]
            continue
        }

        set period [dict get $result period_ns]
        set slack [dict get $result wns_ns]
        set status PASS
        if {abs($period - $expected_period) > 0.010} {
            set status FAIL
            lappend failures [format \
                "%s: period %.3f ns differs from expected %.3f ns" \
                $label $period $expected_period]
        }
        if {$slack < 0.0} {
            set status FAIL
            lappend failures [format \
                "%s: placed WNS %g ns is negative" $label $slack]
        }

        lappend summary_lines \
            "${label}_status=$status" \
            "${label}_clock=[dict get $result clock]" \
            [format "%s_period_ns=%.3f" $label $period] \
            [format "%s_wns_ns=%.3f" $label $slack] \
            "${label}_required_wns_ns=0.000" \
            "${label}_startpoint=[dict get $result startpoint]" \
            "${label}_endpoint=[dict get $result endpoint]"
        puts [format "%-5s %-4s  placed WNS %+0.3f ns  required %+0.3f ns" \
            [string toupper $label] $status $slack 0.0]
    }

    set congestion_file [file join $output_dir placed_congestion.rpt]
    file delete -force $congestion_file
    set congestion_ok 1
    if {[catch {
        report_design_analysis \
            -congestion \
            -min_congestion_level 3 \
            -file $congestion_file
        set fp [open $congestion_file r]
        set read_error [catch {read $fp} congestion_text]
        close $fp
        if {$read_error} {
            error $congestion_text
        }
    } congestion_error]} {
        set congestion_ok 0
        lappend warnings "congestion: report unavailable: $congestion_error"
        lappend summary_lines "congestion_status=WARN" \
            "congestion_reason=$congestion_error"
        puts "CONG  WARN  report unavailable (advisory only)"
    }

    if {$congestion_ok} {
        set global_level 0
        set short_level 0
        foreach line [split $congestion_text "\n"] {
            if {![regexp \
                {^\|\s*(North|South|East|West)\s*\|\s*(Global|Short)\s*\|\s*([0-9]+)\s*\|} \
                $line -> direction kind level]} {
                continue
            }
            if {$kind eq "Global" && $level > $global_level} {
                set global_level $level
            }
            if {$kind eq "Short" && $level > $short_level} {
                set short_level $level
            }
        }

        set congestion_status PASS
        if {$global_level > $max_global_level} {
            set congestion_status WARN
            lappend warnings \
                "congestion: global level $global_level exceeds $max_global_level"
        }
        if {$short_level > $max_short_level} {
            set congestion_status WARN
            lappend warnings \
                "congestion: short level $short_level exceeds $max_short_level"
        }
        lappend summary_lines \
            "congestion_status=$congestion_status" \
            "global_congestion_level=$global_level" \
            "global_congestion_warning_threshold=$max_global_level" \
            "short_congestion_level=$short_level" \
            "short_congestion_warning_threshold=$max_short_level"
        puts [format \
            "CONG  %-4s  global level %d/%d  short level %d/%d (advisory only)" \
            $congestion_status $global_level $max_global_level \
            $short_level $max_short_level]
    }

    if {[llength $failures] == 0} {
        set result_status PASS
    } else {
        set result_status FAIL
    }
    set summary_lines [linsert $summary_lines 0 "status=$result_status"]
    if {[llength $failures] > 0} {
        set failure_index 0
        foreach failure $failures {
            incr failure_index
            lappend summary_lines "failure_${failure_index}=$failure"
        }
    }
    set warning_index 0
    foreach warning $warnings {
        incr warning_index
        lappend summary_lines "warning_${warning_index}=$warning"
    }
    write_text_file [file join $output_dir fury_preflight_summary.txt] \
        "[join $summary_lines \n]\n"

    puts "--------------------------------"
    puts "FURY PREFLIGHT: $result_status"
    if {[llength $failures] > 0} {
        foreach failure $failures {
            puts "  - $failure"
        }
    }
    foreach warning $warnings {
        puts "WARNING: $warning (does not block routing)"
    }
    puts "Reports: $output_dir"
    puts ""

    return [expr {$result_status ne "FAIL"}]
}
