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
work_dir="$(mktemp -d /tmp/groadgpu5_core_probe.XXXXXX)"
trap 'if [[ "${KEEP_TEST_OUTPUT:-0}" == 1 ]]; then echo "Test output: ${work_dir}"; else rm -rf "${work_dir}"; fi' EXIT
cd "${work_dir}"
ln -s "${repo_dir}/rtl/mygpu_fury_mip_offset_low.mem" .
ln -s "${repo_dir}/rtl/mygpu_fury_mip_offset_high.mem" .
"${tool_dir}/xvlog" "${repo_dir}"/rtl/*.v
"${tool_dir}/xvlog" --sv "${repo_dir}/sim/tb_mygpu_core_fragment_probe.sv"
for profile in fury debug standard fury_forced standard_forced debug_off; do
    debug=0
    standard=0
    requested=0
    expected=0
    case "${profile}" in
        debug) debug=1; requested=1; expected=1 ;;
        standard) standard=1 ;;
        fury_forced) requested=1 ;;
        standard_forced) standard=1; requested=1 ;;
        debug_off) debug=1 ;;
    esac
    "${tool_dir}/xelab" tb_mygpu_core_fragment_probe \
        -generic_top "DEBUG_CLOCKS=${debug}" \
        -generic_top "DIAGNOSTICS_REQUESTED=${requested}" \
        -generic_top "STANDARD_PROFILE=${standard}" -mt 2 -s "core_probe_${profile}" -a -R \
        2>&1 | tee "core_probe_${profile}.log"
    if grep -Eq '^FAIL|^Fatal:|^Error:|^ERROR:' "core_probe_${profile}.log" ||
       ! grep -Fq 'PASS core probe AXI/CDC readback' "core_probe_${profile}.log"; then
        exit 1
    fi
    if [[ ${expected} == 0 ]] &&
       grep -Eq '^Compiling module work\.mygpu_(descriptor_observer|geometry_trace_writer|pixel_write_probe|rop_input_observer)' \
            "core_probe_${profile}.log"; then
        echo "FAIL: corruption observer elaborated in ${profile} core" >&2
        exit 1
    fi
    if [[ ${expected} == 1 ]]; then
        for module in descriptor_observer geometry_trace_writer pixel_write_probe rop_input_observer; do
            if ! grep -Fq "Compiling module work.mygpu_${module}" "core_probe_${profile}.log"; then
                echo "FAIL: ${module} missing from debug core" >&2
                exit 1
            fi
        done
    fi
    echo "PASS ${profile}: corruption observers=${expected} in core elaboration"
done
