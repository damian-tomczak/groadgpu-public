#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
repo_dir="$(cd -- "${script_dir}/.." && pwd)"
original_args=("$@")

vivado="${VIVADO:-$(command -v vivado || true)}"
jobs="${JOBS:-1}"
incremental="${INCREMENTAL:-0}"
force_ooc="${FORCE_OOC:-0}"
impl_mode="${BITSTREAM_MODE:-normal}"
fast_update_ref="${FAST_UPDATE_REF:-0}"
fast_full_mode="${FAST_FULL_MODE:-normal}"
gpu_clock_mhz="${GPU_CLOCK_MHZ:-125.000}"
raster_architecture="${RASTER_ARCHITECTURE:-standard}"
tmu_clock_mhz="${TMU_CLOCK_MHZ:-150.000}"
corruption_diagnostics="${CORRUPTION_DIAGNOSTICS:-0}"
requested_impl_mode=""
place_only=0
project_dir=""

usage() {
    cat <<EOF
Usage: $0 [--incremental|--full] [--fast|--normal] [--place-only] [--jobs N] [project_dir]

Environment:
  VIVADO=/path/to/vivado
  INCREMENTAL=1
  FORCE_OOC=1
  BITSTREAM_MODE=normal|fast
  FAST_UPDATE_REF=1
  FAST_FULL_MODE=normal|allow|fail
  GPU_CLOCK_MHZ=125.000
  RASTER_ARCHITECTURE=standard  (standard or fury, independent of clocks)
  TMU_CLOCK_MHZ=150.000
  CORRUPTION_DIAGNOSTICS=0  (1 allowed only for Fury debug 100/120 MHz)
  FURY_PREFLIGHT_MAX_GLOBAL_CONGESTION_LEVEL=4  (warning only)
  FURY_PREFLIGHT_MAX_SHORT_CONGESTION_LEVEL=5   (warning only)
  JOBS=N

Fury pre-route check requires setup WNS >= 0 ns, without extra margins.
Congestion is advisory. Final routed setup/hold checks remain mandatory.
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --incremental)
            incremental=1
            ;;
        --full)
            incremental=0
            ;;
        --fast)
            impl_mode="fast"
            ;;
        --normal)
            impl_mode="normal"
            ;;
        --place-only)
            place_only=1
            ;;
        --jobs)
            if [[ $# -lt 2 ]]; then
                echo "--jobs requires a value" >&2
                exit 2
            fi
            jobs="$2"
            shift
            ;;
        --force-ooc)
            force_ooc=1
            ;;
        --reuse-ooc)
            force_ooc=0
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        -*)
            echo "Unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
        *)
            if [[ -n "${project_dir}" ]]; then
                echo "Unexpected extra argument: $1" >&2
                usage >&2
                exit 2
            fi
            project_dir="$1"
            ;;
    esac
    shift
done

project_dir="${project_dir:-${repo_dir}/build/vivado/ku5p_xdma_ddr4_linux}"
project_name="ku5p_xdma_ddr4_linux"
project_file="${project_dir}/${project_name}.xpr"
bd_file="${project_dir}/${project_name}.srcs/sources_1/bd/design_1/design_1.bd"
topology_version_file="${repo_dir}/scripts/project_topology.version"
topology_marker="${project_dir}/.ku5p_project_topology_version"
clock_profile_marker="${project_dir}/.ku5p_clock_profile"
topology_version="$(tr -d '[:space:]' <"${topology_version_file}")"
run_dir="${project_dir}/${project_name}.runs/impl_1"
impl_run_log="${run_dir}/runme.log"
bit_file="${project_dir}/${project_name}.runs/impl_1/design_1_wrapper.bit"
routed_checkpoint="${run_dir}/design_1_wrapper_routed.dcp"
placed_checkpoint="${run_dir}/design_1_wrapper_placed.dcp"
timing_summary="${run_dir}/design_1_wrapper_timing_summary_routed.rpt"
placement_hier_report="${run_dir}/design_1_wrapper_hier_utilization_placed.rpt"
placement_floorplan_report="${run_dir}/design_1_wrapper_floorplan_placed.rpt"
fury_preflight_report_dir="${FURY_PREFLIGHT_REPORT_DIR:-${run_dir}/fury_preflight}"
fury_preflight_report_dir="$(realpath -m -- "${fury_preflight_report_dir}")"
fury_preflight_core_tcl="${repo_dir}/scripts/fury_preflight_core.tcl"
effective_impl_mode_file="${run_dir}/.ku5p_effective_impl_mode"
incremental_dir="${project_dir}/incremental"
incremental_ok_file="${incremental_dir}/design_1_wrapper_routed_ref.ok"
incremental_checkpoint=""
regenerated_project=0
raster_rtl_dependencies=(
    "${repo_dir}/rtl/mygpu_raster_core.v"
    "${repo_dir}/rtl/mygpu_vertex_lighting.v"
    "${repo_dir}/rtl/mygpu_vertex_lighting_alu.v"
    "${repo_dir}/rtl/mygpu_vertex_lighting_mmio.v"
    "${repo_dir}/rtl/mygpu_axi_recovery_bridge.v"
    "${repo_dir}/rtl/mygpu_recovery_controller.v"
    "${repo_dir}/rtl/axi_lite_status_regs.v"
    "${repo_dir}/rtl/mygpu_control_addr_decode.v"
    "${repo_dir}/rtl/mygpu_axi_control_slave.v"
    "${repo_dir}/rtl/mygpu_axi_control_cdc.v"
    "${repo_dir}/rtl/mygpu_control_read_engine.v"
    "${repo_dir}/rtl/mygpu_control_read_mux.v"
    "${repo_dir}/rtl/mygpu_control_regs.v"
    "${repo_dir}/rtl/mygpu_axi_r_skid_buffer.v"
    "${repo_dir}/rtl/mygpu_elastic_fifo2.v"
    "${repo_dir}/rtl/mygpu_tile_metadata_store.v"
    "${repo_dir}/rtl/mygpu_tile_bin_storage.v"
    "${repo_dir}/rtl/mygpu_tile_page_prefetch.v"
    "${repo_dir}/rtl/mygpu_texture_descriptor_cache.v"
    "${repo_dir}/rtl/mygpu_descriptor_observer.v"
    "${repo_dir}/rtl/mygpu_axi_aw_hold.v"
    "${repo_dir}/rtl/mygpu_framebuffer_clear.v"
    "${repo_dir}/rtl/mygpu_streaming_tile_backend_lane.v"
    "${repo_dir}/rtl/mygpu_sync_ram.v"
    "${repo_dir}/rtl/mygpu_sync_uram.v"
    "${repo_dir}/rtl/mygpu_streaming_tile_renderer.v"
    "${repo_dir}/rtl/mygpu_tile_coverage.v"
    "${repo_dir}/rtl/mygpu_async_fifo.v"
    "${repo_dir}/rtl/mygpu_texture_clock_bridge.v"
    "${repo_dir}/rtl/mygpu_raster_stall_counters.v"
    "${repo_dir}/rtl/mygpu_setup_cache_bank.v"
    "${repo_dir}/rtl/mygpu_setup_cache.v"
    "${repo_dir}/rtl/mygpu_tile_store_bram.v"
    "${repo_dir}/rtl/mygpu_pixel_write_probe.v"
    "${repo_dir}/rtl/mygpu_dsp_mul_pipeline.v"
    "${repo_dir}/rtl/mygpu_abs_pair_pipeline.v"
    "${repo_dir}/rtl/mygpu_fixed_round_pipeline.v"
    "${repo_dir}/rtl/mygpu_perspective_math_pipeline.v"
    "${repo_dir}/rtl/mygpu_plane_start_evaluator.v"
    "${repo_dir}/rtl/mygpu_perspective_pipeline.v"
    "${repo_dir}/rtl/mygpu_signed_divider.v"
    "${repo_dir}/rtl/mygpu_vertex_quotient_fraction.v"
    "${repo_dir}/rtl/mygpu_vertex_quotient_lane.v"
    "${repo_dir}/rtl/mygpu_vertex_transform_stream.v"
    "${repo_dir}/rtl/mygpu_vertex_transform_compact_stream.v"
    "${repo_dir}/rtl/mygpu_vertex_transform.v"
    "${repo_dir}/rtl/mygpu_viewport_transform.v"
    "${repo_dir}/rtl/mygpu_homogeneous_clipper.v"
    "${repo_dir}/rtl/mygpu_primitive_assembler.v"
    "${repo_dir}/rtl/mygpu_geometry_frontend.v"
    "${repo_dir}/rtl/mygpu_geometry_trace_writer.v"
    "${repo_dir}/rtl/mygpu_vram_present_blit.v"
    "${repo_dir}/rtl/mygpu_fragment_pipeline.v"
    "${repo_dir}/rtl/mygpu_tile_raster_lane.v"
    "${repo_dir}/rtl/mygpu_shared_tmu_cluster.v"
    "${repo_dir}/rtl/mygpu_color_lerp_pipeline.v"
    "${repo_dir}/rtl/mygpu_texture_nearest_frontend.v"
    "${repo_dir}/rtl/mygpu_texture_l1_store.v"
    "${repo_dir}/rtl/mygpu_palette_ram.v"
    "${repo_dir}/rtl/mygpu_fury_mip_offset_rom.v"
    "${repo_dir}/rtl/mygpu_fury_mip_offset_low.mem"
    "${repo_dir}/rtl/mygpu_fury_mip_offset_high.mem"
    "${repo_dir}/rtl/mygpu_fury_lod_input_pipeline.v"
    "${repo_dir}/rtl/mygpu_fury_lod_pipeline.v"
    "${repo_dir}/rtl/mygpu_fury_texture_address_pipeline.v"
    "${repo_dir}/rtl/mygpu_fury_bilinear_stream.v"
    "${repo_dir}/rtl/mygpu_fury_texture_unit.v"
    "${repo_dir}/rtl/mygpu_texture_cache.v"
    "${repo_dir}/rtl/mygpu_texture_read_arbiter.v"
    "${repo_dir}/rtl/mygpu_attribute_setup.v"
    "${repo_dir}/rtl/mygpu_attribute_plane_worker.v"
    "${repo_dir}/rtl/mygpu_varying_setup.v"
    "${repo_dir}/rtl/mygpu_framebuffer_writer.v"
    "${repo_dir}/rtl/mygpu_triangle_setup.v"
)

