if {[llength $argv] < 1 || [llength $argv] > 2} {
    puts stderr "usage: report_routing_placement.tcl routed.dcp ?report.txt?"
    exit 2
}

set dcp_file [file normalize [lindex $argv 0]]
set report_file ""
if {[llength $argv] == 2} {
    set report_file [file normalize [lindex $argv 1]]
}

open_checkpoint $dcp_file

set lines {}

proc emit {text} {
    global lines
    lappend lines $text
    puts $text
}

proc summarize_locs {label pattern ref_pattern} {
    set cells [get_cells -quiet -hier -filter \
        "NAME =~ $pattern && REF_NAME =~ $ref_pattern && LOC != \"\""]
    set locs {}
    foreach cell $cells {
        lappend locs [get_property LOC $cell]
    }
    set locs [lsort -dictionary -unique $locs]
    emit [format "%s count=%d locs=%s" $label [llength $cells] \
        [join $locs {,}]]
}

proc summarize_xy {label pattern ref_pattern} {
    set cells [get_cells -quiet -hier -filter \
        "NAME =~ $pattern && REF_NAME =~ $ref_pattern && LOC != \"\""]
    set min_x 1000000
    set max_x -1
    set min_y 1000000
    set max_y -1
    set matched 0
    foreach cell $cells {
        set loc [get_property LOC $cell]
        if {[regexp {_X([0-9]+)Y([0-9]+)$} $loc unused x y]} {
            if {$x < $min_x} { set min_x $x }
            if {$x > $max_x} { set max_x $x }
            if {$y < $min_y} { set min_y $y }
            if {$y > $max_y} { set max_y $y }
            incr matched
        }
    }
    if {$matched == 0} {
        emit [format "%s count=0" $label]
    } else {
        emit [format "%s count=%d X=%d..%d Y=%d..%d" $label \
            $matched $min_x $max_x $min_y $max_y]
    }
}

proc summarize_site_prefix {label pattern prefix} {
    set cells [get_cells -quiet -hier -filter \
        "NAME =~ $pattern && LOC =~ ${prefix}_X*Y*"]
    set min_x 1000000
    set max_x -1
    set min_y 1000000
    set max_y -1
    set matched 0
    foreach cell $cells {
        set loc [get_property LOC $cell]
        if {[regexp {_X([0-9]+)Y([0-9]+)$} $loc unused x y]} {
            if {$x < $min_x} { set min_x $x }
            if {$x > $max_x} { set max_x $x }
            if {$y < $min_y} { set min_y $y }
            if {$y > $max_y} { set max_y $y }
            incr matched
        }
    }
    if {$matched == 0} {
        emit [format "%s count=0" $label]
    } else {
        emit [format "%s count=%d X=%d..%d Y=%d..%d" $label \
            $matched $min_x $max_x $min_y $max_y]
    }
}

emit "DCP: $dcp_file"
emit ""

foreach block {
    design_1_i/raster_core_0/*
    design_1_i/raster_core_0/inst/streaming_renderer/backend_lane0/*
    design_1_i/raster_core_0/inst/streaming_renderer/backend_lane1/*
    design_1_i/raster_core_0/inst/streaming_renderer/backend_lane2/*
    design_1_i/raster_core_0/inst/streaming_renderer/backend_lane3/*
    design_1_i/ddr4_0/*
    design_1_i/xdma_0/*
} {
    emit "BLOCK $block"
    summarize_site_prefix "  SLICE" $block "SLICE"
    summarize_xy "  DSP" $block "DSP48E2"
    summarize_xy "  BRAM36" $block "RAMB36E2"
    summarize_xy "  BRAM18" $block "RAMB18E2"
    summarize_xy "  URAM" $block "URAM288"
}

emit ""
set raster_urams [get_cells -quiet -hier -filter \
    {NAME =~ design_1_i/raster_core_0/* && REF_NAME == URAM288 && LOC != ""}]
foreach cell [lsort -dictionary $raster_urams] {
    emit [format "raster URAM %-100s %s" $cell [get_property LOC $cell]]
}

emit ""
foreach lane {0 1 2 3} {
    set base "design_1_i/raster_core_0/inst/streaming_renderer/backend_lane${lane}"
    summarize_locs "lane${lane} L1 data URAM" \
        "${base}/texture_l1/texture_cache/l1_store/cache_data*" "URAM288"
    summarize_locs "lane${lane} L1 metadata BRAM" \
        "${base}/texture_l1/texture_cache/l1_store/metadata_way*" "RAMB*E2"
}

if {$report_file ne ""} {
    set fd [open $report_file w]
    puts $fd [join $lines "\n"]
    close $fd
    puts "Report written: $report_file"
}

close_design
