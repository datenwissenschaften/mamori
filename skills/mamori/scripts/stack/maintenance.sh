#!/usr/bin/env bash
# Runs on a stack host as root: Mamori's maintenance lock, and with --reboot-at a guarded reboot.
# Scans and backups hold /run/mamori/maintenance.lock shared, updates and reboots exclusively. apt's upgrade run starts
# only while nobody holds it: a busy lock skips the run (exec-condition), and the next night's run installs.
# --reboot-at=HH:MM turns unattended-upgrades' own reboot off and reboots at that time instead, once nothing holds the
# lock (it waits up to 3 hours, then the next night tries again) and status.sh says a reboot is needed.
# A run states the whole wanted state: a run without --reboot-at removes the guarded reboot.
# Usage: maintenance.sh [--reboot-at=HH:MM]
set -euo pipefail

readonly LOCK_DIR=/run/mamori
readonly LOCK="${LOCK_DIR}/maintenance.lock"
readonly TMPFILES=/etc/tmpfiles.d/mamori.conf
readonly TMPFILES_RULES="d ${LOCK_DIR} 0700 root root -"
readonly APT_DROP_IN=/etc/systemd/system/apt-daily-upgrade.service.d/50-mamori-lock.conf
# Without the folder nobody can hold the lock, so apt goes on; a broken lock must never stop security updates.
readonly APT_DROP_IN_RULES="[Service]
ExecCondition=/bin/sh -c '[ ! -d ${LOCK_DIR} ] || exec flock --nonblock --exclusive ${LOCK} true'"
readonly STATUS_SCRIPT=/usr/local/lib/mamori/status.sh
readonly GUARD_SCRIPT=/usr/local/lib/mamori/reboot-guard.sh
readonly GUARD_APT=/etc/apt/apt.conf.d/53mamori-guarded-reboot
readonly GUARD_APT_RULES='Unattended-Upgrade::Automatic-Reboot "false";'
readonly GUARD_FILE=/etc/mamori/reboot-guard
readonly GUARD_TIMER_NAME=mamori-reboot.timer
readonly GUARD_SERVICE=/etc/systemd/system/mamori-reboot.service
readonly GUARD_SERVICE_UNIT="[Unit]
Description=Mamori guarded reboot
After=apt-daily-upgrade.service

[Service]
Type=oneshot
# A lock still busy after 3 hours postpones the reboot to the next night (exit 75).
ExecStart=/usr/bin/flock --exclusive --wait 10800 --conflict-exit-code 75 ${LOCK} ${GUARD_SCRIPT}
SuccessExitStatus=75"
readonly GUARD_TIMER="/etc/systemd/system/${GUARD_TIMER_NAME}"

die() {
    echo "$*" >&2
    exit 1
}

changed_file() {
    [[ -f "$1" && "$(<"$1")" == "$2" ]] && return 1
    mkdir -p "$(dirname "$1")"
    printf '%s\n' "$2" >"$1"
    chmod 0644 "$1"
}

guarded_reboot() {
    local reload="$1" source
    source="$(dirname "${BASH_SOURCE[0]}")/reboot-guard.sh"
    [[ -f "${STATUS_SCRIPT}" ]] || die "${STATUS_SCRIPT} is missing: run harden.sh first"
    [[ -f "${source}" ]] || die "reboot-guard.sh must sit next to maintenance.sh"
    if ! cmp -s "${source}" "${GUARD_SCRIPT}"; then
        mkdir -p "$(dirname "${GUARD_SCRIPT}")"
        cp "${source}" "${GUARD_SCRIPT}"
        chmod 0755 "${GUARD_SCRIPT}"
    fi
    changed_file "${GUARD_APT}" "${GUARD_APT_RULES}" || true
    changed_file "${GUARD_SERVICE}" "${GUARD_SERVICE_UNIT}" && reload=1
    changed_file "${GUARD_TIMER}" "[Unit]
Description=Mamori guarded reboot at $2

[Timer]
OnCalendar=*-*-* $2:00

[Install]
WantedBy=timers.target" && reload=1
    changed_file "${GUARD_FILE}" "${GUARD_TIMER_NAME}" || true
    ((reload == 0)) || systemctl daemon-reload
    systemctl enable --quiet --now "${GUARD_TIMER_NAME}"
}

no_guarded_reboot() {
    local reload="$1"
    if [[ -e "${GUARD_TIMER}" ]]; then
        systemctl disable --quiet --now "${GUARD_TIMER_NAME}"
        reload=1
    fi
    rm -f "${GUARD_TIMER}" "${GUARD_SERVICE}" "${GUARD_APT}" "${GUARD_SCRIPT}"
    # A reboot guard of the machine's own stays named.
    if [[ -f "${GUARD_FILE}" && "$(<"${GUARD_FILE}")" == "${GUARD_TIMER_NAME}" ]]; then rm -f "${GUARD_FILE}"; fi
    ((reload == 0)) || systemctl daemon-reload
}

main() {
    local reboot_at="" reload=0
    case "${1:-}" in
    --reboot-at=*) reboot_at="${1#*=}" ;;
    "") ;;
    *) die "Usage: maintenance.sh [--reboot-at=HH:MM]" ;;
    esac
    (($# <= 1)) || die "Usage: maintenance.sh [--reboot-at=HH:MM]"
    [[ -z "${reboot_at}" || "${reboot_at}" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] || die "pass the reboot time as HH:MM"
    changed_file "${TMPFILES}" "${TMPFILES_RULES}" || true
    systemd-tmpfiles --create "${TMPFILES}"
    changed_file "${APT_DROP_IN}" "${APT_DROP_IN_RULES}" && reload=1
    if [[ -n "${reboot_at}" ]]; then
        guarded_reboot "${reload}" "${reboot_at}"
        echo "Maintenance lock in place; apt waits for it, and the machine reboots at ${reboot_at} once it is free."
    else
        no_guarded_reboot "${reload}"
        echo "Maintenance lock in place; apt waits for it."
    fi
}

[[ "${BASH_SOURCE[0]}" != "${0}" ]] || main "$@"
