#!/usr/bin/env bash
# Runs on the primary as root: every zone notifies the secondary and lets it transfer with a TSIG key.
# Usage: primary.sh <secondary-address>
set -euo pipefail

readonly SECONDARY_ADDRESS="${1:?pass the address of the secondary nameserver}"
readonly CONFIG=/etc/nsd/nsd.conf
readonly KEY=/etc/nsd/transfer.key
readonly PATTERN=/etc/nsd/nsd.conf.d/secondary.conf
readonly REWRITE=/usr/local/lib/mamori/zones-to-secondary.awk
readonly BACKUP="${CONFIG}.before-secondary"

[[ -s "${KEY}" ]] || (umask 077 && openssl rand -base64 32 >"${KEY}")
mkdir -p "${PATTERN%/*}"
# Ubuntu 26.04's Rust coreutils install cannot read /dev/stdin, so write with a redirect.
(umask 027 && cat >"${PATTERN}") <<EOF
key:
    name: "transfer"
    algorithm: hmac-sha256
    secret: "$(<"${KEY}")"

pattern:
    name: "to-secondary"
    notify: ${SECONDARY_ADDRESS} transfer
    provide-xfr: ${SECONDARY_ADDRESS} transfer
EOF
chmod 0640 "${PATTERN}"
chgrp nsd "${PATTERN}"
[[ -e "${BACKUP}" ]] || cp --preserve=all "${CONFIG}" "${BACKUP}"
rewritten="$(mktemp)"
trap 'rm -f "${rewritten}"' EXIT
awk -f "${REWRITE}" "${CONFIG}" >"${rewritten}"
nsd-checkconf "${rewritten}"
if ! cmp --quiet "${rewritten}" "${CONFIG}"; then
    cat "${rewritten}" >"${CONFIG}"
    systemctl restart nsd
fi
systemctl is-active --quiet nsd
echo "Primary: every zone notifies and transfers to the secondary."
