#!/usr/bin/env bash
# Runs on one machine as root from mamori-status.timer: writes a report of the baseline to /var/lib/mamori/status.json
# and, only when /etc/mamori/report.env exists, posts it to an evidence API. Reads cheap local commands, changes nothing.
# report.env (root, mode 600): MAMORI_REPORT_URL=<https URL, or http to a private address> and MAMORI_REPORT_TOKEN=<token>,
# optionally MAMORI_REPORT_NAME=<name to report under instead of the host name>.
# Usage: status.sh
set -euo pipefail

readonly VERSION=2.6.0
readonly STATUS=/var/lib/mamori/status.json
readonly REPORT_ENV=/etc/mamori/report.env
readonly OS_RELEASE=/etc/os-release
readonly BOOT_TIME=/proc/stat
readonly REBOOT_REQUIRED=/var/run/reboot-required
# NVIDIA's packages never create reboot-required, so a loaded driver older than the one built for the kernel counts too.
readonly NVIDIA_LOADED=/sys/module/nvidia/version
# A machine that reboots through its own timer instead of unattended-upgrades names that unit here.
readonly REBOOT_GUARD=/etc/mamori/reboot-guard
# Plain http only to a private address, such as a WireGuard network that encrypts it; a name could resolve anywhere.
readonly ALLOWED_URL='^(https://|http://(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.)[0-9]+\.[0-9]+(\.[0-9]+)?(:[0-9]+)?(/|$))'
# The evidence API keeps one row per category and day, so each machine reports under its own name, cut to the API's length.
readonly CATEGORY_PREFIX=mamori-status-
readonly CATEGORY_LENGTH=32
readonly ISO_TIME=+%Y-%m-%dT%H:%M:%SZ

die() {
    echo "$*" >&2
    exit 1
}

flag() {
    if "$@"; then echo b:true; else echo b:false; fi
}

active() {
    systemctl is-active --quiet "$1"
}

lines() {
    grep -c "$1" <<<"$2" || true
}

matches() {
    grep -xF "$1" <<<"$2" >/dev/null
}

# Updates install by themselves when the periodic run is on and its timer is active.
unattended() {
    matches 'APT::Periodic::Unattended-Upgrade "1";' "$1" && active apt-daily-upgrade.timer
}

reboot_time() {
    matches 'Unattended-Upgrade::Automatic-Reboot "true";' "$1" || return 0
    sed -n 's/^Unattended-Upgrade::Automatic-Reboot-Time "\(.*\)";$/\1/p' <<<"$1"
}

reboot_needed() {
    local built
    [[ ! -e "${REBOOT_REQUIRED}" ]] || return 0
    [[ -r "${NVIDIA_LOADED}" ]] || return 1
    built="$(modinfo -F version nvidia 2>/dev/null)" || return 1
    [[ -n "${built}" && "${built}" != "$(<"${NVIDIA_LOADED}")" ]]
}

reboot_guard() {
    local unit
    [[ -f "${REBOOT_GUARD}" ]] || return 0
    unit="$(<"${REBOOT_GUARD}")"
    if active "${unit}"; then echo "${unit}"; else echo "${unit} inactive"; fi
}

fail2ban_banned() {
    local jails jail
    jails="$(fail2ban-client status 2>/dev/null | sed -n 's/.*Jail list:[[:space:]]*//p' | tr , ' ')" || true
    for jail in ${jails}; do fail2ban-client status "${jail}" 2>/dev/null || true; done |
        awk '/Currently banned:/ { banned += $NF } END { print banned + 0 }'
}

# "<failed> <skipped>" over the last run of every timer's service. A run its start condition skipped on purpose,
# for example a prune while a deploy builds, ends with exec-condition, which is no failure.
timer_runs() {
    local services results
    services="$(systemctl list-timers --all --no-legend --plain 2>/dev/null | awk '{ print $NF }')" || true
    # shellcheck disable=SC2086 # one argument per service
    [[ -z "${services}" ]] || results="$(systemctl show --property=Result --value ${services} 2>/dev/null)" || true
    echo "$(grep -cvxE '(success|exec-condition)?' <<<"${results:-}" || true) $(grep -cx exec-condition <<<"${results:-}" || true)"
}

passwords_off() {
    local config
    # The whole output is read first, so a long sshd -T never breaks a pipe.
    config="$(sshd -T 2>/dev/null)" || return 1
    matches "passwordauthentication no" "${config}"
}

# Each argument is name=<s|n|b>:value, a string (empty is null), a number or a flag.
to_json() {
    python3 -I -c '
import json, sys
kinds = {"s": lambda v: v or None, "n": int, "b": lambda v: v == "true"}
pairs = (arg.split("=", 1) for arg in sys.argv[1:])
print(json.dumps({name: kinds[value[0]](value[2:]) for name, value in pairs}, indent=2))' "$@"
}

