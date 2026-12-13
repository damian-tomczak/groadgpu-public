#!/usr/bin/env bash
set -euo pipefail

repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ "${GROAD_BUILD_LIMITED:-0}" != 1 ]]; then
    exec bash "${repo_dir}/scripts/limit_build_resources.sh" bash "${BASH_SOURCE[0]}" "$@"
fi
bash "${repo_dir}/scripts/limit_build_resources.sh" --check-only
vivado="${VIVADO:-$(command -v vivado || true)}"
tool_dir="$(dirname "${vivado}")"
compatibility="${tool_dir}/../lib/lnx64.o/Ubuntu/24"
if [[ -d "${compatibility}" ]]; then
    export LD_LIBRARY_PATH="${compatibility}${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}"
fi
work_dir="$(mktemp -d /tmp/groadgpu5_dsp_pipeline_test.XXXXXX)"
trap 'rm -rf "${work_dir}"' EXIT

run_sim() {
    local top="$1"
    local snapshot="$2"
    local marker="$3"
    local log_file="${work_dir}/${snapshot}.log"
    shift 3

    # XSim 2020.1 can segfault while loading snapshots containing the signed
    # divider. Its standalone kernel executes the same elaborated design
    # correctly and also propagates simulation failures through pipefail.
    "${tool_dir}/xelab" "${top}" "$@" -mt 2 -L unisims_ver -s "${snapshot}" -a -R 2>&1 | \
        tee "${log_file}"
    if grep -q '^FAIL' "${log_file}" ||
       ! grep -Fq "${marker}" "${log_file}"; then
        echo "Simulation ${snapshot} did not report its PASS marker" >&2
        return 1
    fi
}

cd "${work_dir}"
"${tool_dir}/xvlog" \
    "${repo_dir}/rtl/mygpu_dsp_mul_pipeline.v" \
    "${repo_dir}/rtl/mygpu_abs_pair_pipeline.v" \
    "${repo_dir}/rtl/mygpu_fixed_round_pipeline.v" \
    "${repo_dir}/rtl/mygpu_plane_start_evaluator.v" \
    "${repo_dir}/rtl/mygpu_attribute_setup.v" \
    "${repo_dir}/rtl/mygpu_triangle_setup.v" \
    "${repo_dir}/rtl/mygpu_fragment_pipeline.v" \
    "${repo_dir}/rtl/mygpu_signed_divider.v" \
    "${repo_dir}/rtl/mygpu_perspective_math_pipeline.v" \
    "${repo_dir}/rtl/mygpu_perspective_pipeline.v" \
    "${repo_dir}/rtl/mygpu_raster_stall_counters.v" \
    "${repo_dir}/rtl/mygpu_tile_raster_lane.v" \
    "${repo_dir}/rtl/mygpu_tile_store_bram.v" \
    "${repo_dir}/rtl/mygpu_pixel_write_probe.v" \
    "${repo_dir}/rtl/mygpu_framebuffer_writer.v" \
    "${repo_dir}/rtl/mygpu_geometry_trace_writer.v" \
    "${repo_dir}/rtl/mygpu_descriptor_observer.v" \
    "${repo_dir}/rtl/mygpu_framebuffer_clear.v" \
    "${repo_dir}/rtl/mygpu_streaming_tile_backend_lane.v" \
    "${repo_dir}/rtl/mygpu_tile_bin_storage.v" \
    "${repo_dir}/rtl/mygpu_sync_ram.v" \
    "${repo_dir}/rtl/mygpu_sync_uram.v" \
    "${repo_dir}/rtl/mygpu_streaming_tile_renderer.v" \
    "${repo_dir}/rtl/mygpu_tile_coverage.v" \
    "${repo_dir}/sim/tb_mygpu_perspective_pipeline.v" \
    "${repo_dir}/sim/tb_mygpu_raster_stall_counters.v" \
    "${repo_dir}/sim/tb_mygpu_dsp_pipeline.v" \
    "${repo_dir}/sim/tb_mygpu_tile_store_bram.v" \
    "${repo_dir}/sim/tb_mygpu_framebuffer_writer.v" \
    "${repo_dir}/sim/tb_mygpu_framebuffer_clear.v"

