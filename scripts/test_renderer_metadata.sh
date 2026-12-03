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
work_dir="$(mktemp -d /tmp/groadgpu_renderer_metadata.XXXXXX)"
trap 'if [[ "${KEEP_TEST_OUTPUT:-0}" == 1 ]]; then echo "Test output: $work_dir"; else rm -rf "$work_dir"; fi' EXIT
cd "$work_dir"
ln -s "$repo_dir/rtl/mygpu_fury_mip_offset_low.mem" .
ln -s "$repo_dir/rtl/mygpu_fury_mip_offset_high.mem" .
"$tool_dir/xvlog" "$repo_dir"/rtl/*.v
"$tool_dir/xvlog" --sv "$repo_dir/sim/tb_mygpu_renderer_metadata.sv"
"$tool_dir/xelab" tb_mygpu_renderer_metadata -mt 2 -s renderer_metadata_sim -a -R 2>&1 | tee simulation.log
if grep -Eq '^FAIL|^Fatal:|^Error:|^ERROR:' simulation.log ||
   ! grep -Fq 'PASS renderer metadata registered write tuples=' simulation.log; then exit 1; fi
