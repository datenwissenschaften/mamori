# Security stack

A stack host runs the security tools for a machine or a small fleet: Wazuh, CISO Assistant, Greenbone, Trivy, nmap and nuclei, on an encrypted volume, driven by the Mamori agent. The plan is [docs/stack-and-agent-plan.md](https://github.com/datenwissenschaften/mamori/blob/main/docs/stack-and-agent-plan.md).

## Maintenance lock

Some jobs must never overlap: an update must not swap images while a scan reads them, a reboot must not cut a backup, and apt must not replace libraries under a running scan. One lock carries these rules, `/run/mamori/maintenance.lock`, taken with `flock`:

- Scans and backups hold it shared, so they may run together.
- Updates and reboots hold it exclusively.
- apt's upgrade run starts only while nobody holds it. A busy lock skips the run with `exec-condition`, which the status report counts under `timers_skipped`, not as a failure. The next night's run installs what was skipped. Without the `/run/mamori` folder nobody can hold the lock, so apt goes on.

`maintenance.sh` installs the lock folder (through `tmpfiles.d`) and the apt drop-in. Check a busy lock with `flock --nonblock --exclusive /run/mamori/maintenance.lock true; echo $?` (1 while held).

## Guarded reboot

`maintenance.sh --reboot-at=HH:MM` turns unattended-upgrades' own reboot off (`53mamori-guarded-reboot` sorts after `harden.sh`'s `52mamori-reboot`) and installs `mamori-reboot.timer` at that time. Its service waits up to 3 hours for the lock, then reboots only when a reboot is needed by the status report's own rule (`reboot-required`, or an NVIDIA driver built newer than the one loaded) and no apt run is active. A lock that stays busy postpones the reboot to the next night. The status report names the timer under `reboot_guard`.

- Use the same time as `harden.sh`'s reboot time, so the fleet's staggering stays as planned.
- A run without `--reboot-at` removes the guarded reboot again, and `harden.sh`'s reboot applies.
- A machine that must refuse a reboot for its own reason (a driver not yet built for the next kernel) adds an `ExecCondition=` in a drop-in of `mamori-reboot.service`.
