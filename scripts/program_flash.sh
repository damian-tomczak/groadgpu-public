#!/usr/bin/env bash
set -euo pipefail

release=0
cfgmem_part=${CFGMEM_PART:-mt25qu256-spi-x1_x2_x4}
verify=${VERIFY:-0}
dry_run=${DRY_RUN:-0}
case ${1:-} in
    --release-check|--release-write)
        (( $# == 2 )) || { echo "Usage: $0 $1 IMAGE.mcs" >&2; exit 2; }
        release=1
        cfgmem_part=mt25qu256-spi-x1_x2_x4
        verify=1
        if [[ $1 == --release-check ]]; then dry_run=1; else dry_run=0; fi
        mcs_file=$2
        vivado=${VIVADO_LAB:-${VIVADO:-}}
        if [[ -z $vivado ]]; then
            vivado=$(command -v vivado_lab || command -v vivado || true)
        fi
        vivado=${vivado:-vivado_lab}
        ;;
    *)
        repo_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
        vivado=${VIVADO:-$(command -v vivado || true)}
        project_dir=${1:-$repo_dir/build/vivado/ku5p_xdma_ddr4_linux}
        mcs_file=$project_dir/mcs/design_1_wrapper.mcs
        ;;
esac

if ! vivado=$(command -v -- "$vivado") || [[ ! -x $vivado ]]; then
    echo "Vivado not found. Set VIVADO_LAB (release) or VIVADO to the executable on the programming host." >&2
    exit 1
fi
if [[ ! -s $mcs_file || ! -f $mcs_file || ! -r $mcs_file ]]; then
    echo "Missing or unreadable MCS file: $mcs_file" >&2
    exit 1
fi

export KU5P_MCS_FILE KU5P_CFGMEM_PART="$cfgmem_part" KU5P_VERIFY="$verify" KU5P_DRY_RUN="$dry_run" KU5P_RELEASE="$release"
KU5P_MCS_FILE=$(realpath -e -- "$mcs_file")
vivado=$(realpath -s -- "$vivado")
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
tcl_file=$work/program.tcl
export KU5P_RESULT="$work/result"
if (( release )); then cd -- "$work"; fi
cat >"$tcl_file" <<'TCL'
proc set_cfgmem_property_if_exists {name value obj} {
    if {[lsearch -exact [list_property $obj] $name] >= 0} {
        set_property $name $value $obj
    }
}

set mcs_file $::env(KU5P_MCS_FILE)
set cfgmem_part $::env(KU5P_CFGMEM_PART)
set verify_enable $::env(KU5P_VERIFY)
set dry_run $::env(KU5P_DRY_RUN)

proc record_success {} {
    set result [open $::env(KU5P_RESULT) w]
    puts $result OK
    close $result
}

if {![file exists $mcs_file]} {
    error "MCS file does not exist: $mcs_file"
}

open_hw_manager
connect_hw_server

set targets [get_hw_targets *]
if {[llength $targets] == 0} {
    error "No hardware targets found. Check USB/JTAG cable and permissions."
}
if {$::env(KU5P_RELEASE)} {
    # The ordinal of a cable can change when both boards share a host.
    set matches {}
    foreach target $targets {
        open_hw_target $target
        foreach d [get_hw_devices -of_objects $target -filter {NAME =~ xcku5p_*}] {
            lappend matches $target
        }
        close_hw_target $target
    }
    if {[llength $matches] != 1} {
        error "Expected exactly one xcku5p on the attached JTAG targets, found [llength $matches]."
    }
    set target [lindex $matches 0]
    open_hw_target $target
    set devices [get_hw_devices -of_objects $target -filter {NAME =~ xcku5p_*}]
    if {[llength $devices] != 1} { error "Selected KU5P JTAG chain changed." }
} else {
    open_hw_target [lindex $targets 0]
    set devices [get_hw_devices xcku5p*]
    if {[llength $devices] == 0} {
        puts "Available hardware devices:"
        foreach d [get_hw_devices] { puts "  $d" }
        error "No xcku5p device found."
    }
}
set dev [lindex $devices 0]
current_hw_device $dev
refresh_hw_device -update_hw_probes false $dev

set part [lindex [get_cfgmem_parts -quiet -of_objects $dev $cfgmem_part] 0]
if {$part eq ""} {
    puts "Supported MT25 256 Mbit cfgmem parts for $dev:"
    foreach p [lsort -unique [get_cfgmem_parts -of_objects $dev *mt25*256*]] {
        puts "  $p"
    }
    error "Configuration memory part is not supported for $dev: $cfgmem_part"
}

puts "FPGA device: $dev"
puts "Cfgmem part: $part"
puts "MCS file: $mcs_file"

create_hw_cfgmem -hw_device $dev $part
set cfgmem [current_hw_cfgmem]

set_property PROGRAM.ADDRESS_RANGE {use_file} $cfgmem
if {[lsearch -exact [list_property $cfgmem] PROGRAM.FILES] >= 0} {
    set_property PROGRAM.FILES [list $mcs_file] $cfgmem
} elseif {[lsearch -exact [list_property $cfgmem] PROGRAM.FILE] >= 0} {
    set_property PROGRAM.FILE $mcs_file $cfgmem
} else {
    error "Cfgmem object has no PROGRAM.FILE or PROGRAM.FILES property."
}
set_property PROGRAM.ERASE 1 $cfgmem
set_property PROGRAM.CFG_PROGRAM 1 $cfgmem
set_property PROGRAM.VERIFY $verify_enable $cfgmem
set_cfgmem_property_if_exists PROGRAM.BLANK_CHECK 0 $cfgmem
set_cfgmem_property_if_exists PROGRAM.CHECKSUM 0 $cfgmem
set_cfgmem_property_if_exists PROGRAM.READBACK 0 $cfgmem
set_cfgmem_property_if_exists PROGRAM.UNUSED_PIN_TERMINATION pull-none $cfgmem

set cfgmem_bitfile ""
catch {set cfgmem_bitfile [get_property PROGRAM.HW_CFGMEM_BITFILE $dev]}
if {$cfgmem_bitfile eq ""} {
    error "Device has no PROGRAM.HW_CFGMEM_BITFILE property for cfgmem programming."
}
if {$::env(KU5P_RELEASE) && (![file isfile $cfgmem_bitfile] || ![file readable $cfgmem_bitfile])} {
    error "Missing Vivado cfgmem programmer bitfile: $cfgmem_bitfile"
}
puts "Cfgmem programmer bitfile: $cfgmem_bitfile"

if {$dry_run} {
    puts "DRY RUN: cfgmem object configured; flash was not erased or programmed."
    close_hw_manager
    record_success
    exit 0
}

create_hw_bitstream -hw_device $dev $cfgmem_bitfile
set_property PROGRAM.FILE $cfgmem_bitfile $dev
program_hw_devices $dev

program_hw_cfgmem $cfgmem
boot_hw_device $dev

puts "FLASH PROGRAMMED: $mcs_file"
close_hw_manager
record_success
TCL

"${vivado}" -mode batch -nojournal -nolog -notrace -source "${tcl_file}"
[[ -f $KU5P_RESULT && $(<"$KU5P_RESULT") == OK ]] || {
    echo "Vivado exited without confirming completion of the requested KU5P operation." >&2
    exit 1
}
