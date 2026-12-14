#!/usr/bin/env bash
# Keep the complete build process tree separate from desktop applications.
set -euo pipefail

cpu_percent="${GROAD_BUILD_CPU_PERCENT:-75}"
if [[ ! "${cpu_percent}" =~ ^[1-9][0-9]?$ ]] || (( cpu_percent > 80 )); then
    echo 'GROAD_BUILD_CPU_PERCENT must be an integer from 1 to 80.' >&2
    exit 2
fi

if [[ "${1:-}" == --inside-scope || "${1:-}" == --check-only ]]; then
    mode="$1"
    shift
    # Check the actual kernel limits before starting any build process. A
    # successful systemd-run alone does not prove controller availability.
    python3 - "${cpu_percent}" <<'PY'
from pathlib import Path
import os
import sys

cpu_percent = int(sys.argv[1])
membership = Path('/proc/self/cgroup').read_text().splitlines()
unified = next((line[3:] for line in membership if line.startswith('0::')), None)
if unified is None:
    raise SystemExit('Build requires cgroup v2 resource limits.')
group = Path('/sys/fs/cgroup') / unified.lstrip('/')
limits = {
    'memory.high': 22 * 1024**3,
    'memory.max': 24 * 1024**3,
    'memory.swap.max': 1024**3,
}
try:
    for name, ceiling in limits.items():
        value = (group / name).read_text().strip()
        if value == 'max' or not 0 <= int(value) <= ceiling:
            raise ValueError(f'{name}={value}')
    quota, period = (group / 'cpu.max').read_text().split()
    if quota == 'max' or not 0 < 100 * int(quota) <= cpu_percent * os.cpu_count() * int(period):
        raise ValueError(f'cpu.max={quota} {period}')
    if (group / 'memory.oom.group').read_text().strip() != '1':
        raise ValueError('memory.oom.group is not enabled')
except (OSError, ValueError) as error:
    raise SystemExit(f'Refusing to run without verified build limits: {error}')
print(f'Build cgroup: {group}', flush=True)
print(f'Build limits: RAM high 22 GiB / max 24 GiB; swap 1 GiB; CPU {cpu_percent}% of logical CPUs; nice 10.', flush=True)
PY
    if [[ "${mode}" == --check-only ]]; then
        exit 0
    fi
    export GROAD_BUILD_LIMITED=1
    exec nice -n 10 "$@"
fi

if [[ $# == 0 ]]; then
    echo "Usage: $0 command [arguments...]" >&2
    exit 2
fi
if ! command -v systemd-run >/dev/null; then
    echo 'systemd-run is required to enforce build resource limits.' >&2
    exit 1
fi
if ! command -v python3 >/dev/null; then
    echo 'python3 is required to enforce the build wall deadline.' >&2
    exit 1
fi

# Three hours is the default and the largest finite limit. Zero explicitly
# disables the local deadline; an existing parent deadline still applies.
build_timeout_seconds="${GROAD_BUILD_TIMEOUT_SECONDS:-10800}"
if [[ "${build_timeout_seconds}" == 0 ]]; then
    runtime_max=infinity
    echo 'Build wall timeout disabled by request. Any inherited deadline still applies.' >&2
elif [[ ! "${build_timeout_seconds}" =~ ^[1-9][0-9]{0,4}$ ]] || (( build_timeout_seconds > 10800 )); then
    echo 'GROAD_BUILD_TIMEOUT_SECONDS must be an integer from 0 to 10800 (0 disables the local timeout).' >&2
    exit 2
else
    runtime_max="${build_timeout_seconds}s"
    echo "Build hard timeout: ${build_timeout_seconds} seconds (maximum 10800)." >&2
fi

cpu_quota_percent="$(( $(getconf _NPROCESSORS_ONLN) * cpu_percent ))"
# One suspend-aware deadline covers all nested work. Reuse the verified
# parent scope so killing it also catches detached grandchildren.
script_dir="$(cd -- "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd)"
if [[ "${GROAD_BUILD_LIMITED:-0}" == 1 ]]; then
    bash "${BASH_SOURCE[0]}" --check-only
    exec python3 "${script_dir}/build_wallcap.py" --seconds "${build_timeout_seconds}" \
        --unit "${GROAD_BUILD_SCOPE_UNIT:?Missing parent build scope}" --reuse-scope -- "$@"
fi

# RuntimeMaxSec remains an independent active-time backstop. The outer Python
# watchdog uses CLOCK_BOOTTIME, which also advances while the laptop sleeps.
# The scope is excluded from systemd-oomd selection where it honors the
# preference. The kernel still enforces the cgroup memory limits below.
scope_unit="groadgpu-build-$$.scope"
exec python3 "${script_dir}/build_wallcap.py" --seconds "${build_timeout_seconds}" \
    --unit "${scope_unit}" -- \
    systemd-run --user --scope --collect --quiet \
    --unit="${scope_unit}" \
    --property="RuntimeMaxSec=${runtime_max}" \
    --property=KillMode=control-group \
    --property=KillSignal=SIGKILL \
    --property=MemoryHigh=22G \
    --property=MemoryMax=24G \
    --property=MemorySwapMax=1G \
    --property="CPUQuota=${cpu_quota_percent}%" \
    --property=ManagedOOMPreference=omit \
    --property=OOMPolicy=kill \
    bash "${BASH_SOURCE[0]}" --inside-scope "$@"
