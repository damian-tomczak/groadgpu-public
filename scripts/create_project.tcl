set project_name ku5p_xdma_ddr4_linux
set part_name xcku5p-ffvb676-2-i
set gpu_clock_mhz 125.000
set tmu_clock_mhz 150.000
set raster_architecture standard
set corruption_diagnostics 0

set script_dir [file dirname [file normalize [info script]]]
set repo_dir [file normalize [file join $script_dir ..]]
source [file join $script_dir gpu_reset_config.tcl]
set topology_version_path [file join $script_dir project_topology.version]
set topology_version_fd [open $topology_version_path r]
set topology_version [string trim [read $topology_version_fd]]
close $topology_version_fd

if {[llength $argv] > 0} {
    set project_dir [file normalize [lindex $argv 0]]
} else {
    set project_dir [file normalize [file join $repo_dir build vivado $project_name]]
}
if {[llength $argv] > 1} {
    set gpu_clock_mhz [format "%.3f" [lindex $argv 1]]
}
if {[llength $argv] > 2} {
    set tmu_clock_mhz [format "%.3f" [lindex $argv 2]]
}
if {[llength $argv] > 3} {
    set raster_architecture [lindex $argv 3]
}
if {[llength $argv] > 4} {
    set corruption_diagnostics [lindex $argv 4]
}
if {$raster_architecture ni {standard fury}} {
    error "raster architecture must be standard or fury"
}
if {$gpu_clock_mhz <= 0.0 || $tmu_clock_mhz <= 0.0} {
    error "GPU and TMU clock frequencies must be positive"
}
set gpu_clock_hz [expr {int(round($gpu_clock_mhz * 1000000.0))}]
set tmu_clock_hz [expr {int(round($tmu_clock_mhz * 1000000.0))}]
if {$corruption_diagnostics ni {0 1}} {
    error "corruption diagnostics must be 0 or 1"
}
if {$corruption_diagnostics && ($raster_architecture ne "fury" ||
    $gpu_clock_hz != 100000000 || $tmu_clock_hz != 120000000)} {
    error "Corruption diagnostics require the Fury debug 100/120 MHz profile."
}
set clock_profile "gpu_mhz=${gpu_clock_mhz};tmu_mhz=${tmu_clock_mhz};architecture=${raster_architecture};corruption_debug=${corruption_diagnostics}"

proc log_step {message} {
    puts "\n=== $message ==="
}

proc try_set_config {cell key value} {
    set prop CONFIG.$key
    if {[catch {set_property $prop $value $cell} msg]} {
        puts "WARN: could not set $cell $prop = $value: $msg"
        return 0
    }
    puts "SET: $cell $prop = $value"
    return 1
}

proc set_required_config {cell key value} {
    set prop CONFIG.$key
    if {[catch {set_property $prop $value $cell} msg]} {
        error "could not set required $cell $prop = $value: $msg"
    }

    set actual [get_property $prop $cell]
    if {$actual ne $value} {
        error "required $cell $prop = $value, but Vivado selected $actual"
    }
    puts "SET REQUIRED: $cell $prop = $value"
}

proc try_cmd {label body} {
    puts "DO: $label"
    if {[catch {uplevel 1 $body} msg]} {
        puts "WARN: $label failed: $msg"
        return 0
    }
    return 1
}

proc require_same_bd_net {label pin_a pin_b} {
    set net_a [get_bd_nets -quiet -of_objects $pin_a]
    set net_b [get_bd_nets -quiet -of_objects $pin_b]

    if {[llength $net_a] != 1 || [llength $net_b] != 1 ||
        [lindex $net_a 0] ne [lindex $net_b 0]} {
        error "$label: expected $pin_a and $pin_b on one net, got '$net_a' and '$net_b'"
    }

    puts "NET REQUIRED: $label -> [lindex $net_a 0]"
}

proc list_delta {before after} {
    set delta {}
    foreach obj $after {
        if {[lsearch -exact $before $obj] < 0} {
            lappend delta $obj
        }
    }
    return $delta
}

proc make_intf_external_named {pin new_name} {
    set before [get_bd_intf_ports -quiet]
    make_bd_intf_pins_external $pin
    set delta [list_delta $before [get_bd_intf_ports -quiet]]
    if {[llength $delta] != 1} {
        puts "WARN: expected one new interface port for $pin, got $delta"
        return $delta
    }
    set obj [lindex $delta 0]
    if {[get_property NAME $obj] ne $new_name} {
        set_property name $new_name $obj
    }
    return [get_bd_intf_ports $new_name]
}

proc make_pin_external_named {pin new_name} {
    set before [get_bd_ports -quiet]
    make_bd_pins_external $pin
    set delta [list_delta $before [get_bd_ports -quiet]]
    if {[llength $delta] != 1} {
        puts "WARN: expected one new scalar port for $pin, got $delta"
        return $delta
    }
    set obj [lindex $delta 0]
    if {[get_property NAME $obj] ne $new_name} {
        set_property name $new_name $obj
    }
    return [get_bd_ports $new_name]
}

log_step "Create Vivado project"
file mkdir $project_dir
create_project $project_name $project_dir -part $part_name -force
source [file join $script_dir vivado_resource_limits.tcl]
set_property target_language Verilog [current_project]
set_property simulator_language Mixed [current_project]

set implementation_hooks [list \
    [file join $repo_dir scripts validate_control_cdc.tcl] \
    [file join $repo_dir scripts validate_tmu_cdc.tcl] \
    [file join $repo_dir scripts fury_preflight_core.tcl] \
    [file join $repo_dir scripts validate_fury_preflight.tcl]]
if {[llength [get_filesets -quiet utils_1]] == 0} {
    create_fileset -utils utils_1
}
add_files -fileset utils_1 -norecurse $implementation_hooks

set project_xdc_files [list \
    [file join $repo_dir constraints xdma_ddr4_vendor.xdc] \
    [file join $repo_dir constraints mygpu_control_cdc.xdc] \
    [file join $repo_dir constraints mygpu_tmu_cdc.xdc]]
