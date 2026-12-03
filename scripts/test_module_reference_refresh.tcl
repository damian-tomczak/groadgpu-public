# Exercise the real Vivado IP-flow object API, without output products or runs.
set script_dir [file dirname [file normalize [info script]]]
set repo_dir [file normalize [file join $script_dir ..]]
source [file join $script_dir bd_module_reference.tcl]

proc forbid_physical_stage {command operation} {
    error "This regression must not execute a physical build: $command"
}
foreach command {generate_target launch_runs synth_design opt_design place_design route_design write_bitstream} {
    trace add execution $command enter forbid_physical_stage
}

proc write_fixture {width} {
    set channel [open refresh_fixture.v w]
    puts $channel "module refresh_fixture(input wire \[[expr {$width-1}]:0\] d, output wire \[[expr {$width-1}]:0\] q); assign q=d; endmodule"
    close $channel
}

create_project -in_memory module_refresh_test -part xcku5p-ffvb676-2-i
set_param general.maxThreads 2
set_property source_mgmt_mode All [current_project]
write_fixture 8
add_files -norecurse [list [file join $repo_dir rtl mygpu_axi_recovery_bridge.v] \
    [file join $repo_dir rtl mygpu_axi_debug_monitor.v] [file normalize refresh_fixture.v]]
update_compile_order -fileset sources_1
create_bd_design refresh_test
set bridge [create_bd_cell -type module -reference mygpu_axi_recovery_bridge recovery_bridge_0]
set mon0 [create_bd_cell -type module -reference mygpu_axi_debug_monitor xdma_axi_monitor_0]
set mon1 [create_bd_cell -type module -reference mygpu_axi_debug_monitor ddr_axi_monitor_0]
set fixture [create_bd_cell -type module -reference refresh_fixture fixture_0]

# Demonstrate the failure mode that a mock treating all objects as names missed.
set wrong_code [catch {update_module_reference $bridge} wrong_message]
puts "BD-cell argument control: code=$wrong_code message='$wrong_message'"

foreach name {recovery_bridge_0 xdma_axi_monitor_0 ddr_axi_monitor_0 fixture_0} {
    # Refresh can replace BD objects, so reacquire them for every operation,
    # just as the production loop does.
    refresh_bd_module_reference [get_bd_cells $name]
}
# No-change refresh is allowed and must not be treated as an API failure.
refresh_bd_module_reference [get_bd_cells recovery_bridge_0]

set original_time [file mtime refresh_fixture.v]
write_fixture 16
file mtime refresh_fixture.v [expr {$original_time + 2}]
update_compile_order -fileset sources_1
refresh_bd_module_reference [get_bd_cells fixture_0]
foreach port {d q} {
    set pin [get_bd_pins fixture_0/$port]
    if {[get_property LEFT $pin] != 15 || [get_property RIGHT $pin] != 0} {
        error "Refreshed fixture port $port did not acquire its edited 16-bit width"
    }
}
puts "EDIT VERIFIED: fixture ports changed from 8 to 16 bits"
close_project
puts "PASS: real Vivado module-reference refresh; correct IP objects and edited source; no physical build"
