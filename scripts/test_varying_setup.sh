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
work_dir="$(mktemp -d /tmp/groadgpu5_varying_setup_test.XXXXXX)"
trap 'rm -rf "${work_dir}"' EXIT

cd "${work_dir}"
"${tool_dir}/xvlog" \
    "${repo_dir}/rtl/mygpu_dsp_mul_pipeline.v" \
    "${repo_dir}/rtl/mygpu_abs_pair_pipeline.v" \
    "${repo_dir}/rtl/mygpu_fixed_round_pipeline.v" \
    "${repo_dir}/rtl/mygpu_attribute_setup.v" \
    "${repo_dir}/rtl/mygpu_attribute_plane_worker.v" \
    "${repo_dir}/rtl/mygpu_varying_setup.v" \
    "${repo_dir}/sim/tb_mygpu_varying_setup.v"
"${tool_dir}/xelab" tb_mygpu_varying_setup \
    -mt 2 -s varying_setup_sim -a -R 2>&1 | tee simulation.log

if grep -q '^FAIL' simulation.log ||
   ! grep -Fq 'PASS Q8 center-sampled varying setup and saturation diagnostics' \
       simulation.log; then
    echo "Varying setup simulation did not report its PASS marker" >&2
    exit 1
fi
