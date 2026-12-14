# Secondary nameserver

A self-hosted NSD with one nameserver takes every domain offline when its server goes down. A second server in the fleet can serve the same zones as a secondary.

## Zone transfers with TSIG

- **Primary.** Put the key and a pattern in an include file, and add `include-pattern` to every zone. Use `notify` and `provide-xfr` with the secondary's address and the key name.
- **Secondary.** Use `request-xfr` and `allow-notify` with the primary's address and the same key. Add one zone entry per primary zone.
- **Key.** Generate it on the primary (`openssl rand -base64 32`), then copy it server to server through a pipe so it never appears in a terminal or log:

```sh
ssh <primary> sudo cat /etc/nsd/transfer.key | ssh <secondary> "sudo sh -c 'umask 077 && cat >/etc/nsd/transfer.key'"
```

The [scripts](../scripts/nameserver/) do all of this. `secondary.sh <primary-alias> <secondary-alias>` runs on the admin machine, keeps a backup of the primary's `nsd.conf`, checks every config with `nsd-checkconf`, and restarts NSD only when the configuration changed. They install NSD on the host. When NSD runs as a Dokku app, apply the same configuration to the app's mounted `/etc/nsd`.

## Verify

The secondary must serve the same SOA serial as the primary for every zone. `secondary-host.sh` waits up to a minute per zone and fails otherwise:

```sh
dig +short +norecurse @<address> <zone> SOA | awk '{ print $3 }'
```

## Publish it

- Add an `NS` record for the second nameserver to every zone, and bump the serial.
- When the nameserver lives inside its own zone (`ns2.<zone>`), add its glue record at the registrar. Without glue, resolvers cannot find it.
- Open port 53 for TCP and UDP on the secondary. Transfers use TCP.

## ACME DNS-01

A DNS-01 hook that writes the TXT record on the primary must wait until every nameserver serves it. The CA may ask either one, and a lagging secondary fails the challenge:

```sh
for ns in $(dig +short NS <zone>); do
    until dig +short +norecurse "@${ns}" TXT "_acme-challenge.<name>" | grep -qF "<value>"; do sleep 2; done
done
```

Give the loop a deadline so a broken transfer fails the hook instead of hanging it.