add_files -fileset constrs_1 $project_xdc_files
foreach cdc_xdc_file [list \
    [file join $repo_dir constraints mygpu_control_cdc.xdc] \
    [file join $repo_dir constraints mygpu_tmu_cdc.xdc]] {
    set cdc_xdc_obj [get_files -quiet $cdc_xdc_file]
    set_property USED_IN_SYNTHESIS false $cdc_xdc_obj
    set_property USED_IN_IMPLEMENTATION true $cdc_xdc_obj
    set_property PROCESSING_ORDER LATE $cdc_xdc_obj
}
add_files -norecurse [list \
    [file join $repo_dir rtl mygpu_raster_core.v] \
    [file join $repo_dir rtl mygpu_vertex_lighting.v] \
    [file join $repo_dir rtl mygpu_vertex_lighting_alu.v] \
    [file join $repo_dir rtl mygpu_vertex_lighting_mmio.v] \
    [file join $repo_dir rtl mygpu_control_addr_decode.v] \
    [file join $repo_dir rtl mygpu_axi_control_slave.v] \
    [file join $repo_dir rtl mygpu_axi_control_cdc.v] \
    [file join $repo_dir rtl mygpu_control_read_engine.v] \
    [file join $repo_dir rtl mygpu_control_read_mux.v] \
    [file join $repo_dir rtl mygpu_control_regs.v] \
    [file join $repo_dir rtl mygpu_axi_r_skid_buffer.v] \
    [file join $repo_dir rtl mygpu_elastic_fifo2.v] \
    [file join $repo_dir rtl mygpu_tile_metadata_store.v] \
    [file join $repo_dir rtl mygpu_tile_bin_storage.v] \
    [file join $repo_dir rtl mygpu_tile_page_prefetch.v] \
    [file join $repo_dir rtl mygpu_texture_descriptor_cache.v] \
    [file join $repo_dir rtl mygpu_descriptor_observer.v] \
    [file join $repo_dir rtl mygpu_axi_aw_hold.v] \
    [file join $repo_dir rtl mygpu_framebuffer_clear.v] \
    [file join $repo_dir rtl mygpu_streaming_tile_backend_lane.v] \
    [file join $repo_dir rtl mygpu_sync_ram.v] \
    [file join $repo_dir rtl mygpu_sync_uram.v] \
    [file join $repo_dir rtl mygpu_streaming_tile_renderer.v] \
    [file join $repo_dir rtl mygpu_tile_coverage.v] \
    [file join $repo_dir rtl mygpu_async_fifo.v] \
    [file join $repo_dir rtl mygpu_texture_clock_bridge.v] \
    [file join $repo_dir rtl mygpu_raster_stall_counters.v] \
    [file join $repo_dir rtl mygpu_setup_cache_bank.v] \
    [file join $repo_dir rtl mygpu_setup_cache.v] \
    [file join $repo_dir rtl mygpu_tile_store_bram.v] \
    [file join $repo_dir rtl mygpu_pixel_write_probe.v] \
    [file join $repo_dir rtl mygpu_dsp_mul_pipeline.v] \
    [file join $repo_dir rtl mygpu_abs_pair_pipeline.v] \
    [file join $repo_dir rtl mygpu_fixed_round_pipeline.v] \
    [file join $repo_dir rtl mygpu_perspective_math_pipeline.v] \
    [file join $repo_dir rtl mygpu_plane_start_evaluator.v] \
    [file join $repo_dir rtl mygpu_perspective_pipeline.v] \
    [file join $repo_dir rtl mygpu_signed_divider.v] \
    [file join $repo_dir rtl mygpu_vertex_quotient_fraction.v] \
    [file join $repo_dir rtl mygpu_vertex_quotient_lane.v] \
    [file join $repo_dir rtl mygpu_vertex_transform_stream.v] \
    [file join $repo_dir rtl mygpu_vertex_transform_compact_stream.v] \
    [file join $repo_dir rtl mygpu_vertex_transform.v] \
    [file join $repo_dir rtl mygpu_viewport_transform.v] \
    [file join $repo_dir rtl mygpu_homogeneous_clipper.v] \
    [file join $repo_dir rtl mygpu_primitive_assembler.v] \
    [file join $repo_dir rtl mygpu_geometry_frontend.v] \
    [file join $repo_dir rtl mygpu_geometry_trace_writer.v] \
    [file join $repo_dir rtl mygpu_vram_present_blit.v] \
    [file join $repo_dir rtl mygpu_fragment_pipeline.v] \
    [file join $repo_dir rtl mygpu_tile_raster_lane.v] \
    [file join $repo_dir rtl mygpu_shared_tmu_cluster.v] \
    [file join $repo_dir rtl mygpu_color_lerp_pipeline.v] \
    [file join $repo_dir rtl mygpu_texture_nearest_frontend.v] \
    [file join $repo_dir rtl mygpu_texture_l1_store.v] \
    [file join $repo_dir rtl mygpu_palette_ram.v] \
    [file join $repo_dir rtl mygpu_fury_mip_offset_rom.v] \
    [file join $repo_dir rtl mygpu_fury_lod_input_pipeline.v] \
    [file join $repo_dir rtl mygpu_fury_lod_pipeline.v] \
    [file join $repo_dir rtl mygpu_fury_texture_address_pipeline.v] \
    [file join $repo_dir rtl mygpu_fury_bilinear_stream.v] \
    [file join $repo_dir rtl mygpu_fury_texture_unit.v] \
    [file join $repo_dir rtl mygpu_texture_cache.v] \
    [file join $repo_dir rtl mygpu_texture_read_arbiter.v] \
    [file join $repo_dir rtl mygpu_attribute_setup.v] \
    [file join $repo_dir rtl mygpu_attribute_plane_worker.v] \
    [file join $repo_dir rtl mygpu_varying_setup.v] \
    [file join $repo_dir rtl mygpu_framebuffer_writer.v] \
    [file join $repo_dir rtl mygpu_triangle_setup.v] \
    [file join $repo_dir rtl mygpu_axi_debug_monitor.v] \
    [file join $repo_dir rtl mygpu_axi_recovery_bridge.v] \
    [file join $repo_dir rtl mygpu_recovery_controller.v] \
    [file join $repo_dir rtl axi_lite_status_regs.v]]