detect_raster_version() {
    local version
    local version_symbol="RASTER_VERSION_STABLE"

    if [[ "${raster_architecture}" == "fury" ]]; then
        version_symbol="RASTER_VERSION_FURY"
    fi

    version="$(
        sed -n "s/.*${version_symbol} *= *32'h\([0-9A-Fa-f_]*\).*/0x\1/p" \
            "${repo_dir}/rtl/mygpu_raster_core.v" |
        head -n 1 |
        tr -d '_' |
        tr 'A-F' 'a-f'
    )"

    if [[ -z "${version}" ]]; then
        echo "ERROR: could not detect RASTER_VERSION in rtl/mygpu_raster_core.v" >&2
        exit 1
    fi

    printf '%s\n' "${version}"
}

case "${incremental}" in
    1|true|TRUE|yes|YES|on|ON)
        incremental=1
        ;;
    0|false|FALSE|no|NO|off|OFF|"")
        incremental=0
        ;;
    *)
        echo "Invalid INCREMENTAL value: ${incremental}" >&2
        exit 2
        ;;
esac

case "${force_ooc}" in
    1|true|TRUE|yes|YES|on|ON)
        force_ooc=1
        ;;
    0|false|FALSE|no|NO|off|OFF|"")
        force_ooc=0
        ;;
    *)
        echo "Invalid FORCE_OOC value: ${force_ooc}" >&2
        exit 2
        ;;
esac

case "${impl_mode}" in
    normal|NORMAL)
        impl_mode="normal"
        ;;
    fast|FAST|quick|QUICK)
        impl_mode="fast"
        ;;
    *)
        echo "Invalid BITSTREAM_MODE value: ${impl_mode}" >&2
        exit 2
        ;;
esac
requested_impl_mode="${impl_mode}"

case "${fast_update_ref}" in
    1|true|TRUE|yes|YES|on|ON)
        fast_update_ref=1
        ;;
    0|false|FALSE|no|NO|off|OFF|"")
        fast_update_ref=0
        ;;
    *)
        echo "Invalid FAST_UPDATE_REF value: ${fast_update_ref}" >&2
        exit 2
        ;;
esac

case "${fast_full_mode}" in
    normal|NORMAL|fallback|FALLBACK)
        fast_full_mode="normal"
        ;;
    allow|ALLOW|force|FORCE)
        fast_full_mode="allow"
        ;;
    fail|FAIL|error|ERROR)
        fast_full_mode="fail"
        ;;
    *)
        echo "Invalid FAST_FULL_MODE value: ${fast_full_mode}" >&2
        echo "Use normal, allow, or fail." >&2
        exit 2
        ;;
esac

if [[ ! "${jobs}" =~ ^[1-9][0-9]*$ ]]; then
    echo "Invalid JOBS value: ${jobs}" >&2
    exit 2
fi

if [[ ! "${gpu_clock_mhz}" =~ ^[0-9]+([.][0-9]+)?$ ]] ||
    [[ ! "${tmu_clock_mhz}" =~ ^[0-9]+([.][0-9]+)?$ ]]; then
    echo "Invalid GPU/TMU clock frequency: ${gpu_clock_mhz}/${tmu_clock_mhz} MHz" >&2
    exit 2
fi
LC_NUMERIC=C printf -v gpu_clock_mhz '%.3f' "${gpu_clock_mhz}"
LC_NUMERIC=C printf -v tmu_clock_mhz '%.3f' "${tmu_clock_mhz}"
case "${raster_architecture}" in
    standard|fury) ;;
    *) echo "Invalid RASTER_ARCHITECTURE: ${raster_architecture}" >&2; exit 1 ;;
esac
case "${corruption_diagnostics}" in
    0|1) ;;
    *) echo "Invalid CORRUPTION_DIAGNOSTICS: ${corruption_diagnostics}" >&2; exit 2 ;;
esac
if [[ "${corruption_diagnostics}" == 1 &&
      ( "${raster_architecture}" != fury || "${gpu_clock_mhz}" != 100.000 ||
        "${tmu_clock_mhz}" != 120.000 ) ]]; then
    echo "Corruption diagnostics require the Fury debug 100/120 MHz profile." >&2
    exit 2
fi
clock_profile="gpu_mhz=${gpu_clock_mhz};tmu_mhz=${tmu_clock_mhz};architecture=${raster_architecture};corruption_debug=${corruption_diagnostics}"
raster_version="$(detect_raster_version)"

if [[ ! -x "${vivado}" ]]; then
    echo "Vivado not found or not executable: ${vivado}" >&2
    echo "Set VIVADO=/path/to/vivado and rerun." >&2
    exit 1
fi

# Vivado does not select its Ubuntu/24 compatibility libraries on Ubuntu 26.
# Keep direct script invocations consistent with the Makefile FPGA targets.
vivado_runtime="$(dirname "${vivado}")/../lib/lnx64.o/Ubuntu/24"
if [[ -f "${vivado_runtime}/libncurses.so.5" ]]; then
    export LD_LIBRARY_PATH="${vivado_runtime}${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}"
fi

if [[ "${GROAD_BUILD_LIMITED:-0}" != 1 ]]; then
    exec bash "${script_dir}/limit_build_resources.sh" bash "${BASH_SOURCE[0]}" "${original_args[@]}"
fi
bash "${script_dir}/limit_build_resources.sh" --check-only

