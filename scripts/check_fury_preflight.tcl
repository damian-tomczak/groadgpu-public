if {$argc != 2} {
    error "usage: check_fury_preflight.tcl <placed.dcp> <output_dir>"
}

set checkpoint [file normalize [lindex $argv 0]]
set output_dir [file normalize [lindex $argv 1]]
set script_dir [file dirname [file normalize [info script]]]
set core_tcl [file join $script_dir fury_preflight_core.tcl]

if {![file exists $checkpoint]} {
    error "placed checkpoint not found: $checkpoint"
}
if {![file exists $core_tcl]} {
    error "missing Fury preflight core: $core_tcl"
}

source $core_tcl
open_checkpoint $checkpoint
if {[catch {set preflight_ok [::fury_preflight::run $output_dir]} message]} {
    close_design
    puts stderr "Fury preflight could not run: $message"
    exit 2
}
close_design

if {!$preflight_ok} {
    exit 1
}
exit 0
