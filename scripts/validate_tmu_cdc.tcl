set tmu_request_fifo_sync [get_cells -quiet -hier -filter {
    NAME =~ *texture_tmu/request_fifo/*_sync1_reg*
}]
set tmu_response_fifo_sync [get_cells -quiet -hier -filter {
    NAME =~ *texture_tmu/response_fifo/*_sync1_reg*
}]
set tmu_mem_request_fifo_sync [get_cells -quiet -hier -filter {
    NAME =~ *texture_tmu/mem_request_fifo/*_sync1_reg*
}]
set tmu_mem_response_fifo_sync [get_cells -quiet -hier -filter {
    NAME =~ *texture_tmu/mem_response_fifo/*_sync1_reg*
}]
set tmu_flush_sync [get_cells -quiet -hier -filter {
    NAME =~ *texture_tmu/flush_toggle_tmu_sync1_reg
}]
set tmu_debug_sync [get_cells -quiet -hier -filter {
    NAME =~ *texture_tmu/debug_*_sync1_reg*
}]

foreach {label cells expected_count} [list \
    request_fifo $tmu_request_fifo_sync 32 \
    response_fifo $tmu_response_fifo_sync 40 \
    mem_request_fifo $tmu_mem_request_fifo_sync 32 \
    mem_response_fifo $tmu_mem_response_fifo_sync 40 \
    flush $tmu_flush_sync 4 \
    debug $tmu_debug_sync 1024] {
    set count [llength $cells]
    if {$count != $expected_count} {
        error "TMU CDC validation failed: $label has $count first-stage synchronizer cells, expected $expected_count"
    }
    set async_cells [filter $cells {ASYNC_REG == 1}]
    if {[llength $async_cells] != $count} {
        error "TMU CDC validation failed: $label contains cells without ASYNC_REG"
    }
    puts "TMU CDC: $label synchronizers=$count ASYNC_REG=verified"
}

foreach {label cells} [list \
    fifo [concat \
        $tmu_request_fifo_sync \
        $tmu_response_fifo_sync \
        $tmu_mem_request_fifo_sync \
        $tmu_mem_response_fifo_sync] \
    scalar [concat $tmu_flush_sync $tmu_debug_sync]] {
    set d_pins [get_pins -quiet -of_objects \
        $cells -filter {REF_PIN_NAME == D}]
    if {[llength $d_pins] != [llength $cells]} {
        error "TMU CDC validation failed: $label does not have one D pin per synchronizer"
    }
    set path [get_timing_paths -quiet -to $d_pins -max_paths 1]
    if {[llength $path] == 0 ||
        [get_property EXCEPTION [lindex $path 0]] ne "False Path"} {
        error "TMU CDC validation failed: $label first-stage inputs do not have a false-path exception"
    }
}
puts "TMU CDC: first-stage timing exceptions verified"