# New Vivado releases put generated BD products in .gen instead of .srcs.
resolve_bd_product() {
    local relative="$1" candidate
    local matches=()
    for candidate in \
        "${project_dir}/${project_name}.gen/sources_1/bd/design_1/${relative}" \
        "${project_dir}/${project_name}.srcs/sources_1/bd/design_1/${relative}"; do
        [[ ! -f "${candidate}" ]] || matches+=("${candidate}")
    done
    if [[ ${#matches[@]} != 1 ]]; then
        echo "Expected exactly one generated BD product: ${relative}; found ${#matches[@]}" >&2
        return 1
    fi
    printf '%s\n' "${matches[0]}"
}

timing_report_is_clean() {
    local report="$1"

    [[ -f "${report}" ]] && ! grep -q "Timing constraints are not met" "${report}"
}

checkpoint_is_marked_clean() {
    local checkpoint="$1"

    [[ -f "${checkpoint}" ]] &&
        [[ -f "${incremental_ok_file}" ]] &&
        [[ ! "${checkpoint}" -nt "${incremental_ok_file}" ]] &&
        grep -qx "timing_clean=1" "${incremental_ok_file}" &&
        { ! grep -q '^topology_version=' "${incremental_ok_file}" ||
          grep -qx "topology_version=${topology_version}" "${incremental_ok_file}"; }
}

checkpoint_raster_version() {
    if [[ -f "${incremental_ok_file}" ]]; then
        sed -n 's/^raster_version=//p' "${incremental_ok_file}" | tail -n 1
    fi
}

raster_sources_newer_than_checkpoint() {
    local checkpoint="$1"
    local dep

    for dep in "${raster_rtl_dependencies[@]}"; do
        if [[ -f "${dep}" && "${dep}" -nt "${checkpoint}" ]]; then
            return 0
        fi
    done

    return 1
}

incremental_reuse_was_rejected() {
    local log_file="$1"

    [[ -f "${log_file}" ]] &&
        grep -q "Flow is switching to default flow due to incremental criteria not met" "${log_file}"
}

require_xci_value() {
    local xci_file="$1"
    local xci_label="$2"
    local reference_id="$3"
    local expected="$4"

    if [[ ! -f "${xci_file}" ]]; then
        echo "ERROR: generated ${xci_label} XCI is missing: ${xci_file}" >&2
        exit 1
    fi

    python3 "${script_dir}/check_xci_value.py" \
        "${xci_file}" "${xci_label}" "${reference_id}" "${expected}"
}

require_xdma_xci_value() {
    require_xci_value "${xdma_xci}" "XDMA" "$1" "$2"
}

require_xdma_pcie_xci_value() {
    require_xci_value "${xdma_pcie_xci}" "XDMA PCIe hard block" "$1" "$2"
}

needs_project_regen=0
regen_reason=""
if [[ ! -f "${project_file}" ]]; then
    needs_project_regen=1
    regen_reason="project file is missing"
elif [[ ! -f "${bd_file}" ]]; then
    needs_project_regen=1
    regen_reason="block design is missing"
elif [[ -f "${topology_marker}" ]] &&
    [[ "$(tr -d '[:space:]' <"${topology_marker}")" != "${topology_version}" ]]; then
    needs_project_regen=1
    regen_reason="project topology version changed"
elif [[ ! -f "${clock_profile_marker}" ]]; then
    needs_project_regen=1
    regen_reason="project clock profile marker is missing"
elif [[ "$(tr -d '\n\r' <"${clock_profile_marker}")" != "${clock_profile}" ]]; then
    needs_project_regen=1
    regen_reason="project clock profile changed"
# Topology 15 restores the raster hierarchy as an independent DDR master while
# retaining the pure-DMA XDMA configuration proven by topology 14.
elif ! grep -q "raster_core_0" "${bd_file}"; then
    needs_project_regen=1
    regen_reason="block design does not contain raster_core_0"
elif ! grep -q "diag_regs_0" "${bd_file}"; then
    needs_project_regen=1
    regen_reason="block design does not contain AXI-Lite diagnostics"
elif grep -q "xdma_0_S_AXI_B" "${bd_file}"; then
    needs_project_regen=1
    regen_reason="block design still contains XDMA S_AXI_B"
elif grep -q "M_AXI_HOST" "${bd_file}"; then
    needs_project_regen=1
    regen_reason="block design still contains raster M_AXI_HOST"
fi

if [[ "${needs_project_regen}" == "0" && ! -f "${topology_marker}" ]]; then
    printf '%s\n' "${topology_version}" >"${topology_marker}"
    echo "Adopted existing validated project as topology version ${topology_version}."
fi

if [[ "${needs_project_regen}" == "1" ]]; then
    echo "Regenerating Vivado project: ${regen_reason}"
    "${vivado}" -mode batch -nojournal -nolog -notrace \
        -source "${repo_dir}/scripts/create_project.tcl" \
        -tclargs "${project_dir}" "${gpu_clock_mhz}" "${tmu_clock_mhz}" "${raster_architecture}" "${corruption_diagnostics}"
    regenerated_project=1
fi

raster_synth_wrapper="$(resolve_bd_product ip/design_1_raster_core_0_0/synth/design_1_raster_core_0_0.v)"
diag_synth_wrapper="$(resolve_bd_product ip/design_1_diag_regs_0_0/synth/design_1_diag_regs_0_0.v)"
recovery_synth_wrapper="$(resolve_bd_product ip/design_1_recovery_bridge_0_0/synth/design_1_recovery_bridge_0_0.v)"
xdma_monitor_synth_wrapper="$(resolve_bd_product ip/design_1_xdma_axi_monitor_0_0/synth/design_1_xdma_axi_monitor_0_0.v)"
ddr_monitor_synth_wrapper="$(resolve_bd_product ip/design_1_ddr_axi_monitor_0_0/synth/design_1_ddr_axi_monitor_0_0.v)"

bd_hdl_wrapper="$(resolve_bd_product hdl/design_1_wrapper.v)"
xdma_xci="$(resolve_bd_product ip/design_1_xdma_0_0/design_1_xdma_0_0.xci)"
xdma_pcie_xci="$(resolve_bd_product ip/design_1_xdma_0_0/ip_0/design_1_xdma_0_0_pcie4_ip.xci)"

# BAR0 is a 128 KiB AXI-Lite/user aperture. In pure-DMA mode Vivado fixes the
# internal XDMA configuration BAR1 at 64 KiB. The driver requires only 32 KiB
# (XDMA_BAR_SIZE), with its identifiers at offsets 0x2000 and 0x3000.
require_xdma_xci_value "PARAM_VALUE.pf0_bar0_enabled" "true"
require_xdma_xci_value "PARAM_VALUE.en_dma_and_bridge" "false"
require_xdma_xci_value "PARAM_VALUE.functional_mode" "DMA"
require_xdma_xci_value "PARAM_VALUE.en_axi_slave_if" "false"
require_xdma_xci_value "PARAM_VALUE.pf0_bar0_scale" "Kilobytes"
require_xdma_xci_value "PARAM_VALUE.pf0_bar0_size" "128"
require_xdma_xci_value "PARAM_VALUE.pf0_bar1_enabled" "true"
require_xdma_xci_value "PARAM_VALUE.pf0_bar1_scale" "Kilobytes"
require_xdma_xci_value "PARAM_VALUE.pf0_bar1_size" "64"
require_xdma_xci_value "PARAM_VALUE.axilite_master_scale" "Kilobytes"
require_xdma_xci_value "PARAM_VALUE.axilite_master_size" "128"
require_xdma_xci_value "MODELPARAM_VALUE.AXILITE_MASTER_APERTURE_SIZE" "0x0A"
require_xdma_xci_value "MODELPARAM_VALUE.BARLITE_EXT_PF0" "0x01"
require_xdma_xci_value "MODELPARAM_VALUE.BARLITE_INT_PF0" "0x02"
require_xdma_pcie_xci_value "PARAM_VALUE.pf0_bar0_scale" "Kilobytes"
require_xdma_pcie_xci_value "PARAM_VALUE.pf0_bar0_size" "128"
require_xdma_pcie_xci_value "MODELPARAM_VALUE.PF0_BAR0_APERTURE_SIZE" "0x00A"
require_xdma_pcie_xci_value "PARAM_VALUE.pf0_bar1_scale" "Kilobytes"
require_xdma_pcie_xci_value "PARAM_VALUE.pf0_bar1_size" "64"
require_xdma_pcie_xci_value "MODELPARAM_VALUE.PF0_BAR1_APERTURE_SIZE" "0x009"

if [[ "${incremental}" == "1" ]]; then
    incremental_checkpoint="${incremental_dir}/design_1_wrapper_routed_ref.dcp"
    echo "Raster RTL version: ${raster_version}"
    if [[ "${regenerated_project}" == "1" ]]; then
        echo "Project topology was regenerated; not reusing the previous routed checkpoint."
        incremental_checkpoint=""
    elif [[ -f "${incremental_checkpoint}" ]]; then
        if incremental_reuse_was_rejected "${impl_run_log}" &&
            [[ -f "${routed_checkpoint}" ]] &&
            [[ "${incremental_checkpoint}" -nt "${routed_checkpoint}" ]]; then
            echo "Incremental requested, but the saved checkpoint was produced after Vivado rejected incremental reuse."
            echo "Running a normal implementation instead of reusing that checkpoint."
            incremental_checkpoint=""
        elif ! checkpoint_is_marked_clean "${incremental_checkpoint}"; then
            echo "Incremental requested, but saved checkpoint is not marked timing-clean."
            echo "Running a normal implementation to seed a trusted reference."
            incremental_checkpoint=""
        else
            if ! grep -q '^topology_version=' "${incremental_ok_file}"; then
                echo "topology_version=${topology_version}" >>"${incremental_ok_file}"
                echo "Adopted existing timing-clean checkpoint as topology version ${topology_version}."
            fi
            checkpoint_version="$(checkpoint_raster_version)"
            if [[ -n "${checkpoint_version}" && "${checkpoint_version}" != "${raster_version}" ]]; then
                echo "Using timing-clean checkpoint from raster_version=${checkpoint_version} as the physical reference for raster_version=${raster_version}."
                echo "The block-design interface will be checked again inside Vivado before incremental implementation."
            fi
            echo "Using existing incremental checkpoint: ${incremental_checkpoint}"
        fi
    elif [[ -f "${routed_checkpoint}" ]]; then
        if incremental_reuse_was_rejected "${impl_run_log}"; then
            echo "Incremental requested, but the previous routed checkpoint came from a rejected incremental fallback."
            echo "Not seeding a new incremental reference from that routed checkpoint."
            incremental_checkpoint=""
        elif raster_sources_newer_than_checkpoint "${routed_checkpoint}"; then
            echo "Incremental requested, but the previous routed checkpoint is older than raster RTL sources."
            echo "Running a normal implementation instead of seeding from a stale routed checkpoint."
            incremental_checkpoint=""
        elif [[ "${impl_mode}" == "fast" ]] && ! timing_report_is_clean "${timing_summary}"; then
            echo "Fast incremental requested, but the current routed checkpoint has no clean timing report; running a normal seed implementation."
            incremental_checkpoint=""
        else
            mkdir -p "${incremental_dir}"
            cp -f "${routed_checkpoint}" "${incremental_checkpoint}"
            if timing_report_is_clean "${timing_summary}"; then
                {
                    echo "timing_clean=1"
                    echo "raster_version=${raster_version}"
                    echo "topology_version=${topology_version}"
                    echo "source=${routed_checkpoint}"
                    echo "created=$(date -Is)"
                } >"${incremental_ok_file}"
            fi
            echo "Incremental checkpoint copied: ${incremental_checkpoint}"
        fi
    else
        echo "Incremental requested, but no routed checkpoint exists yet; running full implementation."
        incremental_checkpoint=""
    fi
fi

if [[ "${impl_mode}" == "fast" && "${incremental}" == "1" && -z "${incremental_checkpoint}" ]]; then
    case "${fast_full_mode}" in
        normal)
            echo "Fast incremental requested, but no valid routed checkpoint is available."
            echo "Falling back to normal implementation to seed a working incremental reference."
            echo "Set FAST_FULL_MODE=allow to force a risky fast full build, or FAST_FULL_MODE=fail to stop instead."
            impl_mode="normal"
            ;;
        fail)
            echo "Fast incremental requested, but no valid routed checkpoint is available." >&2
            echo "Run 'make bitstream-incremental' once to seed the checkpoint, or use FAST_FULL_MODE=allow to force a risky fast full build." >&2
            exit 1
            ;;
        allow)
            echo "WARN: forcing fast full implementation without a routed checkpoint. This can produce timing-unsafe bitstreams."
            ;;
    esac
