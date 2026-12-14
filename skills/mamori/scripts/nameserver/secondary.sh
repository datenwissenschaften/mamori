#!/usr/bin/env bash
# Runs on the admin machine: makes one server the TSIG secondary of the other's NSD.
# Usage: secondary.sh <primary-alias> <secondary-alias>
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
readonly PRIMARY="${1:?pass the ssh alias of the primary nameserver}"
readonly SECONDARY="${2:?pass the ssh alias of the secondary nameserver}"
readonly KEY=/etc/nsd/transfer.key
readonly LIBRARY=/usr/local/lib/mamori

address() {
    ssh -G "$1" | awk '$1 == "hostname" { print $2 }'
}

# Writes stdin to a root-owned file; the umask keeps the key private from its first byte.
install_file() {
    ssh "$1" "sudo mkdir -p ${2%/*} && sudo sh -c 'umask 077 && cat >$2' && sudo chmod $3 $2"
}

primary_address="$(address "${PRIMARY}")"
secondary_address="$(address "${SECONDARY}")"
install_file "${PRIMARY}" "${LIBRARY}/zones-to-secondary.awk" 0644 <"${HERE}/zones-to-secondary.awk"
install_file "${PRIMARY}" "${LIBRARY}/primary.sh" 0755 <"${HERE}/primary.sh"
ssh "${PRIMARY}" sudo --non-interactive "${LIBRARY}/primary.sh" "${secondary_address}"
# The transfer key goes from server to server through this pipe and is never printed.
ssh "${PRIMARY}" sudo --non-interactive cat "${KEY}" | install_file "${SECONDARY}" "${KEY}" 0600
mapfile -t zones < <(ssh "${PRIMARY}" "awk -f ${LIBRARY}/zones-to-secondary.awk -v list=1 /etc/nsd/nsd.conf")
install_file "${SECONDARY}" "${LIBRARY}/secondary-host.sh" 0755 <"${HERE}/secondary-host.sh"
ssh "${SECONDARY}" sudo --non-interactive "${LIBRARY}/secondary-host.sh" "${secondary_address}" "${primary_address}" \
    "${zones[@]}"
