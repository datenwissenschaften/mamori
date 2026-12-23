#!/usr/bin/env bash
# Runs on the admin machine: copies harden.sh to a machine and runs it with the admin network and every peer trusted.
# Usage: setup.sh <ssh-alias> <reboot-time HH:MM> <open-ports, e.g. 80,443, or none> <admin-network-cidr> [<peer-alias>...]
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
readonly MACHINE="${1:?pass the ssh alias of the machine to harden}"
readonly REBOOT_TIME="${2:?pass the time of day for automatic reboots, HH:MM}"
readonly OPEN_PORTS="${3:?pass the ports open to everyone, e.g. 80,443, or none}"
readonly ADMIN_NETWORK="${4:?pass the admin network in CIDR form}"
shift 4
readonly PEERS=("$@")
readonly HARDEN=/usr/local/lib/mamori/harden.sh
# A fresh connection, never a multiplexed one, proves that a new key login still works.
readonly FRESH=(-o BatchMode=yes -o ControlMaster=no -o ControlPath=none)

address() {
    ssh -G "$1" | awk '$1 == "hostname" { print $2 }'
}

[[ "${ADMIN_NETWORK}" == */* ]] || { echo "the admin network must be in CIDR form" >&2; exit 1; }
# Before passwords go, a key login must already work.
ssh "${FRESH[@]}" "${MACHINE}" true || { echo "${MACHINE} does not accept your key yet; add it first" >&2; exit 1; }
# Peers ssh into each other for deploys, secrets and backups, so none may ban another.
trusted=("${ADMIN_NETWORK}")
for peer in "${PEERS[@]}"; do
    trusted+=("$(address "${peer}")")
done
ssh "${MACHINE}" "sudo mkdir -p ${HARDEN%/*} && sudo tee ${HARDEN} >/dev/null && sudo chmod 0755 ${HARDEN}" <"${HERE}/harden.sh"
ssh "${MACHINE}" sudo --non-interactive "${HARDEN}" "${REBOOT_TIME@Q}" "${OPEN_PORTS@Q}" "${trusted[@]@Q}"
ssh "${FRESH[@]}" "${MACHINE}" true ||
    { echo "A fresh login to ${MACHINE} fails: keep your open session and undo the last change from there" >&2; exit 1; }
echo "${MACHINE}: a fresh key login still works."