fi

if [[ "${gpu_clock_mhz}" == "400.000" &&
      "${tmu_clock_mhz}" == "480.000" ]]; then
    export FURY_PREFLIGHT_CORE_TCL="${fury_preflight_core_tcl}"
    export FURY_PREFLIGHT_REPORT_DIR="${fury_preflight_report_dir}"
fi

tcl_file="$(mktemp /tmp/ku5p_build_bitstream.XXXXXX.tcl)"
trap 'rm -f "${tcl_file}"' EXIT

cat >"${tcl_file}" <<TCL
set resource_limits_tcl [file normalize "${script_dir}/vivado_resource_limits.tcl"]
source \$resource_limits_tcl
open_project [file normalize "${project_file}"]

set repo_dir [file normalize "${repo_dir}"]
set raster_core_rtl_file [file normalize [file join \$repo_dir rtl mygpu_raster_core.v]]
set vertex_lighting_rtl_file [file normalize [file join \$repo_dir rtl mygpu_vertex_lighting.v]]
set vertex_lighting_alu_rtl_file [file normalize [file join \$repo_dir rtl mygpu_vertex_lighting_alu.v]]
set vertex_lighting_mmio_rtl_file [file normalize [file join \$repo_dir rtl mygpu_vertex_lighting_mmio.v]]
set control_addr_decode_rtl_file [file normalize [file join \$repo_dir rtl mygpu_control_addr_decode.v]]
set axi_control_slave_rtl_file [file normalize [file join \$repo_dir rtl mygpu_axi_control_slave.v]]
set axi_control_cdc_rtl_file [file normalize [file join \$repo_dir rtl mygpu_axi_control_cdc.v]]
set control_read_engine_rtl_file [file normalize [file join \$repo_dir rtl mygpu_control_read_engine.v]]
set control_read_mux_rtl_file [file normalize [file join \$repo_dir rtl mygpu_control_read_mux.v]]
set control_regs_rtl_file [file normalize [file join \$repo_dir rtl mygpu_control_regs.v]]
set axi_r_skid_buffer_rtl_file [file normalize [file join \$repo_dir rtl mygpu_axi_r_skid_buffer.v]]
set elastic_fifo2_rtl_file [file normalize [file join \$repo_dir rtl mygpu_elastic_fifo2.v]]
set tile_metadata_store_rtl_file [file normalize [file join \$repo_dir rtl mygpu_tile_metadata_store.v]]
set tile_bin_storage_rtl_file [file normalize [file join \$repo_dir rtl mygpu_tile_bin_storage.v]]
set tile_page_prefetch_rtl_file [file normalize [file join \$repo_dir rtl mygpu_tile_page_prefetch.v]]
set texture_descriptor_cache_rtl_file [file normalize [file join \$repo_dir rtl mygpu_texture_descriptor_cache.v]]
set descriptor_observer_rtl_file [file normalize [file join \$repo_dir rtl mygpu_descriptor_observer.v]]
set axi_aw_hold_rtl_file [file normalize [file join \$repo_dir rtl mygpu_axi_aw_hold.v]]
set framebuffer_clear_rtl_file [file normalize [file join \$repo_dir rtl mygpu_framebuffer_clear.v]]
set streaming_tile_backend_lane_rtl_file [file normalize [file join \$repo_dir rtl mygpu_streaming_tile_backend_lane.v]]
set sync_ram_rtl_file [file normalize [file join \$repo_dir rtl mygpu_sync_ram.v]]
set sync_uram_rtl_file [file normalize [file join \$repo_dir rtl mygpu_sync_uram.v]]
set streaming_tile_renderer_rtl_file [file normalize [file join \$repo_dir rtl mygpu_streaming_tile_renderer.v]]
set tile_coverage_rtl_file [file normalize [file join \$repo_dir rtl mygpu_tile_coverage.v]]
set async_fifo_rtl_file [file normalize [file join \$repo_dir rtl mygpu_async_fifo.v]]
set texture_clock_bridge_rtl_file [file normalize [file join \$repo_dir rtl mygpu_texture_clock_bridge.v]]
set raster_stall_counters_rtl_file [file normalize [file join \$repo_dir rtl mygpu_raster_stall_counters.v]]
set setup_cache_bank_rtl_file [file normalize [file join \$repo_dir rtl mygpu_setup_cache_bank.v]]
set setup_cache_rtl_file [file normalize [file join \$repo_dir rtl mygpu_setup_cache.v]]
set tile_store_bram_rtl_file [file normalize [file join \$repo_dir rtl mygpu_tile_store_bram.v]]
set pixel_write_probe_rtl_file [file normalize [file join \$repo_dir rtl mygpu_pixel_write_probe.v]]
set dsp_mul_pipeline_rtl_file [file normalize [file join \$repo_dir rtl mygpu_dsp_mul_pipeline.v]]
set abs_pair_pipeline_rtl_file [file normalize [file join \$repo_dir rtl mygpu_abs_pair_pipeline.v]]
set fixed_round_pipeline_rtl_file [file normalize [file join \$repo_dir rtl mygpu_fixed_round_pipeline.v]]
set perspective_math_pipeline_rtl_file [file normalize [file join \$repo_dir rtl mygpu_perspective_math_pipeline.v]]
set plane_start_evaluator_rtl_file [file normalize [file join \$repo_dir rtl mygpu_plane_start_evaluator.v]]
set perspective_pipeline_rtl_file [file normalize [file join \$repo_dir rtl mygpu_perspective_pipeline.v]]
set signed_divider_rtl_file [file normalize [file join \$repo_dir rtl mygpu_signed_divider.v]]
set vertex_quotient_fraction_rtl_file [file normalize [file join \$repo_dir rtl mygpu_vertex_quotient_fraction.v]]
set vertex_quotient_lane_rtl_file [file normalize [file join \$repo_dir rtl mygpu_vertex_quotient_lane.v]]
set vertex_transform_stream_rtl_file [file normalize [file join \$repo_dir rtl mygpu_vertex_transform_stream.v]]
set vertex_transform_compact_stream_rtl_file [file normalize [file join \$repo_dir rtl mygpu_vertex_transform_compact_stream.v]]
set vertex_transform_rtl_file [file normalize [file join \$repo_dir rtl mygpu_vertex_transform.v]]
set viewport_transform_rtl_file [file normalize [file join \$repo_dir rtl mygpu_viewport_transform.v]]
set homogeneous_clipper_rtl_file [file normalize [file join \$repo_dir rtl mygpu_homogeneous_clipper.v]]
set primitive_assembler_rtl_file [file normalize [file join \$repo_dir rtl mygpu_primitive_assembler.v]]
set geometry_frontend_rtl_file [file normalize [file join \$repo_dir rtl mygpu_geometry_frontend.v]]
set geometry_trace_writer_rtl_file [file normalize [file join \$repo_dir rtl mygpu_geometry_trace_writer.v]]
set vram_present_blit_rtl_file [file normalize [file join \$repo_dir rtl mygpu_vram_present_blit.v]]
set fragment_pipeline_rtl_file [file normalize [file join \$repo_dir rtl mygpu_fragment_pipeline.v]]
set tile_raster_lane_rtl_file [file normalize [file join \$repo_dir rtl mygpu_tile_raster_lane.v]]
set shared_tmu_cluster_rtl_file [file normalize [file join \$repo_dir rtl mygpu_shared_tmu_cluster.v]]
set color_lerp_pipeline_rtl_file [file normalize [file join \$repo_dir rtl mygpu_color_lerp_pipeline.v]]
set texture_nearest_frontend_rtl_file [file normalize [file join \$repo_dir rtl mygpu_texture_nearest_frontend.v]]
set texture_l1_store_rtl_file [file normalize [file join \$repo_dir rtl mygpu_texture_l1_store.v]]
set palette_ram_rtl_file [file normalize [file join \$repo_dir rtl mygpu_palette_ram.v]]
set fury_mip_offset_rom_rtl_file [file normalize [file join \$repo_dir rtl mygpu_fury_mip_offset_rom.v]]
set fury_mip_offset_low_mem_file [file normalize [file join \$repo_dir rtl mygpu_fury_mip_offset_low.mem]]
set fury_mip_offset_high_mem_file [file normalize [file join \$repo_dir rtl mygpu_fury_mip_offset_high.mem]]
set fury_lod_input_pipeline_rtl_file [file normalize [file join \$repo_dir rtl mygpu_fury_lod_input_pipeline.v]]
set fury_lod_pipeline_rtl_file [file normalize [file join \$repo_dir rtl mygpu_fury_lod_pipeline.v]]
set fury_texture_address_pipeline_rtl_file [file normalize [file join \$repo_dir rtl mygpu_fury_texture_address_pipeline.v]]
set fury_bilinear_stream_rtl_file [file normalize [file join \$repo_dir rtl mygpu_fury_bilinear_stream.v]]
set fury_texture_unit_rtl_file [file normalize [file join \$repo_dir rtl mygpu_fury_texture_unit.v]]
set texture_cache_rtl_file [file normalize [file join \$repo_dir rtl mygpu_texture_cache.v]]
set texture_read_arbiter_rtl_file [file normalize [file join \$repo_dir rtl mygpu_texture_read_arbiter.v]]
set attribute_setup_rtl_file [file normalize [file join \$repo_dir rtl mygpu_attribute_setup.v]]
set attribute_plane_worker_rtl_file [file normalize [file join \$repo_dir rtl mygpu_attribute_plane_worker.v]]
set varying_setup_rtl_file [file normalize [file join \$repo_dir rtl mygpu_varying_setup.v]]
set framebuffer_writer_rtl_file [file normalize [file join \$repo_dir rtl mygpu_framebuffer_writer.v]]
set triangle_setup_rtl_file [file normalize [file join \$repo_dir rtl mygpu_triangle_setup.v]]
set axi_debug_monitor_rtl_file [file normalize [file join \$repo_dir rtl mygpu_axi_debug_monitor.v]]
set recovery_bridge_rtl_file [file normalize [file join \$repo_dir rtl mygpu_axi_recovery_bridge.v]]
set recovery_controller_rtl_file [file normalize [file join \$repo_dir rtl mygpu_recovery_controller.v]]
set diag_rtl_file [file normalize [file join \$repo_dir rtl axi_lite_status_regs.v]]
set raster_core_rtl_files [list \
    \$raster_core_rtl_file \
    \$vertex_lighting_rtl_file \
    \$vertex_lighting_alu_rtl_file \
    \$vertex_lighting_mmio_rtl_file \
    \$control_addr_decode_rtl_file \
    \$axi_control_slave_rtl_file \
    \$axi_control_cdc_rtl_file \
    \$control_read_engine_rtl_file \
    \$control_read_mux_rtl_file \
    \$control_regs_rtl_file \
    \$axi_r_skid_buffer_rtl_file \
    \$elastic_fifo2_rtl_file \
    \$tile_metadata_store_rtl_file \
    \$tile_bin_storage_rtl_file \
    \$tile_page_prefetch_rtl_file \
    \$texture_descriptor_cache_rtl_file \
    \$descriptor_observer_rtl_file \
    \$axi_aw_hold_rtl_file \
    \$framebuffer_clear_rtl_file \
    \$streaming_tile_backend_lane_rtl_file \
    \$sync_ram_rtl_file \
    \$sync_uram_rtl_file \
    \$streaming_tile_renderer_rtl_file \
    \$tile_coverage_rtl_file \
    \$async_fifo_rtl_file \
    \$texture_clock_bridge_rtl_file \
    \$raster_stall_counters_rtl_file \
    \$setup_cache_bank_rtl_file \
    \$setup_cache_rtl_file \
    \$tile_store_bram_rtl_file \
    \$pixel_write_probe_rtl_file \
    \$dsp_mul_pipeline_rtl_file \
    \$abs_pair_pipeline_rtl_file \
    \$fixed_round_pipeline_rtl_file \
    \$perspective_math_pipeline_rtl_file \
    \$plane_start_evaluator_rtl_file \
    \$perspective_pipeline_rtl_file \
    \$signed_divider_rtl_file \
    \$vertex_quotient_fraction_rtl_file \
    \$vertex_quotient_lane_rtl_file \
    \$vertex_transform_stream_rtl_file \
    \$vertex_transform_compact_stream_rtl_file \
    \$vertex_transform_rtl_file \
    \$viewport_transform_rtl_file \
    \$homogeneous_clipper_rtl_file \
    \$primitive_assembler_rtl_file \
    \$geometry_frontend_rtl_file \
    \$geometry_trace_writer_rtl_file \
    \$vram_present_blit_rtl_file \
    \$fragment_pipeline_rtl_file \
    \$tile_raster_lane_rtl_file \
    \$shared_tmu_cluster_rtl_file \
    \$color_lerp_pipeline_rtl_file \
    \$texture_nearest_frontend_rtl_file \
    \$texture_l1_store_rtl_file \
    \$palette_ram_rtl_file \
    \$fury_mip_offset_rom_rtl_file \
    \$fury_lod_input_pipeline_rtl_file \
    \$fury_lod_pipeline_rtl_file \
    \$fury_texture_address_pipeline_rtl_file \
    \$fury_bilinear_stream_rtl_file \
    \$fury_texture_unit_rtl_file \
    \$texture_cache_rtl_file \
    \$texture_read_arbiter_rtl_file \
    \$attribute_setup_rtl_file \
    \$attribute_plane_worker_rtl_file \
    \$varying_setup_rtl_file \
    \$framebuffer_writer_rtl_file \
    \$triangle_setup_rtl_file]
