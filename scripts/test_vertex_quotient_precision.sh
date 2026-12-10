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
work_dir="$(mktemp -d /tmp/groadgpu_vertex_quotient_precision.XXXXXX)"
trap 'if [[ "${KEEP_TEST_OUTPUT:-0}" == 1 ]]; then echo "Test output: ${work_dir}"; else rm -rf "${work_dir}"; fi' EXIT
cd "${work_dir}"
python3 -B "${repo_dir}/sim/gen_vertex_quotient_precision.py"
"${tool_dir}/xvlog" \
    "${repo_dir}/rtl/mygpu_dsp_mul_pipeline.v" \
    "${repo_dir}/rtl/mygpu_abs_pair_pipeline.v" \
    "${repo_dir}/rtl/mygpu_fixed_round_pipeline.v" \
    "${repo_dir}/rtl/mygpu_perspective_math_pipeline.v" \
    "${repo_dir}/rtl/mygpu_perspective_pipeline.v" \
    "${repo_dir}/rtl/mygpu_vertex_quotient_fraction.v" \
    "${repo_dir}/rtl/mygpu_vertex_quotient_lane.v" \
    "${repo_dir}/sim/tb_mygpu_vertex_quotient_precision.v"
"${tool_dir}/xelab" tb_mygpu_vertex_quotient_precision -mt 2 -L unisims_ver \
    -s quotient_precision_sim -a -R 2>&1 | tee simulation.log
if grep -q 'FAIL' simulation.log ||
   ! grep -q '^PASS quotient precision' simulation.log; then
    exit 1
fi
