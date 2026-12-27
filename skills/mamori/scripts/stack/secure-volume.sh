#!/usr/bin/env bash
# Runs on a stack host as root: an encrypted data volume that unlocks at boot through a Tang server, on a disk or a
# file container, and a mountpoint no container can write to while the volume is not mounted.
#   create <name> <device|file:/path:SIZE> <mountpoint> <tang-url> <tang-thumbprint>  <<< recovery-passphrase
#       LUKS2 with the recovery passphrase in key slot 0, read from stdin (pipe it from the vault), and the Clevis
#       binding to Tang in slot 1, checked against the thumbprint. Refuses a device or file that already holds data.
#   adopt <name> <device|file:/path> <mountpoint>
#       An existing LUKS volume with a Clevis binding: prints and writes only the missing crypttab, fstab and unit
#       lines. Never formats, binds or mounts.
#   check <mountpoint>
#       Fails when the mountpoint is neither mounted nor immutable.
# Usage: secure-volume.sh <create|adopt|check> ...
set -euo pipefail

readonly CRYPTTAB=/etc/crypttab
readonly FSTAB=/etc/fstab
readonly UNITS=/etc/systemd/system
readonly PACKAGES=(cryptsetup clevis clevis-luks clevis-systemd)
readonly NAME='^[a-z][a-z0-9-]{0,30}$'
readonly ABSOLUTE='^/[A-Za-z0-9._/-]+$'
readonly TANG_URL='^https?://[A-Za-z0-9.:-]+(/[A-Za-z0-9._/-]*)?$'
readonly THUMBPRINT='^[A-Za-z0-9_-]{27,86}$'
readonly SIZE='^[0-9]+[KMGT]$'
# With Tang down the boot goes on without the volume after 3 minutes, and the stacks stay down.
readonly OPTIONS="_netdev,nofail,x-systemd.device-timeout=180s"
readonly LOOP_UNIT="[Unit]
Description=Mamori loop device for the encrypted container %i
DefaultDependencies=no
Before=systemd-cryptsetup@%i.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/sbin/losetup --find --nooverlap \${MAMORI_LOOP_FILE}
ExecStop=/bin/sh -c 'losetup --associated \"\$MAMORI_LOOP_FILE\" --noheadings --output NAME | xargs -r losetup --detach'"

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

# Appends the line unless the table already has one for this volume (crypttab: field 1, fstab: field 2).
add_line() {
    local table="$1" field="$2" key="$3" line="$4"
    if awk -v field="${field}" -v key="${key}" '$field == key { found = 1 } END { exit !found }' "${table}"; then
        echo "${table} keeps its ${table##*/} line for ${key}."
        return
    fi
    printf '%s\n' "${line}" >>"${table}"
    echo "${table}: +${line}"
}

mount_unit() {
    systemd-escape --path --suffix=mount "$1"
}

# A file container: its loop unit attaches it before systemd-cryptsetup unlocks it.
loop_units() {
    local name="$1" file="$2"
    changed_file "${UNITS}/mamori-loop@.service" "${LOOP_UNIT}" || true
    changed_file "${UNITS}/mamori-loop@${name}.service.d/file.conf" "[Unit]
RequiresMountsFor=$(dirname "${file}")

[Service]
Environment=MAMORI_LOOP_FILE=${file}" || true
    changed_file "${UNITS}/systemd-cryptsetup@${name}.service.d/50-mamori-loop.conf" "[Unit]
Requires=mamori-loop@${name}.service
After=mamori-loop@${name}.service" || true
}

# Docker waits for the volume when both start; ordering only, so other containers still start when Tang is down.
docker_after() {
    changed_file "${UNITS}/docker.service.d/50-mamori-$1.conf" "[Unit]
After=$(mount_unit "$2")" || true
}

tables() {
    local name="$1" uuid="$2" mountpoint="$3"
    add_line "${CRYPTTAB}" 1 "${name}" "${name} UUID=${uuid} none luks,${OPTIONS}"
    add_line "${FSTAB}" 2 "${mountpoint}" "/dev/mapper/${name} ${mountpoint} ext4 defaults,${OPTIONS} 0 2"
}

immutable() {
    mkdir -p "$1"
    chattr +i "$1"
}

check_names() {
    [[ "$1" =~ ${NAME} ]] || die "the name must match ${NAME}"
    [[ "$2" =~ ${ABSOLUTE} ]] || die "the mountpoint must be an absolute path"
}

