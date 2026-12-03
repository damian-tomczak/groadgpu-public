if {$argc < 1 || $argc > 2} {
    puts stderr "Usage: vivado -mode batch -source report_reset_hierarchy.tcl -tclargs <checkpoint> ?output?"
    exit 2
}

set checkpoint [file normalize [lindex $argv 0]]
if {$argc == 2} {
    set output_path [file normalize [lindex $argv 1]]
} else {
    set output_path [file normalize "reset_hierarchy.rpt"]
}

open_checkpoint $checkpoint

set out [open $output_path w]
puts $out "Sequential primitive count by hierarchy"
puts $out "checkpoint=$checkpoint"
puts $out ""
puts $out [format "%-96s %10s %10s %10s %10s %10s" \
    "instance" "FF" "sync_rst" "async_rst" "clock_en" "no_reset"]

proc report_root {out root} {
    set ffs [get_cells -quiet -hierarchical -filter \
        "NAME =~ ${root}/* && (REF_NAME == FDRE || REF_NAME == FDSE || REF_NAME == FDCE || REF_NAME == FDPE)"]
    set sync_reset 0
    set async_reset 0
    set clock_enable 0
    set no_reset 0
    foreach ff $ffs {
        set ref_name [get_property REF_NAME $ff]
        if {$ref_name == "FDRE" || $ref_name == "FDSE"} {
            set reset_pin_name R
            set reset_kind sync
        } else {
            set reset_pin_name CLR
            if {$ref_name == "FDPE"} {
                set reset_pin_name PRE
            }
            set reset_kind async
        }
        set reset_net [get_nets -quiet -of_objects \
            [get_pins -quiet ${ff}/${reset_pin_name}]]
        set reset_type ""
        if {[llength $reset_net] != 0} {
            set reset_type [get_property TYPE [lindex $reset_net 0]]
        }
        if {[llength $reset_net] == 0 || $reset_type == "GROUND"} {
            incr no_reset
        } elseif {$reset_kind == "sync"} {
            incr sync_reset
        } else {
            incr async_reset
        }

        set ce_net [get_nets -quiet -of_objects \
            [get_pins -quiet ${ff}/CE]]
        set ce_type ""
        if {[llength $ce_net] != 0} {
            set ce_type [get_property TYPE [lindex $ce_net 0]]
        }
        if {[llength $ce_net] != 0 && $ce_type != "POWER"} {
            incr clock_enable
        }
    }
    puts $out [format "%-96s %10d %10d %10d %10d %10d" \
        $root [llength $ffs] $sync_reset $async_reset $clock_enable \
        $no_reset]
}

set roots [list \
    "design_1_i/raster_core_0" \
    "design_1_i/raster_core_0/inst/streaming_renderer" \
    "design_1_i/raster_core_0/inst/streaming_renderer/tmu_cluster"]

foreach root $roots {
    report_root $out $root
}

set cache_roots [lsort [get_property NAME [get_cells -quiet -hierarchical \
    -filter {ORIG_REF_NAME == mygpu_texture_cache || REF_NAME == mygpu_texture_cache}]]]
foreach root $cache_roots {
    report_root $out $root
}

close $out
puts "Reset hierarchy report: $output_path"
exit 0
