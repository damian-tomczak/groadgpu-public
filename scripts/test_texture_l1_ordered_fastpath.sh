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

l1_rtl="${L1_RTL:-${repo_dir}/rtl/mygpu_texture_l1_store.v}"
require_fast="${REQUIRE_FAST_PATH:-1}"
if [[ ! -f "${l1_rtl}" || ! "${require_fast}" =~ ^[01]$ ]]; then
    echo 'Set L1_RTL to an existing source and REQUIRE_FAST_PATH to 0 or 1.' >&2
    exit 2
fi
l1_rtl="$(realpath "${l1_rtl}")"
work_dir="$(mktemp -d /tmp/groadgpu_l1_ordered_fastpath.XXXXXX)"
trap 'rm -rf "${work_dir}"' EXIT
cd "${work_dir}"

"${tool_dir}/xvlog" "${l1_rtl}"
"${tool_dir}/xvlog" --sv "${repo_dir}/sim/tb_mygpu_texture_l1_ordered_fastpath.sv"
"${tool_dir}/xelab" tb_mygpu_texture_l1_ordered_fastpath -mt 2 \
    --generic_top "REQUIRE_FAST_PATH=${require_fast}" \
    -s texture_l1_ordered_fastpath_sim -a -R 2>&1 | tee simulation.log
if grep -Eq '(^FAIL|Fatal:|^ERROR:|^Error:)' simulation.log ||
   ! grep -Fq 'PASS ordered texture L1 fast path' simulation.log; then
    echo 'Ordered texture L1 fast-path simulation failed.' >&2
    exit 1
fi
