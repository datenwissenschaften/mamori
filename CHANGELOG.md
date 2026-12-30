# Changelog

All notable changes to the Mamori skill are documented here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the skill uses [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [3.0.0] - 2026-12-30

This release removes a stack and a job that 2.6.0 shipped, and it is the last one of the security stack plan. See [upgrading to 3.0.0](docs/upgrading-to-3.0.0.md).

### Removed

- **Breaking:** Greenbone Community Edition. `install.sh greenbone`, the agent's `greenbone` job (memory gate, watchdog, pause), `mamori-greenbone.timer`, the `memory_gate_gb` and `jobs.greenbone` keys, and the `greenbone` evidence category and fixture are gone. It needed about 7 GB of memory and an hour of feed sync per run; ISO/IEC 27001 A.8.8 needs a vulnerability management process, which Wazuh's vulnerability detection on the agents, Trivy and `netscan` already cover. A 3.0.0 agent refuses a configuration that still names Greenbone and says what to delete.

### Added

- `--ssh-only-from=<networks>` for `harden.sh` and `setup.sh` leaves SSH to the networks listed, for example the WireGuard network and the Docker bridge. A trusted address outside them, such as a peer's public address, keeps its rule for every port and stays in the CrowdSec, fail2ban and sshd penalty allowlists, but loses SSH through a deny rule prepended before its own (`ufw prepend deny from <address> to any port 22 proto tcp`). The lockout check counts only the networks listed. A run without the option deletes the deny rules again. See [the plan](docs/ssh-only-from-plan.md).
- `stack/retire-greenbone.sh <stack-root> [--delete]` retires the Greenbone stack of 2.6.0: without `--delete` it stops the containers and lists the images, volumes, stack folder and admin password file it would remove; with `--delete` it removes them. Exported reports in `<stack-root>/reports/greenbone/` stay as evidence. It refuses while the Greenbone timer is still installed or the stack root is not mounted.
- `agent.sh` stops and deletes the timers of removed jobs (`mamori-greenbone.timer`).
- The design principle in the README and the plan: the smallest tool that meets the need, what already runs first, and a written reason for every heavy component. The plan's [weight review](docs/stack-and-agent-plan.md#weight-review-proposal-owner-decides) proposes lighter options for the Wazuh indexer and dashboard, CISO Assistant and its qdrant, and the planned review container, update execution and restore test, for the owner to decide.

### Changed

- `netscan` (nmap with vulners, then nuclei) is the documented external vulnerability check and runs on the first Sunday of the month instead of every Sunday. Its `nmap` and `nuclei` evidence is monthly; the evidence contract stays v1.
- The releases planned as 2.7.0 to 2.9.0 (updates with an AI review, evidence collectors, ISMS templates and register prefill) are dropped. They cost more to build and maintain than they save.

## [2.6.0] - 2026-12-27

The first of four releases toward a security stack on a host: an encrypted volume, the stack installers, the Mamori agent with its scans, and the maintenance lock. See [the plan](docs/stack-and-agent-plan.md).

### Added

- A `Makefile`: `make check` runs what CI runs, and `make push` pushes only after `make scan-secrets` found no secret in the outgoing commits with gitleaks 8.30.1. A missing scanner or another version blocks the push like a finding.
- Every push to `main` builds a prerelease tarball of the skill, `mamori-X.Y.Z-pre.<run>.tar.gz` with its SHA-256, as a workflow artifact.
- `stack/maintenance.sh` installs a host-wide maintenance lock, `/run/mamori/maintenance.lock`: scans and backups hold it shared, updates and reboots exclusively, and apt's upgrade run is skipped while anyone holds it. `--reboot-at=HH:MM` replaces unattended-upgrades' reboot with `mamori-reboot.timer`, which waits up to 3 hours for the lock and reboots only when a reboot is needed and apt is not running. See [security stack](skills/mamori/references/security-stack.md).
- `stack/secure-volume.sh` creates a LUKS2 data volume that unlocks at boot through Tang (Clevis, thumbprint checked), on a disk or a file container attached by `mamori-loop@<name>.service`, with the recovery passphrase piped in on stdin. It refuses a device or file that already holds data, adopts a volume set up by hand without formatting it, and makes the bare mountpoint immutable so no container writes to the root disk while the volume is not mounted.
- The evidence API contract v1, [docs/evidence-api.md](docs/evidence-api.md), with its JSON schema and one conformance fixture per category in [contracts](contracts). The status report's payload meets it unchanged.
- The Mamori agent, `mamori-agent.service`, installed by `stack/agent.sh`: an HTTP API on the root-only socket `/run/mamori/agent.sock` (`/v1/health`, `/v1/status`, `/v1/runs`, `/v1/jobs/<job>`) that timers call through `mamori-job@<job>.service`. A job runs only while the stack root is mounted, holds the maintenance lock shared, never runs twice at once, and pauses workloads through argv hooks that are resumed after the job, after a failure and after a crash. Standard library plus `python3-yaml`; configuration in `/etc/mamori/agent.yaml` (root, mode 600). See [agent](skills/mamori/references/agent.md).
- `stack/install.sh` installs Wazuh (single node), CISO Assistant, Greenbone Community Edition and Trivy on the mounted volume: upstream's compose file at a pinned version checked by SHA-256, every image pinned by digest, named volumes bound into the stack folder, and host changes in `compose.host.yaml`. `adopt` takes over a stack built by hand: it pins what runs and fails, naming only the paths, while the rendered configuration differs from the running one. It never starts or stops a container.
- Scan jobs in the agent, each with its timer and the report layout `reports/<category>/<date>/` the evidence collectors read: Trivy over every local image from saved archives (no Docker socket for the scanner), nmap with vulners and then nuclei from a pinned image on the ports nmap found, with peers that check the public ports from outside, and Greenbone with a memory gate, pause hooks, a watchdog and a 300 s stop grace. Scan targets that could pass as an option are refused.

## [2.5.0] - 2026-12-27

### Added

- `--ssh-from` for `harden.sh` and `setup.sh` closes SSH to the internet. `--ssh-from=trusted` leaves SSH to the trusted addresses, which reach every port already; a comma-separated list of networks also lets those reach SSH and nothing else (`allow from <network> to any port 22 proto tcp`), for example Docker containers that ssh into their own host, without trusting them in CrowdSec or fail2ban. Like the ports and the trusted networks it is part of every run: a run without it opens SSH to everyone again.
- With `--ssh-from` the run stops before any change when SSH sessions are open and none comes from a trusted address or an `--ssh-from` network, so the admin's own session is never cut off. A console run without SSH sessions goes on.
- With `--ssh-from` the run fails when another rule (`OpenSSH`, `22/tcp` from anywhere, added by hand or by the image) still keeps SSH public, and names it. Mamori does not delete rules it did not write.

### Changed

- A changed rule set adds the new firewall rules before it deletes the ones the run leaves out, so no source loses access in between.

## [2.4.0] - 2026-12-27

### Added

- `00-mamori.conf` closes dead SSH clients and limits logins as the CIS benchmark asks: `ClientAliveInterval 300` and `ClientAliveCountMax 2` (a client that does not answer for 10 minutes is dropped, a long session that answers stays), `LoginGraceTime 60`, `MaxStartups 10:30:60`, and the MACs CIS calls weak removed. The run fails when `sshd -T` shows a keepalive outside 1-900 seconds and 1-3 counts, for example from a drop-in that sorts earlier. Before, sshd's default `ClientAliveInterval 0` applied wherever no other drop-in set it.
- Only root reads `/etc/ssh/sshd_config`, its drop-ins, `/etc/crontab` and the `/etc/cron.*` folders.
- The kernel refuses secure ICMP redirects and sets the `default` values next to `all` for source routes and martian logging. DCCP, TIPC, RDS and SCTP cannot be loaded (`/etc/modprobe.d/90-mamori.conf`), and core dumps are off for logins (`/etc/security/limits.d/90-mamori.conf`).
- The status report lists the held packages (`held_packages`, `held_package_names`), and names a machine's own reboot timer (`reboot_guard`, with `inactive` when it does not run) when `/etc/mamori/reboot-guard` holds its unit name, for machines that reboot through it instead of unattended-upgrades.
- The CIS checks Mamori leaves failing on purpose, and why, are listed in the [2.4.0 plan](docs/2.4.0-implementation-plan.md).

### Fixed

- The status report retries a post that timed out, was refused or got a 5xx, 3 times 20 seconds apart, and `mamori-status.service` runs a failed report again after 5 minutes, at most 3 times an hour. Before, one network timeout left the unit failed until the next run 6 hours later.
- `reboot_required` is also true when the loaded NVIDIA driver is older than the one built for the running kernel. NVIDIA's packages never create `/var/run/reboot-required`.

## [2.3.0] - 2026-12-27

### Added

- On OpenSSH 9.8 and later `harden.sh` exempts the trusted addresses from sshd's own penalties (`PerSourcePenaltyExemptList`) in its own drop-in, `00-mamori-penalty-exempt.conf`. It keeps the drop-in only when `sshd -t` accepts it and removes it on an older sshd, so the keys-only rules never depend on it.
- The status report counts the timers whose last run failed (`timers_failed`) and those whose start condition skipped it (`timers_skipped`, systemd's `Result=exec-condition`), which is no failure.

### Changed

- Root cannot log in over SSH: `00-mamori.conf` sets `PermitRootLogin no`, and the run fails when `sshd -T` still lets root in. Before, its `prohibit-password` was the first value sshd read and beat a later `no`.
- The references no longer advise trusting the admin's home range, which is often the provider's shared NAT (CGNAT): trust a WireGuard network and the peers instead.

### Fixed

- A network or port left out of a new run loses its firewall rule. Before, UFW kept allowing a network that was no longer trusted.
- `slim.sh` stops with apt's message when `apt-get -s` fails, instead of planning with an empty removal list.
- A package kept with `slim.sh apply <package>` stays when only the removed packages had pulled it in: apt keeps it and marks it as manually installed, without upgrading anything. A kept package that needs a removed one stops the run.
- `systemctl enable` and `set-default` run with `--quiet`, so a run no longer prints `Created symlink` on stderr.

## [2.2.0] - 2026-12-26

### Added

- `status.sh` writes a status report of the baseline to `/var/lib/mamori/status.json`: OS, kernel, last boot, pending and security updates, a pending reboot, unattended upgrades, UFW and its rule count, fail2ban and its bans, CrowdSec and its bouncer, sshd refusing passwords, and the reboot time. `harden.sh` installs it with `mamori-status.timer`, 5 minutes after boot and every 6 hours.
- When `/etc/mamori/report.env` (root, mode 600) sets `MAMORI_REPORT_URL` and `MAMORI_REPORT_TOKEN`, the report is posted as evidence (`category`, `date`, `counts`, Markdown `summary` holding the whole report) under the category `mamori-status-<host>` (or `MAMORI_REPORT_NAME`), with a bearer token that never reaches an argument list. Plain `http` only to a private address; anything else needs `https`.
- `setup.sh` copies `status.sh`, runs the report once, and with `MAMORI_REPORT_URL` set reads the token from stdin and writes `report.env` with the ssh alias as the report name.

## [2.1.1] - 2026-12-25

### Fixed

- Raspberry Pi OS 32-bit (`armhf`, `ID=raspbian`): unattended upgrades get the Raspbian and Raspberry Pi Foundation origins. Before, automatic updates never installed anything there.
- A machine without `/var/log/auth.log` gets fail2ban's sshd jail on the journal (`backend = systemd`, with `python3-systemd`), and a fail2ban that could not start is restarted instead of reloaded. Before, fail2ban did not start and the run failed.

## [2.1.0] - 2026-12-23

### Added

- `slim.sh <plan|apply> [<package-to-keep>...]` removes every package a server or home server does not need: desktops, display servers and managers, VNC, browsers and desktop apps, and the desktop's helpers (boot splash, account service, graphical package manager) always, printing, Bluetooth and modem packages only while their service does not run, and what only they pulled in. It boots the machine without a desktop and refuses before changing anything when the removal would take the package of a running service.
- `harden.sh` sets kernel hardening in `/etc/sysctl.d/90-mamori.conf` (kernel addresses and logs hidden, unprivileged BPF off, no ICMP redirects or source routes, SYN cookies) and verifies the kernel took it. Forwarding and reverse-path filtering stay as Docker and WireGuard need them.
- A lean machines reference: services, Raspberry Pi memory and radios, and checking Bluetooth users before removing it.

## [2.0.1] - 2026-12-23

### Fixed

- A machine that already serves port 8080 (common at home) gets CrowdSec's local API on `127.0.0.1:6464` through `.local` overrides, written before CrowdSec and its bouncer are installed. Before, CrowdSec could not start and the bouncer failed with `invalid character '<'`, because it read the other program's web page.

## [2.0.0] - 2026-12-23

### Changed

- Mamori works on any Debian, Ubuntu or Raspberry Pi OS machine, amd64 or arm64, alone or in a fleet, with or without Docker and Dokku.
- **Breaking:** `harden.sh <reboot-time> <open-ports|none> <trusted>...` and `setup.sh <alias> <reboot-time> <open-ports|none> <trusted-networks> [<peer-alias>...]`, with the trusted networks comma-separated (an admin network, a home LAN, a WireGuard network). Peers are optional, so a single machine needs only its networks.
- `harden.sh` applies the baseline it used to assume: keys-only SSH through a drop-in that sorts first (removed again when `sshd -t` refuses it), UFW denying by default with SSH and the given ports open and every port open to trusted addresses, and unattended upgrades that reboot at the given time. It verifies each.
- The forward-hook check only applies where Docker runs.
- `setup.sh` refuses to start until a key login works and proves a fresh login at the end.
- fail2ban's allowlist moves to `zz-mamori-allowlist.local`, which sorts last and keeps the entries other tools wrote: fail2ban keeps one `ignoreip`, and the last file read replaced Mamori's.
- The checks read each tool's whole output, so a long `sshd -T` or `ufw status` no longer fails a run through a broken pipe.

### Added

- References for updates and reboots, clean-up, migrating to Dokku, and home machines (Raspberry Pis, machines that are often off).
- A monitoring reference and step: the Beszel agent on every server's host, registered in a private hub and proven to report, and an uptime check from outside for every server.

## [1.0.0] - 2026-12-14

### Added

- The Mamori skill with references for fleet allowlists, lockouts, Docker and Dokku, Ubuntu, a secondary nameserver, and secrets.
- Example scripts that harden a server with CrowdSec, its nftables bouncer and fail2ban, and that add a TSIG secondary to NSD, with tests.
- Claude Code, Codex, and GitHub Copilot plugin manifests and marketplaces.

[Unreleased]: https://github.com/datenwissenschaften/mamori/compare/v3.0.0...HEAD
[3.0.0]: https://github.com/datenwissenschaften/mamori/compare/v2.6.0...v3.0.0
[2.6.0]: https://github.com/datenwissenschaften/mamori/compare/v2.5.0...v2.6.0
[2.5.0]: https://github.com/datenwissenschaften/mamori/compare/v2.4.0...v2.5.0
[2.4.0]: https://github.com/datenwissenschaften/mamori/compare/v2.3.0...v2.4.0
[2.3.0]: https://github.com/datenwissenschaften/mamori/compare/v2.2.0...v2.3.0
[2.2.0]: https://github.com/datenwissenschaften/mamori/compare/v2.1.1...v2.2.0
[2.1.1]: https://github.com/datenwissenschaften/mamori/compare/v2.1.0...v2.1.1
[2.1.0]: https://github.com/datenwissenschaften/mamori/compare/v2.0.1...v2.1.0
[2.0.1]: https://github.com/datenwissenschaften/mamori/compare/v2.0.0...v2.0.1
[2.0.0]: https://github.com/datenwissenschaften/mamori/compare/v1.0.0...v2.0.0
[1.0.0]: https://github.com/datenwissenschaften/mamori/releases/tag/v1.0.0
