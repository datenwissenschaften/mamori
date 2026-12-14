#!/usr/bin/env bash
# Runs on the secondary as root: NSD pulls every zone from the primary and waits until the SOA serials match.
# Usage: secondary-host.sh <own-address> <primary-address> <zone>...
set -euo pipefail

readonly OWN_ADDRESS="${1:?pass the address this nameserver answers on}"
readonly PRIMARY_ADDRESS="${2:?pass the address of the primary nameserver}"
shift 2
readonly ZONES=("$@")
readonly CONFIG=/etc/nsd/nsd.conf
readonly KEY=/etc/nsd/transfer.key
readonly ZONES_DIR=/var/lib/nsd
readonly SYNC_SECONDS=60

fail() {
    echo "secondary: $1" >&2
    exit 1
}

serial() {
    dig +short +norecurse "@$1" "$2" SOA | awk '{ print $3 }'
}

((${#ZONES[@]} > 0)) || fail "pass the zones to serve"
[[ -s "${KEY}" ]] || fail "copy the transfer key from the primary to ${KEY} first"
export DEBIAN_FRONTEND=noninteractive
apt-get install --yes --quiet nsd dnsutils >/dev/null
ufw allow 53/tcp >/dev/null
ufw allow 53/udp >/dev/null
[[ -s /etc/nsd/nsd_control.key ]] || nsd-control-setup >/dev/null
config="$(
    printf 'server:\n    ip-address: %s\n    port: 53\n    username: nsd\n    zonesdir: "%s"\n\n' "${OWN_ADDRESS}" "${ZONES_DIR}"
    printf 'remote-control:\n    control-enable: yes\n\n'
    printf 'key:\n    name: "transfer"\n    algorithm: hmac-sha256\n    secret: "%s"\n\n' "$(<"${KEY}")"
    printf 'pattern:\n    name: "from-primary"\n    zonefile: "%%s.zone"\n'
    printf '    request-xfr: %s transfer\n    allow-notify: %s transfer\n' "${PRIMARY_ADDRESS}" "${PRIMARY_ADDRESS}"
    for zone in "${ZONES[@]}"; do
        printf '\nzone:\n    name: "%s"\n    include-pattern: "from-primary"\n' "${zone}"
    done
)"
# Ubuntu 26.04's Rust coreutils install cannot read /dev/stdin from a here-string.
printf '%s\n' "${config}" >"${CONFIG}"
chmod 0640 "${CONFIG}"
chgrp nsd "${CONFIG}"
nsd-checkconf "${CONFIG}"
systemctl restart nsd
for zone in "${ZONES[@]}"; do
    wanted="$(serial "${PRIMARY_ADDRESS}" "${zone}")"
    [[ -n "${wanted}" ]] || fail "the primary does not answer for ${zone}"
    for _ in $(seq "${SYNC_SECONDS}"); do
        [[ "$(serial "${OWN_ADDRESS}" "${zone}")" == "${wanted}" ]] && continue 2
        sleep 1
    done
    fail "${zone} did not reach serial ${wanted} within ${SYNC_SECONDS} seconds"
done
echo "Secondary: ${#ZONES[@]} zones match the primary."
