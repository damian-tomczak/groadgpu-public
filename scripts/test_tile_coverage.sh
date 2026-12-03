#!/usr/bin/env bash
set -euo pipefail

repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ "${GROAD_BUILD_LIMITED:-0}" != 1 ]]; then
    exec bash "${repo_dir}/scripts/limit_build_resources.sh" bash "${BASH_SOURCE[0]}" "$@"
fi
bash "${repo_dir}/scripts/limit_build_resources.sh" --check-only

primitive_simulation=0
if [[ "${1:-}" == --dsp-primitives ]]; then
    primitive_simulation=1
    shift
fi
if (( $# != 0 )); then
    echo "Usage: $0 [--dsp-primitives]" >&2
    exit 2
fi

tool_dir="$(dirname "${VIVADO:-$(command -v vivado || true)}")"
compatibility="${tool_dir}/../lib/lnx64.o/Ubuntu/24"
if [[ -d "${compatibility}" ]]; then
    export LD_LIBRARY_PATH="${compatibility}${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}"
fi
work_dir="$(mktemp -d /tmp/groadgpu_tile_coverage.XXXXXX)"
trap 'if [[ "${KEEP_TEST_OUTPUT:-0}" == 1 ]]; then echo "Test output: ${work_dir}"; else rm -rf "${work_dir}"; fi' EXIT
cd "${work_dir}"

"${tool_dir}/xvlog" "${repo_dir}"/rtl/*.v
simulation_tops=(tb_mygpu_tile_coverage)
if (( primitive_simulation )); then
    # Re-analyze only the multiplier through its explicit DSP48E2 branch.
    # This exercises primitive registers and arithmetic in the same fixture.
    "${tool_dir}/xvlog" -d SYNTHESIS \
        "${repo_dir}/rtl/mygpu_dsp_mul_pipeline.v" \
        "${tool_dir}/../data/verilog/src/glbl.v"
    simulation_tops+=(glbl)
fi
"${tool_dir}/xvlog" --sv "${repo_dir}/sim/tb_mygpu_tile_coverage.sv"
"${tool_dir}/xelab" "${simulation_tops[@]}" -mt 2 -L unisims_ver \
    -s tile_coverage_sim -a -R \
    2>&1 | tee simulation.log
if grep -q '^FAIL\|^Fatal:' simulation.log || \
   ! grep -Fq 'PASS conservative tile coverage' simulation.log; then
    echo "Tile coverage simulation did not report its PASS marker" >&2
    exit 1
fi
