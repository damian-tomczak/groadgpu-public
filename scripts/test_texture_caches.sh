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
work_dir="$(mktemp -d /tmp/groadgpu5_texture_cache_test.XXXXXX)"
trap 'rm -rf "${work_dir}"' EXIT

run_sim() {
    local top="$1"
    local snapshot="$2"
    local pass_marker="$3"
    local log_file="${work_dir}/${snapshot}.log"

    # Vivado 2020.1 can fail while reloading a valid XSim snapshot. Execute the
    # elaborated kernel directly, as the other RTL regression scripts do.
    "${tool_dir}/xelab" "${top}" -mt 2 -s "${snapshot}" -a -R 2>&1 | \
        tee "${log_file}"
    if grep -q '^FAIL' "${log_file}" ||
       ! grep -Fq "${pass_marker}" "${log_file}"; then
        echo "Simulation ${snapshot} did not report its PASS marker" >&2
        return 1
    fi
}

cd "${work_dir}"
cp "${repo_dir}/rtl/mygpu_fury_mip_offset_low.mem" .
cp "${repo_dir}/rtl/mygpu_fury_mip_offset_high.mem" .
"${tool_dir}/xvlog" \
    "${repo_dir}/rtl/mygpu_elastic_fifo2.v" \
    "${repo_dir}/rtl/mygpu_fixed_round_pipeline.v" \
    "${repo_dir}/rtl/mygpu_axi_r_skid_buffer.v" \
    "${repo_dir}/rtl/mygpu_tile_metadata_store.v" \
    "${repo_dir}/rtl/mygpu_tile_page_prefetch.v" \
    "${repo_dir}/rtl/mygpu_dsp_mul_pipeline.v" \
    "${repo_dir}/rtl/mygpu_color_lerp_pipeline.v" \
    "${repo_dir}/rtl/mygpu_texture_descriptor_cache.v" \
    "${repo_dir}/rtl/mygpu_texture_nearest_frontend.v" \
    "${repo_dir}/rtl/mygpu_texture_l1_store.v" \
    "${repo_dir}/rtl/mygpu_palette_ram.v" \
    "${repo_dir}/rtl/mygpu_fury_mip_offset_rom.v" \
    "${repo_dir}/rtl/mygpu_fury_lod_input_pipeline.v" \
    "${repo_dir}/rtl/mygpu_fury_lod_pipeline.v" \
    "${repo_dir}/rtl/mygpu_fury_texture_address_pipeline.v" \
    "${repo_dir}/rtl/mygpu_fury_bilinear_stream.v" \
    "${repo_dir}/rtl/mygpu_fury_texture_unit.v" \
    "${repo_dir}/rtl/mygpu_async_fifo.v" \
    "${repo_dir}/rtl/mygpu_texture_cache.v" \
    "${repo_dir}/rtl/mygpu_texture_clock_bridge.v" \
    "${repo_dir}/rtl/mygpu_shared_tmu_cluster.v" \
    "${repo_dir}/rtl/mygpu_texture_read_arbiter.v" \
    "${repo_dir}/rtl/mygpu_texture_l2_cache.v" \
    "${repo_dir}/rtl/mygpu_setup_cache_bank.v" \
    "${repo_dir}/rtl/mygpu_setup_cache.v" \
    "${repo_dir}/sim/tb_mygpu_axi_r_skid_buffer.v" \
    "${repo_dir}/sim/tb_mygpu_tile_metadata_store.v" \
    "${repo_dir}/sim/tb_mygpu_tile_page_prefetch.v" \
    "${repo_dir}/sim/tb_mygpu_color_lerp_pipeline.v" \
    "${repo_dir}/sim/tb_mygpu_texture_descriptor_cache.v" \
    "${repo_dir}/sim/tb_mygpu_fury_mip_offset_rom.v" \
    "${repo_dir}/sim/tb_mygpu_fury_lod_input_pipeline.v" \
    "${repo_dir}/sim/tb_mygpu_fury_lod_pipeline.v" \
    "${repo_dir}/sim/tb_mygpu_fury_texture_address_pipeline.v" \
    "${repo_dir}/sim/tb_mygpu_texture_l1_store.v" \
    "${repo_dir}/sim/tb_mygpu_texture_cache.v" \
    "${repo_dir}/sim/tb_mygpu_texture_clock_bridge.v" \
    "${repo_dir}/sim/tb_mygpu_texture_response_queue.v" \
    "${repo_dir}/sim/tb_mygpu_shared_tmu_cluster.v" \
    "${repo_dir}/sim/tb_mygpu_texture_read_arbiter.v" \
    "${repo_dir}/sim/tb_mygpu_texture_l2_cache.v" \
    "${repo_dir}/sim/tb_mygpu_texture_l2_delayed_grant.v" \
    "${repo_dir}/sim/tb_mygpu_setup_cache.v"

