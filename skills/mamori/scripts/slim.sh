#!/usr/bin/env bash
# Runs on one machine as root: removes what a server or home server never needs (desktops, display servers, VNC,
# browsers and desktop apps, printing, Bluetooth, modems) with everything only they pulled in, and boots it without
# a desktop. Refuses before changing anything when the removal would take the package of a running service.
# Usage: slim.sh <plan|apply> [<package-to-keep>...]
set -euo pipefail

# A server never needs these, even while their services run (a display manager, a VNC server).
readonly DESKTOP='^(task-.*desktop.*|raspberrypi-ui-mods|rpd-.*|rp-prefapps|piwiz|lxde.*|lxpanel.*|lxsession.*|lxterminal|lxappearance.*|lxinput|lxplug-.*|lxtask|pcmanfm.*|labwc|wayfire|wf-panel-pi|xfce4.*|gnome-.*|kde-.*|plasma-.*|xserver-xorg.*|xwayland|xinit|lightdm.*|gdm3|sddm|wayvnc|realvnc-.*|chromium.*|firefox.*|epiphany-browser|libreoffice.*|thonny|geany.*|vlc.*|xarchiver|mousepad|galculator|rpi-imager|accountsservice|packagekit.*|plymouth.*)$'
# Devices a machine may still use: these go only while their service does not run (a home controller may drive
# Bluetooth devices through D-Bus without anything being paired).
readonly DEVICES='^(cups.*|system-config-printer.*|bluez.*|pi-bluetooth|modemmanager)$'
readonly UNNEEDED="${DESKTOP}|${DEVICES}"
readonly DESKTOP_TARGET=graphical.target
readonly SERVER_TARGET=multi-user.target

die() {
    echo "$*" >&2
    exit 1
}

# Installed packages that match the list and are not kept.
candidates() {
    local package
    dpkg-query --show --showformat='${Package}\n' | { grep -E "${UNNEEDED}" || true; } | while read -r package; do
        [[ " $* " == *" ${package} "* ]] || echo "${package}"
    done
}

# The kept packages that are installed, as <package>+: apt keeps them and marks them as manually installed, so
# --autoremove cannot take one that only the removed packages pulled in. Not installed, they stay not installed.
kept() {
    local installed package
    installed="$(dpkg-query --show --showformat='${Package}\n')"
    for package in "$@"; do
        if grep -xF "${package}" <<<"${installed}" >/dev/null; then echo "${package}+"; fi
    done
}

# What apt would purge, dependencies that only the candidates needed included. A failed plan stops the run, since
# an empty list would read as nothing to remove.
removals() {
    local simulation
    simulation="$(apt-get -s --yes --no-upgrade --autoremove purge "$@" 2>&1)" ||
        die "apt could not plan the removal: $(grep '^E:' <<<"${simulation}" || echo "${simulation}")"
    awk '$1 == "Purg" { print $2 }' <<<"${simulation}"
}

# "<package> <unit>" for every active service whose package the removal would take, unless it is a desktop package.
running_removed() {
    local removed="$1" unit path owner
    for unit in $(systemctl list-units --type=service --state=active --no-legend --plain | awk '{ print $1 }'); do
        path="$(systemctl show "${unit}" --property=FragmentPath --value)"
        [[ -n "${path}" ]] || continue
        owner="$(dpkg -S "${path}" 2>/dev/null | cut -d: -f1)" || continue
        if grep -qxF "${owner}" <<<"${removed}" && ! grep -qE "${DESKTOP}" <<<"${owner}"; then
            echo "${owner} ${unit}"
        fi
    done
}

main() {
    local mode="${1:-}" found keep removed conflicts taken
    [[ "${mode}" == plan || "${mode}" == apply ]] || die "pass plan or apply, then the packages to keep"
    shift
    mapfile -t found < <(candidates "$@")
    mapfile -t keep < <(kept "$@")
    if ((${#found[@]} == 0)) && [[ "$(systemctl get-default)" != "${DESKTOP_TARGET}" ]]; then
        echo "Nothing to remove: no desktop, browser, printing, Bluetooth or modem packages, and no desktop boot."
        return 0
    fi
    removed=""
    if ((${#found[@]} > 0)); then removed="$(removals "${found[@]}" "${keep[@]}")"; fi
    conflicts="$(running_removed "${removed}")"
    # apt still removes a kept package that needs one of the removed packages.
    taken=""
    if (($# > 0)) && [[ -n "${removed}" ]]; then
        taken="$(grep -xF -f <(printf '%s\n' "$@") <<<"${removed}" | tr '\n' ' ' || true)"
    fi
    echo "Unneeded: ${found[*]:-none}"
    echo "Removed with them: $(grep -vxF -f <(printf '%s\n' "${found[@]}") <<<"${removed}" | tr '\n' ' ' || true)"
    if [[ -n "${conflicts}" ]]; then
        echo "Would take the package of a running service:"
        sed 's/^/  /' <<<"${conflicts}"
    fi
    [[ -z "${taken}" ]] || echo "Would take kept packages: ${taken}"
    [[ "${mode}" == apply ]] || return 0
    [[ -z "${conflicts}" ]] ||
        die "Refused, the removal would take running services: $(tr '\n' ';' <<<"${conflicts}") keep those packages (slim.sh apply <package>...) or stop their services first"
    [[ -z "${taken}" ]] ||
        die "Refused, the removal would take kept packages: ${taken}because they need a package that goes; keep that one too"
    export DEBIAN_FRONTEND=noninteractive
    if ((${#found[@]} > 0)); then
        apt-get --yes --quiet --no-upgrade --autoremove purge "${found[@]}" "${keep[@]}" >/dev/null
    fi
    # --quiet keeps "Created symlink" off stderr, where it reads like an error.
    [[ "$(systemctl get-default)" == "${SERVER_TARGET}" ]] || systemctl set-default --quiet "${SERVER_TARGET}"
    verify "$@"
}

verify() {
    local left
    left="$(candidates "$@" | tr '\n' ' ')"
    [[ -z "${left// /}" ]] || die "Still installed: ${left}"
    [[ "$(systemctl get-default)" == "${SERVER_TARGET}" ]] || die "The machine still boots into a desktop"
    echo "Slimmed: no unneeded packages left, and the machine boots without a desktop."
}

[[ "${BASH_SOURCE[0]}" != "${0}" ]] || main "$@"
