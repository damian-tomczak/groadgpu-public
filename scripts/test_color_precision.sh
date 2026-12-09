#!/usr/bin/env bash
set -euo pipefail
repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ "${GROAD_BUILD_LIMITED:-0}" != 1 ]]; then
    exec bash "${repo_dir}/scripts/limit_build_resources.sh" bash "${BASH_SOURCE[0]}" "$@"
fi
bash "${repo_dir}/scripts/limit_build_resources.sh" --check-only
tool_dir="$(dirname "${VIVADO:-$(command -v vivado || true)}")"
compatibility="${tool_dir}/../lib/lnx64.o/Ubuntu/24"
if [[ -d "${compatibility}" ]]; then
    export LD_LIBRARY_PATH="${compatibility}${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}"
fi
work_dir="$(mktemp -d /tmp/groadgpu_color_precision.XXXXXX)"
trap 'if [[ "${KEEP_TEST_OUTPUT:-0}" == 1 ]]; then echo "Test output: ${work_dir}"; else rm -rf "${work_dir}"; fi' EXIT
cd "${work_dir}"
"${tool_dir}/xvlog" \
    "${repo_dir}/rtl/mygpu_dsp_mul_pipeline.v" \
    "${repo_dir}/rtl/mygpu_abs_pair_pipeline.v" \
    "${repo_dir}/rtl/mygpu_fixed_round_pipeline.v" \
    "${repo_dir}/rtl/mygpu_attribute_plane_worker.v" \
    "${repo_dir}/rtl/mygpu_varying_setup.v" \
    "${repo_dir}/rtl/mygpu_plane_start_evaluator.v" \
    "${repo_dir}/rtl/mygpu_signed_divider.v" \
    "${repo_dir}/rtl/mygpu_perspective_math_pipeline.v" \
    "${repo_dir}/rtl/mygpu_perspective_pipeline.v" \
    "${repo_dir}/rtl/mygpu_fragment_pipeline.v" \
    "${repo_dir}/rtl/mygpu_tile_raster_lane.v" \
    "${repo_dir}/sim/tb_mygpu_color_precision.v"
"${tool_dir}/xelab" tb_mygpu_color_precision -mt 2 \
    -s color_precision_sim -a -R 2>&1 | tee simulation.log
if grep -q '^FAIL' simulation.log ||
   ! grep -Fq 'PASS fractional RGBA setup/raster lava, fallback, alpha, stalls and reset' simulation.log; then
    echo 'Color precision simulation did not report its PASS marker' >&2
    exit 1
fi
