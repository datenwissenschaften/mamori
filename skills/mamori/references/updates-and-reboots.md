# Updates and reboots

## Security updates reboot by themselves

`harden.sh` enables `unattended-upgrades` and sets the reboot time it is given:

```text
Unattended-Upgrade::Automatic-Reboot "true";
Unattended-Upgrade::Automatic-Reboot-Time "04:00";
```

A machine then reboots only when an installed update needs it (`/var/run/reboot-required`), and only at that time.

Mamori owns `20auto-upgrades` and `52mamori-reboot` in `/etc/apt/apt.conf.d` and rewrites them on every run. apt reads that folder in name order and the last value wins, so put a machine's own settings (more origins, a different reboot rule) in a file that sorts after them, such as `60local-upgrades`. A file that sorts before `52mamori-reboot` loses its reboot settings to Mamori's. A machine that must not reboot by itself at a fixed time (a long job, a GPU driver) sets `Unattended-Upgrade::Automatic-Reboot "false";` there and reboots through its own timer; write that timer's unit name to `/etc/mamori/reboot-guard`, and the status report shows it as `reboot_guard` instead of an empty reboot time.

- Give machines that depend on each other different times, at least 30 minutes apart: a server that deploys to, backs up or syncs secrets with another, and a primary and its secondary nameserver, never reboot together.
- Pick a time in the owner's night, in the machine's own time zone (`timedatectl`).
- On Raspberry Pi OS the default origins cover Debian's security archive, not the Raspberry Pi archive. Kernel and firmware updates from the Raspberry Pi archive come with a normal `apt-get full-upgrade` during clean-up.

## Catching up on a machine that fell behind

A machine with hundreds of pending updates or months of uptime is upgraded by hand once, in the owner's window:

1. Keep a second session open and know the way back in (see [lockouts](lockouts.md)).
2. `apt-get update && apt-get full-upgrade --yes`, then `apt-get autoremove --purge --yes`.
3. Check `needrestart -r l` or `/var/run/reboot-required`, reboot, and prove a fresh login and every service: Dokku apps (`dokku ps:report`), DNS, the monitoring agent.
4. A server others depend on goes last, after the machines that depend on it are back.

## Verify

- `apt-config dump | grep Automatic-Reboot` shows the time.
- `systemctl list-timers apt-daily-upgrade.timer` shows the next run.
- `apt list --upgradable` is short a day later.
