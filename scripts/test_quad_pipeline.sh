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
work_dir="$(mktemp -d /tmp/groadgpu_quad_pipeline.XXXXXX)"
trap 'rm -rf "${work_dir}"' EXIT
cd "${work_dir}"
"${tool_dir}/xvlog" \
    "${repo_dir}/rtl/mygpu_elastic_fifo2.v" \
    "${repo_dir}/rtl/mygpu_dsp_mul_pipeline.v" \
    "${repo_dir}/rtl/mygpu_abs_pair_pipeline.v" \
    "${repo_dir}/rtl/mygpu_fixed_round_pipeline.v" \
    "${repo_dir}/rtl/mygpu_plane_start_evaluator.v" \
    "${repo_dir}/rtl/mygpu_fragment_pipeline.v" \
    "${repo_dir}/rtl/mygpu_signed_divider.v" \
    "${repo_dir}/rtl/mygpu_perspective_math_pipeline.v" \
    "${repo_dir}/rtl/mygpu_perspective_pipeline.v" \
    "${repo_dir}/rtl/mygpu_raster_stall_counters.v" \
    "${LANE_RTL:-${repo_dir}/rtl/mygpu_tile_raster_lane.v}"
"${tool_dir}/xvlog" --sv "${repo_dir}/sim/tb_mygpu_quad_pipeline.sv"
for read_latency in 0 1; do
    for external_math in 0 1; do
        snapshot="quad_pipeline_${read_latency}_${external_math}"
        "${tool_dir}/xelab" tb_mygpu_quad_pipeline -mt 2 \
            --generic_top "READ_LATENCY=${read_latency}" \
            --generic_top "EXTERNAL_MATH=${external_math}" \
            --generic_top "REQUIRE_OVERLAP=${REQUIRE_OVERLAP:-1}" \
            -s "${snapshot}" -a -R 2>&1 | tee "${snapshot}.log"
        if grep -Eq '^FAIL|^Fatal:|^ERROR:|^Error:' "${snapshot}.log" ||
           ! grep -Fq 'PASS quad raster full-tile pipeline' "${snapshot}.log"; then
            echo "Quad pipeline regression failed (${read_latency}/${external_math})" >&2
            exit 1
        fi
    done
done
