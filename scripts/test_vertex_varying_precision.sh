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
work_dir="$(mktemp -d /tmp/groadgpu_vertex_varying_precision.XXXXXX)"
trap 'if [[ "${KEEP_TEST_OUTPUT:-0}" == 1 ]]; then echo "Test output: ${work_dir}"; else rm -rf "${work_dir}"; fi' EXIT
cd "${work_dir}"
python3 -B "${repo_dir}/sim/check_vertex_varying_precision.py" --generate "${work_dir}"
"${tool_dir}/xvlog" \
    "${repo_dir}/rtl/mygpu_dsp_mul_pipeline.v" \
    "${repo_dir}/rtl/mygpu_abs_pair_pipeline.v" \
    "${repo_dir}/rtl/mygpu_fixed_round_pipeline.v" \
    "${repo_dir}/rtl/mygpu_perspective_math_pipeline.v" \
    "${repo_dir}/rtl/mygpu_perspective_pipeline.v" \
    "${repo_dir}/rtl/mygpu_signed_divider.v" \
    "${repo_dir}/rtl/mygpu_vertex_quotient_fraction.v" \
    "${repo_dir}/rtl/mygpu_vertex_quotient_lane.v" \
    "${repo_dir}/rtl/mygpu_vertex_transform_stream.v" \
    "${repo_dir}/rtl/mygpu_vertex_transform_compact_stream.v" \
    "${repo_dir}/rtl/mygpu_viewport_transform.v" \
    "${repo_dir}/rtl/mygpu_attribute_plane_worker.v" \
    "${repo_dir}/rtl/mygpu_varying_setup.v"
"${tool_dir}/xvlog" -sv "${repo_dir}/sim/tb_mygpu_vertex_varying_precision.sv" \
    "${repo_dir}/sim/tb_mygpu_vertex_varying_setup.sv"
"${tool_dir}/xelab" tb_mygpu_vertex_varying_precision -mt 2 -s vertex_varying_precision_sim -a -R 2>&1 | tee simulation.log
if grep -q '^FAIL' simulation.log ||
   ! grep -q '^PASS vertex varying precision producers' simulation.log; then
    exit 1
fi
python3 -B "${repo_dir}/sim/check_vertex_varying_precision.py" --check simulation.log
python3 -B "${repo_dir}/sim/check_vertex_varying_precision_setup.py" \
    --directory "${work_dir}" --generate simulation.log
"${tool_dir}/xelab" tb_mygpu_vertex_varying_setup -mt 2 -s vertex_varying_setup_sim -a -R 2>&1 | tee setup.log
if grep -q '^FAIL' setup.log ||
   ! grep -q '^PASS producer fractions survive varying setup' setup.log; then
    exit 1
fi
python3 -B "${repo_dir}/sim/check_vertex_varying_precision_setup.py" \
    --directory "${work_dir}" --check setup.log
