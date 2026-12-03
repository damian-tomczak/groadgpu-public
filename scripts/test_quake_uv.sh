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
work_dir="$(mktemp -d /tmp/groadgpu5_quake_uv.XXXXXX)"
trap 'if [[ "${KEEP_TEST_OUTPUT:-0}" == 1 ]]; then echo "Test output: ${work_dir}"; else rm -rf "${work_dir}"; fi' EXIT
cd "${work_dir}"
ln -s "${repo_dir}/sim/fixtures/quake_draw16.mem" .
"${tool_dir}/xvlog" "${repo_dir}"/rtl/*.v \
    "${repo_dir}/sim/tb_mygpu_viewport_uv.v" \
    "${repo_dir}/sim/tb_mygpu_quake_uv.v"
"${tool_dir}/xelab" tb_mygpu_viewport_uv -mt 2 -s viewport_uv_sim -a -R 2>&1 | tee viewport.log
if grep -q '^FAIL' viewport.log ||
   ! grep -q '^PASS viewport UV' viewport.log; then
    exit 1
fi
"${tool_dir}/xelab" tb_mygpu_quake_uv -mt 2 -s quake_uv_sim -a -R 2>&1 | tee simulation.log
if grep -q '^FAIL' simulation.log ||
   ! grep -q '^PASS Quake polygon' simulation.log; then
    exit 1
fi
python3 "${repo_dir}/sim/check_quake_uv.py" \
    "${repo_dir}/sim/fixtures/quake_draw16.json" simulation.log
# Keep the legacy projection/oracle active, then run the same preserved input
# through the fractional stream extension and the real setup/perspective path.
"${tool_dir}/xelab" tb_mygpu_quake_uv \
    --generic_top "VARYING_EXTRA_PRECISION=1" \
    -mt 2 -s quake_uv_fraction_sim -a -R 2>&1 | tee fractions.log
if grep -q '^FAIL' fractions.log ||
   ! grep -q '^PASS Quake polygon' fractions.log; then
    exit 1
fi
python3 "${repo_dir}/sim/check_quake_uv.py" \
    --input-fractions --legacy-log simulation.log \
    "${repo_dir}/sim/fixtures/quake_draw16.json" fractions.log
