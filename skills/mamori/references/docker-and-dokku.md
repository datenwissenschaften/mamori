# Docker and Dokku

## Docker routes around the host firewall

Docker publishes a container port with a DNAT rule. The packet is then forwarded to the container, not delivered to the host, so it never passes the `input` hook where UFW and a default firewall bouncer filter. UFW alone does not protect a published port, and a banned address still reaches it.

- The CrowdSec firewall bouncer must also hook `forward`. In nftables mode, `/etc/crowdsec/bouncers/crowdsec-firewall-bouncer.yaml` lists the hooks under `nftables_hooks`. Include `input` and `forward`.
- Verify that the chain exists: `nft list chain ip crowdsec crowdsec-chain-forward`. `harden.sh` fails when it does not.
- The bouncer only drops banned addresses. It does not close a port that should not be public.

## Publish on the right interface

A database started with `-p 5432:5432` listens on every interface, past UFW. Publish only on loopback or the WireGuard address, or not at all:

- Dokku links databases to apps over the Docker network. Most apps need no published port.
- When a peer needs the database, expose it on a private address only, for example `dokku postgres:expose <service> <wireguard-address>:5432`, and reach it over WireGuard.
- Check from outside the fleet that nothing unexpected answers: `nmap -Pn -p- <public-address>`.

## What runs where

Every service runs as a Dokku app: web apps, databases, caches, scheduled jobs (`app.json` cron), even the nameserver. Deploys, restarts, logs, and backups then work the same way for all of them.

Only the protection and network base layer stays on the host, because it must keep working when Docker or Dokku breaks:

- CrowdSec and its firewall bouncer, fail2ban, the firewall
- WireGuard
- the Beszel agent, so the server still reports when Docker is down (see [monitoring](monitoring.md))
- Docker and Dokku themselves
