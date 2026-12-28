---
name: mamori
description: Harden and clean up Linux machines without locking anyone out, from one Raspberry Pi to a fleet of servers that deploy to, back up and sync secrets with each other. Debian, Ubuntu and Raspberry Pi OS on amd64, arm64 or armhf, with or without Docker and Dokku. Use when hardening a server or home machine, or changing SSH, firewalls, CrowdSec, fail2ban, automatic updates and reboots, Docker-published ports, moving services to Dokku, cleaning up a machine, a secondary nameserver, monitoring, or how agents reach secrets.
license: MIT
---

# Mamori

**Guard the Fleet. Never Lock Yourself Out.**

Mamori hardens any Debian-family machine, a public server, a home server or a Raspberry Pi, with one script and one rule set. Machines differ only in the arguments: the ports open to everyone, the addresses they trust, and when they reboot. On top of the baseline it adds the lessons that only show up once servers ban their own peers, Docker routes around the firewall, or a distribution ships a different package than the docs expect.

1. **Discover.** List every machine, its distribution and architecture, which machines ssh into which (deploys, secrets sync, backups), the admin's network, and what each machine publishes (`ss -tlnp`, `docker ps --format '{{.Names}} {{.Ports}}'`). Read addresses at run time from `ssh -G <alias>`. Never write an IP address, host name, or server path into a script or a repository.
2. **Allowlist before you ban.** Add every peer and the admin's WireGuard network to fail2ban `ignoreip` and to a CrowdSec parser whitelist on every server before either can ban. Never trust a home range, which is often the provider's shared NAT. Prove it per peer. See [fleet allowlists](references/fleet-allowlists.md).
3. **Keep a way back in.** Keep a second session open on every server you change. Change sshd only through a drop-in that sorts first, run `sshd -t`, and test a fresh login before closing anything. See [lockouts](references/lockouts.md).
4. **Close the side doors.** Make the firewall bouncer filter Docker's forwarded traffic, and publish container ports only on interfaces that should reach them. See [Docker and Dokku](references/docker-and-dokku.md).
5. **Mind the distribution.** Pin CrowdSec to its own repository on Ubuntu Pro, and write files with redirects on Ubuntu 26.04. See [Ubuntu](references/ubuntu.md). Raspberry Pis and home machines get the same rules; see [home machines](references/home-machines.md).
6. **Update and reboot on time.** Security updates install by themselves and reboot at a time set per machine, staggered so dependent machines never reboot together. See [updates and reboots](references/updates-and-reboots.md).
7. **Clean up and slim down.** Remove every package the machine does not need with `slim.sh`, prune only what rebuilds itself, and ask before anything that holds data. Move services that run outside Dokku into it. See [clean-up](references/clean-up.md) and [migrating to Dokku](references/migrating-to-dokku.md).
8. **Watch every machine.** Run the Beszel agent on every machine's host, registered in the hub and dialing out to it over a private network, and prove each one reports. Give every server an uptime check from outside itself. Each machine writes a status report of its baseline and posts it to an evidence API when its owner sets one up. See [monitoring](references/monitoring.md).
9. **Verify and report.** Each script ends with checks that fail when the protection is missing. Report what each check proved, on which server, and anything left unverified.

## Baseline

`harden.sh` applies it on every machine, so one run hardens a fresh install:

