#!/usr/bin/env bash
set -euo pipefail

repo_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ "${GROAD_BUILD_LIMITED:-0}" != 1 ]]; then
    exec bash "${repo_dir}/scripts/limit_build_resources.sh" bash "${BASH_SOURCE[0]}" "$@"
fi
bash "${repo_dir}/scripts/limit_build_resources.sh" --check-only

profile_trace="${repo_dir}/build/diagnostics/lava-capture-20261003-131213-c08951/fixed-step-80/trace.gtrace"
profile_rtl_root="${RTL_ROOT:-${repo_dir}/rtl}"
profile_output=""
profile_compile_only=0
profile_fast_l1_observer=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --trace) profile_trace="$2"; shift 2 ;;
        --rtl-root) profile_rtl_root="$2"; shift 2 ;;
        --output) profile_output="$2"; shift 2 ;;
        --compile-only) profile_compile_only=1; shift ;;
        --fast-l1-observer) profile_fast_l1_observer=1; shift ;;
        *) echo "Unknown profiling argument: $1" >&2; exit 2 ;;
    esac
done
if [[ -z "${profile_output}" ]]; then
    echo 'Usage: profile_trace_rtl.sh --output DIRECTORY [--rtl-root RTL_DIRECTORY] [--compile-only] [--fast-l1-observer]' >&2
    exit 2
fi
profile_output="$(realpath -m -- "${profile_output}")"
profile_rtl_root="$(realpath -- "${profile_rtl_root}")"
profile_trace="$(realpath -- "${profile_trace}")"
mkdir -p "${profile_output}"
if [[ -e "${profile_output}/profile.json" || -e "${profile_output}/simulate-console.log" ]]; then
    echo "Refusing to overwrite a previous profile: ${profile_output}" >&2
    exit 1
fi
vivado="${VIVADO:-$(command -v vivado || true)}"
tool_dir="$(dirname -- "${vivado}")"
compatibility="${tool_dir}/../lib/lnx64.o/Ubuntu/24"
if [[ -d "${compatibility}" ]]; then
    export LD_LIBRARY_PATH="${compatibility}${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}"
fi

python3 - "${profile_trace}" "${profile_rtl_root}" "${profile_output}" \
    "${repo_dir}" "${profile_fast_l1_observer}" "${tool_dir}" <<'PY'
from pathlib import Path
import hashlib, json, os, shutil, sys
trace, rtl, output, repo = map(Path, sys.argv[1:5])
digest = hashlib.sha256(trace.read_bytes()).hexdigest()
expected = '2c2d6f3f514c98a1e7e298250ab19e1ef5e026e58bbb2a2f5a72f52513b11ba0'
if digest != expected:
    raise SystemExit('The profiler requires the preserved full Quake trace.')
record = {'trace': str(trace), 'trace_sha256': digest, 'rtl_root': str(rtl),
          'rtl_sha256': {p.name: hashlib.sha256(p.read_bytes()).hexdigest()
                         for p in sorted(rtl.iterdir()) if p.suffix in ('.v', '.mem')},
          'validation_scope': 'functional RTL model; no calibrated MIG/PCIe/host scheduling',
          'profiling_observer_version': 2,
          'fast_l1_observer': bool(int(sys.argv[5])),
          'tool_dir': sys.argv[6],
          'elaboration_threads': 2,
          'generics': {name: int(os.environ.get('PROFILE_' + name, str(default)), 0)
                       for name, default in {'READ_LATENCY': 32, 'RANDOM_STALLS': 0,
                                             'RANDOM_SEED': 826366246,
                                             'MAX_CYCLES': 60000000}.items()}}
helpers = ['sim/gen_trace_profile_fixture.c', 'sim/tb_mygpu_trace_profile.sv',
           'scripts/profile_trace_rtl.sh', 'scripts/analyze_trace_profile.py',
           'scripts/limit_build_resources.sh', 'scripts/build_wallcap.py']
record['harness_sha256'] = {}
for name in helpers:
    source = repo / name
    destination = output / 'harness-source' / name
    destination.parent.mkdir(parents=True, exist_ok=True)
    if destination.exists():
        raise SystemExit('Refusing to overwrite frozen helper: ' + str(destination))
    shutil.copy2(source, destination)
    record['harness_sha256'][name] = hashlib.sha256(source.read_bytes()).hexdigest()
with (output / 'INPUTS.json').open('x') as stream:
    json.dump(record, stream, indent=2)
    stream.write('\n')
PY
make -C "${repo_dir}/host/linux" build/groad_trace.o build/libmygpubackend.a
cc -O2 -Wall -Wextra -Werror -std=c11 -I"${repo_dir}/host/linux" \
    "${repo_dir}/sim/gen_trace_profile_fixture.c" \
    "${repo_dir}/host/linux/build/groad_trace.o" \
    "${repo_dir}/host/linux/build/libmygpubackend.a" -lm \
    -o "${profile_output}/generate-fixture"
cd "${profile_output}"
./generate-fixture "${profile_trace}" | tee fixture-console.log
python3 - <<'PY'
from pathlib import Path
import hashlib, json
files = sorted(Path('.').glob('profile_*.mem')) + [Path('profile_fixture.svh'),
                                                 Path('fixture.json')]
with Path('FIXTURE-IDENTITY.json').open('x') as stream:
    json.dump({p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in files},
              stream, indent=2)
    stream.write('\n')
PY
ln -s "${profile_rtl_root}/mygpu_fury_mip_offset_low.mem" .
ln -s "${profile_rtl_root}/mygpu_fury_mip_offset_high.mem" .
"${tool_dir}/xvlog" "${profile_rtl_root}"/*.v 2>&1 | tee compile-console.log
profile_observer_arguments=()
if [[ "${profile_fast_l1_observer}" == 1 ]]; then
    profile_observer_arguments=(-d CANDIDATE_FAST_L1)
fi
"${tool_dir}/xvlog" --sv -i "${profile_output}" "${profile_observer_arguments[@]}" \
    "${repo_dir}/sim/tb_mygpu_trace_profile.sv" 2>&1 | tee -a compile-console.log
profile_run_arguments=()
profile_elaboration_log=elaborate-console.log
if [[ "${profile_compile_only}" == 0 ]]; then
    # -a builds the standalone axsim executable; xelab -R runs that kernel.
    # The xsim launcher expects a different, non-standalone xsimk snapshot.
    profile_run_arguments=(-R)
    profile_elaboration_log=simulate-console.log
fi
"${tool_dir}/xelab" tb_mygpu_trace_profile -mt 2 -a -s trace_profile_sim \
    --generic_top "READ_LATENCY=${PROFILE_READ_LATENCY:-32}" \
    --generic_top "RANDOM_STALLS=${PROFILE_RANDOM_STALLS:-0}" \
    --generic_top "RANDOM_SEED=${PROFILE_RANDOM_SEED:-826366246}" \
    --generic_top "MAX_CYCLES=${PROFILE_MAX_CYCLES:-60000000}" \
    "${profile_run_arguments[@]}" 2>&1 | tee "${profile_elaboration_log}"
if [[ "${profile_compile_only}" == 1 ]]; then
    echo 'Functional profiling fixture and full-core elaboration completed.'
    exit 0
fi
if rg -q '(^|[[:space:]])(FAIL|Fatal:|ERROR:|Error:)' simulate-console.log ||
   ! rg -q '^PASS complete preserved trace reaches full Fury core:' simulate-console.log; then
    echo "Full-trace functional profile failed; evidence retained in ${profile_output}" >&2
    exit 1
fi
python3 "${repo_dir}/scripts/analyze_trace_profile.py" "${profile_output}"