set fury_mip_init_files [list \
    [file join $repo_dir rtl mygpu_fury_mip_offset_low.mem] \
    [file join $repo_dir rtl mygpu_fury_mip_offset_high.mem]]
add_files -norecurse $fury_mip_init_files
foreach fury_mip_init_file $fury_mip_init_files {
    set_property FILE_TYPE {Memory Initialization Files} \
        [get_files -quiet $fury_mip_init_file]
}
update_compile_order -fileset sources_1

log_step "Create block design"
create_bd_design design_1

set xdma [create_bd_cell -type ip -vlnv xilinx.com:ip:xdma:* xdma_0]
try_set_config $xdma en_dma_and_bridge false
try_set_config $xdma functional_mode DMA
try_set_config $xdma en_axi_slave_if false
try_set_config $xdma axi_addr_width 64
try_set_config $xdma axibar_num 1
try_set_config $xdma axibar_0 0x0000000000000000
try_set_config $xdma axibar_highaddr_0 0x7FFFFFFFFFFFFFFF
try_set_config $xdma axibar2pciebar_0 0x0000000000000000
try_set_config $xdma pl_link_cap_max_link_width X4
try_set_config $xdma pl_link_cap_max_link_speed 8.0_GT/s
try_set_config $xdma ref_clk_freq 100_MHz
try_set_config $xdma axisten_freq 250
try_set_config $xdma axi_data_width 128_bit
try_set_config $xdma xdma_rnum_chnl 4
try_set_config $xdma xdma_wnum_chnl 4
try_set_config $xdma xdma_axi_intf_mm AXI_Memory_Mapped
try_set_config $xdma sys_reset_polarity ACTIVE_LOW
try_set_config $xdma cfg_mgmt_if false
set_required_config $xdma axilite_master_en true
set_required_config $xdma axilite_master_scale Kilobytes
set_required_config $xdma axilite_master_size 128
try_set_config $xdma axil_master_64bit_en false
try_set_config $xdma axil_master_prefetchable false
try_set_config $xdma pciebar2axibar_axil_master 0x00000000

# Keep the user AXI-Lite aperture and XDMA's internal configuration registers
# in separate BARs. The XDMA driver cannot probe if BARLITE_INT_PF0 points at
# BAR1 while BAR1 is disabled. Set scale before size because Vivado validates
# the allowed size against the current scale.
set_required_config $xdma pf0_bar0_enabled true
set_required_config $xdma pf0_bar0_scale Kilobytes
set_required_config $xdma pf0_bar0_size 128
set_required_config $xdma pf0_bar1_enabled true
set_required_config $xdma pf0_bar1_scale Kilobytes
set_required_config $xdma pf0_bar1_size 64

set ddr4 [create_bd_cell -type ip -vlnv xilinx.com:ip:ddr4:* ddr4_0]
try_set_config $ddr4 C0.DDR4_TimePeriod 750
try_set_config $ddr4 C0.DDR4_InputClockPeriod 10000
try_set_config $ddr4 C0.DDR4_MemoryPart MT40A512M16LY-075
try_set_config $ddr4 C0.DDR4_DataWidth 32
try_set_config $ddr4 C0.DDR4_AxiDataWidth 128
try_set_config $ddr4 C0.DDR4_AxiSelection true
try_set_config $ddr4 System_Clock Differential
try_set_config $ddr4 Reference_Clock Differential

set refbuf [create_bd_cell -type ip -vlnv xilinx.com:ip:util_ds_buf:* pcie_refclk_buf]
try_set_config $refbuf C_BUF_TYPE IBUFDSGTE

set reset_inv [create_bd_cell -type ip -vlnv xilinx.com:ip:util_vector_logic:* ddr4_reset_inv]
try_set_config $reset_inv C_OPERATION not
try_set_config $reset_inv C_SIZE 1

set irq_zero [create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant:* irq_zero]
try_set_config $irq_zero CONST_WIDTH 1
try_set_config $irq_zero CONST_VAL 0

set gpu_clk_wiz [create_bd_cell -type ip -vlnv xilinx.com:ip:clk_wiz:* gpu_clk_wiz]
try_set_config $gpu_clk_wiz PRIM_IN_FREQ 250.000
try_set_config $gpu_clk_wiz PRIM_SOURCE No_buffer
set_required_config $gpu_clk_wiz CLKOUT1_REQUESTED_OUT_FREQ $gpu_clock_mhz
try_set_config $gpu_clk_wiz CLKOUT1_REQUESTED_PHASE 0.000
set_required_config $gpu_clk_wiz NUM_OUT_CLKS 1
try_set_config $gpu_clk_wiz USE_LOCKED true
try_set_config $gpu_clk_wiz USE_RESET true
try_set_config $gpu_clk_wiz RESET_TYPE ACTIVE_HIGH

# Use a separate MMCM for the TMU. Both 400 MHz and 480 MHz can therefore be
# generated exactly from XDMA's 250 MHz clock without coupling their VCO/output
# divider choices.
set tmu_clk_wiz [create_bd_cell -type ip -vlnv xilinx.com:ip:clk_wiz:* tmu_clk_wiz]
try_set_config $tmu_clk_wiz PRIM_IN_FREQ 250.000
try_set_config $tmu_clk_wiz PRIM_SOURCE No_buffer
set_required_config $tmu_clk_wiz CLKOUT1_REQUESTED_OUT_FREQ $tmu_clock_mhz
try_set_config $tmu_clk_wiz CLKOUT1_REQUESTED_PHASE 0.000
set_required_config $tmu_clk_wiz NUM_OUT_CLKS 1
try_set_config $tmu_clk_wiz USE_LOCKED true
try_set_config $tmu_clk_wiz USE_RESET true
try_set_config $tmu_clk_wiz RESET_TYPE ACTIVE_HIGH

set clocks_locked_and [create_bd_cell -type ip -vlnv xilinx.com:ip:util_vector_logic:* clocks_locked_and]
try_set_config $clocks_locked_and C_OPERATION and
try_set_config $clocks_locked_and C_SIZE 1

