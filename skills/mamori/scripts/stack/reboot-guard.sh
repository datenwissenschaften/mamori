#!/usr/bin/env bash
# Run by mamori-reboot.service while it holds the maintenance lock exclusively (maintenance.sh installs both):
# reboots when status.sh says a reboot is needed and no apt run is active, otherwise leaves it to the next night.
# Usage: reboot-guard.sh
set -euo pipefail

readonly STATUS_SH=/usr/local/lib/mamori/status.sh
readonly APT_UNITS=(apt-daily-upgrade.service apt-daily.service)

# The same rule as the status report: reboot-required, or an NVIDIA driver built newer than the one loaded.
# shellcheck source=../status.sh
source "${STATUS_SH}"

main() {
    local unit
    if ! reboot_needed; then
        echo "No reboot needed."
        return 0
    fi
    for unit in "${APT_UNITS[@]}"; do
        if systemctl is-active --quiet "${unit}"; then
            echo "Reboot postponed to the next night: ${unit} runs."
            return 0
        fi
    done
    echo "Rebooting."
    systemctl reboot
}

[[ "${BASH_SOURCE[0]}" != "${0}" ]] || main "$@"
