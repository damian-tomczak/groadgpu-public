#!/usr/bin/env bash
# Runs in a transient system service on the programming host.
set -euo pipefail
cd -- "$(dirname -- "$0")"
choice=$1 action=$2 account=$3 manifest_hash=$4
vivado=$5 gowin=$6 location=$7
case $choice in
    both) cards=(tang ku5p) ;;
    tang|ku5p) cards=("$choice") ;;
    *) exit 2 ;;
esac
[[ $action == check || $action == program ]] || exit 2

# The SSH client can disappear while the service is writing flash. This log
# and the service must stay on the target until verification has finished.
exec >>program.log 2>&1
trap 'rc=$?; if ((rc)); then echo "Błąd podczas: $phase (kod $rc)."; fi; rm -f -- taau.fs fury.mcs' EXIT
phase="weryfikacja plików"
printf '%s  SHA256SUMS\n' "$manifest_hash" | sha256sum --check --status
sha256sum --strict --check SHA256SUMS
phase="uzyskiwanie blokady programowania"
exec 9>/run/groadgpu-release-flash.lock
flock -n 9 || { echo "Trwa inna operacja programowania GROADGPU."; exit 1; }

run_card() {
    local card=$1 step=$2
    if [[ $card == tang ]]; then
        local opts=()
        if [[ -n $gowin ]]; then opts+=(--programmer "$gowin"); fi
        if [[ -n $location ]]; then opts+=(--location "$location"); fi
        SUDO_USER="$account" python3 -B ./release_flash_tang.py "$step" "$PWD/taau.fs" "${opts[@]}"
    else
        local option=--release-check
        if [[ $step == program ]]; then option=--release-write; fi
        runuser -u "$account" -- env VIVADO_LAB="$vivado" bash ./program_flash.sh "$option" "$PWD/fury.mcs"
    fi
}

for card in "${cards[@]}"; do
    phase="kontrola JTAG $card"
    echo "$phase"
    run_card "$card" check
done
if [[ $action == check ]]; then
    echo "Zakończono kontrolę JTAG. Flash pozostał bez zmian."
    exit 0
fi
for card in "${cards[@]}"; do
    phase="programowanie i weryfikacja $card"
    echo "$phase"
    run_card "$card" program
    echo "Zapis i weryfikacja zakończone: $card"
done
echo "Zakończono programowanie. Uruchom ponownie komputer FPGA, aby system ponownie wykrył karty PCIe."
