#!/usr/bin/env bash
# Runs on a stack host as root: one stack of the security stack in <stack-root>/<stack>, on the encrypted volume.
# The folder holds compose.base.yaml (upstream's file at a pinned version, checked by SHA-256, or Mamori's own),
# compose.mamori.yaml (every image pinned by digest; on a fresh install every named volume bound into data/) and,
# when the host needs changes, its own compose.host.yaml. Run the stack with
#   docker compose -f compose.base.yaml -f compose.mamori.yaml [-f compose.host.yaml] up -d
# A fresh install pulls the images and starts nothing. adopt takes over a stack built by hand: it pins the images
# that run, renders the old and the new configuration and fails, naming only the differing paths, until they match.
# It never starts or stops a container, and the old compose files stay in place.
# Usage: install.sh <wazuh|ciso-assistant|greenbone|trivy> <stack-root> [adopt]
set -euo pipefail

readonly STACKS=" wazuh ciso-assistant greenbone trivy "
readonly HAND_BUILT=(compose.yaml compose.yml docker-compose.yml docker-compose.yaml)
readonly WAZUH_SYSCTL=/etc/sysctl.d/91-mamori-wazuh.conf
readonly WAZUH_SYSCTL_RULES="vm.max_map_count = 262144"

die() {
    echo "$*" >&2
    exit 1
}

usage() {
    die "Usage: install.sh <wazuh|ciso-assistant|greenbone|trivy> <stack-root> [adopt]"
}

compose_files() {
    local file
    for file in compose.base.yaml compose.mamori.yaml compose.host.yaml; do
        [[ ! -f "${dir}/${file}" ]] || printf -- '-f\n%s\n' "${dir}/${file}"
    done
}

compose() {
    local files
    mapfile -t files < <(compose_files)
    docker compose --project-directory "${dir}" -p "${project}" "${files[@]}" "$@"
}

fetch_base() {
    local url="${ARCHIVE_URL:-${BASE_URL:-}}" sum="${ARCHIVE_SHA256:-${BASE_SHA256:-}}" extra
    if [[ -n "${BASE_FILE:-}" ]]; then
        cp "${definition}/${BASE_FILE}" "${dir}/compose.base.yaml"
        return
    fi
    curl --fail --silent --show-error --location --retry 3 "${url}" -o "${work}/download"
    sha256sum --check --quiet --status <<<"${sum}  ${work}/download" ||
        die "${url} does not match its checksum: upstream changed it, or it was tampered with"
    if [[ -z "${ARCHIVE_URL:-}" ]]; then
        cp "${work}/download" "${dir}/compose.base.yaml"
        return
    fi
    tar -xzf "${work}/download" -C "${work}" "${ARCHIVE_PATH}"
    cp "${work}/${ARCHIVE_PATH}/${ARCHIVE_BASE}" "${dir}/compose.base.yaml"
    # Configuration and certificates the host already has are never overwritten.
    for extra in ${ARCHIVE_EXTRAS}; do
        [[ -e "${dir}/${extra}" ]] || cp -R "${work}/${ARCHIVE_PATH}/${extra}" "${dir}/"
    done
}

write_overlay() {
    local pins="$1" mode="$2"
    docker compose --project-directory "${dir}" -p "${project}" -f "${dir}/compose.base.yaml" config --format json --no-interpolate |
        python3 -I "${here}/compose.py" overlay "${project}" "${dir}" "${pins}" "${mode}" >"${work}/compose.mamori.yaml"
    install -m 0644 "${work}/compose.mamori.yaml" "${dir}/compose.mamori.yaml"
}

wazuh_host() {
    [[ "${stack}" == wazuh ]] || return 0
    if [[ ! -f "${WAZUH_SYSCTL}" || "$(<"${WAZUH_SYSCTL}")" != "${WAZUH_SYSCTL_RULES}" ]]; then
        printf '%s\n' "${WAZUH_SYSCTL_RULES}" >"${WAZUH_SYSCTL}"
        sysctl --quiet --load "${WAZUH_SYSCTL}"
    fi
}

