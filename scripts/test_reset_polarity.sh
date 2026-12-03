#!/usr/bin/env bash
# Exercise the installed Vivado reset IP propagation; no output products or runs.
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
work_dir="$(mktemp -d /tmp/groadgpu_reset_polarity_test.XXXXXX)"
if [[ "${KEEP_TEST_ARTIFACTS:-0}" == 1 ]]; then
    echo "Reset polarity test artifacts: ${work_dir}"
else
    trap 'rm -rf "${work_dir}"' EXIT
fi
cd "${work_dir}"
"${vivado}" -mode batch -notrace \
    -source "${repo_dir}/scripts/test_reset_polarity.tcl" \
    -log reset_polarity.log -journal reset_polarity.jou \
    2>&1 | tee reset_polarity.stdout.log
if ! rg -q '^PASS: reset polarity propagation and negative checks$' reset_polarity.stdout.log; then
    echo 'Reset polarity regression did not report success' >&2
    exit 1
fi
