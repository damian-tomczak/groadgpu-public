if {$argc != 1} {
    error "usage: check_cdc_checkpoint.tcl <raster-core-checkpoint>"
}

set script_dir [file dirname [file normalize [info script]]]
set repo_dir [file normalize [file join $script_dir ..]]
set checkpoint [file normalize [lindex $argv 0]]

if {![file exists $checkpoint]} {
    error "raster core checkpoint not found: $checkpoint"
}

open_checkpoint $checkpoint
read_xdc [file join $repo_dir constraints mygpu_control_cdc.xdc]
read_xdc [file join $repo_dir constraints mygpu_tmu_cdc.xdc]
source [file join $script_dir validate_control_cdc.tcl]
puts "CDC CHECKPOINT: all transactional crossings verified"
exit
