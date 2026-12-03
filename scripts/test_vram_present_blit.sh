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
work_dir="$(mktemp -d /tmp/groadgpu5_vram_present_test.XXXXXX)"
trap 'rm -rf "${work_dir}"' EXIT

cd "${work_dir}"
"${tool_dir}/xvlog" --sv \
    "${repo_dir}/rtl/mygpu_fixed_round_pipeline.v" \
    "${repo_dir}/rtl/mygpu_vram_present_blit.v" \
    "${repo_dir}/sim/tb_mygpu_vram_present_blit.v"
run_sim() {
    local snapshot="$1"
    shift
    "${tool_dir}/xelab" tb_mygpu_vram_present_blit "$@" \
        -mt 2 -s "${snapshot}" -a -R 2>&1 | tee "${snapshot}.log"
    if grep -Eq '^FAIL|^Fatal:|^Error:|^ERROR:' "${snapshot}.log" ||
       ! grep -Fq 'PASS VRAM present scaled' "${snapshot}.log"; then
        echo "VRAM present simulation ${snapshot} failed" >&2
        exit 1
    fi
}

# Retain the old two-row pixel-doubling test, including unequal padded strides
# and bursts starting just before 4 KiB boundaries. The new copy path is tested
# both with padded strides and with every pixel of all five native modes.
run_sim vram_present_legacy
run_sim vram_present_native_padded -generic_top SCALE_FACTOR=1
for mode in 640x360 800x450 960x540 1280x720 1600x900; do
    width="${mode%x*}"
    height="${mode#*x}"
    run_sim "vram_present_native_${mode}" \
        -generic_top SCALE_FACTOR=1 -generic_top SOURCE_WIDTH="${width}" \
        -generic_top SOURCE_HEIGHT="${height}" \
        -generic_top SOURCE_STRIDE="$((width * 4))" \
        -generic_top DESTINATION_STRIDE="$((width * 4))" \
        -generic_top BURST_BEATS=32
done
