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
capture=0
if [[ $# == 3 && $1 == --capture ]]; then
    capture=1
    trace_file="$(realpath "$2")"
    geometry_file="$(realpath "$3")"
elif [[ $# != 0 ]]; then
    echo "Usage: $0 [--capture preserved.gtrace fpga.ggeo]" >&2
    exit 2
fi
work_dir="$(mktemp -d /tmp/groadgpu5_descriptor_sequence.XXXXXX)"
trap 'if [[ "${KEEP_TEST_OUTPUT:-0}" == 1 ]]; then echo "Test output: ${work_dir}"; else rm -rf "${work_dir}"; fi' EXIT
cd "${work_dir}"
sha256sum "${repo_dir}"/rtl/*.v > rtl.sha256
ln -s "${repo_dir}/rtl/mygpu_fury_mip_offset_low.mem" .
ln -s "${repo_dir}/rtl/mygpu_fury_mip_offset_high.mem" .
if [[ ${capture} == 1 ]]; then
    sha256sum "${trace_file}" "${geometry_file}" > inputs.sha256
    make -C "${repo_dir}/host/linux" build/libmygpubackend.a build/groad_trace.o
    "${CC:-cc}" -std=c11 -Wall -Wextra -Werror -I"${repo_dir}/host/linux" \
        "${repo_dir}/sim/gen_descriptor_sequence.c" \
        "${repo_dir}/host/linux/build/groad_trace.o" \
        "${repo_dir}/host/linux/build/libmygpubackend.a" -lm -o fixture
    ./fixture "${trace_file}" "${geometry_file}" | tee fixture.log
fi
"${tool_dir}/xvlog" "${repo_dir}"/rtl/*.v
"${tool_dir}/xvlog" --sv "${repo_dir}/sim/tb_mygpu_descriptor_cache_tags.sv"
"${tool_dir}/xelab" tb_mygpu_descriptor_cache_tags -mt 2 -s cache_tags -a -R 2>&1 | tee cache_tags.log
if grep -Eq '^FAIL|^Fatal:|^Error:' cache_tags.log ||
   ! grep -Fq 'PASS descriptor cache full tags: 4096 indices' cache_tags.log; then
    exit 1
fi
"${tool_dir}/xvlog" --sv "${repo_dir}/sim/tb_mygpu_descriptor_observer.sv"
"${tool_dir}/xelab" tb_mygpu_descriptor_observer -mt 2 -s observer -a -R 2>&1 | tee observer.log
if grep -Eq '^FAIL|^Fatal:|^Error:' observer.log ||
   ! grep -Fq 'PASS descriptor observer:' observer.log; then
    exit 1
fi
"${tool_dir}/xvlog" --sv "${repo_dir}/sim/tb_mygpu_descriptor_sequence.sv"
run_renderer() {
    local name="$1"
    shift
    "${tool_dir}/xelab" tb_mygpu_descriptor_sequence -mt 2 -s "${name}" -a -R "$@" 2>&1 | tee "${name}.log"
    if grep -Eq '^FAIL|^Fatal:|^Error:' "${name}.log" ||
       ! grep -Fq 'PASS renderer descriptor sequence:' "${name}.log"; then
        return 1
    fi
}
run_renderer synthetic
run_renderer synthetic_no_diagnostics -generic_top CORRUPTION_DIAGNOSTICS=0 \
    -generic_top TRACE_ENABLE=1 -generic_top STRESS=1
if [[ ${capture} == 1 ]]; then
    "${tool_dir}/xvlog" --sv "${repo_dir}/sim/tb_mygpu_descriptor_cache_sequence.sv"
    "${tool_dir}/xelab" tb_mygpu_descriptor_cache_sequence -mt 2 -s full_cache -a -R 2>&1 | tee full_cache.log
    if grep -Eq '^FAIL|^Fatal:|^Error:' full_cache.log ||
       ! grep -Fq 'PASS full descriptor cache sequence: triangles=5381' full_cache.log; then
        exit 1
    fi
    common=(-generic_top CAPTURED_INPUT=1 -generic_top N=70 -generic_top STRESS=1)
    run_renderer captured_no_trace "${common[@]}" -generic_top SEED=1
    run_renderer captured_trace_1 "${common[@]}" -generic_top TRACE_ENABLE=1 -generic_top SEED=1
    run_renderer captured_trace_17 "${common[@]}" -generic_top TRACE_ENABLE=1 -generic_top SEED=17
    # A deliberately stale DDR response must fail the setup scoreboard at the
    # original HUD rebind, proving that a simulation PASS cannot hide this swap.
    "${tool_dir}/xelab" tb_mygpu_descriptor_sequence -mt 2 -s stale_control -a -R \
        "${common[@]}" -generic_top TRACE_ENABLE=1 -generic_top INJECT_STALE=1 \
        2>&1 | tee stale_control.log || true
    if ! grep -Fq 'setup descriptor mismatch source_triangle=5083' stale_control.log ||
       grep -Fq 'PASS renderer descriptor sequence:' stale_control.log; then
        echo 'FAIL: stale-response negative control did not catch the HUD descriptor swap' >&2
        exit 1
    fi
    echo 'PASS stale-response negative control: rejected at source triangle 5083'
fi
