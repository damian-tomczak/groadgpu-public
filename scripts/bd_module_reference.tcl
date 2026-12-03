# update_module_reference is an IP-flow command: a BD cell path is not an IP.
# Resolve the generated component rather than assuming the BD name is accepted.
proc refresh_bd_module_reference {cell} {
    set component [get_property CONFIG.Component_Name $cell]
    if {$component eq ""} {
        error "Missing IP component name for module reference $cell"
    }
    set ips [get_ips -all -quiet $component]
    if {[llength $ips] != 1} {
        error "Expected one IP for module reference $cell ($component), found [llength $ips]"
    }
    set ip [lindex $ips 0]
    if {[get_property NAME $ip] ne $component} {
        error "IP name mismatch for module reference $cell ($component): $ip"
    }
    puts "Refreshing RTL module reference: $cell (IP $component)"
    # -quiet would hide refresh failures, allowing old checkpoints to survive.
    if {[catch {update_module_reference $ip} message]} {
        if {$message eq ""} {set message "Vivado returned an empty error message"}
        error "Module reference refresh failed for $cell (IP $component): $message"
    }
}
