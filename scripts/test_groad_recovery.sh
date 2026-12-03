#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
mkdir -p "${project_root}/build/tests"
"${CC:-cc}" -std=c11 -Wall -Wextra -Werror -pedantic -O2 \
    -fsanitize=undefined -fno-sanitize-recover=all \
    "${project_root}/host/linux/test_groad_recovery.c" \
    -o "${project_root}/build/tests/test_groad_recovery"
"${project_root}/build/tests/test_groad_recovery"
