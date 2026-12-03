set script_dir [file dirname [file normalize [info script]]]
if {[info exists ::env(FURY_PREFLIGHT_CORE_TCL)] &&
    $::env(FURY_PREFLIGHT_CORE_TCL) ne ""} {
    set core_tcl [file normalize $::env(FURY_PREFLIGHT_CORE_TCL)]
} else {
    set core_tcl [file join $script_dir fury_preflight_core.tcl]
}
if {![file exists $core_tcl]} {
    error "missing Fury preflight core: $core_tcl"
}
source $core_tcl

if {[info exists ::env(FURY_PREFLIGHT_REPORT_DIR)] &&
    $::env(FURY_PREFLIGHT_REPORT_DIR) ne ""} {
    set report_dir [file normalize $::env(FURY_PREFLIGHT_REPORT_DIR)]
} else {
    set report_dir [file normalize [file join [pwd] fury_preflight]]
}

if {[catch {set preflight_ok [::fury_preflight::run $report_dir]} message]} {
    error "Fury pre-route preflight could not run: $message"
}
if {!$preflight_ok} {
    error "Fury pre-route preflight rejected this placement; routing was not started"
}
