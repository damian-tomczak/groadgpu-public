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
work_dir="$(mktemp -d /tmp/groadgpu5_fragment_pipeline_test.XXXXXX)"
trap 'rm -rf "${work_dir}"' EXIT

cd "${work_dir}"
"${tool_dir}/xvlog" \
    "${repo_dir}/rtl/mygpu_dsp_mul_pipeline.v" \
    "${repo_dir}/rtl/mygpu_fragment_pipeline.v" \
    "${repo_dir}/rtl/mygpu_control_addr_decode.v" \
    "${repo_dir}/sim/tb_mygpu_fragment_pipeline.v" \
    "${repo_dir}/sim/tb_mygpu_control_addr_decode.v"
# The XSim 2020.1 launcher can crash while loading an otherwise valid
# snapshot. Run the standalone simulation kernel directly from xelab.
"${tool_dir}/xelab" tb_mygpu_fragment_pipeline \
    -mt 2 -s fragment_pipeline_sim -a -R 2>&1 | tee simulation.log

if grep -q '^FAIL' simulation.log ||
   ! grep -Fq 'PASS DSP fragment pipeline texture alpha and blend state' \
       simulation.log; then
    echo "Fragment pipeline simulation did not report its PASS marker" >&2
    exit 1
fi

"${tool_dir}/xelab" tb_mygpu_control_addr_decode \
    -mt 2 -s control_addr_decode_sim -a -R 2>&1 | tee control_addr_decode.log

if grep -q '^FAIL' control_addr_decode.log ||
   ! grep -Fq 'PASS 4 KiB control register decode includes fragment probe' \
       control_addr_decode.log; then
    echo "Control address decode simulation did not report its PASS marker" >&2
    exit 1
fi
