---
name: mamori
description: Harden a small fleet of Dokku servers that deploy to, back up and sync secrets with each other, without locking anyone out. Use when installing or changing CrowdSec, fail2ban, firewalls, sshd, Docker-published ports, a secondary nameserver, server monitoring and uptime checks, or how agents reach secrets on such servers.
license: MIT
---

# Mamori

**Guard the Fleet. Never Lock Yourself Out.**

Mamori covers what generic hardening guides miss when a few Dokku servers talk to each other. It assumes the baseline below and adds the lessons that only show up once servers ban their own peers, Docker routes around the firewall, or a distribution ships a different package than the docs expect.

1. **Discover.** List every server, which servers ssh into which (deploys, secrets sync, backups), the admin's home network, and what each server publishes (`ss -tlnp`, `docker ps --format '{{.Names}} {{.Ports}}'`). Read addresses at run time from `ssh -G <alias>`. Never write an IP address, host name, or server path into a script or a repository.
2. **Allowlist before you ban.** Add every peer and the admin network to fail2ban `ignoreip` and to a CrowdSec parser whitelist on every server before either can ban. Prove it per peer. See [fleet allowlists](references/fleet-allowlists.md).
3. **Keep a way back in.** Keep a second session open on every server you change. Change sshd only through a drop-in that sorts first, run `sshd -t`, and test a fresh login before closing anything. See [lockouts](references/lockouts.md).
4. **Close the side doors.** Make the firewall bouncer filter Docker's forwarded traffic, and publish container ports only on interfaces that should reach them. See [Docker and Dokku](references/docker-and-dokku.md).
5. **Mind the distribution.** Pin CrowdSec to its own repository on Ubuntu Pro, and write files with redirects on Ubuntu 26.04. See [Ubuntu](references/ubuntu.md).
6. **Watch every server.** Run the Beszel agent on every server's host, registered in the hub and dialing out to it over a private network, and prove each one reports. Give every server an uptime check from outside itself. See [monitoring](references/monitoring.md).
7. **Verify and report.** Each script ends with checks that fail when the protection is missing. Report what each check proved, on which server, and anything left unverified.

## Baseline

Generic hardening is covered elsewhere. Mamori only expects it to be in place:

- SSH accepts keys only, and root logs in with a key or not at all.
- UFW denies incoming traffic by default and allows SSH, HTTP, HTTPS, and DNS where served.
- `unattended-upgrades` installs security updates.
- CrowdSec itself (collections, scenarios, the hub, the console) follows the official [CrowdSec skill](https://github.com/crowdsecurity/crowdsec-skill).

## Rules

- Every service runs as a Dokku app: web apps, databases, caches, scheduled jobs, even the nameserver. Only the protection, network and monitoring base layer stays on the host (CrowdSec, fail2ban, the firewall, WireGuard, the Beszel agent, Docker and Dokku themselves), because it must keep working when Docker breaks.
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

## Scripts

- [harden.sh](scripts/harden.sh) runs on a server as root. It installs CrowdSec with the nftables bouncer and fail2ban, allows the given addresses in both, and verifies the result.
- [setup.sh](scripts/setup.sh) runs on the admin machine. It resolves the peers from `ssh -G` and runs `harden.sh` on one server.
- [nameserver/secondary.sh](scripts/nameserver/secondary.sh) runs on the admin machine. It makes one server the TSIG secondary of another's NSD with [primary.sh](scripts/nameserver/primary.sh), [secondary-host.sh](scripts/nameserver/secondary-host.sh), and [zones-to-secondary.awk](scripts/nameserver/zones-to-secondary.awk).
