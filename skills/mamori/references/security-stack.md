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

## Encrypted volume

The stack's data lives on a LUKS2 volume that unlocks at boot through a [Tang](https://github.com/latchset/tang) server on another machine, with no prompt. `secure-volume.sh` sets it up:

- `secure-volume.sh create <name> <device|file:/path:SIZE> <mountpoint> <tang-url> <tang-thumbprint>`, with the recovery passphrase piped in from the vault: `bw get password <item> | ssh <alias> "sudo secure-volume.sh create …"`. Key slot 0 holds the recovery passphrase, slot 1 the Clevis binding. Read the thumbprint on the Tang server with `tang-show-keys`, so the binding never trusts a key by eye.
- A disk, or a file container on a disk that already holds other data (`file:/var/lib/vault.luks:200G`). A file container gets `mamori-loop@<name>.service`, which attaches it before `systemd-cryptsetup@<name>` unlocks it, and waits for the file's own file system.
- It refuses any device or file that already holds a signature, a file that exists, and a name crypttab already has. It never formats twice.
- crypttab and fstab get `_netdev,nofail,x-systemd.device-timeout=180s`: with Tang down the machine still boots, without the volume, and the stacks stay down.
- `secure-volume.sh adopt <name> <device|file:/path> <mountpoint>` takes over a volume set up by hand: it checks the LUKS header and the Clevis binding, prints the crypttab and fstab lines it adds, keeps lines the host already has, and never formats, binds or mounts.

### Unmounted mountpoints

When the volume is not mounted, its mountpoint is an empty folder on the root disk, and Docker creates bind folders there, unencrypted. Two guards stop that:

- The bare mountpoint is immutable (`chattr +i`), so nothing can create a file or folder in it, and a container that binds a folder under it fails to start instead of writing to the root disk. A mounted volume hides the flag. `adopt` sets it only while the volume is unmounted: plan a maintenance window for a volume that is in use.
- A mount check: Docker is ordered after the mount (ordering only, so other containers still start when Tang is down), Mamori's units have `RequiresMountsFor=`, and the agent refuses a job whose folder is not mounted. `secure-volume.sh check <mountpoint>` fails when a mountpoint is neither mounted nor immutable.

Check a real boot on a VM or a Raspberry Pi before relying on it: CI proves the loop unit, the Clevis unlock and the immutable mountpoint, not the boot order of a real machine.
