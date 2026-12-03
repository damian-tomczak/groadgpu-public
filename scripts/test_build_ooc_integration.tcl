# Run the actual build-script Tcl fragments against mocks, without Vivado.
# This complements cache-policy tests: adding a BD RTL module but omitting its
# refresh or assigning a cache the wrong source/wrapper must fail a regression.
package require tcltest 2
namespace import ::tcltest::test

set script_dir [file dirname [file normalize [info script]]]
proc read_text {path} {
    set channel [open $path r]
    set value [read $channel]
    close $channel
    return $value
}
set build_text [read_text [file join $script_dir build_bitstream.sh]]
set project_text [read_text [file join $script_dir create_project.tcl]]
source [file join $script_dir bd_module_reference.tcl]

proc extract_build_fragment {first last} {
    set start [string first $first $::build_text]
    if {$start < 0} { error "Missing build fragment start: $first" }
    set end [string first $last $::build_text $start]
    if {$end <= $start} { error "Missing build fragment end: $last" }
    # The shell heredoc protects Tcl variables with backslash-dollar. Shell
    # variables are provided explicitly below; no shell command is evaluated.
    set body [string map [list {\$} {$}] [string range $::build_text $start [expr {$end - 1}]]]
    if {![info complete $body]} { error "Incomplete extracted Tcl fragment: $first" }
    return $body
}

set refresh_body [extract_build_fragment {set bd_interface_changed 0} "\nset wrapper_file "]
set guards_body [extract_build_fragment \
    {foreach {module_name module_rtl wrapper_file}} "\nforeach candidate_run "]
set diagnostics_body [extract_build_fragment \
    {set diag_synth_wrapper_file } {    set diag_ooc_salt }]

set declared_refs {}
foreach {whole reference cell} [regexp -all -inline \
    {create_bd_cell -type module -reference ([[:alnum:]_]+) ([[:alnum:]_]+)} $project_text] {
    lappend declared_refs $cell
}
if {[llength $declared_refs] == 0} { error "No module references found in production project" }

proc fixture {} {
    set ::events {}
    set ::calls {}
    set ::missing_ref {}
    set ::bad_ref {}
    set ::empty_refresh_error {}
    set ::empty_component {}
    set ::missing_ip {}
    set ::ambiguous_ip {}
    set ::wrong_ip_name {}
    set ::changed_ref {}
    set ::guard_failure {}
    set ::bd_exists 1
    set ::force_ooc 1
    set ::jobs 3
    set ::topology_version 32
    set ::clock_profile test-profile
    set ::recovery_bridge_rtl_file /test/rtl/mygpu_axi_recovery_bridge.v
    set ::axi_debug_monitor_rtl_file /test/rtl/mygpu_axi_debug_monitor.v
    set ::diag_rtl_file /test/rtl/axi_lite_status_regs.v
    set ::recovery_controller_rtl_file /test/rtl/mygpu_recovery_controller.v
    set ::recovery_synth_wrapper /test/generated/recovery.v
    set ::xdma_monitor_synth_wrapper /test/generated/xdma_monitor.v
    set ::ddr_monitor_synth_wrapper /test/generated/ddr_monitor.v
    set ::diag_synth_wrapper /test/generated/diagnostics.v
}