set gpu_reset_inv [create_bd_cell -type ip -vlnv xilinx.com:ip:util_vector_logic:* gpu_reset_from_xdma]
try_set_config $gpu_reset_inv C_OPERATION not
try_set_config $gpu_reset_inv C_SIZE 1

set gpu_reset_sync [create_gpu_reset_generator gpu_reset_sync]
set tmu_reset_sync [create_gpu_reset_generator tmu_reset_sync]

# Soft recovery resets only the rendering domains. The DDR interconnect and
# recovery bridge retain the base GPU reset so accepted AXI traffic can drain.
set gpu_core_reset_sync [create_gpu_reset_generator gpu_core_reset_sync]
set tmu_core_reset_sync [create_gpu_reset_generator tmu_core_reset_sync]

# Keep the PCIe user BAR control plane physically separate from the DDR data
# plane. The raster core performs transactional CDC internally, so every BAR
# interconnect port remains in the stable XDMA 250 MHz domain.
set bar_control_intercon [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_interconnect:* bar_control_intercon]
set_required_config $bar_control_intercon NUM_SI 1
set_required_config $bar_control_intercon NUM_MI 2

set xdma_axi_monitor [create_bd_cell -type module -reference mygpu_axi_debug_monitor xdma_axi_monitor_0]
set ddr_axi_monitor [create_bd_cell -type module -reference mygpu_axi_debug_monitor ddr_axi_monitor_0]
set_required_config $xdma_axi_monitor ADDR_WIDTH 64
set_required_config $xdma_axi_monitor ID_WIDTH 4
set_required_config $ddr_axi_monitor ADDR_WIDTH 31
set_required_config $ddr_axi_monitor ID_WIDTH 5
set raster_core [create_bd_cell -type module -reference mygpu_raster_core raster_core_0]
set_required_config $raster_core GPU_CLOCK_HZ $gpu_clock_hz
set_required_config $raster_core TMU_CLOCK_HZ $tmu_clock_hz
set_required_config $raster_core FURY_PROFILE [expr {$raster_architecture eq "fury" ? 1 : 0}]
set_required_config $raster_core CORRUPTION_DIAGNOSTICS $corruption_diagnostics
set diag_regs [create_bd_cell -type module -reference axi_lite_status_regs diag_regs_0]
set recovery_bridge [create_bd_cell -type module -reference mygpu_axi_recovery_bridge recovery_bridge_0]
set_required_config $recovery_bridge ADDR_WIDTH 64
set_required_config $recovery_bridge DATA_WIDTH 128
set_required_config $recovery_bridge ID_WIDTH 4
set_required_config $recovery_bridge MAX_OUTSTANDING 32
foreach recovery_interface [list S_AXI M_AXI] {
    set recovery_pin [get_bd_intf_pins $recovery_bridge/$recovery_interface]
    foreach {key expected} {NUM_READ_OUTSTANDING 32 NUM_WRITE_OUTSTANDING 32
                           NUM_READ_THREADS 16 NUM_WRITE_THREADS 16} {
        if {[get_property CONFIG.$key $recovery_pin] ne $expected} {
            error "Recovery boundary $recovery_interface must declare $key=$expected in HDL"
        }
    }
}
# Module references expose independent S_AXI and M_AXI address views. Their
# native BRIDGES property is read-only and cannot be supplied by a bus parameter.
# Map both views at the identical DDR base below; RTL forwards addresses intact.

log_step "External interfaces and status pins"
set pcie_ref_if [make_intf_external_named [get_bd_intf_pins $refbuf/CLK_IN_D] diff_clock_rtl_0]

set pcie_mgt_if [make_intf_external_named [get_bd_intf_pins $xdma/pcie_mgt] pcie_7x_mgt_rtl_0]

set ddr_clk_if [make_intf_external_named [get_bd_intf_pins $ddr4/C0_SYS_CLK] DDR4_DIFF_CLK]

set ddr_mem_if [make_intf_external_named [get_bd_intf_pins $ddr4/C0_DDR4] ddr4_rtl_0]

set pcie_rst [make_pin_external_named [get_bd_pins $xdma/sys_rst_n] reset_rtl_0]
try_cmd "mark reset_rtl_0 active low" {
    set_property CONFIG.POLARITY ACTIVE_LOW [get_bd_ports reset_rtl_0]
}

set link_led [make_pin_external_named [get_bd_pins $xdma/user_lnk_up] user_lnk_up_0]

set calib_led [make_pin_external_named [get_bd_pins $ddr4/c0_init_calib_complete] c0_init_calib_complete_0]

set ddr_rst [create_bd_port -dir I -type rst ddr4_mig_resetn]
try_cmd "mark ddr4_mig_resetn active low" {
    set_property CONFIG.POLARITY ACTIVE_LOW [get_bd_ports ddr4_mig_resetn]
}

log_step "Clock, reset and AXI wiring"
connect_bd_net [get_bd_pins $refbuf/IBUF_OUT] [get_bd_pins $xdma/sys_clk_gt]
connect_bd_net [get_bd_pins $refbuf/IBUF_DS_ODIV2] [get_bd_pins $xdma/sys_clk]
connect_bd_net [get_bd_ports ddr4_mig_resetn] [get_bd_pins $reset_inv/Op1]
connect_bd_net [get_bd_pins $reset_inv/Res] [get_bd_pins $ddr4/sys_rst]
connect_bd_net [get_bd_pins $irq_zero/dout] [get_bd_pins $xdma/usr_irq_req]

connect_bd_net [get_bd_pins $xdma/axi_aclk] \
    [get_bd_pins $gpu_clk_wiz/clk_in1] \
    [get_bd_pins $tmu_clk_wiz/clk_in1] \
    [get_bd_pins $diag_regs/s_axi_aclk] \
    [get_bd_pins $raster_core/s_axi_aclk] \
    [get_bd_pins $xdma_axi_monitor/mon_clk]
connect_bd_net [get_bd_pins $ddr4/c0_ddr4_ui_clk] \
    [get_bd_pins $diag_regs/status_ddr_clk] \
    [get_bd_pins $ddr_axi_monitor/mon_clk]
