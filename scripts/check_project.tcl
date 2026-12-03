set project_name ku5p_xdma_ddr4_linux
set part_name xcku5p-ffvb676-2-i
set script_dir [file dirname [file normalize [info script]]]
set repo_dir [file normalize [file join $script_dir ..]]
set resource_limits_tcl [file join $script_dir vivado_resource_limits.tcl]
source $resource_limits_tcl

if {[llength $argv] > 0} {
    set project_dir [file normalize [lindex $argv 0]]
} else {
    set project_dir [file normalize [file join $repo_dir build vivado $project_name]]
}

open_project [file join $project_dir $project_name.xpr]
update_compile_order -fileset sources_1

reset_run synth_1
foreach synth_run [get_runs -quiet -filter {IS_SYNTHESIS == 1}] {
    set_property STEPS.SYNTH_DESIGN.TCL.PRE $resource_limits_tcl $synth_run
}
launch_runs synth_1 -jobs 1
wait_on_run synth_1

set synth_status [get_property STATUS [get_runs synth_1]]
set synth_progress [get_property PROGRESS [get_runs synth_1]]
puts "synth_1 status: $synth_status ($synth_progress)"

if {$synth_progress ne "100%"} {
    error "CHECK FAILED: synth_1 did not complete"
}

puts "CHECK PASSED: synth_1 completed with project constraints loaded."
close_project