# XDMA remains pure DMA. The rasterizer is a separate DDR4 master and therefore
# needs its complete RTL hierarchy in the active fileset.
set rtl_files [concat \$raster_core_rtl_files [list \
    \$axi_debug_monitor_rtl_file \
    \$recovery_bridge_rtl_file \
    \$recovery_controller_rtl_file \
    \$diag_rtl_file]]
set fury_mip_init_files [list \
    \$fury_mip_offset_low_mem_file \
    \$fury_mip_offset_high_mem_file]

# These files were removed from rtl/ when the design became streaming-only.
# Keep their paths here so existing Vivado projects drop stale fileset entries.
set legacy_rtl_files [list \
    [file normalize [file join \$repo_dir rtl axi_triangle_framebuffer.v]] \
    [file normalize [file join \$repo_dir rtl mygpu_geometry_vertex_cache.v]] \
    [file normalize [file join \$repo_dir rtl mygpu_scene_addr_decode.v]] \
    [file normalize [file join \$repo_dir rtl mygpu_axi_scene_slave.v]] \
    [file normalize [file join \$repo_dir rtl mygpu_cached_tile_renderer.v]] \
    [file normalize [file join \$repo_dir rtl mygpu_scene_store.v]] \
    [file normalize [file join \$repo_dir rtl mygpu_tile_frontend.v]] \
    [file normalize [file join \$repo_dir rtl mygpu_tile_scheduler.v]] \
    [file normalize [file join \$repo_dir rtl mygpu_tile_dispatcher4.v]] \
    [file normalize [file join \$repo_dir rtl mygpu_tile_backend_lane.v]] \
    [file normalize [file join \$repo_dir rtl mygpu_tile_rasterizer.v]] \
    [file normalize [file join \$repo_dir rtl mygpu_framebuffer_clearer.v]] \
    [file normalize [file join \$repo_dir rtl mygpu_axi_write_arbiter2.v]] \
    [file normalize [file join \$repo_dir rtl mygpu_axi_write_arbiter4.v]] \
    [file normalize [file join \$repo_dir rtl mygpu_valid_slice.v]] \
    [file normalize [file join \$repo_dir rtl mygpu_tile_binner.v]] \
    [file normalize [file join \$repo_dir rtl mygpu_tile_list_store.v]] \
    [file normalize [file join \$repo_dir rtl mygpu_raster_pixel2.v]]]

foreach legacy_rtl_file \$legacy_rtl_files {
    set legacy_sources [get_files -quiet \$legacy_rtl_file]
    if {[llength \$legacy_sources] != 0} {
        puts "Removing inactive legacy RTL source: \$legacy_rtl_file"
        remove_files \$legacy_sources
    }
}

foreach rtl_file \$rtl_files {
    if {![file exists \$rtl_file]} {
        error "Missing RTL source: \$rtl_file"
    }

    if {[llength [get_files -quiet \$rtl_file]] == 0} {
        puts "Adding RTL source: \$rtl_file"
        add_files -norecurse \$rtl_file
    }
}
foreach fury_mip_init_file \$fury_mip_init_files {
    if {![file exists \$fury_mip_init_file]} {
        error "Missing Fury mip initialization file: \$fury_mip_init_file"
    }
    if {[llength [get_files -quiet \$fury_mip_init_file]] == 0} {
        puts "Adding Fury mip initialization file: \$fury_mip_init_file"
        add_files -norecurse \$fury_mip_init_file
    }
    set_property FILE_TYPE {Memory Initialization Files} \
        [get_files -quiet \$fury_mip_init_file]
}
update_compile_order -fileset sources_1

proc try_set_run_property {run prop value} {
    if {[catch {set_property \$prop \$value \$run} msg]} {
        puts "WARN: could not set \$prop=\$value: \$msg"
    } else {
        puts "Run property: \$prop=\$value"
    }
}

source [file join \$repo_dir scripts ooc_source_cache.tcl]
source [file join \$repo_dir scripts bd_module_reference.tcl]

proc safe_bd_prop {obj prop} {
    if {[catch {get_property \$prop \$obj} value]} {
        return ""
    }
    return \$value
}

