# Validate production RTL as a module reference, without output products or runs.
# AXI VIP provides address-space endpoints only; this is not a DMA simulation.
set script_dir [file dirname [file normalize [info script]]]
set repo_dir [file normalize [file join $script_dir ..]]
create_project -in_memory recovery_bridge_bd_test -part xcku5p-ffvb676-2-i
set_param general.maxThreads 2
set_property source_mgmt_mode All [current_project]
add_files -norecurse [file join $repo_dir rtl mygpu_axi_recovery_bridge.v]
update_compile_order -fileset sources_1
create_bd_design recovery_bridge_bd_test

set bridge [create_bd_cell -type module -reference mygpu_axi_recovery_bridge recovery_bridge]
set master [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_vip:* upstream_master]
set memory [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_vip:* downstream_memory]
foreach {cell mode} [list $master MASTER $memory SLAVE] {
    set_property -dict [list CONFIG.INTERFACE_MODE $mode \
        CONFIG.PROTOCOL AXI4 CONFIG.DATA_WIDTH 128 CONFIG.ADDR_WIDTH 64 \
        CONFIG.ID_WIDTH 4 CONFIG.HAS_REGION 0] $cell
}
set_property CONFIG.SLAVE_SEG_TYPE MEM $memory

set clk [create_bd_port -dir I -type clk -freq_hz 400000000 gpu_clk]
set resetn [create_bd_port -dir I -type rst base_resetn]
set_property CONFIG.POLARITY ACTIVE_LOW $resetn
set_property CONFIG.ASSOCIATED_RESET base_resetn $clk
set isolate [create_bd_port -dir I isolate]
connect_bd_net $clk [get_bd_pins $bridge/clk] \
    [get_bd_pins $master/aclk] [get_bd_pins $memory/aclk]
connect_bd_net $resetn [get_bd_pins $bridge/resetn] \
    [get_bd_pins $master/aresetn] [get_bd_pins $memory/aresetn]
connect_bd_net $isolate [get_bd_pins $bridge/isolate]
connect_bd_intf_net [get_bd_intf_pins $master/M_AXI] [get_bd_intf_pins $bridge/S_AXI]
connect_bd_intf_net [get_bd_intf_pins $bridge/M_AXI] [get_bd_intf_pins $memory/S_AXI]

foreach interface {S_AXI M_AXI} {
    set pin [get_bd_intf_pins $bridge/$interface]
    foreach {property expected} {
        NUM_READ_OUTSTANDING 32 NUM_WRITE_OUTSTANDING 32
        NUM_READ_THREADS 16 NUM_WRITE_THREADS 16
        DATA_WIDTH 128 ADDR_WIDTH 64 ID_WIDTH 4
    } {
        set actual [get_property CONFIG.$property $pin]
        if {$actual != $expected} {
            error "$pin CONFIG.$property=$actual, expected $expected"
        }
    }
}

set master_space [get_bd_addr_spaces -of_objects [get_bd_intf_pins $master/M_AXI]]
set memory_segment [get_bd_addr_segs -of_objects [get_bd_intf_pins $memory/S_AXI]]
set bridge_segment [get_bd_addr_segs -of_objects [get_bd_intf_pins $bridge/S_AXI]]
set bridge_space [get_bd_addr_spaces -of_objects [get_bd_intf_pins $bridge/M_AXI]]
foreach endpoint [list $master_space $memory_segment $bridge_segment $bridge_space] {
    if {[llength $endpoint] != 1} {
        error "expected exactly one address object, got '$endpoint'"
    }
}
# Module references expose independent S_AXI and M_AXI address views. Both
# ranges must match because recovery hardware forwards the address unchanged.
create_bd_addr_seg -range 2G -offset 0x80000000 \
    $master_space $bridge_segment SEG_gpu_recovery
create_bd_addr_seg -range 2G -offset 0x80000000 \
    $bridge_space $memory_segment SEG_recovery_ddr
validate_bd_design
foreach {space segment} [list $master_space SEG_gpu_recovery $bridge_space SEG_recovery_ddr] {
    set assigned [get_bd_addr_segs $space/$segment]
    if {[get_property OFFSET $assigned] != 0x80000000 ||
        [get_property RANGE $assigned] != 0x80000000} {
        error "GPU DDR mapping was not retained at 0x80000000 for 2 GiB"
    }
    puts "ADDRESS VERIFIED: $assigned at 0x80000000, range 2 GiB"
}
set clock_pin [get_bd_pins $bridge/clk]
if {[get_property CONFIG.ASSOCIATED_BUSIF $clock_pin] ne "S_AXI:M_AXI" ||
    [get_property CONFIG.FREQ_HZ $clock_pin] != 400000000} {
    error "recovery bridge AXI interfaces did not acquire the GPU clock"
}
close_project
puts "PASS: recovery bridge metadata and 2 GiB address path"
