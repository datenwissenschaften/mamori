# Changelog

All notable changes to the Mamori skill are documented here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the skill uses [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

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

[Unreleased]: https://github.com/datenwissenschaften/mamori/compare/v2.2.0...HEAD
[2.2.0]: https://github.com/datenwissenschaften/mamori/compare/v2.1.1...v2.2.0
[2.1.1]: https://github.com/datenwissenschaften/mamori/compare/v2.1.0...v2.1.1
[2.1.0]: https://github.com/datenwissenschaften/mamori/compare/v2.0.1...v2.1.0
[2.0.1]: https://github.com/datenwissenschaften/mamori/compare/v2.0.0...v2.0.1
[2.0.0]: https://github.com/datenwissenschaften/mamori/compare/v1.0.0...v2.0.0
[1.0.0]: https://github.com/datenwissenschaften/mamori/releases/tag/v1.0.0
