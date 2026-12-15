# Monitoring

A server you cannot see failing is not hardened. Every server reports its load to a hub, and something outside it notices when it goes quiet.

## Run the agent on the host

The [Beszel](https://beszel.dev) agent reports CPU, memory, disks, network and containers. Install it on the host as a systemd service, not as a container: it belongs to the base layer that must keep reporting when Docker or Dokku is what broke.

- Register the server in the hub first (Add system) and take its token. Move the token and the hub's public key through a pipe, never through chat or shell history. See [secrets](secrets.md).
- Run the official `install-agent.sh` with every value as an argument, `-k <hub-public-key> -t <token> -url <hub-url> --auto-update true`, so it never prompts and a re-run reconfigures the same service.
- The installer adds the agent's user to the `docker` group to read container stats. That group is root on the host. Accept it knowingly, or remove the user from the group and lose the container stats.

## Dial out, open nothing

- The agent connects out to the hub over a WebSocket with its token. The hub never has to reach the agent, so keep the agent's port closed in UFW.
- Keep the hub private, on the admin network or WireGuard, and give each agent the hub's private address.
- A server outside that network cannot report. Join it to WireGuard instead of publishing the hub or opening the agent's port to the internet.

## Prove each server reports

- On the server: `systemctl is-active beszel-agent beszel-agent-update.timer`, and `journalctl -u beszel-agent` shows `WebSocket connected`.
- In the hub: the system is up with fresh data. Fix or remove systems that stay down because a server moved, was renamed or is retired, so a real outage stands out.
- A server that is off most of the time keeps its system in the hub. Install its agent the next time it runs.

## Check every server from outside

- Give every server an uptime check that runs somewhere else. A watcher cannot report its own outage, so the server that runs the uptime checker needs a check from another one.
- When the checker cannot reach a server, for example one behind a home router, the server calls a push monitor from a cron job every minute instead. Keep the push URL in a root-only file and pass it as `curl --config <file>`, so it stays out of the crontab and the process list.
- A server that resolves through its own DNS proves with every push that reaches the checker that its DNS answers.
