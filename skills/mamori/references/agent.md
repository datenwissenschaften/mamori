# Agent

The Mamori agent runs on a stack host as `mamori-agent.service`. Everything that runs on a schedule, holds state or decides goes through it: scans now, updates from 2.7.0, collectors from 2.8.0. Installers stay shell scripts; the agent drives the host behind one API.

## API

HTTP on `/run/mamori/agent.sock`, a socket only root can open. Timers, the admin and the skill use the same calls:

```bash
sudo curl --silent --unix-socket /run/mamori/agent.sock http://agent/v1/status
sudo curl --silent --unix-socket /run/mamori/agent.sock http://agent/v1/runs?limit=10
sudo curl --fail --silent --unix-socket /run/mamori/agent.sock -X POST 'http://agent/v1/jobs/trivy?wait=true'
```

- `GET /v1/health`, `GET /v1/status` (mount, lock, running and paused jobs, each job's last run), `GET /v1/runs`.
- `POST /v1/jobs/<job>` starts a job in the background (202); with `?wait=true` it answers at the run's end: 200 ok, 500 failed, 409 refused because the maintenance lock or the same job is busy, 503 refused because the stack root is not mounted, 404 for an unknown job.
- A timer starts `mamori-job@<job>.service`, whose `curl --fail` makes the unit fail with the run, so the status report counts failed runs under `timers_failed`.
- Every run, refused ones too, lands in `/var/lib/mamori/agent/runs.jsonl`.

## Rules every job keeps

- **Mounted volume.** A job runs only while `stack_root` is a mounted file system; otherwise it is refused before it writes anything.
- **Maintenance lock.** A scan holds the lock shared for its whole run and is refused while an update or a reboot holds it exclusively.
- **One at a time.** The same job never runs twice at once.
- **Pause hooks.** A job that needs memory or quiet pauses workloads first: `ready` must exit 0 within `max_wait_minutes` before `stop` runs, and `start` runs after the job, also when it failed. A marker is written before `stop` and removed after `start` succeeded, so a run killed in between is resumed by the next agent start or the unit's `ExecStopPost`.

## Scan jobs

Each writes `<stack_root>/reports/<category>/<YYYY-MM-DD>/summary.md` and `<category>.json` with severity counts, the layout the evidence collectors read. `agent.sh` enables the timer of every job `agent.yaml` configures and disables the others.

| Job         | Timer                            | What it does                                                                                                                                                                                                                                                                                                          |
| ----------- | -------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `trivy`     | Sundays 05:00                    | Every local image, saved to the Trivy stack's `scan/` folder and scanned with `--input`, so the scanner never gets the Docker socket. Vulnerabilities only: the secret scanner would copy secrets into the report. A failed image fails the run; the others are still reported.                                       |
| `netscan`   | Sundays 02:00                    | `nmap -sV --script vulners` over `targets_file` (addresses, networks or host names, one per line), then nuclei from a pinned image on the open TCP ports nmap found, at `nuclei_rate` requests per second. `peers` run commands on other machines that print nmap XML of the public ports (a forced-command ssh key). |
| `greenbone` | first Sunday of the month, 03:00 | Only with more than `memory_gate_gb` available: pauses its hooks, starts the stack, sets the admin password from `/etc/mamori/secrets/greenbone-admin` on stdin, waits for the feeds, runs Full and fast on `targets_file` for at most `max_hours`, exports the report and stops the stack with a 300 s grace.        |

Greenbone's watchdog stops the stack when available memory falls below `watchdog_gb`, and the run fails naming it. nuclei and Trivy stay pinned until a Mamori release moves them; nmap updates with the distribution. Change a timer's time in a drop-in, `systemctl edit mamori-trivy.timer`.

## Configuration

`/etc/mamori/agent.yaml`, owned by root with mode 600, or the agent refuses to start. Unknown keys and missing values stop the start too. Start from [agent.example.yaml](../agent/agent.example.yaml). Secrets never go in it: they are root-only files under `/etc/mamori/secrets/`, written through a pipe from the vault.

The sandbox is `ProtectSystem=full`, `PrivateTmp` and `NoNewPrivileges`, like the status report: pause hooks drive Dokku, whose files live under `/home` and `/var/lib`.