connect_bd_net [get_bd_pins $xdma/axi_aresetn] \
    [get_bd_pins $diag_regs/s_axi_aresetn] \
    [get_bd_pins $diag_regs/status_xdma_aresetn] \
    [get_bd_pins $raster_core/s_axi_aresetn] \
    [get_bd_pins $gpu_reset_inv/Op1] \
    [get_bd_pins $gpu_reset_sync/ext_reset_in] \
    [get_bd_pins $xdma_axi_monitor/mon_resetn]
connect_bd_net [get_bd_pins $gpu_clk_wiz/clk_out1] \
    [get_bd_pins $gpu_reset_sync/slowest_sync_clk] \
    [get_bd_pins $gpu_core_reset_sync/slowest_sync_clk] \
    [get_bd_pins $recovery_bridge/clk] \
    [get_bd_pins $diag_regs/status_gpu_clk] \
    [get_bd_pins $raster_core/gpu_clk]
set tmu_clk_out [get_bd_pins -quiet $tmu_clk_wiz/clk_out1]
if {[llength $tmu_clk_out] != 1} {
    error "tmu_clk_wiz did not create the required ${tmu_clock_mhz} MHz output"
}
connect_bd_net $tmu_clk_out \
    [get_bd_pins $tmu_reset_sync/slowest_sync_clk] \
    [get_bd_pins $tmu_core_reset_sync/slowest_sync_clk] \
    [get_bd_pins $diag_regs/status_tmu_clk] \
    [get_bd_pins $raster_core/tmu_clk]
connect_bd_net [get_bd_pins $gpu_reset_sync/peripheral_aresetn] \
    [get_bd_pins $recovery_bridge/resetn] \
    [get_bd_pins $gpu_core_reset_sync/ext_reset_in]
connect_bd_net [get_bd_pins $tmu_reset_sync/peripheral_aresetn] \
    [get_bd_pins $tmu_core_reset_sync/ext_reset_in]
connect_bd_net [get_bd_pins $gpu_core_reset_sync/peripheral_aresetn] \
    [get_bd_pins $diag_regs/status_gpu_resetn] \
    [get_bd_pins $raster_core/gpu_resetn]
connect_bd_net [get_bd_pins $tmu_core_reset_sync/peripheral_aresetn] \
    [get_bd_pins $diag_regs/status_tmu_resetn] \
    [get_bd_pins $raster_core/tmu_resetn]
connect_bd_net [get_bd_pins $diag_regs/recovery_reset_hold] \
    [get_bd_pins $gpu_core_reset_sync/aux_reset_in] \
    [get_bd_pins $tmu_core_reset_sync/aux_reset_in]
connect_bd_net [get_bd_pins $diag_regs/recovery_isolate] [get_bd_pins $recovery_bridge/isolate]
connect_bd_net [get_bd_pins $recovery_bridge/drained] [get_bd_pins $diag_regs/recovery_drained]
connect_bd_net [get_bd_pins $recovery_bridge/fault] [get_bd_pins $diag_regs/recovery_fault]
connect_bd_net [get_bd_pins $irq_zero/dout] \
    [get_bd_pins $gpu_core_reset_sync/mb_debug_sys_rst] \
    [get_bd_pins $tmu_core_reset_sync/mb_debug_sys_rst]
connect_bd_net [get_bd_pins $irq_zero/dout] \
    [get_bd_pins $gpu_reset_sync/aux_reset_in] \
    [get_bd_pins $gpu_reset_sync/mb_debug_sys_rst]
connect_bd_net [get_bd_pins $xdma/axi_aresetn] \
    [get_bd_pins $tmu_reset_sync/ext_reset_in]
connect_bd_net [get_bd_pins $irq_zero/dout] \
    [get_bd_pins $tmu_reset_sync/aux_reset_in] \
    [get_bd_pins $tmu_reset_sync/mb_debug_sys_rst]

set gpu_clk_wiz_reset [get_bd_pins -quiet $gpu_clk_wiz/reset]
if {[llength $gpu_clk_wiz_reset]} {
    connect_bd_net [get_bd_pins $gpu_reset_inv/Res] $gpu_clk_wiz_reset
}
set tmu_clk_wiz_reset [get_bd_pins -quiet $tmu_clk_wiz/reset]
if {[llength $tmu_clk_wiz_reset]} {
    connect_bd_net [get_bd_pins $gpu_reset_inv/Res] $tmu_clk_wiz_reset
}

set gpu_clk_wiz_locked [get_bd_pins -quiet $gpu_clk_wiz/locked]
set tmu_clk_wiz_locked [get_bd_pins -quiet $tmu_clk_wiz/locked]
if {[llength $gpu_clk_wiz_locked] != 1 || [llength $tmu_clk_wiz_locked] != 1} {
    error "GPU and TMU clock wizards must expose locked outputs"
}
connect_bd_net $gpu_clk_wiz_locked \
    [get_bd_pins $gpu_reset_sync/dcm_locked] \
    [get_bd_pins $gpu_core_reset_sync/dcm_locked] \
    [get_bd_pins $clocks_locked_and/Op1]
connect_bd_net $tmu_clk_wiz_locked \
    [get_bd_pins $tmu_reset_sync/dcm_locked] \
    [get_bd_pins $tmu_core_reset_sync/dcm_locked] \
    [get_bd_pins $clocks_locked_and/Op2]
connect_bd_net [get_bd_pins $clocks_locked_and/Res] \
    [get_bd_pins $diag_regs/status_gpu_clk_locked]

