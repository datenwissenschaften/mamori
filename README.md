# Mamori (守り)

![A robot hangs an omamori charm on a row of server racks inside a glowing shield, behind a torii gate and a castle wall under the full moon](https://raw.githubusercontent.com/datenwissenschaften/mamori/main/assets/banner.webp)

**Guard the Fleet. Never Lock Yourself Out.**

Mamori gives AI agents the hardening lessons that generic guides miss when a few Dokku servers deploy to, back up and sync secrets with each other. Allow the fleet before anything can ban it, close the doors Docker opens around the firewall, and keep a way back in.

Generic SSH, UFW and CIS hardening is covered by other skills, and CrowdSec itself by the official [CrowdSec skill](https://github.com/crowdsecurity/crowdsec-skill). Mamori assumes that baseline in one checklist and adds the rest.

**9 lessons · 7 references · 6 example scripts**

[Install](#installation) · [Read the skill](skills/mamori/SKILL.md) · [Example scripts](skills/mamori/scripts)

## What it covers

- **Fleet allowlists.** Every server that ssh-es into another, and the admin's home network, sits in fail2ban `ignoreip` and a CrowdSec parser whitelist on every server. Addresses come from `ssh -G` at run time, and each peer is proven unbannable.
- **Docker routes around the firewall.** The CrowdSec bouncer must hook `forward`, or banned addresses still reach published container ports. UFW alone does not protect them.
- **The Ubuntu Pro trap.** Ubuntu Pro's CrowdSec 1.4 outranks the current release until you pin the CrowdSec repository.
- **Rust coreutils on Ubuntu 26.04.** `install /dev/stdin` with a here-string fails. Write with a redirect.
- **Lockouts.** Multi-key clients, home NAT, sshd drop-in order, and recovery through a jump host.
- **A second nameserver.** NSD zone transfers with TSIG, registrar glue, and ACME hooks that wait for both servers.
- **Secrets in a vault.** Agents get a short-lived vault session, and secrets move through pipes.
- **Dokku runs every service.** Only the protection, network and monitoring base layer stays on the host.
- **Every server is watched.** The Beszel agent runs on the host and dials a private hub, and every server has an uptime check from outside, a push heartbeat when it sits behind a router.

## Try it

Give your agent a real fleet problem.

> Our deploys from the build server to the web server started failing with connection refused. Find out why and make sure it cannot happen again on any of our three servers.

Mamori has the agent check both fail2ban and CrowdSec for a ban of the peer, lift it through an allowlisted jump host, and allow every peer in both tools on every server, with a check per peer that proves it.

## Used by RetroSpeedLab

[RetroSpeedLab](https://www.retrospeedlab.com) is a game studio run by AI agents. It runs three Dokku servers that deploy to, back up and sync secrets with each other. Mamori is what its agents learned hardening them, taken out of its [suite](https://github.com/datenwissenschaften/retro-speedlab-suite). Its sibling [Kanso](https://github.com/datenwissenschaften/kanso) holds the engineering guidance.

## Installation

### Claude Code plugin

Run these in Claude Code. Append `--scope project` to the install command for project scope.

```text
/plugin marketplace add datenwissenschaften/mamori
/plugin install mamori@mamori
```

### Codex plugin

```sh
codex plugin marketplace add datenwissenschaften/mamori
codex plugin add mamori@mamori
```

### GitHub Copilot CLI plugin

```sh
copilot plugin marketplace add datenwissenschaften/mamori
copilot plugin install mamori@mamori
```

Start a fresh session. The agent loads Mamori when a task touches server hardening. Unlike Kanso, it ships no hooks, because it only matters for that work.

### Other agents and plain skill folders

Run the [Skills CLI](https://skills.sh/) from your project directory. Add `--global` to install for your user instead.

```sh
npx --yes skills@1.9.1 add datenwissenschaften/mamori --skill mamori
```

For a manual install, copy [`skills/mamori`](skills/mamori) into your agent's skills directory.

| Agent                   | Personal skills directory | Repository skills directory |
| ----------------------- | ------------------------- | --------------------------- |
| Codex, Cursor, OpenCode | `~/.agents/skills/`       | `.agents/skills/`           |
| Claude Code             | `~/.claude/skills/`       | `.claude/skills/`           |
| GitHub Copilot          | `~/.agents/skills/`       | `.agents/skills/`           |
| Gemini CLI              | `~/.gemini/skills/`       | `.gemini/skills/`           |

For example, a Claude Code repository should contain `.claude/skills/mamori/SKILL.md`. On Windows, `~` is your Windows home directory. In WSL, use the Linux home directory if the agent runs there.

### Update or remove

Use the agent's plugin manager to update or uninstall a plugin. For a manual install, review local changes before replacing the `mamori` folder, and remove the folder to uninstall.

[Contribute](CONTRIBUTING.md) · [Changelog](CHANGELOG.md) · [Security](SECURITY.md) · [MIT license](LICENSE)
