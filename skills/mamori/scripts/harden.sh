#!/usr/bin/env bash
# Runs on one machine as root (Debian, Ubuntu or Raspberry Pi OS; amd64, arm64 or armhf): keys-only SSH, a firewall,
# CrowdSec with its nftables bouncer and fail2ban, security updates that reboot at a set time, and a status report.
# Trusted addresses (the fleet and the admin network) are never banned and reach every port.
# SSH is open to everyone, or with --ssh-from only to the trusted addresses (=trusted) plus the networks listed, or with
# --ssh-only-from only to the networks listed: trusted addresses outside them keep every other port but lose SSH.
# Usage: harden.sh [--ssh-from=<trusted|network,...>|--ssh-only-from=<network,...>] <reboot-time HH:MM> <open-ports, e.g. 80,443,53, or none> <trusted address-or-network>...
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
readonly OS_RELEASE=/etc/os-release
# CrowdSec's local API defaults to 8080, which home machines often serve already; the bouncer then reads that
# program's web page ("invalid character '<'") and never starts. Such a machine moves the API to a free port.
readonly LAPI_PORT=8080
readonly LAPI_MOVED=127.0.0.1:6464
readonly LAPI_OVERRIDE=/etc/crowdsec/config.yaml.local
readonly LAPI_CREDENTIALS=/etc/crowdsec/local_api_credentials.yaml
readonly BOUNCER_OVERRIDE=/etc/crowdsec/bouncers/crowdsec-firewall-bouncer.yaml.local
readonly COLLECTIONS=(crowdsecurity/linux crowdsecurity/sshd)
readonly WEB_COLLECTIONS=(crowdsecurity/nginx crowdsecurity/base-http-scenarios)
readonly ACQUISITION=/etc/crowdsec/acquis.d
readonly WHITELIST=/etc/crowdsec/parsers/s02-enrich/mamori-allowlist.yaml
# fail2ban keeps one ignoreip and the file read last wins, so Mamori's sorts last and extends what came before.
readonly IGNORE=/etc/fail2ban/jail.d/zz-mamori-allowlist.local
readonly OLD_IGNORE=/etc/fail2ban/jail.d/mamori-allowlist.local
readonly LOOPBACK="127.0.0.1/8 ::1"
readonly AUTH_LOG=/var/log/auth.log
readonly NGINX_LOGS=/var/log/nginx
readonly NGINX_ACQUISITION="filenames:
  - ${NGINX_LOGS}/*-access.log
labels:
  type: nginx"
readonly SSHD_DROP_IN=/etc/ssh/sshd_config.d/00-mamori.conf
# sshd keeps the first value it reads, so this drop-in must sort before every other one.
# The keepalive drops a client only after 10 minutes without an answer, so long sessions stay (CIS wants both > 0).
readonly SSHD_RULES="PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
ClientAliveInterval 300
ClientAliveCountMax 2
LoginGraceTime 60
MaxStartups 10:30:60
MACs -umac-64@openssh.com,umac-64-etm@openssh.com,umac-128-etm@openssh.com"
# CIS ranges of the effective keepalive, which a drop-in that sorts earlier could still set.
readonly CLIENT_ALIVE_MAX=(900 3)
# OpenSSH 9.8 and later penalise an address for failed and unauthenticated connections. The exemption has its own
# drop-in that sorts first too, so a sshd that refuses it never takes the keys-only rules with it.
readonly SSHD_PENALTY_EXEMPT=/etc/ssh/sshd_config.d/00-mamori-penalty-exempt.conf
readonly PENALTIES_SINCE=(9 8)
readonly FIREWALL_STATE=/etc/mamori/firewall
readonly SSH_PORT=22/tcp
readonly PERIODIC=/etc/apt/apt.conf.d/20auto-upgrades
readonly PERIODIC_RULES='APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";'
readonly REBOOT=/etc/apt/apt.conf.d/52mamori-reboot
# Debian's unattended-upgrades only knows Debian's origins, so on Raspberry Pi OS 32-bit nothing would install.
readonly RASPBIAN_ORIGINS=/etc/apt/apt.conf.d/51mamori-raspbian-origins
readonly RASPBIAN_ORIGINS_RULES='Unattended-Upgrade::Origins-Pattern {
        "origin=Raspbian,codename=${distro_codename},label=Raspbian";
        "origin=Raspberry Pi Foundation,codename=${distro_codename},label=Raspberry Pi Foundation";
};'
# Without rsyslog fail2ban's sshd jail finds no log and fail2ban does not start.
readonly SSHD_JOURNAL_JAIL=/etc/fail2ban/jail.d/mamori-sshd-journal.local
readonly SSHD_JOURNAL_JAIL_RULES="[sshd]
backend = systemd"
readonly KERNEL=/etc/sysctl.d/90-mamori.conf
# Safe on every machine: forwarding and reverse-path filtering stay as Docker and WireGuard need them.
readonly KERNEL_RULES="kernel.kptr_restrict = 2
kernel.dmesg_restrict = 1
kernel.unprivileged_bpf_disabled = 1
net.core.bpf_jit_harden = 2
kernel.yama.ptrace_scope = 1
fs.protected_fifos = 2
fs.protected_regular = 2
fs.suid_dumpable = 0
net.ipv4.conf.all.accept_redirects = 0
net.ipv4.conf.default.accept_redirects = 0
net.ipv6.conf.all.accept_redirects = 0
net.ipv6.conf.default.accept_redirects = 0
net.ipv4.conf.all.send_redirects = 0
net.ipv4.conf.default.send_redirects = 0
net.ipv4.conf.all.secure_redirects = 0
net.ipv4.conf.default.secure_redirects = 0
net.ipv4.conf.all.accept_source_route = 0
net.ipv4.conf.default.accept_source_route = 0
net.ipv6.conf.all.accept_source_route = 0
net.ipv6.conf.default.accept_source_route = 0
net.ipv4.conf.all.log_martians = 1
net.ipv4.conf.default.log_martians = 1
net.ipv4.icmp_echo_ignore_broadcasts = 1
net.ipv4.tcp_syncookies = 1"
readonly MODULES=/etc/modprobe.d/90-mamori.conf
# Network protocols nothing on a server uses; userspace SCTP (WebRTC) needs no kernel module.
readonly UNUSED_MODULES=(dccp tipc rds sctp)
readonly LIMITS=/etc/security/limits.d/90-mamori.conf
readonly LIMITS_RULES="* hard core 0"
readonly STATUS_SCRIPT=/usr/local/lib/mamori/status.sh
readonly STATUS_SERVICE=/etc/systemd/system/mamori-status.service
readonly STATUS_SERVICE_UNIT="[Unit]
Description=Mamori status report
After=network-online.target
Wants=network-online.target
# A failed post (the API timed out) runs again after 5 minutes, at most 3 times an hour.
StartLimitIntervalSec=1h
StartLimitBurst=4

[Service]
Type=oneshot
ExecStart=${STATUS_SCRIPT}
Restart=on-failure
RestartSec=5min
Nice=10
ProtectSystem=full
ProtectHome=read-only
PrivateTmp=yes
NoNewPrivileges=yes"
readonly STATUS_TIMER=/etc/systemd/system/mamori-status.timer
readonly STATUS_TIMER_UNIT="[Unit]
Description=Mamori status report 5 minutes after boot and every 6 hours

[Timer]
OnBootSec=5min
OnUnitActiveSec=6h

[Install]
WantedBy=timers.target"
readonly SSH_JOURNAL_ACQUISITION="source: journalctl
journalctl_filter:
  - _SYSTEMD_UNIT=ssh.service
labels:
  type: syslog"

die() {
    echo "$*" >&2
    exit 1
}

raspbian() {
    grep -qxE 'ID="?raspbian"?' "${OS_RELEASE}"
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

# The ignoreip entries of every other fail2ban file, which Mamori's file would otherwise replace.
ignored_elsewhere() {
    local file
    for file in /etc/fail2ban/jail.local /etc/fail2ban/jail.d/*.conf /etc/fail2ban/jail.d/*.local; do
        [[ -f "${file}" && "${file}" != "${IGNORE}" && "${file}" != "${OLD_IGNORE}" ]] || continue
        sed -n 's/^[[:space:]]*ignoreip[[:space:]]*=//p' "${file}"
    done | tr -s ' \t' '\n\n'
}

configure_fail2ban() {
    local reload=0 entry entries=()
    if [[ ! -e "${AUTH_LOG}" ]]; then
        changed_file "${SSHD_JOURNAL_JAIL}" "${SSHD_JOURNAL_JAIL_RULES}" && reload=1
    fi
    if [[ -e "${OLD_IGNORE}" ]]; then
        rm -f "${OLD_IGNORE}"
        reload=1
    fi
    for entry in ${LOOPBACK} "$@" $(ignored_elsewhere); do
        if [[ -n "${entry}" && " ${entries[*]} " != *" ${entry} "* ]]; then entries+=("${entry}"); fi
    done
    changed_file "${IGNORE}" "$(printf '[DEFAULT]\nignoreip = %s' "${entries[*]}")" && reload=1
    ((reload == 1)) || return 0
    if systemctl is-active --quiet fail2ban; then
        fail2ban-client reload >/dev/null
        return 0
    fi
    # It could not start before (no log for the sshd jail), so there is nothing to reload.
    systemctl restart fail2ban
    for _ in {1..30}; do fail2ban-client ping >/dev/null 2>&1 && return 0; sleep 1; done
    die "fail2ban did not start"
}

penalties_supported() {
    local version
    # An sshd older than -V still prints its version, in the usage message.
    version="$(sshd -V 2>&1)" || true
    [[ "${version}" =~ OpenSSH_([0-9]+)\.([0-9]+) ]] || return 1
    ((BASH_REMATCH[1] > PENALTIES_SINCE[0] ||
        (BASH_REMATCH[1] == PENALTIES_SINCE[0] && BASH_REMATCH[2] >= PENALTIES_SINCE[1])))
}

configure_sshd() {
    local reload=0
    if changed_file "${SSHD_DROP_IN}" "${SSHD_RULES}"; then
        if ! sshd -t; then
            rm -f "${SSHD_DROP_IN}"
            die "sshd refused the Mamori drop-in, so it was removed again"
        fi
        reload=1
    fi
    if ! penalties_supported; then
        if [[ -e "${SSHD_PENALTY_EXEMPT}" ]]; then
            rm -f "${SSHD_PENALTY_EXEMPT}"
            reload=1
        fi
    elif changed_file "${SSHD_PENALTY_EXEMPT}" "PerSourcePenaltyExemptList $(IFS=,; echo "$*")"; then
        if sshd -t 2>/dev/null; then
            reload=1
        else
            rm -f "${SSHD_PENALTY_EXEMPT}"
            echo "sshd refused the penalty exemption, so it was removed again: trusted addresses can be penalised" >&2
        fi
    fi
    # A reload keeps every open session, which is the way back in if the new rules shut someone out.
    ((reload == 0)) || systemctl reload ssh
}

firewall_rules() {
    local ports="$1" entry port network
    shift
    echo "default deny incoming"
    echo "default allow outgoing"
    if [[ -z "${ssh_from}" ]]; then
        echo "allow ${SSH_PORT}"
    elif [[ "${ssh_from}" != trusted ]]; then
        for network in ${ssh_from//,/ }; do echo "allow from ${network} to any port ${SSH_PORT%/*} proto tcp"; done
    fi
    if [[ "${ports}" != none ]]; then
        for port in ${ports//,/ }; do echo "allow ${port}"; done
    fi
    for entry in "$@"; do echo "allow from ${entry}"; done
    ((ssh_only == 1)) || return 0
    # UFW keeps the first matching rule, so the deny sorts before the trusted address's rule for every port.
    for entry in $(outside_networks "${ssh_from}" "$@"); do
        echo "prepend deny from ${entry} to any port ${SSH_PORT%/*} proto tcp"
    done
}

# The entries that lie in none of the comma-separated networks of their own address family.
outside_networks() {
    python3 -I -c '
import ipaddress, sys
networks = [ipaddress.ip_network(network) for network in sys.argv[1].split(",")]
for entry in sys.argv[2:]:
    inside = ipaddress.ip_network(entry)
    if not any(inside.version == network.version and inside.subnet_of(network) for network in networks):
        print(entry)
' "$@"
}

configure_firewall() {
    local rules rule previous=""
    rules="$(firewall_rules "$@")"
    [[ ! -f "${FIREWALL_STATE}" ]] || previous="$(<"${FIREWALL_STATE}")"
    changed_file "${FIREWALL_STATE}" "${rules}" || return 0
    while read -r rule; do
        # shellcheck disable=SC2086 # each rule is a list of ufw arguments
        ufw ${rule} >/dev/null
    done <<<"${rules}"
    # UFW keeps a rule until it is deleted, so a network or port the new run leaves out would stay open. The new
    # rules come first, so no source loses SSH in between.
    while read -r rule; do
        if [[ "${rule}" == allow* || "${rule}" == prepend* ]] && ! grep -xF "${rule}" <<<"${rules}" >/dev/null; then
            # shellcheck disable=SC2086 # each rule is a list of ufw arguments
            ufw delete ${rule#prepend } >/dev/null
        fi
    done <<<"${previous}"
    ufw --force enable >/dev/null
}

configure_kernel() {
    local module
    changed_file "${MODULES}" "$(for module in "${UNUSED_MODULES[@]}"; do
        printf 'install %s /bin/false\nblacklist %s\n' "${module}" "${module}"
    done)" || true
    changed_file "${LIMITS}" "${LIMITS_RULES}" || true
    changed_file "${KERNEL}" "${KERNEL_RULES}" || return 0
    sysctl --system >/dev/null
}

# Only root reads sshd's and cron's configuration (CIS); both run as root. A mode change never makes a conffile prompt.
restrict_files() {
    local file
    for file in /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf /etc/crontab /etc/cron.{hourly,daily,weekly,monthly,d}; do
        [[ ! -e "${file}" ]] || chmod og-rwx "${file}"
    done
}

configure_updates() {
    changed_file "${PERIODIC}" "${PERIODIC_RULES}" || true
    changed_file "${REBOOT}" "Unattended-Upgrade::Automatic-Reboot \"true\";
Unattended-Upgrade::Automatic-Reboot-Time \"$1\";" || true
    if raspbian; then changed_file "${RASPBIAN_ORIGINS}" "${RASPBIAN_ORIGINS_RULES}" || true; fi
}

# status.sh comes next to harden.sh; the timer only reads the machine, and posts only once report.env exists.
configure_status() {
    local reload=0 source
    source="$(dirname "${BASH_SOURCE[0]}")/status.sh"
    [[ -f "${source}" ]] || die "status.sh must sit next to harden.sh"
    if ! cmp -s "${source}" "${STATUS_SCRIPT}"; then
        mkdir -p "$(dirname "${STATUS_SCRIPT}")"
        cp "${source}" "${STATUS_SCRIPT}"
        chmod 0755 "${STATUS_SCRIPT}"
    fi
    changed_file "${STATUS_SERVICE}" "${STATUS_SERVICE_UNIT}" && reload=1
    changed_file "${STATUS_TIMER}" "${STATUS_TIMER_UNIT}" && reload=1
    ((reload == 1)) || return 0
    systemctl daemon-reload
    # --quiet keeps "Created symlink" off stderr, where it reads like an error.
    systemctl enable --quiet --now mamori-status.timer
}

failed_login() {
    echo "Dec 14 10:00:00 server sshd[1]: Failed password for invalid user probe from $1 port 22 ssh2"
}

verify() {
    local entry config
    # The whole output is read first, so a long sshd -T never breaks a pipe.
    config="$(sshd -T)"
    grep -x "passwordauthentication no" <<<"${config}" >/dev/null || die "sshd still accepts passwords"
    grep -x "permitrootlogin no" <<<"${config}" >/dev/null || die "sshd still lets root log in"
    awk -v interval="${CLIENT_ALIVE_MAX[0]}" -v count="${CLIENT_ALIVE_MAX[1]}" '
        $1 == "clientaliveinterval" { i = $2 } $1 == "clientalivecountmax" { c = $2 }
        END { exit !(i > 0 && i <= interval && c > 0 && c <= count) }' <<<"${config}" ||
        die "sshd's ClientAliveInterval and ClientAliveCountMax must be 1-${CLIENT_ALIVE_MAX[0]} and 1-${CLIENT_ALIVE_MAX[1]}: another drop-in sorts before ${SSHD_DROP_IN}"
    if [[ -e "${SSHD_PENALTY_EXEMPT}" ]]; then
        grep -xF "persourcepenaltyexemptlist $(IFS=,; echo "$*")" <<<"${config}" >/dev/null ||
            die "Another sshd drop-in sets the penalty exemption before ${SSHD_PENALTY_EXEMPT}"
    fi
    [[ "$(sysctl -n kernel.kptr_restrict)" == 2 && "$(sysctl -n net.ipv4.conf.all.accept_redirects)" == 0 ]] ||
        die "The kernel did not take the Mamori settings in ${KERNEL}"
    ufw status verbose | grep -x "Status: active" >/dev/null || die "The firewall is not active"
    ufw status verbose | grep "deny (incoming)" >/dev/null || die "The firewall does not deny incoming traffic by default"
    if [[ -n "${ssh_from}" ]]; then
        local public
        # Read whole first, so a long rule list never breaks a pipe.
        public="$(ufw status)"
        public="$(grep -E "^(22(/tcp)?|OpenSSH)( \(v6\))? +ALLOW( IN)? +Anywhere( \(v6\))?( |$)" <<<"${public}")" &&
            die "The firewall still allows SSH from anywhere through a rule Mamori did not write; delete it with an open session: ${public//$'\n'/; }"
    fi
    cscli lapi status >/dev/null || die "The CrowdSec local API does not answer"
    cscli bouncers list -o raw | grep '^cs-firewall-bouncer-' >/dev/null || die "The firewall bouncer is not registered"
    # Docker's published ports bypass the input hook, so on a Docker host the bouncer must also drop in forward.
    if systemctl is-active --quiet docker; then
        nft list chain ip crowdsec crowdsec-chain-forward >/dev/null || die "The bouncer does not filter forwarded traffic"
    fi
    fail2ban-client status sshd >/dev/null || die "The fail2ban jail sshd is not running"
    for entry in "$@"; do
        fail2ban-client get sshd ignoreip | awk -v entry="${entry}" '$NF == entry { found = 1 } END { exit !found }' ||
            die "fail2ban could ban ${entry}"
        cscli explain --type syslog --log "$(failed_login "${entry%/*}")" | grep -F "ignored by whitelist" >/dev/null ||
            die "CrowdSec could ban ${entry}"
    done
}

# Run before the firewall changes: an SSH session from an address that keeps no SSH rule would be cut off.
refuse_lockout() {
    local extra=()
    [[ "${ssh_from}" == trusted ]] || IFS=, read -ra extra <<<"${ssh_from}"
    ss -tnH state established "( sport = :${SSH_PORT%/*} )" | python3 -I -c '
import ipaddress, sys
allowed = [ipaddress.ip_network(entry) for entry in sys.argv[1:]]
peers = []
for line in sys.stdin:
    fields = line.split()
    if len(fields) >= 4:
        address = ipaddress.ip_address(fields[3].rsplit(":", 1)[0].strip("[]").split("%")[0])
        peers.append(getattr(address, "ipv4_mapped", None) or address)
sys.exit(1 if peers and not any(peer in network for peer in peers for network in allowed) else 0)
' "$@" "${extra[@]}" ||
        die "No SSH session comes from a trusted address or an --ssh-from network: --ssh-from would lock you out. Connect over a trusted network first."
}

main() {
    ssh_from="" ssh_only=0
    if [[ "${1:-}" == --ssh-from=* || "${1:-}" == --ssh-only-from=* ]]; then
        [[ "$1" != --ssh-only-from=* ]] || ssh_only=1
        ssh_from="${1#*=}"
        shift
        [[ -n "${ssh_from}" ]] || die "pass --ssh-from=trusted or the networks that may reach SSH, comma-separated"
        [[ "${ssh_only}${ssh_from}" != 1trusted ]] || die "pass --ssh-only-from the networks that may reach SSH, comma-separated"
    fi
    (($# > 2)) || die "pass the reboot time, the open ports and the trusted addresses and networks"
    local reboot_time="$1" ports="$2"
    shift 2
    [[ "${reboot_time}" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] || die "pass the reboot time as HH:MM"
    [[ "${ports}" == none || "${ports}" =~ ^[0-9]{1,5}(,[0-9]{1,5})*$ ]] || die "pass the open ports as 80,443 or none"
    python3 -I -c 'import ipaddress, sys; [ipaddress.ip_network(entry) for entry in sys.argv[1:]]' "$@" ||
        die "pass IP addresses or networks without host bits"
    if [[ -n "${ssh_from}" && "${ssh_from}" != trusted ]]; then
        [[ "${ssh_from}" =~ ^[0-9a-fA-F.:/]+(,[0-9a-fA-F.:/]+)*$ ]] &&
            python3 -I -c 'import ipaddress, sys; [ipaddress.ip_network(entry) for entry in sys.argv[1].split(",")]' "${ssh_from}" ||
            die "pass --ssh-from=trusted or networks without host bits, comma-separated"
    fi
    # With --ssh-only-from a session from a trusted address outside the networks would be cut off too.
    if ((ssh_only == 1)); then
        refuse_lockout
    elif [[ -n "${ssh_from}" ]]; then
        refuse_lockout "$@"
    fi
    export DEBIAN_FRONTEND=noninteractive
    install_packages fail2ban python3-systemd ufw unattended-upgrades
    configure_sshd "$@"
    restrict_files
    configure_firewall "${ports}" "$@"
    configure_kernel
    configure_updates "${reboot_time}"
    [[ -e "${REPOSITORY}" ]] || curl --fail --silent --show-error --location "${REPOSITORY_SCRIPT}" | sh >/dev/null
    changed_file "${PIN}" "${PIN_RULE}" || true
    refuse_old_crowdsec
    local moved=0
    # Decided once: after the move CrowdSec itself no longer listens on 8080, so the override marks it.
    if [[ -e "${LAPI_OVERRIDE}" ]] || ss -tlnpH "sport = :${LAPI_PORT}" | grep -v '"crowdsec"' | grep . >/dev/null; then
        moved=1
        changed_file "${LAPI_OVERRIDE}" "$(printf 'api:\n  server:\n    listen_uri: %s' "${LAPI_MOVED}")" || true
        changed_file "${BOUNCER_OVERRIDE}" "api_url: http://${LAPI_MOVED}/" || true
    fi
    install_packages crowdsec
    if ((moved == 1)) && ! grep -x "url: http://${LAPI_MOVED}" "${LAPI_CREDENTIALS}" >/dev/null; then
        sed -i "s#^url: .*#url: http://${LAPI_MOVED}#" "${LAPI_CREDENTIALS}"
        systemctl restart crowdsec
    fi
    # The bouncer registers itself with the local API only when CrowdSec is already installed.
    install_packages "${BOUNCER}"
    configure_crowdsec "$@"
    configure_fail2ban "$@"
    configure_status
    verify "$@"
    echo "Hardened: keys-only SSH, a firewall open on ${ssh_from:+trusted-only }SSH and ${ports}, reboots at ${reboot_time}; CrowdSec and fail2ban trust $# addresses and networks."
}

[[ "${BASH_SOURCE[0]}" != "${0}" ]] || main "$@"
