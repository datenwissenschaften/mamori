#!/usr/bin/env bash
# Runs on the admin machine: copies harden.sh to a machine and runs it with the trusted networks and every peer trusted.
# Usage: setup.sh [--ssh-from=<trusted|network,...>|--ssh-only-from=<network,...>] <ssh-alias> <reboot-time HH:MM> <open-ports, e.g. 80,443, or none> <trusted-networks, e.g. 198.51.100.0/24,10.0.0.0/24> [<peer-alias>...]
# --ssh-from closes SSH to everyone but the trusted addresses and the networks listed, --ssh-only-from to everyone but
# the networks listed; see harden.sh.
# To post the status report, set MAMORI_REPORT_URL and pass the token on stdin, never as an argument:
#   vault-command | MAMORI_REPORT_URL=https://evidence.example.com/api/evidence setup.sh <ssh-alias> ...
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ssh_from=()
if [[ "${1:-}" == --ssh-from=* || "${1:-}" == --ssh-only-from=* ]]; then
    ssh_from=("$1")
    shift
fi
readonly MACHINE="${1:?pass the ssh alias of the machine to harden}"
readonly REBOOT_TIME="${2:?pass the time of day for automatic reboots, HH:MM}"
readonly OPEN_PORTS="${3:?pass the ports open to everyone, e.g. 80,443, or none}"
readonly NETWORKS="${4:?pass the trusted networks in CIDR form, comma-separated}"
shift 4
readonly PEERS=("$@")
readonly HARDEN=/usr/local/lib/mamori/harden.sh
readonly STATUS=/usr/local/lib/mamori/status.sh
readonly REPORT_ENV=/etc/mamori/report.env
readonly REPORT_URL="${MAMORI_REPORT_URL:-}"
# A fresh connection, never a multiplexed one, proves that a new key login still works.
readonly FRESH=(-o BatchMode=yes -o ControlMaster=no -o ControlPath=none)

address() {
    ssh -G "$1" | awk '$1 == "hostname" { print $2 }'
}

# Read before any ssh, which would take stdin with it.
report_token=""
if [[ -n "${REPORT_URL}" ]]; then
    IFS= read -rs report_token || true
    [[ -n "${report_token}" ]] || { echo "MAMORI_REPORT_URL is set: pass the report token on stdin" >&2; exit 1; }
fi
IFS=, read -ra trusted <<<"${NETWORKS}"
for network in "${trusted[@]}"; do
    [[ "${network}" == */* ]] || { echo "${network} is not in CIDR form" >&2; exit 1; }
done
# Before passwords go, a key login must already work.
ssh "${FRESH[@]}" "${MACHINE}" true || { echo "${MACHINE} does not accept your key yet; add it first" >&2; exit 1; }
# Peers ssh into each other for deploys, secrets and backups, so none may ban another.
for peer in "${PEERS[@]}"; do
    trusted+=("$(address "${peer}")")
done
ssh "${MACHINE}" "sudo mkdir -p ${HARDEN%/*} && sudo tee ${HARDEN} >/dev/null && sudo chmod 0755 ${HARDEN}" <"${HERE}/harden.sh"
ssh "${MACHINE}" "sudo tee ${STATUS} >/dev/null && sudo chmod 0755 ${STATUS}" <"${HERE}/status.sh"
ssh "${MACHINE}" sudo --non-interactive "${HARDEN}" "${ssh_from[@]@Q}" "${REBOOT_TIME@Q}" "${OPEN_PORTS@Q}" "${trusted[@]@Q}"
if [[ -n "${REPORT_URL}" ]]; then
    printf 'MAMORI_REPORT_URL=%s\nMAMORI_REPORT_TOKEN=%s\nMAMORI_REPORT_NAME=%s\n' "${REPORT_URL}" "${report_token}" "${MACHINE}" |
        ssh "${MACHINE}" "sudo sh -c 'umask 077 && cat >${REPORT_ENV} && chown root:root ${REPORT_ENV} && chmod 0600 ${REPORT_ENV}'"
fi
# One run proves the report works, and the push too once report.env exists.
ssh "${MACHINE}" sudo --non-interactive systemctl start mamori-status.service ||
    { echo "The status report of ${MACHINE} failed: journalctl -u mamori-status" >&2; exit 1; }
ssh "${FRESH[@]}" "${MACHINE}" true ||
    { echo "A fresh login to ${MACHINE} fails: keep your open session and undo the last change from there" >&2; exit 1; }
echo "${MACHINE}: a fresh key login still works."