run_sim tb_mygpu_dsp_mul_pipeline dsp_mul_pipeline_sim \
    "PASS registered DSP input, MREG and PREG pipeline"
run_sim tb_mygpu_dsp_mul_u16_pipeline dsp_u16_pipeline_sim \
    "PASS unsigned DSP post-product FF mapping"
run_sim tb_mygpu_perspective_pipeline perspective_pipeline_sim \
    "PASS pipelined reciprocal perspective divide"
run_sim tb_mygpu_perspective_quad_pipeline perspective_quad_pipeline_sim \
    "PASS shared pipelined perspective divider"
run_sim tb_mygpu_shared_perspective shared_perspective_sim \
    "PASS shared perspective round-robin tags and quad throughput"
run_sim tb_mygpu_dual_perspective_cluster dual_perspective_cluster_sim \
    "PASS dual perspective clusters accept two quads in parallel"
run_sim tb_mygpu_lane_perspective_cluster lane_perspective_cluster_sim \
    "PASS four private perspective lanes accept four quads in parallel"
run_sim tb_mygpu_raster_stall_counters raster_stall_counters_sim \
    "PASS raster request and response stall counters"
run_sim tb_mygpu_attribute_setup attribute_setup_pipeline_sim \
    "PASS pipelined attribute setup"
run_sim tb_mygpu_triangle_setup triangle_setup_pipeline_sim \
    "PASS pipelined triangle edge and Z setup"
run_sim tb_mygpu_tile_raster_lane raster_lane_pipeline_sim \
    "PASS pipelined raster lane setup products"
run_sim tb_mygpu_tile_raster_lane_texture_queue raster_lane_texture_queue_sim \
    "PASS raster lane tracks four concurrent TMU quads"
run_sim tb_mygpu_tile_raster_lane_perspective_color \
    raster_lane_perspective_color_sim \
    "PASS Quake Q8 perspective-correct UV and interpolated color"
run_sim tb_mygpu_tile_raster_lane_fragment_state raster_lane_fragment_state_sim \
    "PASS raster lane depth-mask alpha-test and blend state"
run_sim tb_mygpu_tile_store_bram tile_store_bram_sim \
    "PASS banked BRAM tile color/Z store and four-pixel flush"
run_sim tb_mygpu_framebuffer_writer framebuffer_writer_sim \
    "PASS pipelined framebuffer row addressing"
run_sim tb_mygpu_framebuffer_clear framebuffer_clear_sim \
    "PASS registered framebuffer clear configuration validation"
run_sim tb_mygpu_tile_raster_lane_bram_prefetch raster_lane_bram_prefetch_sim \
    "PASS raster lane synchronous BRAM next-quad prefetch"
run_sim tb_mygpu_tile_raster_lane_textured_probe_prefetch \
    raster_lane_textured_probe_prefetch_sim \
    "PASS textured fragment probe survives next-quad prefetch"
run_sim tb_mygpu_tile_raster_lane_textured_probe_prefetch \
    raster_lane_precision_probe_sim \
    "PASS textured fragment probe survives next-quad prefetch" \
    -generic_top FRACTION=8 -generic_top BOOST_SEQUENCE=1
run_sim tb_mygpu_tile_raster_lane_textured_probe_prefetch \
    raster_lane_precision_passive_sim \
    "PASS textured fragment probe survives next-quad prefetch" \
    -generic_top FRACTION=8 -generic_top BOOST_SEQUENCE=1 -generic_top PASSIVE=1

# Also exercise the instantiated DSP48E2 AREG/MREG/PREG branch, not just the
# behavioral multiplier model. This is primitive simulation, not synthesis.
"${tool_dir}/xvlog" -d SYNTHESIS "${repo_dir}/rtl/mygpu_dsp_mul_pipeline.v" \
    "${tool_dir}/../data/verilog/src/glbl.v"
run_sim tb_mygpu_dsp_mul_u16_pipeline dsp_u16_primitive_sim \
    "PASS unsigned DSP post-product FF mapping" glbl
