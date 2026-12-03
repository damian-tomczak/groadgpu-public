#!/usr/bin/env bash
set -euo pipefail
repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ "${GROAD_BUILD_LIMITED:-0}" != 1 ]]; then
    exec bash "${repo_dir}/scripts/limit_build_resources.sh" bash "${BASH_SOURCE[0]}" "$@"
fi
bash "${repo_dir}/scripts/limit_build_resources.sh" --check-only
vivado="${VIVADO:-$(command -v vivado || true)}"
compatibility="$(dirname "${vivado}")/../lib/lnx64.o/Ubuntu/24"
if [[ -d "${compatibility}" ]]; then
    export LD_LIBRARY_PATH="${compatibility}${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}"
fi
work_dir="$(mktemp -d /tmp/groadgpu_module_refresh.XXXXXX)"
if [[ "${KEEP_TEST_ARTIFACTS:-0}" == 1 ]]; then
    echo "Module-reference refresh artifacts: ${work_dir}"
else
    trap 'rm -rf "${work_dir}"' EXIT
fi
cd "${work_dir}"
"${vivado}" -mode batch -nojournal -nolog -notrace \
    -source "${repo_dir}/scripts/test_module_reference_refresh.tcl" 2>&1 | tee refresh.log
if ! rg -q '^PASS: real Vivado module-reference refresh; correct IP objects and edited source; no physical build$' refresh.log; then
    echo 'Module-reference refresh regression did not report success' >&2
    exit 1
fi
