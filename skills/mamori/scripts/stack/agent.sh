#!/usr/bin/env bash
# Runs on a stack host as root: installs the Mamori agent from this copy of the skill, starts it and proves its API
# answers. Run maintenance.sh first, and write /etc/mamori/agent.yaml (root, mode 600) from agent.example.yaml.
# Python 3.11 or later with the distribution's python3-yaml; nothing comes from pip.
# Usage: agent.sh
set -euo pipefail

readonly TARGET=/usr/lib/mamori/agent
readonly CONFIG=/etc/mamori/agent.yaml
readonly UNITS=/etc/systemd/system
readonly TMPFILES=/etc/tmpfiles.d/mamori.conf
readonly SOCKET=/run/mamori/agent.sock
readonly MOUNT_DROP_IN="${UNITS}/mamori-job@.service.d/50-mamori-mount.conf"
readonly PACKAGES=(python3 python3-yaml curl)
readonly HEALTH_CHECKS=20
readonly JOBS=(trivy netscan)
# Timers of jobs a release removed (Greenbone in 3.0.0): stopped and deleted, so none starts a job that is gone.
readonly RETIRED_TIMERS=(mamori-greenbone.timer)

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

healthy() {
    local check
    for ((check = 0; check < HEALTH_CHECKS; check++)); do
        curl --fail --silent --show-error --unix-socket "${SOCKET}" http://agent/v1/health >/dev/null 2>&1 && return 0
        sleep 1
    done
    return 1
}

main() {
    local here source stack_root unit configured job
    here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    source="${here}/../../agent/mamori_agent"
    [[ -d "${source}" ]] || die "the agent must sit in the skill next to scripts/: ${source} is missing"
    [[ -f "${TMPFILES}" ]] || die "the maintenance lock is missing: run maintenance.sh first"
    [[ -f "${CONFIG}" ]] || die "write ${CONFIG} first (root, mode 600), starting from agent/agent.example.yaml"
    stack_root="$(sed -n 's/^stack_root:[[:space:]]*\([^[:space:]#]*\).*/\1/p' "${CONFIG}")"
    [[ "${stack_root}" == /* ]] || die "${CONFIG} must name an absolute stack_root"
    configured="$(sed -n '/^jobs:/,/^[^[:space:]#]/s/^  \([a-z]*\):.*/\1/p' "${CONFIG}")"
    local -a packages=("${PACKAGES[@]}")
    # nmap comes from the distribution and updates with it; nuclei and Trivy run from pinned images.
    ! grep -qx netscan <<<"${configured}" || packages+=(nmap)
    DEBIAN_FRONTEND=noninteractive apt-get install -y -q "${packages[@]}" >/dev/null
    python3 -c 'import sys; sys.exit(sys.version_info < (3, 11))' || die "the agent needs Python 3.11 or later"
    rm -rf "${TARGET}.new"
    mkdir -p "${TARGET}.new"
    cp -R "${source}" "${TARGET}.new/"
    find "${TARGET}.new" -name __pycache__ -prune -exec rm -rf {} +
    rm -rf "${TARGET}"
    mv "${TARGET}.new" "${TARGET}"
    for unit in "${RETIRED_TIMERS[@]}"; do
        if [[ -e "${UNITS}/${unit}" ]]; then
            systemctl disable --quiet --now "${unit}"
            rm -f "${UNITS}/${unit}"
        fi
    done
    for unit in "${here}"/units/*; do
        changed_file "${UNITS}/${unit##*/}" "$(<"${unit}")" || true
    done
    # A job's unit waits for the encrypted volume; the agent refuses the job anyway when it is not mounted.
    changed_file "${MOUNT_DROP_IN}" "[Unit]
RequiresMountsFor=${stack_root}" || true
    systemctl daemon-reload
    systemctl enable --quiet mamori-agent.service
    systemctl restart mamori-agent.service
    healthy || die "the agent does not answer on ${SOCKET}: see journalctl -u mamori-agent"
    for job in "${JOBS[@]}"; do
        if grep -qx "${job}" <<<"${configured}"; then
            systemctl enable --quiet --now "mamori-${job}.timer"
        else
            systemctl disable --quiet --now "mamori-${job}.timer"
        fi
    done
    echo "The Mamori agent runs and answers on ${SOCKET}; its jobs need ${stack_root} mounted."
}

[[ "${BASH_SOURCE[0]}" != "${0}" ]] || main "$@"
