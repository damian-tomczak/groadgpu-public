# Content checks for repository RTL module-reference synthesis checkpoints.
proc file_sha256 {path} {
    if {![file exists $path]} {
        error "Cannot hash missing build dependency: $path"
    }
    if {[catch {exec sha256sum -- $path} output]} {
        error "Could not hash build dependency $path: $output"
    }
    return [lindex $output 0]
}

proc source_content_manifest {source_files salt} {
    set entries [list "salt=$salt"]
    foreach source_file [lsort -dictionary $source_files] {
        set normalized [file normalize $source_file]
        lappend entries "$normalized=[file_sha256 $normalized]"
    }
    return [join $entries "\n"]
}

proc read_content_manifest {path} {
    if {![file exists $path]} {
        return ""
    }
    set channel [open $path r]
    set contents [read $channel]
    close $channel
    return [string trimright $contents "\r\n"]
}

proc write_content_manifest {path contents} {
    set temporary "${path}.tmp"
    set channel [open $temporary w]
    puts -nonewline $channel $contents
    close $channel
    file rename -force $temporary $path
}

# Run only from a user-requested physical build. Unit tests replace the Vivado
# commands; sourcing this helper alone never launches synthesis.
proc ensure_content_ooc {run_name dcp_name source_files salt force jobs} {
    set runs [get_runs -quiet $run_name]
    if {[llength $runs] != 1} {
        error "Required RTL OOC run missing or ambiguous: $run_name"
    }
    set run [lindex $runs 0]
    set directory [get_property DIRECTORY $run]
    set dcp [file join $directory $dcp_name]
    set manifest_file [file join $directory .groad_ooc_sources.sha256]
    set before [source_content_manifest $source_files $salt]
    set progress [get_property PROGRESS $run]
    set status [get_property STATUS $run]
    set rebuild [expr {$force || ![file exists $dcp] ||
        $progress ne "100%" || $status ne "synth_design Complete!" ||
        [read_content_manifest $manifest_file] ne $before}]

    if {$rebuild} {
        puts "Rebuilding RTL OOC run: $run_name (forced=$force; source content/checkpoint validity)"
        # Remove the proof before any fallible tool operation. An interrupted
        # or failed run cannot leave a manifest certifying its previous DCP.
        file delete -force $manifest_file
        reset_run $run_name
        launch_runs $run_name -jobs $jobs
        wait_on_run $run_name
        set progress [get_property PROGRESS $run]
        set status [get_property STATUS $run]
        if {$progress ne "100%" || $status ne "synth_design Complete!"} {
            error "RTL OOC synthesis failed: $run_name status=$status ($progress)"
        }
        if {![file exists $dcp]} {
            error "RTL OOC synthesis completed without producing $dcp"
        }
        set after [source_content_manifest $source_files $salt]
        if {$after ne $before} {
            error "RTL sources changed during OOC synthesis: $run_name; rerun the build"
        }
        write_content_manifest $manifest_file $after
    } else {
        puts "Skipping RTL OOC run: $run_name; source content matches the existing DCP manifest"
    }
    if {[read_content_manifest $manifest_file] ne [source_content_manifest $source_files $salt]} {
        error "RTL OOC DCP content manifest is stale after build: $dcp"
    }
    return $rebuild
}
