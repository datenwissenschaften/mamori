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

## Report the baseline

`harden.sh` installs `status.sh` with `mamori-status.timer`, 5 minutes after boot and every 6 hours. Each run writes `/var/lib/mamori/status.json`: the OS, kernel and last boot, pending and security updates, a pending reboot (a newer NVIDIA driver built but not loaded counts too), the held packages, whether unattended upgrades, UFW (with its rule count), fail2ban (with its bans), CrowdSec and its bouncer run, whether sshd refuses passwords, the reboot time or the machine's own reboot timer, and how many timers' last run failed or was skipped. A run that its service's `ExecCondition` skipped (`Result=exec-condition`) counts as skipped, never as failed. It only reads, so a missing tool shows as inactive instead of failing the run.

- Nothing leaves the machine until `/etc/mamori/report.env` exists. It belongs to root with mode 600 and sets `MAMORI_REPORT_URL` and `MAMORI_REPORT_TOKEN`; any other owner or mode stops the push.
- Set it up with `setup.sh`, the token on stdin: `<vault command> | MAMORI_REPORT_URL=https://evidence.example.com/api/evidence setup.sh <alias> ...`. The token never reaches an argument list, on the admin machine or on the server, where curl takes the header from a file descriptor.
- The report goes as `POST {"category", "date", "counts", "summary"}` with `Authorization: Bearer <token>`: every number and flag as a count, the whole report as a JSON block in the Markdown summary. An API that keeps one row per category and day would keep only one machine, so the category is `mamori-status-<host>`, or `mamori-status-<name>` when `report.env` sets `MAMORI_REPORT_NAME`. `setup.sh` writes the ssh alias there, since a provider's host names are long and the API cuts categories at 32 characters.
- The API's side is the [evidence API contract v1](https://github.com/datenwissenschaften/mamori/blob/main/docs/evidence-api.md), with a JSON schema and conformance fixtures a receiver can test against.
- Plain `http` only to a private address such as a WireGuard network, which encrypts it. Anything else, a host name too, needs `https`.
- A post that times out, is refused or gets a 5xx is retried 3 times, 20 seconds apart, and a failed run starts again after 5 minutes, at most 3 times an hour. A retried post is harmless when the API keeps one row per category and day.
- Prove it: `systemctl start mamori-status.service` succeeds, `/var/lib/mamori/status.json` is fresh, and the API lists the machine's category.

## Check every server from outside

- Give every server an uptime check that runs somewhere else. A watcher cannot report its own outage, so the server that runs the uptime checker needs a check from another one.
- When the checker cannot reach a server, for example one behind a home router, the server calls a push monitor from a cron job every minute instead. Keep the push URL in a root-only file and pass it as `curl --config <file>`, so it stays out of the crontab and the process list.
- A server that resolves through its own DNS proves with every push that reaches the checker that its DNS answers.
