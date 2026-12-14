#!/usr/bin/env bash
# Runs on the admin machine: copies harden.sh to a server and runs it with every peer allowed.
# Usage: setup.sh <server-alias> <admin-network-cidr> <peer-alias>...
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
readonly SERVER="${1:?pass the ssh alias of the server to harden}"
readonly ADMIN_NETWORK="${2:?pass the admin network in CIDR form}"
shift 2
readonly PEERS=("$@")
readonly HARDEN=/usr/local/lib/mamori/harden.sh

address() {
    ssh -G "$1" | awk '$1 == "hostname" { print $2 }'
}

((${#PEERS[@]} > 0)) || { echo "pass the ssh aliases of the servers that ssh into each other" >&2; exit 1; }
[[ "${ADMIN_NETWORK}" == */* ]] || { echo "the admin network must be in CIDR form" >&2; exit 1; }
# Peers ssh into each other for deploys, secrets and backups, so none may ban another.
allowed=("${ADMIN_NETWORK}")
for peer in "${PEERS[@]}"; do
    allowed+=("$(address "${peer}")")
done
ssh "${SERVER}" "sudo mkdir -p ${HARDEN%/*} && sudo tee ${HARDEN} >/dev/null && sudo chmod 0755 ${HARDEN}" <"${HERE}/harden.sh"
ssh "${SERVER}" sudo --non-interactive "${HARDEN}" "${allowed[@]@Q}"