connect_bd_net [get_bd_pins $xdma/user_lnk_up] [get_bd_pins $diag_regs/status_user_lnk_up]
connect_bd_net [get_bd_pins $ddr4/c0_init_calib_complete] [get_bd_pins $diag_regs/status_ddr_calib_done]
connect_bd_net [get_bd_pins $xdma_axi_monitor/stats] [get_bd_pins $diag_regs/status_xdma_axi]
connect_bd_net [get_bd_pins $ddr_axi_monitor/stats] [get_bd_pins $diag_regs/status_ddr_axi]
set ddr_ui_reset_pin [get_bd_pins -quiet $ddr4/c0_ddr4_ui_clk_sync_rst]
if {[llength $ddr_ui_reset_pin]} {
    connect_bd_net $ddr_ui_reset_pin [get_bd_pins $diag_regs/status_ddr_ui_reset]
} else {
    set ddr_ui_reset_unknown [create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant:* ddr_ui_reset_unknown]
    try_set_config $ddr_ui_reset_unknown CONST_WIDTH 1
    try_set_config $ddr_ui_reset_unknown CONST_VAL 0
    connect_bd_net [get_bd_pins $ddr_ui_reset_unknown/dout] [get_bd_pins $diag_regs/status_ddr_ui_reset]
}

set xdma_axilite_connected 0
set xdma_m_axi_lite [get_bd_intf_pins -quiet $xdma/M_AXI_LITE]
if {[llength $xdma_m_axi_lite]} {
    set xdma_axilite_connected 1
}

if {!$xdma_axilite_connected} {
    error "XDMA M_AXI_LITE was not created; axilite_master_en/user BAR diagnostics are unavailable"
}

set axi_connected 0
set axi_auto_config [list \
    Master "/xdma_0/M_AXI" \
    Slave "/ddr4_0/C0_DDR4_S_AXI" \
    Clk_master "/xdma_0/axi_aclk" \
    Clk_slave "/ddr4_0/c0_ddr4_ui_clk" \
    Clk_xbar "/ddr4_0/c0_ddr4_ui_clk" \
    intc_ip "New AXI Interconnect" \
    master_apm "0"]

if {[try_cmd "AXI connection automation" {
    apply_bd_automation -rule xilinx.com:bd_rule:axi4 \
        -config $axi_auto_config \
        [get_bd_intf_pins $ddr4/C0_DDR4_S_AXI]
}]} {
    set axi_connected 1
}

if {!$axi_connected} {
    try_cmd "direct AXI connection fallback" {
        connect_bd_intf_net [get_bd_intf_pins $xdma/M_AXI] [get_bd_intf_pins $ddr4/C0_DDR4_S_AXI]
    }
}

set axi_interconnect [get_bd_cells -quiet axi_mem_intercon]
if {[llength $axi_interconnect]} {
    set_required_config $axi_interconnect NUM_SI 2
    set_required_config $axi_interconnect NUM_MI 1
}

set xdma_bar_connected 0
if {[llength $bar_control_intercon]} {
    if {[try_cmd "connect dedicated XDMA user BAR control interconnect" {
        connect_bd_intf_net $xdma_m_axi_lite \
            [get_bd_intf_pins $bar_control_intercon/S00_AXI]
        connect_bd_intf_net [get_bd_intf_pins $bar_control_intercon/M00_AXI] \
            [get_bd_intf_pins $diag_regs/S_AXI]
        connect_bd_intf_net [get_bd_intf_pins $bar_control_intercon/M01_AXI] \
            [get_bd_intf_pins $raster_core/S_AXI]

        connect_bd_net [get_bd_pins $xdma/axi_aclk] \
            [get_bd_pins $bar_control_intercon/ACLK] \
            [get_bd_pins $bar_control_intercon/S00_ACLK] \
            [get_bd_pins $bar_control_intercon/M00_ACLK]
        connect_bd_net [get_bd_pins $xdma/axi_aresetn] \
            [get_bd_pins $bar_control_intercon/ARESETN] \
            [get_bd_pins $bar_control_intercon/S00_ARESETN] \
            [get_bd_pins $bar_control_intercon/M00_ARESETN]
        connect_bd_net [get_bd_pins $xdma/axi_aclk] \
            [get_bd_pins $bar_control_intercon/M01_ACLK]
        connect_bd_net [get_bd_pins $xdma/axi_aresetn] \
            [get_bd_pins $bar_control_intercon/M01_ARESETN]
    }]} {
        set xdma_bar_connected 1
    }
}

if {!$xdma_bar_connected} {
    error "Could not connect XDMA user BAR to diagnostics and raster controls"
}

require_same_bd_net "raster control clock" \
    [get_bd_pins $xdma/axi_aclk] \
    [get_bd_pins $raster_core/s_axi_aclk]
require_same_bd_net "raster control reset" \
    [get_bd_pins $xdma/axi_aresetn] \
    [get_bd_pins $raster_core/s_axi_aresetn]
require_same_bd_net "BAR raster master clock" \
    [get_bd_pins $xdma/axi_aclk] \
    [get_bd_pins $bar_control_intercon/M01_ACLK]
require_same_bd_net "BAR raster master reset" \
    [get_bd_pins $xdma/axi_aresetn] \
    [get_bd_pins $bar_control_intercon/M01_ARESETN]

# Run the shared memory interconnect in the MIG UI domain. XDMA crosses from
# 250 MHz through S00 and the rasterizer crosses from 125 MHz through S01.
set ddr_memory_reset [get_bd_pins -quiet rst_ddr4_0_333M/peripheral_aresetn]
if {[llength $ddr_memory_reset] != 1} {
    error "DDR4-domain reset generator was not created by AXI automation"
}
connect_bd_net $ddr_memory_reset [get_bd_pins $ddr_axi_monitor/mon_resetn]

if {![try_cmd "connect independent raster DDR4 master" {
    connect_bd_intf_net [get_bd_intf_pins $raster_core/M_AXI] \
        [get_bd_intf_pins $recovery_bridge/S_AXI]
    connect_bd_intf_net [get_bd_intf_pins $recovery_bridge/M_AXI] \
        [get_bd_intf_pins $axi_interconnect/S01_AXI]
    connect_bd_net [get_bd_pins $gpu_clk_wiz/clk_out1] \
        [get_bd_pins $axi_interconnect/S01_ACLK]
    connect_bd_net [get_bd_pins $gpu_reset_sync/peripheral_aresetn] \
        [get_bd_pins $axi_interconnect/S01_ARESETN]
}]} {
    error "Could not connect raster_core_0/M_AXI to DDR4 memory interconnect"
}