run_sim tb_mygpu_axi_r_skid_buffer texture_axi_r_skid_sim \
    "PASS AXI R skid buffer backpressure and RID switching"
run_sim tb_mygpu_tile_metadata_store tile_metadata_sim \
    "PASS tile metadata fields and FIFO page order"
run_sim tb_mygpu_tile_page_prefetch tile_page_prefetch_sim \
    "PASS tile-list prefetch staged promotion"
run_sim tb_mygpu_color_lerp_pipeline color_lerp_pipeline_sim \
    "PASS registered DSP color lerp pipeline"
run_sim tb_mygpu_texture_descriptor_cache texture_descriptor_cache_sim \
    "PASS texture descriptor cache pipelined write and flush"
run_sim tb_mygpu_fury_mip_offset_rom fury_mip_offset_rom_sim \
    "PASS Fury POT mip offset ROM and slot pipeline"
run_sim tb_mygpu_fury_lod_input_pipeline fury_lod_input_pipeline_sim \
    "PASS Fury pipelined LOD derivative input"
run_sim tb_mygpu_fury_lod_pipeline fury_lod_pipeline_sim \
    "PASS Fury pipelined LOD selection"
run_sim tb_mygpu_fury_texture_address_pipeline fury_texture_address_sim \
    "PASS Fury pipelined per-pixel texture address generation"
run_sim tb_mygpu_texture_l1_store texture_l1_store_sim \
    "PASS four-way 64 KiB 128-bit texture L1 reservations and residency"
run_sim tb_mygpu_texture_cache texture_l1_sim \
    "PASS tiled 4x4 ARGB/INDEX8 four-context blocking DDR texture L1 with local palette"
run_sim tb_mygpu_texture_clock_bridge texture_clock_bridge_sim \
    "PASS asynchronous ARGB/INDEX8 125 MHz raster to 150 MHz TMU bridge"
run_sim tb_mygpu_fury_texture_clock_bridge fury_texture_clock_bridge_sim \
    "PASS asynchronous ARGB/INDEX8 125 MHz raster to 150 MHz TMU bridge"
run_sim tb_mygpu_texture_response_queue texture_response_queue_sim \
    "PASS four-slot TMU response queue"
run_sim tb_mygpu_shared_tmu_cluster shared_tmu_cluster_sim \
    "PASS dedicated 4-lane/4-TMU parallel issue"
run_sim tb_mygpu_texture_read_arbiter texture_read_arbiter_sim \
    "PASS direct four-lane texture AXI arbiter preserves four-beat bursts"
run_sim tb_mygpu_texture_l2_cache texture_l2_sim \
    "PASS nonblocking four-bank texture L2"
run_sim tb_mygpu_texture_l2_delayed_grant texture_l2_delayed_grant_sim \
    "PASS delayed L2 grant follows captured AXI ID"
run_sim tb_mygpu_setup_cache setup_cache_sim \
    "PASS shared banked two-way setup cache with coalesced misses"
