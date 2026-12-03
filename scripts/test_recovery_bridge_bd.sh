#!/usr/bin/env bash
# Check the real module-reference AXI metadata and DDR address path in Vivado.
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
work_dir="$(mktemp -d /tmp/groadgpu_recovery_bridge_bd.XXXXXX)"
if [[ "${KEEP_TEST_ARTIFACTS:-0}" == 1 ]]; then
    echo "Recovery bridge BD test artifacts: ${work_dir}"
else
    trap 'rm -rf "${work_dir}"' EXIT
fi
cd "${work_dir}"
"${vivado}" -mode batch -notrace \
    -source "${repo_dir}/scripts/test_recovery_bridge_bd.tcl" \
    -log recovery_bridge_bd.log -journal recovery_bridge_bd.jou \
    2>&1 | tee recovery_bridge_bd.stdout.log
if ! rg -q '^PASS: recovery bridge metadata and 2 GiB address path$' recovery_bridge_bd.stdout.log; then
    echo 'Recovery bridge BD regression did not report success' >&2
    exit 1
fi
