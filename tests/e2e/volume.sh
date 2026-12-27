#!/usr/bin/env bash
# End-to-end on a disposable machine (CI) as root: a LUKS2 file container bound to a local Tang server, its loop
# unit, the Clevis unlock with no prompt, and a bare mountpoint nothing can write to. Removes only its own files.
# Usage: sudo tests/e2e/volume.sh
set -euo pipefail

SCRIPT="$(cd "$(dirname "$0")/../../skills/mamori/scripts/stack" && pwd)/secure-volume.sh"
readonly SCRIPT
readonly NAME=mamorie2e
readonly FOLDER=/var/tmp/mamori-e2e
readonly FILE="${FOLDER}/${NAME}.luks"
readonly MOUNT=/srv/mamori-e2e
readonly PASSPHRASE="e2e recovery passphrase"
MOUNT_UNIT="$(systemd-escape --path --suffix=mount "${MOUNT}")"
readonly MOUNT_UNIT
port=""
thp=""

step() { echo "--- $*"; }

# set -e ignores a command inverted with !, so a command that must fail goes through here.
fails() {
    if "$@"; then
        echo "should have failed: $*" >&2
        exit 1
    fi
}

create() {
    echo "${PASSPHRASE}" | bash "${SCRIPT}" create "${NAME}" "file:${FILE}:64M" "${MOUNT}" "http://127.0.0.1:${port}" "${thp}"
}

attached() {
    losetup --associated "${FILE}" | grep -q loop
}

clean_up() {
    systemctl stop "${MOUNT_UNIT}" "systemd-cryptsetup@${NAME}.service" "mamori-loop@${NAME}.service" 2>/dev/null || true
    chattr -i "${MOUNT}" 2>/dev/null || true
    rm -rf "${MOUNT}" "${FOLDER}" /etc/systemd/system/mamori-loop@* "/etc/systemd/system/systemd-cryptsetup@${NAME}.service.d" \
        "/etc/systemd/system/docker.service.d/50-mamori-${NAME}.conf"
    sed -i "/^${NAME} /d" /etc/crypttab
    sed -i "\\| ${MOUNT} |d" /etc/fstab
    systemctl daemon-reload
}
trap clean_up EXIT
trap 'echo "failed at line ${LINENO}" >&2' ERR

step "a local Tang server"
DEBIAN_FRONTEND=noninteractive apt-get install -y -q tang >/dev/null
systemctl enable --now tangd.socket
port="$(systemctl show --property=Listen --value tangd.socket | grep -o '[0-9]*' | tail -n 1)"
thp="$(tang-show-keys "${port}" | head -n 1)"

step "create refuses a container file that exists"
mkdir -p "${FOLDER}"
echo data >"${FILE}"
fails create
grep -qx data "${FILE}"
rm "${FILE}"

step "create: LUKS2 on a file container, bound to Tang, mounted"
create
mountpoint -q "${MOUNT}"
echo proof >"${MOUNT}/proof"
cryptsetup luksDump "${FILE}" | grep -q clevis

step "the recovery passphrase opens the volume too"
echo -n "${PASSPHRASE}" | cryptsetup open --test-passphrase --key-file=- "${FILE}"

step "as after a reboot: volume closed, loop detached"
systemctl stop "${MOUNT_UNIT}" "systemd-cryptsetup@${NAME}.service" "mamori-loop@${NAME}.service"
fails attached
fails mountpoint -q "${MOUNT}"

step "nothing writes to the unmounted mountpoint"
bash "${SCRIPT}" check "${MOUNT}"
fails mkdir "${MOUNT}/container-data"
fails touch "${MOUNT}/file"

step "the mount unit brings up the loop device, the Clevis unlock and the mount with no prompt"
timeout 120 systemctl start "${MOUNT_UNIT}" </dev/null
mountpoint -q "${MOUNT}"
grep -qx proof "${MOUNT}/proof"
attached

step "adopt changes nothing on a volume it created"
cp /etc/crypttab /etc/fstab "${FOLDER}/"
bash "${SCRIPT}" adopt "${NAME}" "file:${FILE}" "${MOUNT}"
cmp /etc/crypttab "${FOLDER}/crypttab"
cmp /etc/fstab "${FOLDER}/fstab"

echo "volume end-to-end: all steps passed"
