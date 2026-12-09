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
if [[ -n "${TEST_OUTPUT:-}" ]]; then
    mkdir "${TEST_OUTPUT}"
    work_dir="$(cd "${TEST_OUTPUT}" && pwd)"
else
    work_dir="$(mktemp -d /tmp/groadgpu_varying_zero.XXXXXX)"
    trap 'rm -rf "${work_dir}"' EXIT
fi
worker_rtl="$(realpath -- "${VARYING_RTL:-${repo_dir}/rtl/mygpu_attribute_plane_worker.v}")"
# Accept the previous in-tree path as well as archived files containing the worker.
if [[ "$worker_rtl" -ef "$repo_dir/rtl/mygpu_varying_setup.v" ]]; then
    worker_rtl="$repo_dir/rtl/mygpu_attribute_plane_worker.v"
fi
expect_fastpath="${EXPECT_ZERO_FASTPATH:-1}"
python3 -B "${repo_dir}/sim/gen_attribute_plane_worker_vectors.py" "${work_dir}/vectors.txt"
python3 -B - "${repo_dir}" "${worker_rtl}" "${work_dir}" "${expect_fastpath}" <<'PY'
from pathlib import Path
import hashlib
import json
import sys
root, worker, output = map(Path, sys.argv[1:4])
files = [worker, root / "sim/gen_attribute_plane_worker_vectors.py",
         root / "sim/tb_mygpu_attribute_plane_worker_zero.sv",
         root / "scripts/test_varying_zero.sh"]
files.extend(root / "rtl" / name for name in (
    "mygpu_dsp_mul_pipeline.v", "mygpu_abs_pair_pipeline.v",
    "mygpu_fixed_round_pipeline.v", "mygpu_attribute_setup.v"))
(output / "IDENTITY.json").write_text(json.dumps({
    "expect_zero_fastpath": int(sys.argv[4]),
    "source_sha256": {str(path.resolve()): hashlib.sha256(path.read_bytes()).hexdigest()
                      for path in files},
}, indent=2) + "\n")
PY
cd "${work_dir}"
"${tool_dir}/xvlog" \
    "${repo_dir}/rtl/mygpu_dsp_mul_pipeline.v" \
    "${repo_dir}/rtl/mygpu_abs_pair_pipeline.v" \
    "${repo_dir}/rtl/mygpu_fixed_round_pipeline.v" \
    "${repo_dir}/rtl/mygpu_attribute_setup.v" \
    "${worker_rtl}"
"${tool_dir}/xvlog" -sv "${repo_dir}/sim/tb_mygpu_attribute_plane_worker_zero.sv"
"${tool_dir}/xelab" tb_mygpu_attribute_plane_worker_zero -mt 2 -s varying_zero_sim \
    --generic_top "EXPECT_ZERO_FASTPATH=${expect_fastpath}" -a -R 2>&1 | tee simulation.log
if rg -q '^FAIL|FATAL_ERROR|Fatal:' simulation.log ||
   ! rg -Fq "PASS exact zero-numerator worker oracle" simulation.log; then
    echo "Zero-numerator worker regression did not report PASS" >&2
    exit 1
fi
