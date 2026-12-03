# Small real-IP BD regression, deliberately without generate_target or any run.
set script_dir [file dirname [file normalize [info script]]]
source [file join $script_dir gpu_reset_config.tcl]

proc expect_reset_polarity_rejection {label cells} {
    if {![catch {require_gpu_reset_polarity $cells} message]} {
        error "FAIL: reset polarity guard accepted $label"
    }
    puts "EXPECTED REJECTION ($label): $message"
}

create_project -in_memory reset_polarity_test -part xcku5p-ffvb676-2-i
set_param general.maxThreads 2
create_bd_design reset_polarity_test

set base_reset [create_bd_port -dir I -type rst base_resetn]
set_property CONFIG.POLARITY ACTIVE_LOW $base_reset
set recovery_reset [create_bd_port -dir I -type rst recovery_reset_hold]
set_property CONFIG.POLARITY ACTIVE_HIGH $recovery_reset
set gpu_clk [create_bd_port -dir I -type clk -freq_hz 400000000 gpu_clk]
set tmu_clk [create_bd_port -dir I -type clk -freq_hz 480000000 tmu_clk]
set_property CONFIG.ASSOCIATED_RESET base_resetn $gpu_clk
set_property CONFIG.ASSOCIATED_RESET base_resetn $tmu_clk

set zero [create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant:* zero]
set one [create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant:* one]
set_property CONFIG.CONST_VAL 0 $zero
set_property CONFIG.CONST_VAL 1 $one

set cells {}
foreach domain {gpu tmu} {
    set fabric [create_gpu_reset_generator ${domain}_reset_sync]
    set core [create_gpu_reset_generator ${domain}_core_reset_sync]
    lappend cells $fabric $core
    connect_bd_net [get_bd_ports ${domain}_clk] \
        [get_bd_pins $fabric/slowest_sync_clk] \
        [get_bd_pins $core/slowest_sync_clk]
    connect_bd_net $base_reset [get_bd_pins $fabric/ext_reset_in]
    connect_bd_net [get_bd_pins $fabric/peripheral_aresetn] \
        [get_bd_pins $core/ext_reset_in]
    connect_bd_net $recovery_reset [get_bd_pins $core/aux_reset_in]
    connect_bd_net [get_bd_pins $zero/dout] \
        [get_bd_pins $fabric/aux_reset_in] \
        [get_bd_pins $fabric/mb_debug_sys_rst] \
        [get_bd_pins $core/mb_debug_sys_rst]
    connect_bd_net [get_bd_pins $one/dout] \
        [get_bd_pins $fabric/dcm_locked] \
        [get_bd_pins $core/dcm_locked]
    foreach cell [list $fabric $core] {
        puts "BEFORE PROPAGATION: $cell C_EXT_RESET_HIGH=[get_property CONFIG.C_EXT_RESET_HIGH $cell]"
    }
}

validate_bd_design
require_gpu_reset_polarity $cells
puts "PASS: four reset generators infer active-low external resets"

# External polarity is inferred rather than forced by the helper. A wrong
# source must propagate through and be rejected before implementation.
set_property CONFIG.POLARITY ACTIVE_HIGH $base_reset
validate_bd_design
expect_reset_polarity_rejection "active-high external reset source" $cells
set_property CONFIG.POLARITY ACTIVE_LOW $base_reset
validate_bd_design
require_gpu_reset_polarity $cells

# AUX is intentionally user-configurable, so check that an accidental override
# cannot change recovery into a permanently asserted or inverted reset.
set core [get_bd_cells gpu_core_reset_sync]
set_property CONFIG.C_AUX_RESET_HIGH 0 $core
expect_reset_polarity_rejection "active-low auxiliary reset override" $cells
set_property CONFIG.C_AUX_RESET_HIGH 1 $core
validate_bd_design
require_gpu_reset_polarity $cells

close_project
puts "PASS: reset polarity propagation and negative checks"
