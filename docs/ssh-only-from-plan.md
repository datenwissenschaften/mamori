# SSH only over WireGuard: implementation plan

`--ssh-from` (2.5.0) closes SSH to the internet, but every trusted address keeps it, because its rule opens every port. A peer server is trusted by its public address, so it never gets banned and its WireGuard handshakes always pass. That same rule lets it reach SSH over the internet, and the deploys, backups and secrets syncs that ssh from one server to the other keep using the public address. SSH is then reachable only over WireGuard in name. A minor release: a new option, off by default, and every run without it behaves as before.

## Scope

- **`--ssh-only-from=<networks>`.** `harden.sh --ssh-only-from=<network,...> <reboot-time> <open-ports|none> <trusted>...` lets SSH in only from the listed networks, for example the WireGuard network and the Docker bridge. Each network gets the SSH-only rule `--ssh-from` writes (`allow from <network> to any port 22 proto tcp`). A trusted address outside every listed network keeps its rule for every port and stays in the CrowdSec, fail2ban and sshd penalty allowlists, and loses SSH through a rule that sorts before its own: `prepend deny from <address> to any port 22 proto tcp`.
- **One option or the other.** `--ssh-only-from` takes networks, never `trusted`, and replaces `--ssh-from` in the same place, the first argument.
- **The lockout check counts only the listed networks.** A session from a trusted peer outside them would be cut off, so the run stops before any change, as with `--ssh-from`.
- **Rollback is a run without it.** Like every option it is part of the run: the next run without it deletes the deny rules after adding its own (`ufw delete deny from <address> to any port 22 proto tcp`), so the trusted addresses get SSH back, and a run without any SSH option opens SSH to everyone again.
- **`setup.sh` passes it on**, like `--ssh-from`.

Experiment: none, an operator tool without users to measure.

## Deliberately left out

- **`ListenAddress` on the WireGuard address.** sshd would fail to start whenever the tunnel is not up at boot, and nothing would be left but the console. The firewall closes the same door and keeps sshd on every address.
- **sshd `Match Address` or `AllowUsers user@network`.** A second place to keep in step with the firewall, and the same lockout when WireGuard is down.
- **Auditing who still logs in over the internet.** One `journalctl`/`auth.log` line per server (see [lockouts](../skills/mamori/references/lockouts.md)); a parser in `harden.sh` would guess wrong on log formats.
- **Retargeting the clients.** Deploy scripts and ssh configurations that name a peer's public address are the admin's, not Mamori's; the lockouts reference says to move them first.

## Decisions and conflicts

- The deny rule is prepended because UFW keeps the first matching rule and the trusted address's `allow from <address>` already exists. `ufw prepend` needs UFW 0.36 (Debian 11, Ubuntu 20.04).
- A trusted network inside a listed network needs no deny rule. IPv4 and IPv6 entries are compared only with networks of their own family.
- The public peer addresses stay trusted on purpose: a CrowdSec ban on a peer's public address would also drop its WireGuard handshakes and take its only way to SSH with it.

## Acceptance

```gherkin
Feature: SSH only from the listed networks

  Scenario: A trusted address outside the networks loses only SSH
    When harden.sh runs with --ssh-only-from=198.51.100.0/24 and trusts 198.51.100.0/24 and 203.0.113.10
    Then the firewall allows 198.51.100.0/24 to port 22/tcp
    And it prepends a deny for 203.0.113.10 to port 22/tcp
    And 203.0.113.10 keeps its rule for every port and stays in the CrowdSec and fail2ban allowlists
    And no rule allows 22/tcp from anywhere

  Scenario: A trusted address inside a listed network keeps SSH
    When harden.sh runs with --ssh-only-from=203.0.113.0/24 and trusts 203.0.113.10
    Then no deny rule is written for 203.0.113.10

  Scenario: A session from a trusted peer outside the networks stops the run
    Given the only SSH connection comes from 203.0.113.10
    When harden.sh runs with --ssh-only-from=198.51.100.0/24
    Then the run fails before the firewall changes

  Scenario: A run without the option rolls it back
    Given a run with --ssh-only-from=198.51.100.0/24
    When harden.sh runs without an SSH option
    Then the deny rules are deleted and 22/tcp is allowed from anywhere again

  Scenario: Bad values are rejected before anything changes
    When harden.sh runs with --ssh-only-from=trusted
    Then the run fails and the firewall is not touched

  Scenario: setup.sh passes the option on
    When setup.sh runs with --ssh-only-from=10.0.0.0/24
    Then harden.sh gets --ssh-only-from=10.0.0.0/24
```

## Verification

`node --test tests/*.test.mjs` in WSL, shellcheck and prettier as in the quality workflow, gitleaks before the push. On a server before the rollout, with two sessions open over WireGuard: move every client that names a peer's public address to its WireGuard address and prove each with one harmless command, check the console login, `ufw --dry-run prepend deny from <peer> to any port 22 proto tcp`, then run `setup.sh --ssh-only-from=...`. Afterwards a fresh login over WireGuard works and SSH to the public address from the peer times out.
