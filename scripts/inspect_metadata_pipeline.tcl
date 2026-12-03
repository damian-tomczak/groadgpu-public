if {$argc != 1} {
    error "usage: inspect_metadata_pipeline.tcl <checkpoint>"
}

set checkpoint [file normalize [lindex $argv 0]]
if {![file exists $checkpoint]} {
    error "checkpoint does not exist: $checkpoint"
}

open_checkpoint $checkpoint

foreach stem {count_rdata_q offset_rdata_q tail_rdata_q cursor_rdata_q} {
    set cells [get_cells -quiet -hier -filter \
        [format {NAME =~ "*tile_metadata_store/%s_reg*"} $stem]]
    set driven 0
    set constants 0
    set loads 0
    set first_d_net ""
    set first_d_driver ""
    set first_q_net ""
    foreach cell $cells {
        set d_pin [get_pins -quiet $cell/D]
        set q_pin [get_pins -quiet $cell/Q]
        set d_net [get_nets -quiet -segments -of_objects $d_pin]
        set q_net [get_nets -quiet -segments -of_objects $q_pin]
        if {[llength $d_net] != 0} {
            incr driven
            if {[get_property IS_CONSTANT $d_net] eq "1"} {
                incr constants
            }
            if {$first_d_net eq ""} {
                set first_d_net [lindex $d_net 0]
                set first_d_driver [get_pins -quiet -leaf \
                    -of_objects $d_net -filter {DIRECTION == OUT}]
            }
        }
        if {$first_q_net eq "" && [llength $q_net] != 0} {
            set first_q_net [lindex $q_net 0]
        }
        incr loads [llength [get_pins -quiet \
            -of_objects $q_net -filter {DIRECTION == IN}]]
    }
    puts [format \
        "METADATA_PIPELINE %s cells=%d driven=%d constants=%d loads=%d" \
        $stem [llength $cells] $driven $constants $loads]
    puts [format "METADATA_SAMPLE %s d_net=%s d_driver=%s q_net=%s" \
        $stem $first_d_net $first_d_driver $first_q_net]
}

close_design
