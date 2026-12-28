# Lockouts

Every lockout in a small fleet has a cheap prevention and an expensive recovery. Prepare the recovery before you need it.

## Prevent

- **Allowlist the admin network first.** Add it to fail2ban and CrowdSec before enabling either. See [fleet allowlists](fleet-allowlists.md).
- **Offer one key.** An SSH client with several keys in its agent tries each one, and every rejected key counts as a failure. Set `IdentitiesOnly yes` and one `IdentityFile` per host in `~/.ssh/config`.
- **Remember the NAT.** A ban on a home address blocks every machine behind the same router, including the laptop you would recover from. Many home connections share one address with strangers (CGNAT), so their noise can get it banned too: keep a way in over WireGuard, through a peer that allows TCP forwarding (`ssh -J <peer> <user>@<wireguard-address>`, with `-o HostKeyAlias=<server-address>` when `known_hosts` has the server under its public address).
- **Mind sshd's own penalties.** OpenSSH 9.8 and later delay an address after failed or unauthenticated connections (`PerSourcePenalties`), independent of fail2ban and CrowdSec. `harden.sh` exempts the trusted addresses in `00-mamori-penalty-exempt.conf`; check with `sshd -T | grep persourcepenalty`.
- **Change sshd through a drop-in that sorts first.** sshd keeps the first value it reads for most options, and Ubuntu includes `/etc/ssh/sshd_config.d/*.conf` in name order. cloud-init's `50-cloud-init.conf` may set `PasswordAuthentication yes`, and a `PermitRootLogin` in an earlier file beats a `no` in a later one, so Mamori's `00-mamori.conf` sorts first. Check the effective values with `sshd -T | grep -iE 'passwordauthentication|permitrootlogin|allowusers'`, and keep your own user in any `AllowUsers`.
- **Close public SSH last, and only from a trusted network.** `--ssh-from=trusted` leaves SSH to the trusted addresses only; `--ssh-only-from=<wireguard-network>[,<bridge-network>]` leaves it to the networks listed, so a peer trusted by its public address no longer reaches SSH that way. Keep that public address trusted: a ban on it would also drop the peer's WireGuard handshakes. Before either, find everything that still logs in from elsewhere: `journalctl -u ssh | grep Accepted` by source address, CI runners that deploy over SSH, scripts and ssh configurations on a peer that name the other server's public address (move them to its WireGuard address first), backups and certificate pulls from a home address, and containers that ssh into their own host (they come from the Docker bridge, which needs `--ssh-from=<bridge network>`). Keep two sessions open, one over WireGuard and one through a jump host, and make sure the provider's console has a user with a password (`passwd -S <user>` shows `P`, not `L`) and that you have logged in there once. Without WireGuard the console is then the only way in; the rollback is a run without the option, or `ufw allow 22/tcp` from the console. `harden.sh` refuses when no open SSH session comes from an allowed address, and fails when a rule it did not write (`OpenSSH`, `22/tcp` from anywhere) keeps SSH public; check `ufw status numbered` before deleting such a rule, since the numbers shift after every delete.
- **Test before you leave.** Run `sshd -t`, reload sshd, and open a second login in a new terminal before closing the first session.

## Recover

From a peer that is allowlisted, jump to the banned server and lift the ban in both tools:

```sh
ssh -J <peer-alias> <server-alias>
sudo fail2ban-client set sshd unbanip <address>
sudo cscli decisions delete --ip <address>
```

Without a reachable peer, use the provider's web console. Then find out what produced the failures before allowing the address again.