if {![try_cmd "attach passive XDMA and DDR AXI monitors" {
    connect_bd_intf_net [get_bd_intf_pins $xdma/M_AXI] \
        [get_bd_intf_pins $xdma_axi_monitor/MON_AXI]
    connect_bd_intf_net [get_bd_intf_pins $axi_interconnect/M00_AXI] \
        [get_bd_intf_pins $ddr_axi_monitor/MON_AXI]
}]} {
    error "Could not attach passive AXI diagnostics to XDMA M_AXI and DDR M00_AXI"
}

require_same_bd_net "XDMA memory master clock" \
    [get_bd_pins $xdma/axi_aclk] \
    [get_bd_pins $axi_interconnect/S00_ACLK]
require_same_bd_net "DDR memory fabric clock" \
    [get_bd_pins $ddr4/c0_ddr4_ui_clk] \
    [get_bd_pins $axi_interconnect/ACLK]
require_same_bd_net "DDR memory slave clock" \
    [get_bd_pins $ddr4/c0_ddr4_ui_clk] \
    [get_bd_pins $axi_interconnect/M00_ACLK]
require_same_bd_net "XDMA memory master reset" \
    [get_bd_pins $xdma/axi_aresetn] \
    [get_bd_pins $axi_interconnect/S00_ARESETN]
require_same_bd_net "raster memory master clock" \
    [get_bd_pins $gpu_clk_wiz/clk_out1] \
    [get_bd_pins $axi_interconnect/S01_ACLK]
require_same_bd_net "raster core GPU clock" \
    [get_bd_pins $gpu_clk_wiz/clk_out1] \
    [get_bd_pins $raster_core/gpu_clk]
require_same_bd_net "raster memory master reset" \
    [get_bd_pins $gpu_reset_sync/peripheral_aresetn] \
    [get_bd_pins $axi_interconnect/S01_ARESETN]
require_same_bd_net "raster core GPU reset" \
    [get_bd_pins $gpu_core_reset_sync/peripheral_aresetn] \
    [get_bd_pins $raster_core/gpu_resetn]
require_same_bd_net "recovery bridge base reset" \
    [get_bd_pins $gpu_reset_sync/peripheral_aresetn] \
    [get_bd_pins $recovery_bridge/resetn]
require_same_bd_net "raster core TMU reset" \
    [get_bd_pins $tmu_core_reset_sync/peripheral_aresetn] \
    [get_bd_pins $raster_core/tmu_resetn]
require_same_bd_net "DDR memory fabric reset" \
    $ddr_memory_reset \
    [get_bd_pins $axi_interconnect/ARESETN]
require_same_bd_net "DDR memory slave reset" \
    $ddr_memory_reset \
    [get_bd_pins $axi_interconnect/M00_ARESETN]

set xdma_host_bridge [get_bd_intf_pins -quiet $xdma/S_AXI_B]
if {[llength $xdma_host_bridge] != 0} {
    error "XDMA S_AXI_B unexpectedly exists in pure-DMA raster topology"
}
if {[llength [get_bd_intf_pins -quiet $raster_core/M_AXI_HOST]] != 0} {
    error "raster_core_0 still exposes the removed M_AXI_HOST interface"
}

try_cmd "assign DDR4 address map" {
    assign_bd_address [get_bd_addr_segs $ddr4/C0_DDR4_MEMORY_MAP/C0_DDR4_ADDRESS_BLOCK]
}

