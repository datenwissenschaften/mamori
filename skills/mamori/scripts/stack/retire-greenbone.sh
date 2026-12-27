#!/usr/bin/env bash
# Runs on a stack host as root, after agent.sh from 3.0.0: retires the Greenbone stack that 2.6.0 installed.
# Without --delete it stops the stack's containers and lists what --delete removes; nothing is removed.
# With --delete it removes the containers, images and volumes (docker compose down), the stack folder
# <stack-root>/greenbone with its data, and /etc/mamori/secrets/greenbone-admin. The reports already exported to
# <stack-root>/reports/greenbone stay: they are the evidence of the scans that ran.
# Usage: retire-greenbone.sh <stack-root> [--delete]
set -euo pipefail

readonly TIMER=/etc/systemd/system/mamori-greenbone.timer
readonly SECRET=/etc/mamori/secrets/greenbone-admin
readonly GRACE=300

die() {
    echo "$*" >&2
    exit 1
}

main() {
    (($# == 1 || $# == 2)) && [[ "${2:---delete}" == --delete ]] || die "Usage: retire-greenbone.sh <stack-root> [--delete]"
    local root="${1%/}" delete="${2:-}" dir file
    local -a compose=(docker compose)
    [[ "${root}" == /* ]] || die "the stack root must be an absolute path"
    [[ ! -e "${TIMER}" ]] || die "${TIMER} is still installed: run agent.sh from this release first, so no timer starts Greenbone again"
    mountpoint -q "${root}" || die "${root} is not mounted: unlock the encrypted volume first"
    dir="${root}/greenbone"
    if [[ ! -d "${dir}" ]]; then
        [[ -z "${delete}" ]] || rm -f "${SECRET}"
        echo "${dir} does not exist: Greenbone is retired already."
        return 0
    fi
    [[ -f "${dir}/compose.mamori.yaml" ]] || die "${dir} has no compose.mamori.yaml: Mamori did not install it, remove it by hand"
    compose+=(--project-directory "${dir}")
    for file in compose.base.yaml compose.mamori.yaml compose.host.yaml; do
        [[ ! -f "${dir}/${file}" ]] || compose+=(-f "${dir}/${file}")
    done
    "${compose[@]}" stop -t "${GRACE}"
    if [[ -z "${delete}" ]]; then
        echo "Greenbone is stopped. retire-greenbone.sh ${root} --delete removes:"
        "${compose[@]}" config --images | sed 's/^/  image /'
        "${compose[@]}" config --volumes | sed 's/^/  volume /'
        echo "  folder ${dir} ($(du -sh "${dir}" | cut -f1))"
        [[ ! -e "${SECRET}" ]] || echo "  file ${SECRET}"
        echo "The reports in ${root}/reports/greenbone stay."
        return 0
    fi
    "${compose[@]}" down --volumes --rmi all -t "${GRACE}"
    rm -rf "${dir}"
    rm -f "${SECRET}"
    echo "Greenbone is removed. Its reports in ${root}/reports/greenbone stay as evidence."
}

[[ "${BASH_SOURCE[0]}" != "${0}" ]] || main "$@"