create() {
    (($# == 5)) || die "Usage: secure-volume.sh create <name> <device|file:/path:SIZE> <mountpoint> <tang-url> <tang-thumbprint>"
    local name="$1" target="$2" mountpoint="$3" url="$4" thp="$5" passphrase device file="" size
    check_names "${name}" "${mountpoint}"
    [[ "${url}" =~ ${TANG_URL} ]] || die "the Tang URL must be http(s)://host[:port][/path]"
    [[ "${thp}" =~ ${THUMBPRINT} ]] || die "the Tang thumbprint must be its base64url key hash (tang-show-keys)"
    IFS= read -r passphrase || true
    [[ -n "${passphrase}" ]] || die "pipe the recovery passphrase into stdin"
    ! awk -v key="${name}" '$1 == key { found = 1 } END { exit !found }' "${CRYPTTAB}" ||
        die "${CRYPTTAB} already names ${name}: use adopt"
    if [[ "${target}" == file:* ]]; then
        file="${target#file:}"
        size="${file##*:}"
        file="${file%:*}"
        [[ "${file}" =~ ${ABSOLUTE} && "${size}" =~ ${SIZE} ]] || die "pass a file container as file:/path:SIZE, e.g. file:/var/lib/vault.luks:20G"
        [[ ! -e "${file}" ]] || die "${file} exists already: Mamori never formats an existing file"
    else
        device="${target}"
        [[ "${device}" =~ ${ABSOLUTE} ]] || die "pass a device such as /dev/sdb or file:/path:SIZE"
        ! blkid -p "${device}" >/dev/null 2>&1 || die "${device} already holds a signature: Mamori never formats it"
    fi
    DEBIAN_FRONTEND=noninteractive apt-get install -y -q "${PACKAGES[@]}" >/dev/null
    if [[ -n "${file}" ]]; then
        mkdir -p "$(dirname "${file}")"
        fallocate -l "${size}" "${file}"
        chmod 0600 "${file}"
        device="$(losetup --find --show --nooverlap "${file}")"
        ! blkid -p "${device}" >/dev/null 2>&1 || die "${file} already holds a signature: Mamori never formats it"
    fi
    # printf is a builtin: the passphrase reaches each tool through a pipe and never an argument list.
    printf '%s' "${passphrase}" | cryptsetup luksFormat --type luks2 --batch-mode --label "${name}" --key-file=- "${device}"
    printf '%s' "${passphrase}" | clevis luks bind -y -k - -d "${device}" tang "{\"url\":\"${url}\",\"thp\":\"${thp}\"}"
    printf '%s' "${passphrase}" | cryptsetup open --key-file=- "${device}" "${name}"
    mkfs.ext4 -q -L "${name}" "/dev/mapper/${name}"
    cryptsetup close "${name}"
    tables "${name}" "$(cryptsetup luksUUID "${device}")" "${mountpoint}"
    [[ -z "${file}" ]] || loop_units "${name}" "${file}"
    docker_after "${name}" "${mountpoint}"
    immutable "${mountpoint}"
    systemctl daemon-reload
    systemctl enable --quiet --now clevis-luks-askpass.path
    systemctl start "$(mount_unit "${mountpoint}")"
    mountpoint -q "${mountpoint}" || die "${mountpoint} did not mount: check systemctl status $(mount_unit "${mountpoint}")"
    echo "${name} is encrypted, unlocks through ${url} at boot and is mounted on ${mountpoint}."
}

adopt() {
    (($# == 3)) || die "Usage: secure-volume.sh adopt <name> <device|file:/path> <mountpoint>"
    local name="$1" device="$2" mountpoint="$3" file=""
    check_names "${name}" "${mountpoint}"
    if [[ "${device}" == file:* ]]; then
        file="${device#file:}"
        device="${file}"
        [[ -f "${file}" ]] || die "${file} does not exist"
    fi
    cryptsetup isLuks "${device}" || die "${device} is not a LUKS device"
    clevis luks list -d "${device}" | grep -q tang || die "${device} has no Clevis binding to Tang: bind it first"
    tables "${name}" "$(cryptsetup luksUUID "${device}")" "${mountpoint}"
    [[ -z "${file}" ]] || loop_units "${name}" "${file}"
    docker_after "${name}" "${mountpoint}"
    if mountpoint -q "${mountpoint}"; then
        echo "${mountpoint} is mounted: unmount it in a maintenance window and run adopt again, which makes the bare mountpoint immutable."
    else
        immutable "${mountpoint}"
    fi
    systemctl daemon-reload
}

check() {
    (($# == 1)) || die "Usage: secure-volume.sh check <mountpoint>"
    if mountpoint -q "$1"; then
        echo "$1 is mounted."
        return
    fi
    [[ "$(lsattr -d "$1" | awk '{ print $1 }')" == *i* ]] || die "$1 is not mounted and not immutable: containers could write to the bare disk"
    echo "$1 is not mounted, and immutable."
}

main() {
    local command="${1:-}"
    shift || true
    case "${command}" in
    create) create "$@" ;;
    adopt) adopt "$@" ;;
    check) check "$@" ;;
    *) die "Usage: secure-volume.sh <create|adopt|check> ..." ;;
    esac
}

[[ "${BASH_SOURCE[0]}" != "${0}" ]] || main "$@"
