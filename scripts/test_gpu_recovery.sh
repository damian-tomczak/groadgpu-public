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
work_dir="$(mktemp -d /tmp/groadgpu_recovery_test.XXXXXX)"
if [[ "${KEEP_TEST_ARTIFACTS:-0}" == 1 ]]; then
    echo "Recovery test artifacts: ${work_dir}"
else
    trap 'rm -rf "${work_dir}"' EXIT
fi
cd "${work_dir}"
"${tool_dir}/xvlog" --sv \
    "${tool_dir}/../data/verilog/src/glbl.v" \
    "${tool_dir}/../data/ip/xpm/xpm_cdc/hdl/xpm_cdc.sv" \
    "${repo_dir}/rtl/mygpu_recovery_controller.v" \
    "${repo_dir}/rtl/mygpu_axi_recovery_bridge.v" \
    "${repo_dir}/rtl/axi_lite_status_regs.v" \
    "${repo_dir}/sim/tb_mygpu_recovery_controller.v" \
    "${repo_dir}/sim/tb_mygpu_axi_recovery_bridge.v" \
    "${repo_dir}/sim/tb_mygpu_recovery_integration.v"
for name in recovery_controller axi_recovery_bridge recovery_integration; do
    "${tool_dir}/xelab" "tb_mygpu_${name}" glbl -mt 2 \
        -s "${name}_sim" -a -R 2>&1 | tee "${name}.log"
    if grep -q 'FAIL' "${name}.log" || ! grep -q 'PASS' "${name}.log"; then
        echo "GPU recovery ${name} simulation failed" >&2
        exit 1
    fi
done
