# Fleet allowlists

Servers that ssh into each other look like attackers to fail2ban and CrowdSec. A deploy that retries, a secrets sync with a stale key, or a backup job after a host key change produces failed logins, and the peer gets banned. Deploys, syncs, and backups then fail without saying why.

## What to allow

- Every server that opens SSH connections to another: deploy sources, secrets sync, backup pullers, monitoring.
- The admin's WireGuard network, and the admin connects through it. Never the provider's range of a home connection: it is often a NAT pool shared with strangers (CGNAT), and trusting it opens every port to all of them. From a home address, SSH with a key and get banned like anyone else; the WireGuard network is the way back in.

Allow them in both tools on every server. fail2ban and CrowdSec ban independently, so an entry in one does not protect against the other.

## Where

- fail2ban: `ignoreip` in a `[DEFAULT]` section of a file under `/etc/fail2ban/jail.d/`, so every jail inherits it. Keep `127.0.0.1/8 ::1` in the list.
- CrowdSec: a parser whitelist under `/etc/crowdsec/parsers/s02-enrich/` with `ip:` and `cidr:` lists. A whitelist on the parser stops the event before any scenario counts it.
- sshd on OpenSSH 9.8 and later: `PerSourcePenaltyExemptList`, since sshd delays an address after failed or unauthenticated connections on its own (`PerSourcePenalties`).

To withdraw a network, run `setup.sh` again without it, and remove it from every other tool's files too: `harden.sh` merges the `ignoreip` entries of other fail2ban files into its own, and other CrowdSec whitelists stay in force.

## Resolve peers at run time

Read each peer's address from the SSH client configuration the deploys already use:

```sh
ssh -G <alias> | awk '$1 == "hostname" { print $2 }'
```

The `HostName` must be an IP address. `harden.sh` rejects host names and networks with host bits set before it changes anything. Run `setup.sh` again on every server whenever a peer's address changes.

## Verify both, per peer

```sh
fail2ban-client get sshd ignoreip
cscli explain --type syslog --log "Dec 14 10:00:00 server sshd[1]: Failed password for invalid user probe from <peer> port 22 ssh2"
```

The first must list the peer. The second must say `ignored by whitelist`. `harden.sh` runs both for every allowed entry and fails on the first that could be banned.

## fail2ban keeps one ignoreip

`ignoreip` in `[DEFAULT]` is one value, and the file read last wins: a second tool's `jail.d/*.local` silently replaces the first one's list. `%(known/ignoreip)s` does not help there, because fail2ban cannot resolve it in `[DEFAULT]` and the reload fails. `harden.sh` therefore writes `zz-mamori-allowlist.local`, which sorts last, and merges in the entries of every other jail file. Check the effective list with `fail2ban-client get sshd ignoreip`, never the files.
