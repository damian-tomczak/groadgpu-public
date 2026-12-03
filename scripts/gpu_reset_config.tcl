# proc_sys_reset C_EXT_RESET_HIGH is propagate-only in current Vivado.
# Connect its ext_reset_in to an ACTIVE_LOW source, then validate the BD before
# inspecting the resulting parameter. C_AUX_RESET_HIGH supports user override;
# explicit ACTIVE_HIGH is necessary for the plain-bit recovery_reset_hold.
proc create_gpu_reset_generator {name} {
    set cell [create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:* $name]
    set_property CONFIG.C_AUX_RESET_HIGH 1 $cell
    if {[get_property CONFIG.C_AUX_RESET_HIGH $cell] ne "1"} {
        error "$cell requires an active-high auxiliary reset"
    }
    return $cell
}

proc require_gpu_reset_polarity {cells} {
    foreach cell $cells {
        foreach {key expected} {C_EXT_RESET_HIGH 0 C_AUX_RESET_HIGH 1} {
            set actual [get_property CONFIG.$key $cell]
            if {$actual ne $expected} {
                error "reset polarity after BD propagation: $cell CONFIG.$key = '$actual', required $expected"
            }
        }
        foreach {pin expected} {ext_reset_in ACTIVE_LOW aux_reset_in ACTIVE_HIGH} {
            set actual [get_property CONFIG.POLARITY [get_bd_pins $cell/$pin]]
            if {$actual ne $expected} {
                error "reset polarity after BD propagation: $cell/$pin = '$actual', required $expected"
            }
        }
        puts "RESET VERIFIED: $cell external=ACTIVE_LOW auxiliary=ACTIVE_HIGH"
    }
}
