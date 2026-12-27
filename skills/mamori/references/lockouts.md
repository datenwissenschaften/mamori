# Lockouts

Every lockout in a small fleet has a cheap prevention and an expensive recovery. Prepare the recovery before you need it.

## Prevent

- **Allowlist the admin network first.** Add it to fail2ban and CrowdSec before enabling either. See [fleet allowlists](fleet-allowlists.md).
- **Offer one key.** An SSH client with several keys in its agent tries each one, and every rejected key counts as a failure. Set `IdentitiesOnly yes` and one `IdentityFile` per host in `~/.ssh/config`.
- **Remember the NAT.** A ban on a home address blocks every machine behind the same router, including the laptop you would recover from. Many home connections share one address with strangers (CGNAT), so their noise can get it banned too: keep a way in over WireGuard, through a peer that allows TCP forwarding (`ssh -J <peer> <user>@<wireguard-address>`, with `-o HostKeyAlias=<server-address>` when `known_hosts` has the server under its public address).
- **Mind sshd's own penalties.** OpenSSH 9.8 and later delay an address after failed or unauthenticated connections (`PerSourcePenalties`), independent of fail2ban and CrowdSec. `harden.sh` exempts the trusted addresses in `00-mamori-penalty-exempt.conf`; check with `sshd -T | grep persourcepenalty`.
- **Change sshd through a drop-in that sorts first.** sshd keeps the first value it reads for most options, and Ubuntu includes `/etc/ssh/sshd_config.d/*.conf` in name order. cloud-init's `50-cloud-init.conf` may set `PasswordAuthentication yes`, and a `PermitRootLogin` in an earlier file beats a `no` in a later one, so Mamori's `00-mamori.conf` sorts first. Check the effective values with `sshd -T | grep -iE 'passwordauthentication|permitrootlogin|allowusers'`, and keep your own user in any `AllowUsers`.
- **Test before you leave.** Run `sshd -t`, reload sshd, and open a second login in a new terminal before closing the first session.

## Recover

From a peer that is allowlisted, jump to the banned server and lift the ban in both tools:

```sh
ssh -J <peer-alias> <server-alias>
sudo fail2ban-client set sshd unbanip <address>
sudo cscli decisions delete --ip <address>
```

Without a reachable peer, use the provider's web console. Then find out what produced the failures before allowing the address again.
