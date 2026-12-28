# Security stack

A stack host runs the security tools for a machine or a small fleet: Wazuh, CISO Assistant, Trivy, nmap and nuclei, on an encrypted volume, driven by the Mamori agent. The plan is [docs/stack-and-agent-plan.md](https://github.com/datenwissenschaften/mamori/blob/main/docs/stack-and-agent-plan.md).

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

## Stacks

`install.sh <wazuh|ciso-assistant|trivy> <stack-root>` puts one stack into `<stack-root>/<stack>` on the mounted volume, and refuses a stack root that is not mounted:

- `compose.base.yaml` is upstream's file at a pinned version, checked by SHA-256 (Wazuh's single-node release archive, CISO Assistant's release tag), or Mamori's own for Trivy. A changed or tampered upstream file fails the install.
- `compose.mamori.yaml` is generated: every service pinned by digest (`image:tag@sha256:…`, `pull_policy: missing`), and on a fresh install every named volume bound into `data/`, so nothing lands in `/var/lib/docker` on the root disk. Services behind a profile stay opt-in and unpinned.
- `compose.host.yaml` is the host's own, private file: ports bound to an address, limits, hostnames. Mamori never writes it. It is not called `compose.override.yaml`, which Compose would also load with a hand-built `docker-compose.yml` during an adoption.
- Run a stack with `docker compose -f compose.base.yaml -f compose.mamori.yaml -f compose.host.yaml up -d`, or set `COMPOSE_FILE=compose.base.yaml:compose.mamori.yaml:compose.host.yaml` in the shell.

A fresh install pulls the images and starts nothing. Before the first start:

- **Wazuh:** the installer sets `vm.max_map_count` and creates the certificates with upstream's generator. Change the default passwords of the indexer and API users as [Wazuh's Docker guide](https://documentation.wazuh.com/current/deployment-options/docker/wazuh-container.html) describes, before the stack is reachable.
- **CISO Assistant:** set `CISO_ASSISTANT_URL` and `ALLOWED_HOSTS` in `compose.host.yaml`, start it and create the first superuser with `docker compose … exec backend poetry run python manage.py createsuperuser`.

### Adopting a stack built by hand

`install.sh <stack> <stack-root> adopt` takes over a stack that runs from its own compose files in `<stack-root>/<stack>`. It finds the project from the running containers, pins the images they run, renders the old and the new configuration and compares them. While they differ it fails and names the differing paths, never their values. Move those settings into `compose.host.yaml` and run it again until it passes. Adopt never starts or stops a container and leaves the old files in place; switch to the new files at the next restart.

## Vulnerability management without Greenbone

ISO/IEC 27001 A.8.8 asks for a process that finds, rates and fixes technical vulnerabilities, not for a particular scanner. Three light parts cover it: Wazuh's vulnerability detection on the agents (endpoints and servers), Trivy over every container image (weekly), and the agent's `netscan` job (nmap with vulners, then nuclei) as the external check of the internet-facing hosts (monthly). Greenbone needed about 7 GB of memory and an hour of feed sync per run, and left in 3.0.0.

A host that installed Greenbone with 2.6.0 retires it once, in this order:

1. Delete `memory_gate_gb` and `jobs.greenbone` from `/etc/mamori/agent.yaml`: the 3.0.0 agent refuses to start while they are there, and says so.
2. Run `agent.sh`: it installs the new agent and removes `mamori-greenbone.timer`.
3. Run `retire-greenbone.sh <stack-root>`: it stops the stack and lists the images, volumes, folder and password file `--delete` would remove. Check the list, then run `retire-greenbone.sh <stack-root> --delete`.

The reports in `<stack-root>/reports/greenbone/` stay, as evidence of the scans that ran. Remove the Greenbone admin password from the vault when the stack is gone.
