if {[info exists ::env(GROAD_BUILD_LIMITED)] && $::env(GROAD_BUILD_LIMITED) eq "1"} {
    # Generated implementation Tcl restores parent parameters after INIT_DESIGN.
    # Reapply the current build limits before optimization/place/route.
    source [file join [file dirname [file normalize [info script]]] vivado_resource_limits.tcl]
}

set control_write_sync [get_cells -quiet -hier -filter {
    NAME =~ *axi_control_cdc/control_write_cdc/*_sync1_reg*
}]
set control_read_request_sync [get_cells -quiet -hier -filter {
    NAME =~ *axi_control_cdc/control_read_request_cdc/*_sync1_reg*
}]
set control_read_response_sync [get_cells -quiet -hier -filter {
    NAME =~ *axi_control_cdc/control_read_response_cdc/*_sync1_reg*
}]
set control_ready_sync [get_cells -quiet -hier -filter {
    NAME =~ *axi_control_cdc/gpu_resetn_control_meta_reg
}]

foreach {label cells minimum_count} [list \
    write_fifo $control_write_sync 6 \
    read_request_fifo $control_read_request_sync 6 \
    read_response_fifo $control_read_response_sync 6 \
    gpu_ready $control_ready_sync 1] {
    set count [llength $cells]
    if {$count < $minimum_count} {
        error "control CDC validation failed: $label has $count first-stage synchronizer cells, expected at least $minimum_count"
    }
    set async_cells [filter $cells {ASYNC_REG == 1}]
    if {[llength $async_cells] != $count} {
        error "control CDC validation failed: $label contains cells without ASYNC_REG"
    }
    puts "CONTROL CDC: $label synchronizers=$count ASYNC_REG=verified"
}

set control_sync_cells [concat \
    $control_write_sync \
    $control_read_request_sync \
    $control_read_response_sync \
    $control_ready_sync]

foreach {label cells} [list \
    fifo [concat \
        $control_write_sync \
        $control_read_request_sync \
        $control_read_response_sync] \
    gpu_ready $control_ready_sync] {
    set d_pins [get_pins -quiet -of_objects \
        $cells -filter {REF_PIN_NAME == D}]
    if {[llength $d_pins] != [llength $cells]} {
        error "control CDC validation failed: $label does not have one D pin per synchronizer"
    }
    set path [get_timing_paths -quiet -to $d_pins -max_paths 1]
    if {[llength $path] == 0 ||
        [get_property EXCEPTION [lindex $path 0]] ne "False Path"} {
        error "control CDC validation failed: $label first-stage inputs do not have a false-path exception"
    }
}
puts "CONTROL CDC: first-stage timing exceptions verified"

set validation_script_dir [file dirname [file normalize [info script]]]
source [file join $validation_script_dir validate_tmu_cdc.tcl]