collect() {
    local config updates ufw timers held
    config="$(apt-config dump 2>/dev/null)" || true
    read -r -a timers <<<"$(timer_runs)"
    updates="$(apt list --upgradable 2>/dev/null | grep /)" || true
    ufw="$(ufw status numbered 2>/dev/null)" || true
    held="$(apt-mark showhold 2>/dev/null)" || true
    to_json \
        "generated_at=s:$(date -u "${ISO_TIME}")" \
        "mamori_version=s:${VERSION}" \
        "hostname=s:$(uname -n)" \
        "os=s:$(sed -n 's/^PRETTY_NAME="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' "${OS_RELEASE}")" \
        "kernel=s:$(uname -r)" \
        "last_boot=s:$(date -u -d "@$(awk '$1 == "btime" { print $2 }' "${BOOT_TIME}")" "${ISO_TIME}")" \
        "pending_updates=n:$(lines . "${updates}")" \
        "security_updates=n:$(lines '^[^ ]*-security' "${updates}")" \
        "reboot_required=$(flag reboot_needed)" \
        "unattended_upgrades_active=$(flag unattended "${config}")" \
        "ufw_active=$(flag matches "Status: active" "${ufw}")" \
        "ufw_rules=n:$(lines '^\[' "${ufw}")" \
        "fail2ban_active=$(flag active fail2ban)" \
        "fail2ban_banned=n:$(fail2ban_banned)" \
        "crowdsec_active=$(flag active crowdsec)" \
        "crowdsec_bouncer_active=$(flag active crowdsec-firewall-bouncer)" \
        "sshd_password_auth_off=$(flag passwords_off)" \
        "reboot_time=s:$(reboot_time "${config}")" \
        "reboot_guard=s:$(reboot_guard)" \
        "timers_failed=n:${timers[0]}" \
        "timers_skipped=n:${timers[1]}" \
        "held_packages=n:$(lines . "${held}")" \
        "held_package_names=s:$(paste -sd, <<<"${held}")"
}

# The evidence API's payload: every number and flag as a count, the whole report in the Markdown summary.
evidence() {
    python3 -I -c '
import json, re, sys
status = json.load(sys.stdin)
prefix, length, name = sys.argv[1], int(sys.argv[2]), sys.argv[3]
version, host, at = status["mamori_version"], status["hostname"], status["generated_at"]
counts = {name: int(value) for name, value in status.items() if isinstance(value, (bool, int))}
rows = "\n".join(f"| {name} | {json.dumps(value)} |" for name, value in status.items())
report = json.dumps(status, indent=2)
summary = (
    f"Mamori {version} status of **{host}** at {at}.\n\n"
    f"| Check | Value |\n| --- | --- |\n{rows}\n\n```json\n{report}\n```\n"
)
category = (prefix + re.sub(r"[^a-z0-9-]", "-", (name or host).lower()))[:length]
print(json.dumps({"category": category, "date": at[:10], "counts": counts, "summary": summary}))
' "${CATEGORY_PREFIX}" "${CATEGORY_LENGTH}" "$1" <"${STATUS}"
}

setting() {
    sed -n "s/^$1=//p" "${REPORT_ENV}" | tail -n 1
}

push() {
    local url token
    [[ "$(stat -c '%u %a' "${REPORT_ENV}")" == "0 600" ]] || die "${REPORT_ENV} must belong to root with mode 600"
    url="$(setting MAMORI_REPORT_URL)"
    token="$(setting MAMORI_REPORT_TOKEN)"
    [[ -n "${url}" && -n "${token}" ]] || die "${REPORT_ENV} must set MAMORI_REPORT_URL and MAMORI_REPORT_TOKEN"
    [[ "${url}" =~ ${ALLOWED_URL} ]] || die "MAMORI_REPORT_URL must be https, or http to a private address"
    # printf is a builtin, so the token reaches curl through a file descriptor and never an argument list.
    # A retried post is harmless: the API keeps one row per category and day.
    evidence "$(setting MAMORI_REPORT_NAME)" | curl --fail --silent --show-error --max-time 30 \
        --retry 3 --retry-delay 20 --retry-connrefused \
        --config <(printf 'header = "Authorization: Bearer %s"\n' "${token}") \
        --header "Content-Type: application/json" --data-binary @- "${url}" >/dev/null
}

main() {
    local report
    report="$(collect)"
    mkdir -p "$(dirname "${STATUS}")"
    printf '%s\n' "${report}" >"${STATUS}.new"
    chmod 0644 "${STATUS}.new"
    mv "${STATUS}.new" "${STATUS}"
    [[ ! -e "${REPORT_ENV}" ]] || push
}

[[ "${BASH_SOURCE[0]}" != "${0}" ]] || main "$@"