fresh() {
    local file
    for file in "${HAND_BUILT[@]}"; do
        [[ ! -e "${dir}/${file}" ]] || die "${dir}/${file} exists: use adopt to take over a stack built by hand"
    done
    mkdir -p "${dir}"
    fetch_base
    wazuh_host
    write_overlay "${definition}/pins" fresh
    compose config --quiet
    compose pull --quiet
    if [[ "${stack}" == wazuh && ! -d "${dir}/config/wazuh_indexer_ssl_certs" ]]; then
        docker compose --project-directory "${dir}" -f "${dir}/generate-indexer-certs.yml" run --rm generator >/dev/null
    fi
    echo "${stack} is installed in ${dir} with pinned images and nothing started. See the security stack reference for its first start."
}

# The image a service's container runs, as image:tag@sha256:digest.
running_pin() {
    local container ref digest
    container="$(docker ps -a -q --filter "label=com.docker.compose.project=${project}" \
        --filter "label=com.docker.compose.service=$1" | head -n 1)"
    [[ -n "${container}" ]] || die "$1 has no container in ${project}: adopt pins what runs (a host may disable a service with profiles in compose.host.yaml)"
    ref="$(docker inspect --format '{{.Config.Image}}' "${container}")"
    digest="$(docker image inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' \
        "$(docker inspect --format '{{.Image}}' "${container}")" | head -n 1)"
    [[ "${digest}" == *@sha256:* ]] || die "$1 runs an image without a registry digest: pull it by tag first"
    echo "$1=${ref%@*}@${digest#*@}"
}

adopt() {
    local old_files service services file
    local -a old=() listed=() base=()
    [[ -d "${dir}" ]] || die "${dir} does not exist: there is nothing to adopt"
    project="$(docker ps -a --filter "label=com.docker.compose.project.working_dir=${dir}" \
        --format '{{.Label "com.docker.compose.project"}}' | sort -u)"
    [[ -n "${project}" && "${project}" != *$'\n'* ]] || die "${dir} must run exactly one compose project to adopt"
    old_files="$(docker ps -a --filter "label=com.docker.compose.project=${project}" \
        --format '{{.Label "com.docker.compose.project.config_files"}}' | head -n 1)"
    IFS=, read -r -a listed <<<"${old_files}"
    for file in "${listed[@]}"; do old+=(-f "${file}"); done
    # Rendered with their values, which can hold secrets: they stay in the root-only work folder and are never printed.
    docker compose --project-directory "${dir}" -p "${project}" "${old[@]}" config --format json >"${work}/old.json"
    fetch_base
    wazuh_host
    : >"${work}/pins"
    base=(-f "${dir}/compose.base.yaml")
    [[ -z "${host}" ]] || base+=(-f "${host}")
    services="$(docker compose --project-directory "${dir}" -p "${project}" "${base[@]}" config --format json \
        --no-interpolate | python3 -I "${here}/compose.py" services)"
    for service in ${services}; do running_pin "${service}" >>"${work}/pins"; done
    write_overlay "${work}/pins" adopt
    compose config --format json >"${work}/new.json"
    if ! python3 -I "${here}/compose.py" diff "${work}/old.json" "${work}/new.json"; then
        die "The new configuration differs from the running one in the paths above. Move those settings into ${dir}/compose.host.yaml and run adopt again. Nothing was started or stopped."
    fi
    echo "${stack} in ${dir} is adopted: the same configuration, every image pinned to what runs. Nothing was started or stopped."
}

main() {
    (($# == 2 || $# == 3)) || usage
    stack="$1"
    local root="$2" mode="${3:-fresh}"
    [[ "${STACKS}" == *" ${stack} "* && ("${mode}" == fresh || "${mode}" == adopt) ]] || usage
    [[ "${root}" == /* ]] || die "the stack root must be an absolute path"
    mountpoint -q "${root}" || die "${root} is not mounted: the stack's data belongs on the encrypted volume"
    here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    definition="${here}/compose/${stack}"
    dir="${root}/${stack}"
    host="${dir}/compose.host.yaml"
    [[ -f "${host}" ]] || host=""
    unset BASE_FILE BASE_URL BASE_SHA256 ARCHIVE_URL ARCHIVE_SHA256 ARCHIVE_PATH ARCHIVE_BASE ARCHIVE_EXTRAS PROJECT
    # shellcheck source=/dev/null
    source "${definition}/stack.env"
    project="${PROJECT:-${stack}}"
    work="$(mktemp -d)"
    trap 'rm -rf "${work}"' EXIT
    if [[ "${mode}" == adopt ]]; then adopt; else fresh; fi
}

[[ "${BASH_SOURCE[0]}" != "${0}" ]] || main "$@"