- SSH accepts keys only, root cannot log in, dead clients are dropped after 10 minutes, and weak MACs are off, through a drop-in that sorts first. Only root reads sshd's and cron's configuration. On OpenSSH 9.8 and later the trusted addresses are exempt from sshd's penalties, in a drop-in of their own.
- UFW denies incoming traffic by default, opens SSH and the given ports to everyone, and every port to trusted addresses.
- CrowdSec with the nftables bouncer and fail2ban, both trusting the fleet and the admin network. CrowdSec itself (collections, scenarios, the hub, the console) follows the official [CrowdSec skill](https://github.com/crowdsecurity/crowdsec-skill).
- `unattended-upgrades` installs security updates and reboots at the given time.
- Kernel settings that hide kernel addresses and logs, block unprivileged BPF, refuse ICMP redirects and source routes, and keep unused network protocols and core dumps off. Forwarding stays as Docker and WireGuard need it.
- A status report of this baseline every 6 hours in `/var/lib/mamori/status.json`, posted to an evidence API only when `/etc/mamori/report.env` exists.
- Only what the machine needs is installed: `slim.sh` removes the rest.

## Rules

- Where Dokku runs, every service runs as a Dokku app: web apps, databases, caches, scheduled jobs, even the nameserver. Only the protection, network and monitoring base layer stays on the host (CrowdSec, fail2ban, the firewall, WireGuard, the Beszel agent, Docker and Dokku themselves), because it must keep working when Docker breaks.
- Secrets live in a vault such as Vaultwarden, never in chat, logs, shell history, or repositories. Move them through pipes. See [secrets](references/secrets.md).
- A second nameserver needs TSIG transfers, glue at the registrar, and ACME hooks that wait for both servers. See [secondary nameserver](references/secondary-nameserver.md).
- Scripts are idempotent, start with `set -euo pipefail`, take every required value as an argument, and have no defaults. A re-run that changes nothing restarts nothing.

## References

- [Fleet allowlists](references/fleet-allowlists.md) for peers that must never ban each other.
- [Lockouts](references/lockouts.md) for sshd changes, multi-key clients, NAT, and recovery.
- [Docker and Dokku](references/docker-and-dokku.md) for published ports, the forward hook, and what stays on the host.
- [Ubuntu](references/ubuntu.md) for the Ubuntu Pro CrowdSec trap and Rust coreutils.
- [Secondary nameserver](references/secondary-nameserver.md) for NSD zone transfers, glue, and DNS-01.
- [Secrets](references/secrets.md) for vault access by agents.
- [Monitoring](references/monitoring.md) for the Beszel agent, a private hub, and uptime checks from outside.
- [Updates and reboots](references/updates-and-reboots.md) for automatic reboot times and catching up a machine that fell behind.
- [Clean-up](references/clean-up.md) for what may be pruned and what needs the owner.
- [Migrating to Dokku](references/migrating-to-dokku.md) for moving Compose stacks into Dokku apps.
- [Lean machines](references/lean-machines.md) for removing unneeded packages and services, and keeping a small machine fast.
- [Home machines](references/home-machines.md) for Raspberry Pis and machines behind a home router or often switched off.
- [Agent](references/agent.md) for the Mamori agent on a stack host: its API, the jobs, pause hooks and the mount check.
- [Security stack](references/security-stack.md) for a host that runs Wazuh, CISO Assistant and the scanners: the maintenance lock, the guarded reboot, the encrypted volume, the stacks, and retiring Greenbone after 2.6.0.

## Scripts

- [slim.sh](scripts/slim.sh) runs on a machine as root: `slim.sh <plan|apply> [<package-to-keep>...]`. It removes desktops, display servers, VNC, browsers and desktop apps with what only they pulled in, and printing, Bluetooth and modem packages whose service does not run, and boots the machine without a desktop. It refuses when the removal would take the package of a running service or a kept package, and stops when apt cannot plan the removal. See [lean machines](references/lean-machines.md).
- [harden.sh](scripts/harden.sh) runs on a machine as root: `harden.sh [--ssh-from=<trusted|networks>|--ssh-only-from=<networks>] <reboot-time> <open-ports|none> <trusted>...`. It applies the baseline, trusts the given addresses in the firewall, CrowdSec and fail2ban, and verifies the result. SSH is open to everyone unless `--ssh-from` limits it to the trusted addresses (`trusted`) and the comma-separated networks listed, which reach SSH only, or `--ssh-only-from` to the networks listed alone: trusted addresses outside them, such as a peer's public address, keep every other port and the allowlists but lose SSH; see [lockouts](references/lockouts.md).
- [status.sh](scripts/status.sh) runs on a machine as root from `mamori-status.timer`, which `harden.sh` installs: 5 minutes after boot and every 6 hours. It writes `/var/lib/mamori/status.json` (updates, pending reboot, firewall, CrowdSec, fail2ban, sshd, reboot time) and posts it as evidence when `/etc/mamori/report.env` (root, mode 600) sets `MAMORI_REPORT_URL` and `MAMORI_REPORT_TOKEN`. See [monitoring](references/monitoring.md).
- [setup.sh](scripts/setup.sh) runs on the admin machine: `setup.sh [--ssh-from=<trusted|networks>|--ssh-only-from=<networks>] <alias> <reboot-time> <open-ports|none> <trusted-networks> [<peer-alias>...]`, with the trusted networks comma-separated (a WireGuard network, a home LAN). Run it again with a shorter list to withdraw a network: `harden.sh` deletes the firewall rules of networks and ports the new run leaves out. It refuses to start until a key login works, resolves the peers from `ssh -G`, runs `harden.sh`, runs the status report once, and proves a fresh login afterwards. With `MAMORI_REPORT_URL` set it reads the report token from stdin and writes `report.env`.
- [nameserver/secondary.sh](scripts/nameserver/secondary.sh) runs on the admin machine. It makes one server the TSIG secondary of another's NSD with [primary.sh](scripts/nameserver/primary.sh), [secondary-host.sh](scripts/nameserver/secondary-host.sh), and [zones-to-secondary.awk](scripts/nameserver/zones-to-secondary.awk).
- [stack/maintenance.sh](scripts/stack/maintenance.sh) runs on a stack host as root: `maintenance.sh [--reboot-at=HH:MM]`. It installs the maintenance lock that apt waits for, and with `--reboot-at` the guarded reboot, [stack/reboot-guard.sh](scripts/stack/reboot-guard.sh), which reboots once no scan, backup or update holds the lock. See [security stack](references/security-stack.md).
- [stack/secure-volume.sh](scripts/stack/secure-volume.sh) runs on a stack host as root: `secure-volume.sh create <name> <device|file:/path:SIZE> <mountpoint> <tang-url> <tang-thumbprint>` with the recovery passphrase on stdin, `adopt <name> <device|file:/path> <mountpoint>` or `check <mountpoint>`. A LUKS2 volume that unlocks through Tang at boot, on a disk or a file container, never formats a device that holds data, and keeps the bare mountpoint immutable. See [security stack](references/security-stack.md).
- [stack/agent.sh](scripts/stack/agent.sh) runs on a stack host as root after `maintenance.sh`: `agent.sh`. It installs the Mamori agent from the skill (`agent/mamori_agent`, standard library plus `python3-yaml`), its units and the `mamori-job@<job>.service` that timers start, then proves the API answers on `/run/mamori/agent.sock`. Write `/etc/mamori/agent.yaml` first from [agent.example.yaml](agent/agent.example.yaml). See [agent](references/agent.md).
- [stack/install.sh](scripts/stack/install.sh) runs on a stack host as root: `install.sh <wazuh|ciso-assistant|trivy> <stack-root> [adopt]`. It installs one stack on the mounted volume from upstream's checksummed compose file with every image pinned by digest and its data bound into the stack folder, or adopts a stack built by hand without starting or stopping anything, through [stack/compose.py](scripts/stack/compose.py). See [security stack](references/security-stack.md).
- [stack/retire-greenbone.sh](scripts/stack/retire-greenbone.sh) runs on a stack host as root, once, after `agent.sh` from 3.0.0: `retire-greenbone.sh <stack-root> [--delete]`. It stops the Greenbone stack 2.6.0 installed and lists what `--delete` removes (containers, images, volumes, the stack folder, the admin password file); only `--delete` removes them, and the exported reports stay. See [security stack](references/security-stack.md).