proc bd_selected_props {obj props} {
    set values {}
    foreach prop \$props {
        lappend values "\$prop=[safe_bd_prop \$obj \$prop]"
    }
    return [join \$values ","]
}

proc bd_module_signature {cell_name} {
    if {[llength [get_bd_cells -quiet \$cell_name]] == 0} {
        return "MISSING:\$cell_name"
    }

    set sig {}
    foreach pin [lsort [get_bd_pins -quiet \${cell_name}/*]] {
        set name [safe_bd_prop \$pin NAME]
        set dir [safe_bd_prop \$pin DIR]
        set type [safe_bd_prop \$pin TYPE]
        set left [safe_bd_prop \$pin LEFT]
        set right [safe_bd_prop \$pin RIGHT]
        set cfg [bd_selected_props \$pin {CONFIG.FREQ_HZ CONFIG.POLARITY CONFIG.TYPE}]
        lappend sig "PIN:\$name:\$dir:\$type:\$left:\$right:\$cfg"
    }
    foreach intf_pin [lsort [get_bd_intf_pins -quiet \${cell_name}/*]] {
        set name [safe_bd_prop \$intf_pin NAME]
        set mode [safe_bd_prop \$intf_pin MODE]
        set vlnv [safe_bd_prop \$intf_pin VLNV]
        set cfg [bd_selected_props \$intf_pin {CONFIG.PROTOCOL CONFIG.DATA_WIDTH CONFIG.ADDR_WIDTH CONFIG.ID_WIDTH CONFIG.FREQ_HZ CONFIG.READ_WRITE_MODE}]
        lappend sig "INTF:\$name:\$mode:\$vlnv:\$cfg"
    }
    return [join [lsort \$sig] "\\n"]
}

set bd_interface_changed 0
set bd_files [get_files -quiet */design_1.bd]
if {[llength \$bd_files] == 0} {
    set bd_files [get_files -quiet design_1.bd]
}

if {[llength \$bd_files] > 0} {
    set bd_file [lindex \$bd_files 0]
    puts "Refreshing block design output products: \$bd_file"
    open_bd_design \$bd_file

    # Every repository module reference must refresh before generated products
    # or OOC reuse is considered; a warning here can silently reuse old RTL.
    foreach module_cell {raster_core_0 diag_regs_0 recovery_bridge_0 xdma_axi_monitor_0 ddr_axi_monitor_0} {
        set cells [get_bd_cells -quiet \$module_cell]
        if {[llength \$cells] != 1} {
            error "Required block-design module reference missing: \$module_cell"
        }
        set sig_before [bd_module_signature \$module_cell]
        refresh_bd_module_reference [lindex \$cells 0]
        set sig_after [bd_module_signature \$module_cell]
        if {\$sig_before ne \$sig_after} {
            set bd_interface_changed 1
            puts "Block design module interface changed: \$module_cell"
        }
    }

    validate_bd_design
    save_bd_design
    generate_target all \$bd_file
    create_ip_run \$bd_file
    update_compile_order -fileset sources_1
} else {
    error "design_1.bd not found; cannot refresh module_ref output products"
}

set wrapper_file [file normalize "${bd_hdl_wrapper}"]
if {[file exists \$wrapper_file] && [llength [get_files -quiet \$wrapper_file]] == 0} {
    puts "Adding block-design wrapper: \$wrapper_file"
    add_files -norecurse \$wrapper_file
}
set_property top design_1_wrapper [current_fileset]
update_compile_order -fileset sources_1
puts "Project top: [get_property top [current_fileset]]"

set obsolete_fury_xdc [get_files -quiet *mygpu_fury_400_480_routability.xdc]
if {[llength \$obsolete_fury_xdc] > 0} {
    puts "Removing obsolete relaxed Fury timing constraint: \$obsolete_fury_xdc"
    remove_files \$obsolete_fury_xdc
}
if {"${gpu_clock_mhz}" eq "400.000" && "${tmu_clock_mhz}" eq "480.000"} {
    puts "Fury physical clocks: GPU ${gpu_clock_mhz} MHz, TMU ${tmu_clock_mhz} MHz"
    puts "Fury timing contract: strict single-cycle setup and hold"
}

foreach synth_run [get_runs -quiet -filter {IS_SYNTHESIS == 1}] {
    set_property STEPS.SYNTH_DESIGN.TCL.PRE \$resource_limits_tcl \$synth_run
}
set ooc_runs [get_runs -quiet design_1_raster_core_0_0_synth_1]
if {[llength \$ooc_runs] > 0} {
    set ooc_run [lindex \$ooc_runs 0]
    set requested_impl_mode "${requested_impl_mode}"
    if {\$requested_impl_mode eq "fast"} {
        puts "Raster core OOC mode: fast synthesis"
        try_set_run_property \$ooc_run strategy Flow_RuntimeOptimized
        try_set_run_property \$ooc_run STEPS.SYNTH_DESIGN.ARGS.DIRECTIVE RuntimeOptimized
    } elseif {"${raster_architecture}" eq "fury"} {
        puts "Raster core OOC mode: Fury PerformanceOptimized directive"
        # Flow_PerfOptimized_high globally forces one-hot FSM encoding, keeps
        # equivalent registers and disables resource sharing.  On this large
        # core that adds thousands of registers and makes top-level routing
        # harder.  Match the independently validated Fury OOC synthesis: use
        # the PerformanceOptimized directive with otherwise default options.
        try_set_run_property \$ooc_run strategy {Vivado Synthesis Defaults}
        try_set_run_property \$ooc_run STEPS.SYNTH_DESIGN.ARGS.DIRECTIVE PerformanceOptimized
    } else {
        puts "Raster core OOC mode: area optimized for routability"
        try_set_run_property \$ooc_run strategy Flow_AreaOptimized_high
    }
    # Applying a strategy resets its Tcl hooks.
    set_property STEPS.SYNTH_DESIGN.TCL.PRE \$resource_limits_tcl \$ooc_run
    set ooc_dir [get_property DIRECTORY \$ooc_run]
    set ooc_dcp [file normalize [file join \$ooc_dir design_1_raster_core_0_0.dcp]]
    set ooc_manifest_file [file normalize [file join \$ooc_dir .groad_ooc_sources.sha256]]
    set raster_synth_wrapper_file [file normalize "${raster_synth_wrapper}"]
    set raster_ooc_dependencies [concat \
        \$raster_core_rtl_files \$fury_mip_init_files]
    lappend raster_ooc_dependencies \$raster_synth_wrapper_file
    set raster_ooc_salt "kind=raster;topology=${topology_version};clock=${clock_profile};mode=${requested_impl_mode};fury_perf_synth=v2;vivado=[version -short]"
    set ooc_manifest_before [source_content_manifest \$raster_ooc_dependencies \$raster_ooc_salt]
    set ooc_status [get_property STATUS \$ooc_run]
    set ooc_progress [get_property PROGRESS \$ooc_run]
    set force_ooc ${force_ooc}
    set rebuild_ooc \$force_ooc

    if {! \$rebuild_ooc} {
        if {![file exists \$ooc_dcp]} {
            set rebuild_ooc 1
        } elseif {\$ooc_progress ne "100%"} {
            set rebuild_ooc 1
        } elseif {[read_content_manifest \$ooc_manifest_file] ne \$ooc_manifest_before} {
            set rebuild_ooc 1
        }
    }

    if {\$rebuild_ooc} {
        if {\$force_ooc} {
            puts "Rebuilding Raster core OOC run: design_1_raster_core_0_0_synth_1 (forced)"
        } else {
            puts "Rebuilding Raster core OOC run: design_1_raster_core_0_0_synth_1"
        }
        file delete -force \$ooc_manifest_file
        reset_run design_1_raster_core_0_0_synth_1
        launch_runs design_1_raster_core_0_0_synth_1 -jobs ${jobs}
        wait_on_run design_1_raster_core_0_0_synth_1

        set ooc_status [get_property STATUS \$ooc_run]
        set ooc_progress [get_property PROGRESS \$ooc_run]
        puts "design_1_raster_core_0_0_synth_1 status: \$ooc_status (\$ooc_progress)"

        if {\$ooc_progress ne "100%"} {
            error "Raster core OOC synthesis failed: design_1_raster_core_0_0_synth_1 did not complete"
        }

        set ooc_manifest_after [source_content_manifest \$raster_ooc_dependencies \$raster_ooc_salt]
        if {\$ooc_manifest_after ne \$ooc_manifest_before} {
            error "Raster core sources changed during OOC synthesis; rerun the bitstream build"
        }
        if {![file exists \$ooc_dcp]} {
            error "Raster core OOC synthesis completed without producing \$ooc_dcp"
        }
        write_content_manifest \$ooc_manifest_file \$ooc_manifest_after
    } else {
        puts "Skipping Raster core OOC run: source content matches the existing DCP manifest"
        puts "design_1_raster_core_0_0_synth_1 status: \$ooc_status (\$ooc_progress)"
    }

    set ooc_manifest_final [source_content_manifest \$raster_ooc_dependencies \$raster_ooc_salt]
    if {[read_content_manifest \$ooc_manifest_file] ne \$ooc_manifest_final} {
        error "Raster core OOC DCP content manifest is stale after build: \$ooc_dcp"
    }
} else {
    puts "Raster core OOC run not found; continuing with project runs."
}

set diag_ooc_runs [get_runs -quiet design_1_diag_regs_0_0_synth_1]
if {[llength \$diag_ooc_runs] > 0} {
    set diag_ooc_run [lindex \$diag_ooc_runs 0]
    set diag_ooc_dir [get_property DIRECTORY \$diag_ooc_run]
    set diag_ooc_dcp [file normalize [file join \$diag_ooc_dir design_1_diag_regs_0_0.dcp]]
    set diag_ooc_manifest_file [file normalize [file join \$diag_ooc_dir .groad_ooc_sources.sha256]]
    set diag_synth_wrapper_file [file normalize "${diag_synth_wrapper}"]
    set diag_ooc_dependencies [list \$diag_rtl_file \$recovery_controller_rtl_file \$diag_synth_wrapper_file]
    set diag_ooc_salt "kind=diagnostics;topology=${topology_version};vivado=[version -short]"
    set diag_ooc_manifest_before [source_content_manifest \$diag_ooc_dependencies \$diag_ooc_salt]
    set diag_ooc_status [get_property STATUS \$diag_ooc_run]
    set diag_ooc_progress [get_property PROGRESS \$diag_ooc_run]
    set force_ooc ${force_ooc}
    set rebuild_diag_ooc \$force_ooc

    if {! \$rebuild_diag_ooc} {
        if {![file exists \$diag_ooc_dcp]} {
            set rebuild_diag_ooc 1
        } elseif {\$diag_ooc_progress ne "100%"} {
            set rebuild_diag_ooc 1
        } elseif {[read_content_manifest \$diag_ooc_manifest_file] ne \$diag_ooc_manifest_before} {
            set rebuild_diag_ooc 1
        }
    }

    if {\$rebuild_diag_ooc} {
        if {\$force_ooc} {
            puts "Rebuilding diagnostics OOC run: design_1_diag_regs_0_0_synth_1 (forced)"
        } else {
            puts "Rebuilding diagnostics OOC run: design_1_diag_regs_0_0_synth_1"
        }
        file delete -force \$diag_ooc_manifest_file
        reset_run design_1_diag_regs_0_0_synth_1
        launch_runs design_1_diag_regs_0_0_synth_1 -jobs ${jobs}
        wait_on_run design_1_diag_regs_0_0_synth_1

        set diag_ooc_status [get_property STATUS \$diag_ooc_run]
        set diag_ooc_progress [get_property PROGRESS \$diag_ooc_run]
        puts "design_1_diag_regs_0_0_synth_1 status: \$diag_ooc_status (\$diag_ooc_progress)"

        if {\$diag_ooc_progress ne "100%"} {
            error "Diagnostics OOC synthesis failed: design_1_diag_regs_0_0_synth_1 did not complete"
        }

        set diag_ooc_manifest_after [source_content_manifest \$diag_ooc_dependencies \$diag_ooc_salt]
        if {\$diag_ooc_manifest_after ne \$diag_ooc_manifest_before} {
            error "Diagnostics sources changed during OOC synthesis; rerun the bitstream build"
        }
        if {![file exists \$diag_ooc_dcp]} {
            error "Diagnostics OOC synthesis completed without producing \$diag_ooc_dcp"
        }
        write_content_manifest \$diag_ooc_manifest_file \$diag_ooc_manifest_after
    } else {
        puts "Skipping diagnostics OOC run: source content matches the existing DCP manifest"
        puts "design_1_diag_regs_0_0_synth_1 status: \$diag_ooc_status (\$diag_ooc_progress)"
    }

    set diag_ooc_manifest_final [source_content_manifest \$diag_ooc_dependencies \$diag_ooc_salt]
    if {[read_content_manifest \$diag_ooc_manifest_file] ne \$diag_ooc_manifest_final} {
        error "Diagnostics OOC DCP content manifest is stale after build: \$diag_ooc_dcp"
    }
} else {
    puts "Diagnostics OOC run not found; continuing with project runs."
}

foreach {module_name module_rtl wrapper_file} [list \
    recovery_bridge_0 \$recovery_bridge_rtl_file "${recovery_synth_wrapper}" \
    xdma_axi_monitor_0 \$axi_debug_monitor_rtl_file "${xdma_monitor_synth_wrapper}" \
    ddr_axi_monitor_0 \$axi_debug_monitor_rtl_file "${ddr_monitor_synth_wrapper}"] {
    set module_top "design_1_\${module_name}_0"
    set module_salt "kind=\$module_name;topology=${topology_version};clock=${clock_profile};vivado=[version -short]"
    ensure_content_ooc "\${module_top}_synth_1" "\${module_top}.dcp" \
        [list \$module_rtl [file normalize \$wrapper_file]] \
        \$module_salt ${force_ooc} ${jobs}
}

foreach candidate_run [get_runs -quiet] {
    set candidate_name [get_property NAME \$candidate_run]
    if {\$candidate_name eq "impl_1"} {
        continue
    }

    set candidate_dir [get_property DIRECTORY \$candidate_run]
    set candidate_status [get_property STATUS \$candidate_run]
    set candidate_progress [get_property PROGRESS \$candidate_run]
    set begin_marker [file join \$candidate_dir .vivado.begin.rst]
    set end_marker [file join \$candidate_dir .vivado.end.rst]
    set error_marker [file join \$candidate_dir .vivado.error.rst]

    set stale_marker 0
    if {[file exists \$begin_marker] && ![file exists \$end_marker] && ![file exists \$error_marker]} {
        set stale_marker 1
    }

    if {\$stale_marker || [string match -nocase "*running*" \$candidate_status] || [string match -nocase "*queued*" \$candidate_status]} {
        puts "Resetting stale run after interrupted build: \$candidate_name status=\$candidate_status progress=\$candidate_progress"
        reset_run \$candidate_name
    }
}

reset_run impl_1

set run [get_runs impl_1]
set incremental_checkpoint "${incremental_checkpoint}"
set impl_mode "${impl_mode}"
set requested_incremental "${incremental}"
set fast_full_mode "${fast_full_mode}"
set effective_impl_mode_file [file normalize "${effective_impl_mode_file}"]
if {\$incremental_checkpoint ne ""} {
    set incremental_checkpoint [file normalize \$incremental_checkpoint]
}

if {\$bd_interface_changed} {
    puts "Incremental mode: off because a module-reference interface changed"
    set incremental_checkpoint ""
}

if {\$impl_mode eq "fast" && \$requested_incremental eq "1" && \$incremental_checkpoint eq ""} {
    if {\$fast_full_mode eq "normal"} {
        puts "Fast incremental requested, but the effective checkpoint is empty after BD refresh."
        puts "Implementation mode fallback: normal"
        set impl_mode "normal"
    } elseif {\$fast_full_mode eq "fail"} {
        error "Fast incremental requested, but the effective checkpoint is empty after BD refresh."
    } else {
        puts "WARN: fast full implementation forced after BD refresh; timing risk is high."
    }
}

if {\$incremental_checkpoint ne "" && [file exists \$incremental_checkpoint]} {
    puts "Incremental checkpoint: \$incremental_checkpoint"
    if {[catch {config_implementation {autoIncr.Impl.RejectBehavior Terminate}} msg]} {
        puts "WARN: could not request incremental reject termination: \$msg"
    } else {
        puts "Incremental reject behavior: terminate instead of falling back to default flow"
    }
    set_property incremental_checkpoint \$incremental_checkpoint \$run
} else {
    puts "Incremental mode: off"
    catch {set_property incremental_checkpoint {} \$run}
}

if {\$impl_mode eq "fast"} {
    puts "Implementation mode: fast"

    try_set_run_property \$run strategy Flow_RuntimeOptimized
    try_set_run_property \$run STEPS.OPT_DESIGN.ARGS.DIRECTIVE RuntimeOptimized
    try_set_run_property \$run STEPS.PLACE_DESIGN.ARGS.DIRECTIVE Quick
    try_set_run_property \$run STEPS.PHYS_OPT_DESIGN.IS_ENABLED false
    try_set_run_property \$run STEPS.ROUTE_DESIGN.ARGS.DIRECTIVE Quick
    try_set_run_property \$run STEPS.POST_ROUTE_PHYS_OPT_DESIGN.IS_ENABLED false
} elseif {"${gpu_clock_mhz}" eq "400.000" &&
          "${tmu_clock_mhz}" eq "480.000"} {
    puts "Implementation mode: Fury timing optimized"

    # At 400/480 MHz the critical paths are dominated by routed net delay.
    # Preserve the stable profile's congestion strategy while asking the Fury
    # profile to spend placement effort directly on those paths.
    try_set_run_property \$run strategy Performance_NetDelay_high
    set_property -dict [list {STEPS.ROUTE_DESIGN.ARGS.MORE OPTIONS} {-ultrathreads}] \$run
} else {
    puts "Implementation mode: normal"

    try_set_run_property \$run strategy Congestion_SpreadLogic_high
}

# A strategy assignment restores all step defaults, including Tcl hooks.  Set
# the CDC validator afterwards so every implementation mode retains it.
set_property STEPS.INIT_DESIGN.TCL.PRE \$resource_limits_tcl \$run
set control_cdc_validation_tcl [file normalize \
    [file join "${repo_dir}" scripts validate_control_cdc.tcl]]
if {![file exists \$control_cdc_validation_tcl]} {
    error "Missing control CDC validation hook: \$control_cdc_validation_tcl"
}
set control_cdc_validation_file [get_files -quiet \$control_cdc_validation_tcl]
if {[llength \$control_cdc_validation_file] != 1} {
    error "Control CDC validation hook is not registered in the project: \$control_cdc_validation_tcl"
}
set_property STEPS.OPT_DESIGN.TCL.PRE \$control_cdc_validation_file \$run
set effective_control_cdc_hook [get_property STEPS.OPT_DESIGN.TCL.PRE \$run]
if {\$effective_control_cdc_hook eq ""} {
    error "Control CDC validation hook was cleared by the implementation strategy"
}
puts "Implementation pre-opt CDC hook: \$effective_control_cdc_hook"

if {"${gpu_clock_mhz}" eq "400.000" &&
    "${tmu_clock_mhz}" eq "480.000"} {
    set fury_preflight_tcl [file normalize \
        [file join "${repo_dir}" scripts validate_fury_preflight.tcl]]
    if {![file exists \$fury_preflight_tcl]} {
        error "Missing Fury pre-route preflight hook: \$fury_preflight_tcl"
    }
    set fury_preflight_file [get_files -quiet \$fury_preflight_tcl]
    if {[llength \$fury_preflight_file] == 0} {
        add_files -fileset utils_1 -norecurse \$fury_preflight_tcl
        set fury_preflight_file [get_files -quiet \$fury_preflight_tcl]
    }
    if {[llength \$fury_preflight_file] != 1} {
        error "Fury preflight hook is not registered exactly once: \$fury_preflight_tcl"
    }
    set_property STEPS.ROUTE_DESIGN.TCL.PRE \$fury_preflight_file \$run
    set effective_fury_preflight_hook \
        [get_property STEPS.ROUTE_DESIGN.TCL.PRE \$run]
    if {\$effective_fury_preflight_hook eq ""} {
        error "Fury pre-route preflight hook was cleared by the implementation strategy"
    }
    puts "Implementation pre-route Fury gate: \$effective_fury_preflight_hook"
}

file mkdir [file dirname \$effective_impl_mode_file]
set mode_fp [open \$effective_impl_mode_file w]
puts \$mode_fp \$impl_mode
close \$mode_fp

set place_only ${place_only}
if {\$place_only} {
    puts "Implementation goal: place_design diagnostic"
    launch_runs impl_1 -to_step place_design -jobs ${jobs}
} else {
    launch_runs impl_1 -to_step write_bitstream -jobs ${jobs}
}
wait_on_run impl_1

set status [get_property STATUS [get_runs impl_1]]
set progress [get_property PROGRESS [get_runs impl_1]]
puts "impl_1 status: \$status (\$progress)"

if {[string match -nocase "*error*" \$status] ||
    [string match -nocase "*fail*" \$status]} {
    error "Implementation run failed: \$status"
}

if {\$place_only} {
    set placed_checkpoint [file normalize "${placed_checkpoint}"]
    if {![file exists \$placed_checkpoint]} {
        error "Placement diagnostic failed: \$placed_checkpoint was not produced"
    }
    puts "PLACED CHECKPOINT: \$placed_checkpoint"
} elseif {\$progress ne "100%"} {
    error "Bitstream generation failed: impl_1 did not complete"
}

if {!\$place_only} {
    puts "BITSTREAM: [file normalize "${bit_file}"]"
}
close_project
TCL

"${vivado}" -mode batch -nojournal -nolog -notrace -source "${tcl_file}"

effective_impl_mode="${impl_mode}"
if [[ -f "${effective_impl_mode_file}" ]]; then
    effective_impl_mode="$(<"${effective_impl_mode_file}")"
fi

if [[ "${place_only}" == "1" ]]; then
    if [[ ! -f "${placed_checkpoint}" ]]; then
        echo "Vivado finished, but the placed checkpoint was not found at: ${placed_checkpoint}" >&2
        exit 1
    fi
    "${vivado}" -mode batch -nojournal -nolog -notrace \
        -source "${repo_dir}/scripts/report_hier_utilization.tcl" \
        -tclargs "${placed_checkpoint}" "${placement_hier_report}"
    "${vivado}" -mode batch -nojournal -nolog -notrace \
        -source "${repo_dir}/scripts/report_routing_placement.tcl" \
        -tclargs "${placed_checkpoint}" "${placement_floorplan_report}"
    if [[ "${gpu_clock_mhz}" == "400.000" &&
          "${tmu_clock_mhz}" == "480.000" ]]; then
        if ! "${vivado}" -mode batch -nojournal -nolog -notrace \
            -source "${repo_dir}/scripts/check_fury_preflight.tcl" \
            -tclargs "${placed_checkpoint}" "${fury_preflight_report_dir}"; then
            echo "ERROR: Fury placement retained for diagnosis, but the pre-route gate rejected it." >&2
            echo "       Routing was not started. Reports: ${fury_preflight_report_dir}" >&2
            exit 1
        fi
    fi
    echo "Placement diagnostic generated: ${placed_checkpoint}"
    echo "Placement utilization: ${run_dir}/design_1_wrapper_utilization_placed.rpt"
    echo "Placement hierarchy: ${placement_hier_report}"
    echo "Placement floorplan: ${placement_floorplan_report}"
    exit 0
fi

if [[ -f "${bit_file}" ]]; then
    if ! timing_report_is_clean "${timing_summary}"; then
        timing_recovery_dir="${run_dir}/timing_recovery"
        recovered_checkpoint="${timing_recovery_dir}/design_1_wrapper_timing_recovered.dcp"
        recovered_bit="${timing_recovery_dir}/design_1_wrapper_timing_recovered.bit"

        mkdir -p "${timing_recovery_dir}"
        echo "Routed timing is not clean; attempting post-route timing recovery."
        echo "Timing report: ${timing_summary}"
        if "${vivado}" -mode batch -nojournal -nolog -notrace \
            -source "${repo_dir}/scripts/recover_routed_timing.tcl" \
            -tclargs \
                "${routed_checkpoint}" \
                "${recovered_checkpoint}" \
                "${recovered_bit}" \
                "${timing_recovery_dir}"; then
            cp -f "${recovered_checkpoint}" "${routed_checkpoint}"
            cp -f "${recovered_bit}" "${bit_file}"
            cp -f \
                "${timing_recovery_dir}/recovered_timing_summary.rpt" \
                "${timing_summary}"
        else
            failed_timing_bit="${bit_file%.bit}.timing_failed.bit"
            mv -f "${bit_file}" "${failed_timing_bit}"
            echo "ERROR: bitstream rejected because timing recovery did not close setup and hold." >&2
            echo "       Diagnostic bitstream retained as: ${failed_timing_bit}" >&2
            echo "       Recovery reports: ${timing_recovery_dir}" >&2
            exit 1
        fi
    fi
    # Recovery returning success does not replace checking its final report.
    # Do this before accepting the BIT or updating the reference checkpoint.
    if ! timing_report_is_clean "${timing_summary}"; then
        echo "Refusing to accept bitstream artifacts without clean routed timing: ${timing_summary}" >&2
        exit 1
    fi
    if [[ ! -f "${routed_checkpoint}" ]]; then
        echo "Vivado finished, but routed checkpoint was not found at: ${routed_checkpoint}" >&2
        exit 1
    fi
    if [[ -f "${routed_checkpoint}" ]]; then
        if [[ "${incremental}" == "1" ]] &&
            [[ -n "${incremental_checkpoint}" ]] &&
            incremental_reuse_was_rejected "${impl_run_log}"; then
            echo "ERROR: Vivado rejected the requested incremental checkpoint and fell back to default implementation." >&2
            echo "       Leaving the generated bitstream in place for inspection, but not accepting it" >&2
            echo "       as an incremental build and not updating the reference checkpoint." >&2
            echo "       Build log: ${impl_run_log}" >&2
            exit 1
        elif [[ "${effective_impl_mode}" == "fast" && "${fast_update_ref}" != "1" ]]; then
            echo "Fast mode: incremental reference not updated. Set FAST_UPDATE_REF=1 to keep this checkpoint."
        elif ! timing_report_is_clean "${timing_summary}"; then
            echo "Incremental reference not updated because routed timing is not clean."
            echo "Timing report: ${timing_summary}"
        else
            mkdir -p "${incremental_dir}"
            cp -f "${routed_checkpoint}" "${incremental_dir}/design_1_wrapper_routed_ref.dcp"
            {
                echo "timing_clean=1"
                echo "raster_version=${raster_version}"
                echo "topology_version=${topology_version}"
                echo "source=${routed_checkpoint}"
                echo "created=$(date -Is)"
            } >"${incremental_ok_file}"
            echo "Incremental reference updated: ${incremental_dir}/design_1_wrapper_routed_ref.dcp"
        fi
    fi
else
    echo "Vivado finished, but bitstream was not found at: ${bit_file}" >&2
    exit 1
fi
echo "Bitstream generated: ${bit_file}"
echo "Effective implementation mode: ${effective_impl_mode}"