try_cmd "assign XDMA AXI-Lite user BAR address map" {
    set axil_space [get_bd_addr_spaces -quiet -of_objects [get_bd_intf_pins $xdma/M_AXI_LITE]]
    if {[llength $axil_space] == 0} {
        set axil_space [get_bd_addr_spaces -quiet $xdma/*M_AXI_LITE*]
    }
    if {[llength $axil_space] == 0} {
        error "No address space found for xdma_0/M_AXI_LITE"
    }

    set diag_addr_segs [get_bd_addr_segs -quiet -of_objects [get_bd_intf_pins $diag_regs/S_AXI]]
    if {[llength $diag_addr_segs] == 0} {
        set diag_addr_segs [get_bd_addr_segs -quiet $diag_regs/*]
    }
    if {[llength $diag_addr_segs] == 0} {
        error "No address segment found for diag_regs_0/S_AXI"
    }

    set raster_bar_addr_segs [get_bd_addr_segs -quiet -of_objects \
        [get_bd_intf_pins $raster_core/S_AXI]]
    if {[llength $raster_bar_addr_segs] == 0} {
        set raster_bar_addr_segs [get_bd_addr_segs -quiet $raster_core/*]
    }
    if {[llength $raster_bar_addr_segs] == 0} {
        error "No address segment found for raster_core_0/S_AXI"
    }

    set existing_axil_segments \
        [get_bd_addr_segs -quiet [lindex $axil_space 0]/*]
    if {[llength $existing_axil_segments]} {
        delete_bd_objs $existing_axil_segments
    }

    create_bd_addr_seg -range 4K -offset 0x00000000 \
        [lindex $axil_space 0] [lindex $diag_addr_segs 0] SEG_diag_regs_0
    create_bd_addr_seg -range 64K -offset 0x00010000 \
        [lindex $axil_space 0] [lindex $raster_bar_addr_segs 0] \
        SEG_raster_core_0_bar
}

try_cmd "assign XDMA master DDR4 address map" {
    set xdma_spaces [get_bd_addr_spaces -quiet -of_objects [get_bd_intf_pins $xdma/M_AXI]]
    if {[llength $xdma_spaces] == 0} {
        set xdma_spaces [get_bd_addr_spaces -quiet $xdma/*M_AXI*]
    }
    if {[llength $xdma_spaces] == 0} {
        error "No address space found for xdma_0/M_AXI"
    }

    set ddr_addr_segs [get_bd_addr_segs -quiet $ddr4/C0_DDR4_MEMORY_MAP/C0_DDR4_ADDRESS_BLOCK]
    if {[llength $ddr_addr_segs] == 0} {
        set ddr_addr_segs [get_bd_addr_segs -quiet $ddr4/*]
    }
    if {[llength $ddr_addr_segs] == 0} {
        error "No DDR4 address segment found for xdma_0/M_AXI"
    }

    set xdma_space [lindex $xdma_spaces 0]
    set existing_xdma_segments [get_bd_addr_segs -quiet $xdma_space/*]
    if {[llength $existing_xdma_segments]} {
        delete_bd_objs $existing_xdma_segments
    }

    create_bd_addr_seg -range 2G -offset 0x80000000 \
        $xdma_space [lindex $ddr_addr_segs 0] SEG_ddr4_0_xdma
}

log_step "Assign rasterizer and recovery boundary DDR4 address maps"
if {[catch {
    set raster_spaces [get_bd_addr_spaces -quiet -of_objects \
        [get_bd_intf_pins $raster_core/M_AXI]]
    if {[llength $raster_spaces] == 0} {
        set raster_spaces [get_bd_addr_spaces -quiet $raster_core/*]
    }
    if {[llength $raster_spaces] == 0} {
        error "No address space found for raster_core_0/M_AXI"
    }

    set ddr_addr_segs [get_bd_addr_segs -quiet \
        $ddr4/C0_DDR4_MEMORY_MAP/C0_DDR4_ADDRESS_BLOCK]
    if {[llength $ddr_addr_segs] == 0} {
        set ddr_addr_segs [get_bd_addr_segs -quiet $ddr4/*]
    }
    if {[llength $ddr_addr_segs] == 0} {
        error "No DDR4 address segment found for raster_core_0/M_AXI"
    }

    set raster_space [lindex $raster_spaces 0]
    set existing_raster_segments [get_bd_addr_segs -quiet $raster_space/*]
    if {[llength $existing_raster_segments]} {
        delete_bd_objs $existing_raster_segments
    }

    set recovery_segments [get_bd_addr_segs -quiet -of_objects \
        [get_bd_intf_pins $recovery_bridge/S_AXI]]
    set recovery_spaces [get_bd_addr_spaces -quiet -of_objects \
        [get_bd_intf_pins $recovery_bridge/M_AXI]]
    if {[llength $recovery_segments] != 1 || [llength $recovery_spaces] != 1} {
        error "Recovery boundary must expose one slave segment and one master address space"
    }
    set recovery_space [lindex $recovery_spaces 0]
    set existing_recovery_segments [get_bd_addr_segs -quiet $recovery_space/*]
    if {[llength $existing_recovery_segments]} {
        delete_bd_objs $existing_recovery_segments
    }
    # These are two address-editor views of a hardware pass-through. No offset
    # translation exists in the RTL: both views must retain the full DDR base.
    create_bd_addr_seg -range 2G -offset 0x80000000 \
        $raster_space [lindex $recovery_segments 0] SEG_ddr4_0_raster
    create_bd_addr_seg -range 2G -offset 0x80000000 \
        $recovery_space [lindex $ddr_addr_segs 0] SEG_ddr4_0_recovery
    foreach segment [list $raster_space/SEG_ddr4_0_raster \
                          $recovery_space/SEG_ddr4_0_recovery] {
        set mapped [get_bd_addr_segs $segment]
        if {[get_property OFFSET $mapped] != 0x80000000 ||
            [get_property RANGE $mapped] != 0x80000000} {
            error "$segment must map 2 GiB at 0x80000000 without translation"
        }
    }
} address_error]} {
    error "Could not map rasterizer through recovery boundary to DDR4: $address_error"
}

try_cmd "regenerate layout" {
    regenerate_bd_layout
}

set validation_ok [try_cmd "validate block design" {
    validate_bd_design
}]

# Polarity is derived from the connected source in IP post_propagate. The
# unconnected default is not authoritative. A bad reset must block generation.
require_gpu_reset_polarity [list $gpu_reset_sync $tmu_reset_sync \
    $gpu_core_reset_sync $tmu_core_reset_sync]

set clock_validation_ok [try_cmd "validate generated GPU and TMU frequencies" {
    set actual_gpu_hz [get_property CONFIG.FREQ_HZ [get_bd_pins $gpu_clk_wiz/clk_out1]]
    set actual_tmu_hz [get_property CONFIG.FREQ_HZ [get_bd_pins $tmu_clk_wiz/clk_out1]]
    if {$actual_gpu_hz != $gpu_clock_hz} {
        error "GPU clock is ${actual_gpu_hz} Hz, expected ${gpu_clock_hz} Hz"
    }
    if {$actual_tmu_hz != $tmu_clock_hz} {
        error "TMU clock is ${actual_tmu_hz} Hz, expected ${tmu_clock_hz} Hz"
    }
    puts "CLOCKS REQUIRED: GPU=${actual_gpu_hz} Hz TMU=${actual_tmu_hz} Hz"
}]
if {!$clock_validation_ok} {
    set validation_ok 0
}

save_bd_design

log_step "Generate output products and HDL wrapper"
set bd_file [get_files -quiet */design_1.bd]
if {[llength $bd_file] == 0} {
    set bd_file [get_files -quiet design_1.bd]
}
if {[llength $bd_file]} {
    generate_target all $bd_file
    set wrapper_files [make_wrapper -files $bd_file -top]
    if {[llength $wrapper_files] == 0} {
        error "make_wrapper did not return an HDL wrapper"
    }
    add_files -norecurse $wrapper_files
    set_property top design_1_wrapper [current_fileset]
    update_compile_order -fileset sources_1
} else {
    puts "WARN: design_1.bd not found for wrapper generation"
}

log_step "Result"
puts "Project written to: $project_dir"
if {!$validation_ok} {
    puts "NOTE: BD validation did not fully pass. Check the messages above before launching synthesis."
} else {
    set topology_marker [file join $project_dir .ku5p_project_topology_version]
    set topology_marker_fd [open $topology_marker w]
    puts $topology_marker_fd $topology_version
    close $topology_marker_fd
    set clock_marker [file join $project_dir .ku5p_clock_profile]
    set clock_marker_fd [open $clock_marker w]
    puts $clock_marker_fd $clock_profile
    close $clock_marker_fd
    puts "Project topology version: $topology_version"
    puts "Clock profile: $clock_profile"
}
puts "Open with: vivado [file join $project_dir $project_name.xpr]"

close_project
