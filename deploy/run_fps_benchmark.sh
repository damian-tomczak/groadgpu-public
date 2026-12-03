#!/usr/bin/env bash
set -euo pipefail

if (( $# < 4 )); then
    echo "Usage: $0 LOG_DIR LABEL FRAMES COMMAND [ARG ...]" >&2
    exit 2
fi

log_dir=$1
label=$2
frames=$3
shift 3

if [[ ! "$frames" =~ ^[1-9][0-9]{0,9}$ ]] || (( frames > 2147483647 )); then
    echo "FPS_FRAMES must be a positive signed 32-bit integer." >&2
    exit 2
fi

mkdir -p -- "$log_dir"
log=$(mktemp --suffix=.log -- "$log_dir/$label-XXXXXXXX")
printf '%s\n' "Benchmark log: $log"
{
    printf '%s date=%s frames=%s' "$label" "$(date -Is)" "$frames"
    printf ' %q' "$@"
    printf '\n'
    LC_ALL=C "$@"
} 2>&1 | tee "$log"

if ! awk -v expected="$frames" '
    /^FPS summary: mode=[^ ]+ frames=[0-9]+ elapsed=[0-9]+\.[0-9]+ s fps=[0-9]+\.[0-9]+$/ {
        split($4, field, "=")
        if (field[2] == expected) completed = 1
    }
    END { exit !completed }
' "$log"; then
    printf 'Missing FPS summary for %s completed frames.\n' "$frames" >&2
    exit 1
fi
