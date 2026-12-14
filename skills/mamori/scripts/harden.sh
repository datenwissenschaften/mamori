#!/usr/bin/env bash
# Runs on one server as root: CrowdSec with its nftables bouncer and fail2ban, both allowing the fleet.
# Usage: harden.sh <address-or-network>...
set -euo pipefail

readonly REPOSITORY_SCRIPT=https://install.crowdsec.net
readonly REPOSITORY=/etc/apt/sources.list.d/crowdsec_crowdsec.list
readonly PIN=/etc/apt/preferences.d/crowdsec
# Ubuntu Pro ranks its old CrowdSec 1.4 at 510, above the CrowdSec repository's current release.
readonly PIN_RULE="Package: crowdsec*
Pin: origin packagecloud.io
Pin-Priority: 600"
readonly OLD_CROWDSEC='^1\.4\.'
readonly BOUNCER=crowdsec-firewall-bouncer-nftables
readonly COLLECTIONS=(crowdsecurity/linux crowdsecurity/sshd)
readonly WEB_COLLECTIONS=(crowdsecurity/nginx crowdsecurity/base-http-scenarios)
readonly ACQUISITION=/etc/crowdsec/acquis.d
readonly WHITELIST=/etc/crowdsec/parsers/s02-enrich/mamori-allowlist.yaml
readonly IGNORE=/etc/fail2ban/jail.d/mamori-allowlist.local
readonly LOOPBACK="127.0.0.1/8 ::1"
readonly AUTH_LOG=/var/log/auth.log
readonly NGINX_LOGS=/var/log/nginx
readonly NGINX_ACQUISITION="filenames:
  - ${NGINX_LOGS}/*-access.log
labels:
  type: nginx"
readonly SSH_JOURNAL_ACQUISITION="source: journalctl
journalctl_filter:
  - _SYSTEMD_UNIT=ssh.service
labels:
  type: syslog"

die() {
    echo "$*" >&2
    exit 1
}

install_packages() {
    apt-get install --yes --quiet --no-upgrade "$@" >/dev/null
}

# Writes the file and succeeds only when its content changed, so a re-run restarts nothing.
changed_file() {
    [[ -f "$1" && "$(<"$1")" == "$2" ]] && return 1
    mkdir -p "$(dirname "$1")"
    # Ubuntu 26.04's Rust coreutils install cannot read /dev/stdin from a here-string.
    printf '%s\n' "$2" >"$1"
    chmod 0644 "$1"
}

refuse_old_crowdsec() {
    local version
    version="$(dpkg-query --show --showformat='${Version}' crowdsec 2>/dev/null)" || return 0
    # An in-place upgrade from 1.4 leaves dangling hub links behind.
    [[ ! "${version}" =~ ${OLD_CROWDSEC} ]] ||
        die "CrowdSec ${version} came from Ubuntu Pro: apt-get purge crowdsec, remove /etc/crowdsec and /var/lib/crowdsec, then run again"
}

missing_collections() {
    local installed collection
    installed="$(cscli collections list -o raw | cut -d, -f1)"
    for collection in "$@"; do
        grep -qxF "${collection}" <<<"${installed}" || echo "${collection}"
    done
}

whitelist() {
    local entry
    printf 'name: mamori/allowlist\ndescription: The fleet and the admin network\n'
    printf 'whitelist:\n  reason: fleet peer\n  ip:\n'
    for entry in "$@"; do [[ "${entry}" == */* ]] || echo "    - \"${entry}\""; done
    echo "  cidr:"
    for entry in "$@"; do [[ "${entry}" != */* ]] || echo "    - \"${entry}\""; done
}

configure_crowdsec() {
    local wanted=("${COLLECTIONS[@]}") missing restart=0
    if systemctl is-active --quiet nginx; then
        wanted+=("${WEB_COLLECTIONS[@]}")
        # The package's own detection may already read nginx; a second source would count every request twice.
        if ! grep -rqF "${NGINX_LOGS}" "${ACQUISITION}"; then
            changed_file "${ACQUISITION}/nginx.yaml" "${NGINX_ACQUISITION}" && restart=1
        fi
    fi
    # Without rsyslog sshd only logs to the journal.
    if [[ ! -e "${AUTH_LOG}" ]]; then
        changed_file "${ACQUISITION}/ssh-journal.yaml" "${SSH_JOURNAL_ACQUISITION}" && restart=1
    fi
    mapfile -t missing < <(missing_collections "${wanted[@]}")
    if ((${#missing[@]} > 0)); then
        cscli collections install "${missing[@]}"
        restart=1
    fi
    changed_file "${WHITELIST}" "$(whitelist "$@")" && restart=1
    ((restart == 0)) || systemctl restart crowdsec
}

configure_fail2ban() {
    changed_file "${IGNORE}" "$(printf '[DEFAULT]\nignoreip = %s %s' "${LOOPBACK}" "$*")" || return 0
    fail2ban-client reload >/dev/null
}

failed_login() {
    echo "Dec 14 10:00:00 server sshd[1]: Failed password for invalid user probe from $1 port 22 ssh2"
}

verify() {
    local entry
    cscli lapi status >/dev/null || die "The CrowdSec local API does not answer"
    cscli bouncers list -o raw | grep '^cs-firewall-bouncer-' >/dev/null || die "The firewall bouncer is not registered"
    # Docker's published ports bypass the input hook, so the bouncer must also drop in forward.
    nft list chain ip crowdsec crowdsec-chain-forward >/dev/null || die "The bouncer does not filter forwarded traffic"
    fail2ban-client status sshd >/dev/null || die "The fail2ban jail sshd is not running"
    for entry in "$@"; do
        fail2ban-client get sshd ignoreip | awk -v entry="${entry}" '$NF == entry { found = 1 } END { exit !found }' ||
            die "fail2ban could ban ${entry}"
        cscli explain --type syslog --log "$(failed_login "${entry%/*}")" | grep -F "ignored by whitelist" >/dev/null ||
            die "CrowdSec could ban ${entry}"
    done
}

main() {
    (($# > 0)) || die "pass the addresses and networks to allow"
    python3 -I -c 'import ipaddress, sys; [ipaddress.ip_network(entry) for entry in sys.argv[1:]]' "$@" ||
        die "pass IP addresses or networks without host bits"
    export DEBIAN_FRONTEND=noninteractive
    install_packages fail2ban
    [[ -e "${REPOSITORY}" ]] || curl --fail --silent --show-error --location "${REPOSITORY_SCRIPT}" | sh >/dev/null
    changed_file "${PIN}" "${PIN_RULE}" || true
    refuse_old_crowdsec
    install_packages crowdsec
    # The bouncer registers itself with the local API only when CrowdSec is already installed.
    install_packages "${BOUNCER}"
    configure_crowdsec "$@"
    configure_fail2ban "$@"
    verify "$@"
    echo "Hardened: CrowdSec with the firewall bouncer and fail2ban allow $# addresses and networks."
}

[[ "${BASH_SOURCE[0]}" != "${0}" ]] || main "$@"