proc get_files {args} {
    if {$::bd_exists} { return /test/design_1.bd }
    return {}
}
proc open_bd_design {args} { lappend ::events open }
proc get_bd_cells {flag cell} {
    if {$flag ne "-quiet"} { error "Unexpected get_bd_cells flag: $flag" }
    if {$cell eq $::missing_ref} { return {} }
    if {$cell ni $::declared_refs} { error "Unknown module reference: $cell" }
    return /$cell
}
proc component_for_cell {cell} { return design_1_${cell}_0 }
proc get_property {property object} {
    if {$property eq "CONFIG.Component_Name"} {
        if {![string match /* $object]} { error "Expected a BD cell object: $object" }
        set cell [string range $object 1 end]
        if {$cell ni $::declared_refs} { error "Unknown BD cell: $object" }
        if {$cell eq $::empty_component} { return {} }
        return [component_for_cell $cell]
    }
    if {$property eq "NAME"} {
        if {![string match ip:* $object]} { error "Expected an IP object: $object" }
        return [string range $object 3 end]
    }
    error "Unexpected property lookup: $property $object"
}
proc get_ips {args} {
    if {[llength $args] != 3 || [lrange $args 0 1] ne {-all -quiet}} {
        error "Unexpected IP lookup: $args"
    }
    set component [lindex $args 2]
    foreach cell $::declared_refs {
        if {$component ne [component_for_cell $cell]} { continue }
        if {$cell eq $::missing_ip} { return {} }
        if {$cell eq $::ambiguous_ip} { return [list ip:$component ip:${component}_other] }
        if {$cell eq $::wrong_ip_name} { return ip:${component}_other }
        return ip:$component
    }
    error "Unknown IP component: $component"
}
proc bd_module_signature {cell} {
    if {$cell eq $::changed_ref && [list update $cell] in $::events} { return changed }
    return unchanged
}
proc update_module_reference {ip} {
    if {![string match ip:* $ip]} { error "update_module_reference requires an IP object, got: $ip" }
    foreach cell $::declared_refs {
        if {$ip ne "ip:[component_for_cell $cell]"} { continue }
        lappend ::events [list update $cell]
        if {$cell eq $::bad_ref} { error "Mock module refresh failure: $cell" }
        if {$cell eq $::empty_refresh_error} { error {} }
        return
    }
    error "Unexpected IP object passed for refresh: $ip"
}
proc validate_bd_design {} { lappend ::events validate }
proc save_bd_design {} { lappend ::events save }
proc generate_target {args} { lappend ::events products }
proc create_ip_run {args} { lappend ::events create_runs }
proc update_compile_order {args} { lappend ::events compile_order }
proc version {args} { return mock-vivado }
proc ensure_content_ooc {run dcp sources salt force jobs} {
    lappend ::calls [list $run $dcp $sources $salt $force $jobs]
    if {$run eq $::guard_failure} { error "Mock invalid OOC cache: $run" }
    return 0
}

test refresh-all-module-refs {Every RTL module declared by the project is refreshed} -setup {
    fixture
} -body {
    eval $::refresh_body
    set refreshed {}
    foreach event $::events {
        if {[lindex $event 0] eq "update"} { lappend refreshed [lindex $event 1] }
    }
    list [expr {[lsort $refreshed] eq [lsort $::declared_refs]}] \
        $::bd_interface_changed [lrange $::events end-4 end]
} -result {1 0 {validate save products create_runs compile_order}}

foreach cell $declared_refs {
    test refresh-failure-$cell {Any refresh error stops before output products} -setup {
        fixture
        set ::bad_ref $cell
    } -body {
        list [catch {eval $::refresh_body}] [expr {"products" in $::events}] \
            [expr {"validate" in $::events}]
    } -result {1 0 0}

    test missing-module-$cell {Missing required RTL modules stop before products} -setup {
        fixture
        set ::missing_ref $cell
    } -body {
        list [catch {eval $::refresh_body}] [expr {"products" in $::events}]
    } -result {1 0}
}

test missing-bd {A missing block design must not silently continue to implementation} -setup {
    fixture
    set ::bd_exists 0
} -body {
    list [catch {eval $::refresh_body}] $::events
} -result {1 {}}

test interface-change {Refreshed interface changes retain incremental invalidation} -setup {
    fixture
    set ::changed_ref recovery_bridge_0
} -body {
    eval $::refresh_body
    set ::bd_interface_changed
} -result 1

foreach fault {empty_component missing_ip ambiguous_ip wrong_ip_name} {
    test refresh-invalid-$fault {Invalid cell-to-IP resolution stops before output products} -setup {
        fixture
        set ::$fault raster_core_0
    } -body {
        set code [catch {eval $::refresh_body} message]
        list $code [expr {"products" in $::events}] \
            [expr {"validate" in $::events}] \
            [expr {[string first raster_core_0 $message] >= 0}]
    } -result {1 0 0 1}
}

test refresh-empty-error-context {An empty Vivado refresh error identifies both the cell and IP} -setup {
    fixture
    set ::empty_refresh_error raster_core_0
} -body {
    set code [catch {eval $::refresh_body} message]
    list $code [expr {"products" in $::events}] \
        [expr {[string first /raster_core_0 $message] >= 0}] \
        [expr {[string first design_1_raster_core_0_0 $message] >= 0}] \
        [expr {[string length [string trim $message]] > 0}]
} -result {1 0 1 1 1}

test refresh-bd-cell-is-not-ip {The mock rejects the exact object confusion from the real failure} -setup {
    fixture
} -body {
    list [catch {update_module_reference [get_bd_cells -quiet raster_core_0]} message] \
        [string match {*requires an IP object*} $message] $::events
} -result {1 1 {}}

test guard-own-dependencies {The bridge and both monitors use their own RTL and wrapper} -setup {
    fixture
} -body {
    eval $::guards_body
    set observed {}
    foreach call $::calls {
        lassign $call run dcp sources salt force jobs
        lappend observed [list $run $dcp $sources $force $jobs]
    }
    expr {$observed eq [list \
        {design_1_recovery_bridge_0_0_synth_1 design_1_recovery_bridge_0_0.dcp {/test/rtl/mygpu_axi_recovery_bridge.v /test/generated/recovery.v} 1 3} \
        {design_1_xdma_axi_monitor_0_0_synth_1 design_1_xdma_axi_monitor_0_0.dcp {/test/rtl/mygpu_axi_debug_monitor.v /test/generated/xdma_monitor.v} 1 3} \
        {design_1_ddr_axi_monitor_0_0_synth_1 design_1_ddr_axi_monitor_0_0.dcp {/test/rtl/mygpu_axi_debug_monitor.v /test/generated/ddr_monitor.v} 1 3}]}
} -result 1

test guard-profile-salt {Each cache key includes its module, topology, clocks and tool} -setup {
    fixture
} -body {
    eval $::guards_body
    set salts {}
    foreach call $::calls { lappend salts [lindex $call 3] }
    set salts
} -result {{kind=recovery_bridge_0;topology=32;clock=test-profile;vivado=mock-vivado} {kind=xdma_axi_monitor_0;topology=32;clock=test-profile;vivado=mock-vivado} {kind=ddr_axi_monitor_0;topology=32;clock=test-profile;vivado=mock-vivado}}

test guard-failure-is-fatal {A failed guard cannot continue to other module runs} -setup {
    fixture
    set ::guard_failure design_1_recovery_bridge_0_0_synth_1
} -body {
    list [catch {eval $::guards_body}] [llength $::calls]
} -result {1 1}

test diagnostics-controller-dependency {A controller edit invalidates diagnostics OOC} -setup {
    fixture
} -body {
    eval $::diagnostics_body
    set ::diag_ooc_dependencies
} -result {/test/rtl/axi_lite_status_regs.v /test/rtl/mygpu_recovery_controller.v /test/generated/diagnostics.v}

set failed $::tcltest::numTests(Failed)
::tcltest::cleanupTests
if {$failed} { exit 1 }
