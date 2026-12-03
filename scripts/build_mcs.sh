#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
repo_dir="$(cd -- "${script_dir}/.." && pwd)"
original_args=("$@")

vivado="${VIVADO:-$(command -v vivado || true)}"
project_dir="${1:-${repo_dir}/build/vivado/ku5p_xdma_ddr4_linux}"
project_name="ku5p_xdma_ddr4_linux"
project_file="${project_dir}/${project_name}.xpr"
bit_file="${project_dir}/${project_name}.runs/impl_1/design_1_wrapper.bit"
timing_summary="${project_dir}/${project_name}.runs/impl_1/design_1_wrapper_timing_summary_routed.rpt"
effective_impl_mode_file="${project_dir}/${project_name}.runs/impl_1/.ku5p_effective_impl_mode"
mcs_dir="${project_dir}/mcs"
mcs_file="${mcs_dir}/design_1_wrapper.mcs"

# KU5P docs: Micron MT25QU256ABA1EW9, 256 Mbit = 32 MByte, SPIx4.
flash_size_mb=32
flash_interface="SPIx4"

if [[ ! -f "${project_file}" ]]; then
    echo "Project not found: ${project_file}" >&2
    echo "Build the intended profile explicitly: make bitstream-fury (400/480), make bitstream (125/150), or make bitstream-debug (100/120)." >&2
    exit 1
fi

if [[ ! -f "${bit_file}" ]]; then
    echo "Bitstream not found: ${bit_file}" >&2
    echo "Build the intended profile explicitly: make bitstream-fury (400/480), make bitstream (125/150), or make bitstream-debug (100/120)." >&2
    exit 1
fi

if [[ ! -x "${vivado}" ]]; then
    echo "Vivado not found or not executable: ${vivado}" >&2
    echo "Set VIVADO=/path/to/vivado and rerun." >&2
    exit 1
fi

vivado_runtime="$(dirname "${vivado}")/../lib/lnx64.o/Ubuntu/24"
if [[ -f "${vivado_runtime}/libncurses.so.5" ]]; then
    export LD_LIBRARY_PATH="${vivado_runtime}${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}"
fi

mkdir -p "${mcs_dir}"

effective_impl_mode="unknown"
if [[ -f "${effective_impl_mode_file}" ]]; then
    effective_impl_mode="$(<"${effective_impl_mode_file}")"
fi

allow_timing_fail="${ALLOW_TIMING_FAIL:-0}"
case "${allow_timing_fail}" in
    1|true|TRUE|yes|YES|on|ON)
        allow_timing_fail=1
        ;;
    *)
        allow_timing_fail=0
        ;;
esac

if [[ -f "${timing_summary}" ]] && grep -q "Timing constraints are not met" "${timing_summary}"; then
    if [[ "${effective_impl_mode}" == "fast" && "${allow_timing_fail}" != "1" ]]; then
        echo "Refusing to generate MCS from a fast bitstream with timing violations." >&2
        echo "Timing report: ${timing_summary}" >&2
        echo "Run a normal seed build first: make bitstream-incremental" >&2
        echo "Or override intentionally with: ALLOW_TIMING_FAIL=1 make mcs" >&2
        exit 1
    fi
    echo "WARN: timing constraints are not met in ${timing_summary}" >&2
fi

if [[ "${FORCE_MCS:-0}" != "1" && -f "${mcs_file}" && "${mcs_file}" -nt "${bit_file}" ]]; then
    echo "MCS is up to date: ${mcs_file}"
    echo "Bitstream: ${bit_file}"
    echo "Set FORCE_MCS=1 to regenerate it anyway."
    exit 0
fi

if [[ "${GROAD_BUILD_LIMITED:-0}" != 1 ]]; then
    exec bash "${script_dir}/limit_build_resources.sh" bash "${BASH_SOURCE[0]}" "${original_args[@]}"
fi
bash "${script_dir}/limit_build_resources.sh" --check-only

tcl_file="$(mktemp /tmp/ku5p_build_mcs.XXXXXX.tcl)"
trap 'rm -f "${tcl_file}"' EXIT

cat >"${tcl_file}" <<TCL
open_project [file normalize "${project_file}"]
set obsolete_vertex_cache [file normalize [file join "${repo_dir}" rtl mygpu_geometry_vertex_cache.v]]
set obsolete_sources [get_files -quiet \$obsolete_vertex_cache]
if {[llength \$obsolete_sources] != 0} {
    puts "Removing obsolete RTL source: \$obsolete_vertex_cache"
    remove_files \$obsolete_sources
}
write_cfgmem -force \
    -format mcs \
    -size ${flash_size_mb} \
    -interface ${flash_interface} \
    -loadbit "up 0x00000000 [file normalize "${bit_file}"]" \
    -file [file normalize "${mcs_file}"]
puts "MCS: [file normalize "${mcs_file}"]"
close_project
TCL

"${vivado}" -mode batch -nojournal -nolog -notrace -source "${tcl_file}"

if [[ -f "${mcs_file}" ]]; then
    echo "MCS generated: ${mcs_file}"
else
    echo "Vivado finished, but MCS was not found at: ${mcs_file}" >&2
    exit 1
fi
