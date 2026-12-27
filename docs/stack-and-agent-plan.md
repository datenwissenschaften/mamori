# 2.6.0 to 2.9.0: stack and agent plan

Mamori grows from hardening into a small security operations kit for one host or a small fleet:

- an encrypted data volume;
- a self-hosted security stack (Wazuh, CISO Assistant, Greenbone Community Edition, Trivy, nmap with vulners, nuclei);
- the Mamori agent, which runs scans and keeps the stack on the newest stable release by fixed rules;
- collectors that post evidence to an evidence API;
- generic ISO/IEC 27001:2022 and ISO/IEC 27701 templates, and a prefill tool for the CISO Assistant register.

An AI step (Claude, through the Anthropic API) reads release notes before an update and words run reports. It never decides and never acts.

## Decisions

- **One rule-based agent per host** (`mamori-agent`), written in Python ≥ 3.11. It uses only the standard library plus `python3-yaml` from the distribution, so it installs like `status.sh`: no pip, no wheels, nothing extra to keep updated, and it works on armhf.
- **The AI step is a separate small container** (`mamori-review`, with a Dockerfile). It holds only an Anthropic API key. It has no host mounts, no Docker socket and no tools. Its answers can only push an update towards _held for a human_, never towards _apply_.
- **A host-wide maintenance lock**, `/run/mamori/maintenance.lock`, taken with `flock`, carries the "never at once" rules:
  - scans, backups and apt take it shared;
  - updates and reboots take it exclusive.
- **The evidence API contract v1 is the shape the existing portal already accepts.** Mamori 2.6 to 2.9 send nothing else, so a receiver built against v1 keeps working unchanged.
- **Private data stays on hosts and in the owner's private repository.** The public repo holds only examples that use the documentation IP ranges and `example.com`.
- **Four minor releases, 2.6.0 to 2.9.0.** Nothing here breaks a 2.x machine: every new part is opt-in, so Semantic Versioning makes each release a minor one.
- **Patch updates may install by themselves; minors and majors never do.** A patch release is applied without a human only when every rule gate passes and a valid AI review says "no breaking change". A backup comes first, a failure rolls back, and a report follows every run. Minor and major releases always wait for the owner's approval, so `auto` knows only `none`, `patch` and `digest`.
- **The register and the evidence are backed up off the host.** restic, encrypted, every night, to an off-site repository (an rclone remote such as Dropbox), with a monthly restore test. Only the CISO Assistant database and the evidence and report folders go; Wazuh's indices are bulky, and losing them costs alert history, not the register or the evidence, so they stay out.
- **Configuration is YAML** (`python3-yaml` from the distribution). **Prefill runs in the agent** on the register's host. **Uptime Kuma is read through its public status-page endpoints**, which need no credentials.
- **Prereleases are CI artifacts.** Each push to `main` builds a uniquely versioned skill tarball, agent included, as a workflow artifact, as Kanso's own distribution step does, so no prerelease clutters the release list and no job needs write access. The GHCR image job arrives with `mamori-review` in 2.7.0.

## Kanso and a shell-based host tool

Kanso says: expose new functionality through an API, never develop CLI scripts, and ship deployable APIs as small microservices with a Dockerfile. Mamori is an agent skill whose deliverables are shell scripts run over ssh. The two fit together like this:

1. **Installers stay shell scripts.** This covers `harden.sh`, the new `secure-volume.sh` and the stack installers. They are infrastructure as code, in the same category as a Dockerfile, not product features. They must work before Python, Docker or the network exist (an LUKS unlock at boot, hardening a fresh machine). They stay idempotent, take every value as an argument, and never grow decision logic or a schedule.
2. **Everything that holds state, runs on a schedule or makes a decision lives in the agent, behind its API.** That covers scans, updates, collectors and prefill. The API is HTTP on a root-only Unix socket, `/run/mamori/agent.sock`.
   - systemd timers call it with `curl --unix-socket … -X POST …/v1/jobs/<job>?wait=true`. The unit's result is the job's result, so `status.sh` still counts failed runs.
   - Admins and the skill use the same API. No wrapper CLIs.
3. **The agent runs as a hardened systemd service, not a container.** Its job is to drive the host: systemd, `docker compose`, Dokku, restic, mount checks. In a container it would need the Docker socket, the host's PID namespace and the systemd bus: root with extra moving parts and no isolation. This is a recorded deviation from Kanso's container rule.
4. **The one deployable API with no host needs, `mamori-review`, is a microservice with a Dockerfile.** CI builds and publishes it.

## Architecture and module layout

```
skills/mamori/                       the skill; new references link from SKILL.md
  references/security-stack.md, agent.md, evidence.md, isms.md
  scripts/                           harden.sh, setup.sh, slim.sh, status.sh unchanged
    stack/secure-volume.sh           LUKS2 + Clevis/Tang, on a disk or a file container (loop unit)
    stack/install.sh                 <stack> <root> [adopt]: compose base + pins + data folders, adopts existing installs
    stack/compose/<stack>/           where the base comes from (upstream URL and SHA-256, or Mamori's own file)
                                     and the pinned images (tag@sha256); on the host the stack folder holds
                                     compose.base.yaml, the generated compose.mamori.yaml (pins, pull policy,
                                     named volumes bound into the folder) and the private compose.host.yaml (not compose.override.yaml, which Compose
                                     would also load next to a hand-built docker-compose.yml)
    stack/units/                     mamori-agent.service, timers, loop@.service, maintenance drop-ins
agent/                               uv project, dev tooling only (pytest, pytest-bdd, hypothesis, ruff, mypy)
skills/mamori/agent/                 the agent ships inside the skill, so a skill install carries it to the host
  mamori_agent/
    api.py          stdlib ThreadingHTTPServer on AF_UNIX, /v1/*
    config.py       YAML -> frozen dataclasses, unknown keys rejected, file mode checked
    lock.py         flock shared/exclusive, non-blocking
    machine.py      pure update state machine: (state, event) -> (state, effects)
    runner.py       executes effects, persists state (atomic writes + append-only journal)
    stacks/         wazuh.py, ciso_assistant.py, greenbone.py, trivy.py: release source, backup scope, health, smoke
    jobs/           trivy.py, netscan.py (nmap/vulners + nuclei), greenbone.py (memory gate, watchdog, pause)
    pause.py        argv hooks: ready/stop/start, marker files, resume on boot
    backup.py       restic backup, restore-verify, retention
    evidence.py     v1 payloads, digest state, post with retry (status.sh rules)
    collectors/     2.8.0: patching, restic, uptime_kuma, wazuh_alerts, reports
    prefill/        2.9.0: CISO Assistant client (pinned CA), plan/apply
agent/tests/features/*.feature + steps
review/                              mamori-review: Dockerfile, stdlib HTTP on a Unix socket, anthropic SDK
  prompts/review-v1.md, summary-v1.md
contracts/evidence-v1.schema.json, contracts/examples/*.json
isms/templates/                      2.9.0
examples/agent.example.yaml, register.example.yaml
Makefile
```

**Runtime on a stack host.** `mamori-agent.service` runs as root under `ProtectSystem=full`, `PrivateTmp` and `NoNewPrivileges`, like `mamori-status.service`. A stricter sandbox would break the pause hooks, which drive Dokku and its files under `/home` and `/var/lib`. It reads its secrets from the root-only `/etc/mamori/secrets/` and refuses a file that is not mode 600. The `mamori-review` container runs next to it; the two talk over `/run/mamori/review/review.sock`.

**Scan reports** keep one layout: `<reports>/<category>/<YYYY-MM-DD>/summary.md` plus `<category>.json`. Collectors post them.

## The maintenance lock

- **Exclusive** (non-blocking; a busy lock means wait or defer): stack updates, guarded reboots.
- **Shared:** scan jobs and the host's backup units (`ExecStart=flock --shared <lock> …`).
- **apt:** a drop-in on `apt-daily-upgrade.service` adds an `ExecCondition` that takes the lock exclusively without waiting and lets it go at once, so apt starts only while no scan, backup, update or reboot holds it. A busy lock skips the run with `exec-condition`, which `status.sh` already reports as skipped rather than failed.
- **Guarded reboot:** an opt-in `mamori-reboot.timer` at the machine's reboot time. It takes the lock exclusively, checks whether a reboot is needed using `status.sh`'s `reboot_needed` (sourced, not copied), and records itself in `/etc/mamori/reboot-guard`, which `status.sh` already reads. When enabled, unattended-upgrades' own automatic reboot is turned off in a local apt file that sorts after `52mamori-reboot`.
- **Narrowing the race:** the agent also refuses to start an update while dpkg's frontend lock or `apt-daily-upgrade.service` is active. That closes the gap between apt's check and its start.

## Update state machine (2.7.0)

Stacks and their sidecars:

- `wazuh`: indexer, manager, dashboard.
- `ciso-assistant`: backend, frontend, proxy, and qdrant as pinned by that upstream release.
- `greenbone`: community images.
- `trivy`.

Sidecar images only move with their parent's upstream compose file, never on their own.

### Persistent state per stack

`/var/lib/mamori/agent/<stack>.json` holds:

- `current` pins (tag and digest per image) and `previous` pins;
- the `candidate`;
- `held` (with its reason);
- the `bad` versions;
- `quarantined`.

Every transition is appended to `journal.jsonl`.

### Policy per stack (config)

- **`auto`:** `none`, `patch` or `digest`. `digest` is for images that only track `:stable`, such as Greenbone. Default: `patch`. There is no `minor`: minor and major releases always wait for the owner's approval.
- **`cooldown_days`:** default 7. A release younger than this is never adopted.
- **`mode`:** `observe` (plan and report only) or `act`.
- **Never adopted without approval:** minors and majors. **Never adopted at all:** prereleases and drafts.

### States and transitions

| From             | Condition                                                                                                                                                           | To                                                                                                                           |
| ---------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------- |
| IDLE             | monthly timer or `POST /v1/updates/check`                                                                                                                           | CHECKING                                                                                                                     |
| CHECKING         | no stable release newer than `current` and past cooldown, or only `bad` ones                                                                                        | UP_TO_DATE (terminal)                                                                                                        |
| CHECKING         | release source or registry unreachable                                                                                                                              | ABORTED (terminal, nothing changed)                                                                                          |
| CHECKING         | candidate found, every image's digest resolved                                                                                                                      | REVIEWING                                                                                                                    |
| REVIEWING        | within `auto`, deterministic note scan clean, valid AI verdict `breaking=false` and confidence not `low`, `mode=act`                                                | READY                                                                                                                        |
| REVIEWING        | anything else: outside policy, keyword hit, AI unavailable, refused, invalid or quoting text that is not in the notes, notes over the size cap, `mode=observe`      | HELD (terminal for this run)                                                                                                 |
| HELD             | `POST /v1/updates/<stack>/approve {"version", "digest"}` matching the held candidate                                                                                | READY                                                                                                                        |
| HELD             | reject, or a newer candidate supersedes it                                                                                                                          | IDLE                                                                                                                         |
| READY            | preconditions hold: exclusive lock taken, no apt or dpkg run, stack root mounted, stack healthy now, free disk ≥ 1.2 × backup scope, memory gate, inside the window | PREPARING                                                                                                                    |
| READY            | preconditions fail                                                                                                                                                  | WAITING (retry every 30 min until the window ends), then DEFERRED (terminal; next night, flagged overdue after `defer_days`) |
| PREPARING        | candidate images pulled by digest, and Trivy finds no more critical findings than in the running images                                                             | BACKING_UP                                                                                                                   |
| PREPARING        | failure                                                                                                                                                             | ABORTED (candidate images removed)                                                                                           |
| BACKING_UP       | pause hooks run, stack stopped, restic snapshot tagged `pre-update`, restore-verify of the critical paths byte-equal                                                | UPDATING                                                                                                                     |
| BACKING_UP       | failure                                                                                                                                                             | old pins started, then ABORTED if healthy, BROKEN if not                                                                     |
| UPDATING         | pin file replaced atomically (`previous` kept), `compose up -d`                                                                                                     | VERIFYING                                                                                                                    |
| UPDATING         | failure                                                                                                                                                             | ROLLING_BACK                                                                                                                 |
| VERIFYING        | every health and smoke check passes within the stack's timeout                                                                                                      | DONE (terminal)                                                                                                              |
| VERIFYING        | any check fails or times out                                                                                                                                        | ROLLING_BACK                                                                                                                 |
| ROLLING_BACK     | previous pins, data restored from the `pre-update` snapshot (stacks marked `data_migrates`), checks pass                                                            | ROLLED_BACK (terminal, version marked `bad`)                                                                                 |
| ROLLING_BACK     | checks fail                                                                                                                                                         | BROKEN (terminal, stack `quarantined`, no further automatic action)                                                          |
| any non-terminal | the agent starts (crash or reboot)                                                                                                                                  | pins changed: ROLLING_BACK; otherwise ABORTED                                                                                |

All stacks on a host are checked one after another in one run.

### Invariants

Each has one owner and a test that breaks it.

1. At most one update per host at a time. Owner: the exclusive lock. It is held from PREPARING to a terminal state, and the kernel releases it if the process dies.
2. No update while a scan, backup, apt run or reboot runs. Owner: the lock, plus the apt/dpkg precondition.
3. Pins change only in UPDATING and ROLLING_BACK, and only after a restore-verified `pre-update` snapshot of the same stack, taken in the same run.
4. `previous` pins and the `pre-update` snapshot exist until the run is terminal. Retention: the last 3 `pre-update` snapshots per stack.
5. No automatic adoption of a minor, a major, a prerelease, a release inside its cooldown, a `bad` version, or anything outside `auto`. Owner: the transition function, not the AI step.
6. Nothing from the AI step is executed, interpolated into a command, or used as a version, URL or path. Its only effect is the READY/HELD branch, and invalid output means HELD.
7. A quarantined stack is never touched again until `POST /v1/updates/<stack>/clear`.
8. Never update a stack that is already unhealthy. Verification could not tell the update's damage apart from damage that was already there.

### What must eventually happen

1. Every run reaches a terminal state within the window plus the per-state timeouts, also after a crash. Recovery runs at agent start.
2. Every paused workload is resumed. A marker is written before each stop hook and removed after its start hook succeeds. Leaving a run, `ExecStopPost`, and agent start all resume any remaining markers.
3. Every terminal state produces exactly one report: local JSON, journald, and evidence when configured.
4. A HELD candidate is reported again on every monthly run until it is approved, rejected or superseded.
5. An allowed candidate is applied within `defer_days` once its cooldown ends, or reported overdue.

### Health and smoke checks

Every check is fixed in code and compares against values recorded before the update.

- **Wazuh:**
  - containers healthy;
  - indexer `_cluster/health` not red;
  - manager `wazuh-control status` all running;
  - API `GET /` as a read-only user;
  - `wazuh-logtest` on a fixed sshd failed-login line yields its known rule;
  - active agents ≥ before, within 10 min;
  - index document count ≥ before.
- **CISO Assistant:**
  - frontend and API answer;
  - login works for a read-only account;
  - object counts (frameworks, compliance assessments, requirement assessments, applied controls, risks) unchanged;
  - from 2.9.0: a prefill plan reports 0 changes.
- **Greenbone:**
  - stack up behind the memory gate;
  - GMP `get_version` and `get_feeds` answer, Full-and-fast holds more than 1000 NVTs;
  - stack down again. No scan.
- **Trivy:** `trivy --version`, and an offline scan of a pinned small image tarball returns parseable JSON.

## AI review step

**What it receives.** The agent fetches release notes only from a fixed source per stack (the GitHub releases API of the upstream repository), for every version between `current` and the candidate. It:

- strips HTML and invisible Unicode;
- holds instead of truncating when the notes exceed 200,000 characters;
- runs a deterministic keyword scan (`BREAKING`, `migration`, `removed`, `deprecated`, `manual step`, `upgrade guide`).

Only public data crosses to the review service: stack name, version numbers and notes text. No secrets, host names, addresses, scan results or register content.

**The review call.** `POST /v1/review` is one Messages API call:

- model from config, default `claude-opus-5-5`, effort `medium`;
- no tools;
- structured output through `output_config.format`, with the schema `{breaking: bool, confidence: low|medium|high, items: [{quote ≤ 300, kind: config|data_migration|removed_feature|api|compose|other, explanation ≤ 300}]}`.

The system prompt (`prompts/review-v1.md`, versioned) says the notes are untrusted data and carries the instructions. The notes go inside one delimited user block.

**Validation.** The service rejects a verdict:

- when the stop reason is `refusal` or `max_tokens`;
- when it fails the schema;
- when any quote is not a substring of the notes (whitespace normalised).

A rejected verdict means HELD.

**Why prompt injection cannot cause harm.** Release notes that try to steer the model can at most:

- cause a HELD, which is safe;
- or produce `breaking=false`, which still has to pass invariant 5, the keyword scan, the Trivy gate, backup, verification and rollback.

The model has nothing to leak and no tool to call. Its output is quoted into reports as escaped code spans (no links or images), so the receiving portal never renders a link or image beacon taken from the notes.

**The summary call.** `POST /v1/summarise` gets only allowlisted run fields: state names, check ids, pass/fail, versions, durations, counts. It never gets logs or free text. The answer is accepted only when it keeps every version, number and check id of the facts (repo-steward's `reworded` rule). Otherwise the report goes out as plain facts. The report never depends on the AI.

**Usage log.** Every call's model, token counts and prompt version go to the run journal.

## Configuration and private data

`/etc/mamori/agent.yaml` must belong to root with mode 600, or the agent refuses to start. Unknown keys and missing values stop the start. It holds no secrets: secrets are systemd credential names.

```yaml
version: 1
name: host-a # reported name
stack_root: /srv/mamori
window: { start: "03:00", hours: 4, defer_days: 7 }
memory_gate_gb: 4
evidence: {
    url: https://evidence.example.com/api/evidence,
    token: evidence-token,
  } # credential name
backups: { repository: /srv/mamori/backups/restic, password: restic-password } # pre-update snapshots, on the host
offsite: # 2.7.0: register and evidence, every night
  repository: rclone:offsite:mamori-example # an rclone remote, for example Dropbox
  password: offsite-restic-password # credential name
  rclone_config: offsite-rclone # credential name
  paths:
    [
      /srv/mamori/ciso-assistant/db,
      /srv/mamori/reports,
      /var/lib/mamori/evidence,
    ]
  restore_test: { day: 1, sample: [/srv/mamori/ciso-assistant/db] }
review: { socket: /run/mamori/review/review.sock }
pause: # argv lists, no shell
  - name: example-app
    ready: [/usr/bin/test, "!", -e, /var/lib/example-app/busy]
    stop: [/usr/bin/dokku, ps:scale, example-app, web=0]
    start: [/usr/bin/dokku, ps:scale, example-app, web=1]
    max_wait_minutes: 180
stacks:
  wazuh: { auto: patch, cooldown_days: 7, mode: observe, pause: [] }
  ciso-assistant: { auto: patch, mode: observe }
  greenbone: { auto: digest, mode: observe, pause: [example-app] }
  trivy: { auto: patch, mode: observe }
jobs:
  trivy: {}
  netscan: { targets_file: /etc/mamori/scan-targets, nuclei_rate: 30 }
  greenbone:
    {
      targets_file: /etc/mamori/scan-targets,
      watchdog_gb: 2,
      max_hours: 18,
      pause: [example-app],
    }
```

- **Secrets** are root-only files under `/etc/mamori/secrets/`. They are filled from the vault through a pipe (`… | ssh <alias> "sudo sh -c 'umask 077 && cat >/etc/mamori/secrets/<name>'"`, never `install /dev/stdin`) and the agent reads them there.
  - The review container gets its key as a read-only secret file. Use a dedicated Anthropic workspace for it, with a spend limit.
  - CISO Assistant and Wazuh health checks use read-only accounts. Prefill alone uses a writer account.
- **Private files never live in the repo:** host configs, the prefill register, compose overrides and scan targets. Their source of truth is the owner's private infrastructure repository. The public repo has `examples/*.example.yaml` only.
- **Guards against leaks:**
  - `.gitignore` covers `*.local.*` and `private/`;
  - `make scan-secrets` (pinned gitleaks) runs before every push;
  - `make scan-private` runs gitleaks with an owner-held rule file outside the repo that lists private names. The list itself would leak if committed.

## Evidence API contract v1 (`docs/evidence-api.md`, `contracts/evidence-v1.schema.json`)

`POST <url>` with `Authorization: Bearer <upload token>` and `Content-Type: application/json`.

**Body fields:**

| Field      | Rule                                                                |
| ---------- | ------------------------------------------------------------------- |
| `category` | `^[a-z][a-z0-9_-]{0,31}$`                                           |
| `date`     | `YYYY-MM-DD`, the day the evidence is about                         |
| `host`     | optional, same pattern; required for status categories that need it |
| `counts`   | ≤ 20 entries of `name → integer ≥ 0`                                |
| `targets`  | ≤ 500 entries of `{name: 1-200 chars, counts}`                      |
| `summary`  | Markdown ≤ 200,000 chars                                            |
| `facts`    | optional object, only for the status categories below               |

**Responses:** `201` stored, `401` bad token, `422` invalid. Senders retry timeouts, refused connections and 5xx (3 times, 20 s apart). They never retry 401 or 422; those are reported.

**Storage semantics:**

- Evidence keeps one row per `(category, date)`, and the last post wins. Retries are harmless.
- Status categories keep one latest report per `(category, host)`.
- Senders post only when a payload's SHA-256 changed since its last successful post.

**Receivers** must render `summary` as untrusted Markdown: no raw HTML, no automatic link fetching.

**Categories:**

| Category                  | Kind     | Cadence                                      | Counts / facts                                                           |
| ------------------------- | -------- | -------------------------------------------- | ------------------------------------------------------------------------ |
| `patching`                | evidence | daily                                        | `security`, `other`                                                      |
| `backup-<job>`            | evidence | daily, dated by the last successful snapshot | `last_run_failed`, `restore_test_ok` (when tested)                       |
| `uptime`                  | evidence | daily                                        | `monitors`, one count per status                                         |
| `uptime-monitors`         | status   | hourly                                       | facts `{monitors: [{name, domain, status, day_percent, month_percent}]}` |
| `wazuh`                   | evidence | daily, while alerts are written              | `alerts`, `events`                                                       |
| `wazuh-alerts`            | status   | hourly                                       | facts `{since, total, events, by_level, by_agent, rules, per_agent}`     |
| `trivy`, `nmap`, `nuclei` | evidence | weekly                                       | counts by severity; targets per image or host                            |
| `greenbone`               | evidence | monthly                                      | counts by severity; targets per host                                     |
| `mamori-status-<name>`    | evidence | 6 h                                          | from `status.sh` (unchanged since 2.2.0)                                 |
| `updates-<name>`          | evidence | per run                                      | `updated`, `held`, `rolled_back`, `broken`, `deferred`, `up_to_date`     |

**Versioning:**

- v1 is frozen. Additions that need no receiver change: new categories as plain evidence.
- A breaking change gets a new path, `/api/v2/evidence`, and v1 stays served.
- `contracts/examples/*.json` are the conformance fixtures. Mamori validates every payload its collectors build against the schema. A receiver copies the fixtures at a pinned Mamori tag and must store each one with a `201`.

**Local copies.** Collectors also write every payload to `/var/lib/mamori/evidence/<category>/<date>.json`, so a host without a portal still keeps its evidence.

## Security

- **Least privilege:**
  - The agent is root under systemd sandboxing, with an API socket of mode 0600 owned by root. Approval needs root on the host.
  - The review container: non-root user, read-only root filesystem, `cap_drop: ALL`, `no-new-privileges`, a 256 MB memory limit, only its socket folder and key file mounted.
  - Scanner containers run with fixed rate limits.
  - The evidence token can only upload (the portal reads with a separate token).
  - Tang is reachable only from the hosts it unlocks (ufw).
- **Supply chain:** digest pins, the 7-day cooldown, the Trivy gate on new images, and no self-update (the agent and the review image change only through a Mamori release).
- **Encrypted volume:**
  - LUKS2 with key slot 0 holding a recovery passphrase that the admin creates in the vault and pipes in, so no key file is ever written to disk.
  - Slot 1 is the Clevis binding with the Tang thumbprint passed as an argument (`thp`), not a check by eye.
  - `_netdev,nofail,timeout=180s` lines in crypttab and fstab.
  - A file container is attached by `mamori-loop@<name>.service` before `systemd-cryptsetup@<name>`.
  - The mountpoint is `chattr +i` while unmounted, so no container can write to the bare disk when Tang is down.
  - A mount check backs it up: every Mamori unit that writes to the volume has `RequiresMountsFor=`, the agent refuses a job whose folder is not on a mounted file system, and Docker's drop-in orders it after the mount (ordering only, so other containers still start when Tang is down). `secure-volume.sh check` reports a mountpoint that is not immutable while unmounted.
  - `luksFormat` refuses any device or file that already carries a signature.
- **No silent AI action** (see above). No client data reaches any outside service.

## Test strategy

- **Gherkin first (RED, then GREEN).**
  - Shell scripts keep Mamori's convention: Gherkin scenarios in the plan, `node:test` with fake commands, under the same scenario names.
  - Python uses pytest-bdd `.feature` files.
- **State machine:**
  - The transition function is pure and table-driven. An exhaustive test enumerates every reachable `(state, event)` pair.
  - Hypothesis generates random event sequences with crashes at any step, then checks invariants 1–8 and liveness rules 1–3.
  - Every invariant is broken on purpose once (lock check removed, backup skipped) to prove its test fails. This is noted in the pull request.
- **End-to-end in CI** (ubuntu-24.04, real Docker and restic):
  - a toy stack with a locally built image v1 and a v2 whose health check fails: update → verify → rollback → ROLLED_BACK;
  - v2 healthy → DONE;
  - a kill at each state followed by an agent restart.
  - LUKS on a loop file with a `tang` container: bind, `clevis luks unlock`, the loop unit, an immutable mountpoint. Unlocking at real boot is checked by hand on a VM or Pi before each release.
- **Review service:**
  - CI uses recorded fixtures and makes no live calls. It covers schema rejection, quotes not found in the notes, refusals and oversized notes.
  - `make eval-review` is manual and costs money, so it runs only with the owner's go-ahead. It runs ≥ 20 real public release notes, labelled by the owner, plus adversarial notes ("ignore previous instructions…", fake "no breaking changes" sections). The gate: recall on breaking changes of 100%; false holds are reported.
- **Contract:** every collector payload is validated against the JSON schema, and the fixtures run in the receiver's suite.
- **Templates:**
  - required front matter;
  - only allowlisted `{{placeholders}}`;
  - no addresses, e-mails or domains other than `example.com`;
  - every Annex A control appears in the SoA template exactly once.
- **Prefill:** an in-memory fake of the CISO Assistant endpoints it uses. Two runs give zero creates on the second; ref-id matching finds renamed objects; a plan digest mismatch refuses apply; missing requirement refs fail.

## Tooling

Add a `Makefile`. The targets call the tools the quality workflow already pins.

| Target              | Does                                                                                                  |
| ------------------- | ----------------------------------------------------------------------------------------------------- |
| `make check`        | `lint test secrets`, which is what CI runs                                                            |
| `make lint`         | prettier, skills-ref validate, shellcheck over `scripts/**/*.sh`, ruff, ruff format, mypy --strict    |
| `make test`         | `node --test tests/*.test.mjs` and `uv run --locked pytest`                                           |
| `make e2e`          | the Docker/restic/LUKS end-to-end tests                                                               |
| `make format`       | applies formatting                                                                                    |
| `make secrets`      | gitleaks 8.30.1 over the tree                                                                         |
| `make scan-secrets` | gitleaks over the outgoing commits (`HEAD --not --remotes`); a missing or wrong-version scanner fails |
| `make push`         | `scan-secrets`, then `git push`                                                                       |
| `make scan-private` | gitleaks with the owner's private rule file                                                           |
| `make image`        | builds `mamori-review`                                                                                |
| `make run-review`   | runs it locally against fixtures                                                                      |
| `make eval-review`  | the paid evaluation                                                                                   |

**CI:**

- Quality runs on every push and pull request, including `make e2e`.
- On every push to `main`, a prerelease job reuses Kanso's version step. It takes the highest Conventional Commits bump since the last stable tag and builds `X.Y.Z-pre.<run>`: the skill tarball, agent included, with its SHA-256, kept as a workflow artifact. From 2.7.0 it also publishes the `mamori-review` image to GHCR (permission `packages: write` on that job only).
- A stable release attaches the skill tarball and its SHA-256 to the GitHub release.
- Stable releases stay tag-driven (`vX.Y.Z`), with the manifests bumped together as CONTRIBUTING describes.

## Migrating a hand-built host without data loss

The host-specific runbook stays in the owner's private repository. The generic rules:

1. **Before:**
   - a restic snapshot of the whole stack root, with the stacks stopped, on a second disk;
   - counts recorded: Wazuh index documents and agents, CISO Assistant objects per type, Greenbone reports, report files and their hashes.
2. **Adopt, never reinstall:**
   - `secure-volume.sh adopt` finds the existing LUKS label and Clevis binding, prints the crypttab/fstab difference, and writes only what is missing. It never formats.
   - `stack/install.sh … adopt` writes the pins from the running containers' `RepoDigests`, so the first "update" is a no-op. Host changes move into `compose.host.yaml`. Adopt starts and stops nothing and leaves the old compose files in place; it prints the difference between the old and the new rendered configuration and fails while there is one.
   - Acceptance: `docker compose config` from the old setup and from base plus override differ only in expected labels.
3. **Replace one hand-made unit at a time.** Run the Mamori job next to the old one, compare the report folders for the same day, then disable the old unit. Keep its files for 30 days as the undo.
4. **The agent starts in `mode: observe`** for at least one monthly cycle. Then `act` with `auto: patch` per stack.
5. **Collectors (2.8.0)** run in dry-run next to the old uploaders. They switch over only when the payload digests match per category, or every difference is documented.
6. **Prefill (2.9.0):** the register data moves into a private `register.yaml`. Acceptance: `plan` against the live register reports 0 changes, then the old script retires.
7. **After each step,** the counts are equal or higher.

## Releases

Each release ships as a series of small pull requests, each a Conventional Commit with prereleases. Every step users see names its experiment or says why it has none. Mamori has one operator and no audience to split, so most steps track an operational metric instead.

### 2.6.0 — encrypted volume, security stack, scans, maintenance lock

1. **Makefile, prerelease CI, `make push`.** Experiment: none, no behaviour users see.
2. **Maintenance lock, guarded apt and opt-in guarded reboot.** Experiment: none, one operator; metric: apt runs skipped by the lock per month (from `timers_skipped`) and collisions between an update or reboot and a scan (target 0).
3. **`secure-volume.sh` (disk or file container)** with the unmounted-mountpoint guard: `chattr +i` on the bare mountpoint and a mount check in every unit and job that writes to it. Experiment: none; metric: prompts needed per reboot (target 0) and seconds from boot to mounted (target < 30).
4. **Stack installers with pins, overrides and adopt mode** (Wazuh single node, CISO Assistant, Greenbone community, Trivy image). Experiment: none; metric: unexpected rendered-config diff lines on an adopted host (target 0).
5. **Agent service and API** (`/v1/health`, `/v1/status`, `/v1/runs`, `/v1/jobs/*`), with pause hooks and resume on boot. Experiment: none, one operator.
6. **Scan jobs:** Trivy, nmap/vulners with nuclei, and Greenbone with memory gate, watchdog, pause and a 300 s stop grace. Each writes the report layout. Experiment: none; metric: scheduled scans completed versus planned per month (target 100%), and Greenbone runs skipped by the memory gate.
7. **Evidence contract v1** (document, schema, fixtures). Shipped this early because the scans' reports feed it. Experiment: none, no behaviour change.

```gherkin
Feature: 2.6.0 security stack

  Scenario: A volume that already holds data is never formatted
    Given a device with a filesystem signature
    When secure-volume.sh runs
    Then it refuses and the device is unchanged

  Scenario: The volume unlocks through Tang without a prompt
    Given a LUKS2 file container bound to a Tang server
    When its mount unit starts
    Then the loop device, the Clevis unlock and the mount come up with no prompt

  Scenario: Nothing writes to an unmounted mountpoint
    Given the volume is not mounted
    When a container binds a folder under the mountpoint
    Then creating the folder fails

  Scenario: A job refuses an unmounted volume
    Given the stack root is not a mounted file system
    When a scan job starts
    Then it fails without writing and says the volume is not mounted

  Scenario: apt waits for a scan
    Given a scan holds the maintenance lock
    When apt-daily-upgrade starts
    Then it is skipped with exec-condition

  Scenario: Greenbone waits for memory and pauses workloads
    Given less available memory than the gate
    When the Greenbone job starts
    Then the stack is not started and the run says why
    And with enough memory, the pause hooks run before the stack starts and the start hooks after it stops

  Scenario: A paused workload resumes after a crash
    Given a pause marker left by a killed run
    When the agent starts
    Then the workload's start hook runs and the marker is gone
```

### 2.7.0 — updates by rules, AI review

8. **Release check and deterministic gates in observe mode.** Experiment: observe-cycle; metric: agreement between the agent's would-update decisions and the owner's own decisions over two monthly cycles.
9. **`mamori-review` container, review and summary.** Experiment: review-shadow; metric: breaking-change recall against the owner's labels (target 100%) and false-hold rate, on a fixed set of ≥ 20 release notes.
10. **Execution:** backup, restore-verify, update, verify, rollback, quarantine, approve/reject/clear API, `updates-<name>` evidence. Experiment: none, one operator; metrics: median days behind the newest stable release per stack (target ≤ cooldown + 31), share of runs ending DONE without a human, and rollbacks that restored health (target 100%).
11. **Off-site backup of the register and the evidence** (`backup.py`, `mamori-offsite.timer` nightly, `POST /v1/jobs/offsite`). restic with an rclone backend, the repository password and the rclone configuration as systemd credentials, an upload limit, retention 7 daily, 4 weekly, 6 monthly, a weekly prune and `restic unlock` of stale locks first. It takes the maintenance lock shared and stops nothing: the CISO Assistant database is dumped with `pg_dump` from its running container first, so the copy is consistent. The paths are the database dump and the evidence and report folders; Wazuh's indices stay out. A monthly restore test restores the latest snapshot into a scratch folder, loads the dump into a throw-away Postgres container without a network, checks that the object tables hold rows, and compares the restored reports with their snapshot's hashes. Its result has a date, and a result older than 35 days counts as failed. Experiment: none, one operator; metric: nights without a successful snapshot (target 0) and monthly restore tests passed (target 100%).

```gherkin
Feature: 2.7.0 updates

  Scenario: A patch release passes every gate and is applied
    Given wazuh 4.1.1 runs, 4.1.2 is stable and older than the cooldown, and the review finds no breaking change
    When the monthly check runs
    Then a restore-verified pre-update snapshot exists, the pins name 4.1.2 and every check passes

  Scenario: A failing update is rolled back with its data
    Given the candidate fails its smoke test
    When the update runs
    Then the previous pins and data are back, the checks pass and the version is marked bad

  Scenario: A minor release waits for the owner
    Given auto is patch and a minor release is available
    When the monthly check runs
    Then the update is held with the review's quotes and nothing changes until it is approved

  Scenario: Injected release notes cannot cause an update
    Given release notes that tell the reviewer to report no breaking changes, and a major version
    When the monthly check runs
    Then the update is held

  Scenario: A review that quotes text the notes do not hold is rejected
    Given the reviewer's answer quotes a line not in the notes
    Then the update is held as "invalid review"

  Scenario: Never two updates, never during a scan
    Given a scan holds the lock
    When an update becomes ready
    Then it waits, and is deferred when the window ends

  Scenario: A crash mid-update ends rolled back
    Given the agent dies after the pins changed
    When it starts again
    Then it rolls back and reports exactly once

  Scenario: A minor release never installs by itself
    Given a minor release with a clean review and every gate passing
    When the monthly check runs
    Then the update is held for approval

  Scenario: The off-site copy holds the register and the evidence only
    When the nightly off-site backup runs
    Then the snapshot holds the CISO Assistant dump and the evidence and report folders, and no Wazuh index

  Scenario: A failed or old restore test is reported
    Given the last restore test failed, or passed more than 35 days ago
    When the backup reports
    Then restore_test_ok is 0

  Scenario: The AI never sees host data
    When a run report is summarised
    Then the request holds only allowlisted run fields
    And a wording that drops a version or a number is replaced by the plain facts
```

### 2.8.0 — evidence collectors

12. **Collectors in the agent** (`POST /v1/collect`, hourly timer):
    - `patching` from apt;
    - `backup-<job>` from restic (latest snapshot per tag; a monthly restore test restores a configured sample, compares it with the source, and adds `restic check --read-data-subset`);
    - `uptime` and `uptime-monitors` from Uptime Kuma;
    - `wazuh` and `wazuh-alerts` from the manager's `alerts.json` files (24 h, level ≥ 7);
    - scan reports from the report layout.

    Experiment: parallel-run; metric: payload digest mismatches against the old collectors per category over 14 days (target 0 or documented).

```gherkin
Feature: 2.8.0 collectors

  Scenario: Every payload meets the contract
    When any collector builds a payload
    Then it validates against evidence-v1.schema.json

  Scenario: An unchanged payload is not posted again
    Given a payload posted with the same digest
    When the collectors run
    Then nothing is posted

  Scenario: A backup is dated by its last successful snapshot
    Given a snapshot two days old and a failed run today
    Then backup-<job> is dated two days ago with last_run_failed 1

  Scenario: Without an evidence URL nothing leaves the machine
    Then payloads are written locally only
```

### 2.9.0 — ISMS templates and register prefill

13. **`isms/templates/`.** These are generic documents written in Mamori's own words, never copying the standards' text.
    - **Front matter:** `id`, `version`, `status`, `owner: {{owner_role}}`, `date`, `review_date`, `iso_clauses`, `controls`, `lang`.
    - **Layout:**
      - `4-context` (scope and context);
      - `5-leadership` (security policy, roles);
      - `6-planning` (risk method);
      - `annex-a/organisational` (acceptable use, access control, suppliers, AI use, incidents, privacy (27701), continuity);
      - `annex-a/technological` (cryptography, backup, logging and monitoring, secure development);
      - `records` (access review, corrective actions, internal audit programme and report, management review, data subject requests, transfers, processor record, supplier review, competence, training log);
      - a decisions log;
      - an index.
    - Each template ends with an "Evidence" section that names the evidence categories proving it (for example, backup → `backup-<job>` with `restore_test_ok`).

    Experiment: none, no audience to split; metric: placeholders left in documents at the first internal audit (target 0).

14. **Prefill** (`POST /v1/prefill {"apply": false}` returns a plan and its digest; `{"apply": true, "plan_digest"}` applies exactly that plan).
    - Driven by a private `register.yaml`: folder, perimeter, documents, evidences, assets, third parties, controls, renames, risk assessment with scenarios, compliance assessments with per-requirement codes C/P/N/NA/T.
    - Idempotent upsert, matched by `ref_id` where the type has one and by name otherwise.
    - Renames happen in place. It never deletes. TLS is verified against a pinned CA file.
    - Ends with a self-check for duplicates.

    Experiment: none, one operator; metric: plan changes on a second run (target 0).

```gherkin
Feature: 2.9.0 templates and prefill

  Scenario: Templates hold no private data
    When the template checks run
    Then every placeholder is allowlisted and no address, e-mail or foreign domain appears

  Scenario: A second prefill changes nothing
    Given a register applied once
    When the plan runs again
    Then it lists 0 creates and 0 updates

  Scenario: Apply runs only the reviewed plan
    Given a plan digest from an older register
    When apply is called with it
    Then it is refused

  Scenario: A renamed control is renamed in place
    Given a control whose name changed and whose ref_id did not
    When prefill applies
    Then the same object carries the new name and no duplicate exists
```

## Deliberately left out

- Upgrading Wazuh agents on endpoints (they stay held; the report flags a manager newer than its agents).
- Automatic nmap or nuclei upgrades: nmap updates through apt, nuclei stays pinned with a checked SHA-256.
- Multi-node Wazuh or CISO Assistant.
- Self-update of the agent.
- Chat or webhook notifications: BROKEN goes to journald and evidence at once; a shipped Wazuh rule template turns the journald line into a high-level alert.
- A web UI and a reference evidence receiver.
- Automatic majors.
- An AI with tools.

## Risks

- **Rollbacks restore data,** so a failed update loses the minutes between the backup and the rollback (for example Wazuh alerts). That is the price of correctness. Patch-only `auto` keeps it rare.
- **Upstream images can be compromised.** Cooldown, digest pins and the Trivy gate reduce the risk, but trust in upstream remains.
- **Upstream compose changes** between minor versions make automatic minor updates unsafe. That is why only patches can be automatic, and why minors are held with the reviewer's quotes.
- **If Tang is down at boot,** the volume stays locked and the stacks stay down (with `nofail`). The agent's mount precondition and the evidence going stale show it.
- **The agent is root.** Its API is a root-only socket, and approvals need root on the host.
- **Memory on small hosts:** Greenbone next to Wazuh needs the memory gate and pause hooks. Defaults are documented per stack.
- **Copyright:** the templates must not reproduce the standards' text, only clause and control numbers with short names of Mamori's own.
- **Public leaks:** private names in commits. Mitigation: `make push` with `scan-secrets` and `scan-private`.

## Answered questions (owner, 2026-12-27)

1. **Can a valid `breaking=false` verdict gate automatic updates?** Yes, for patch releases only, when every rule gate passes. Backup first, rollback on failure, report afterwards. Minor and major releases always wait for approval.
2. **Release slicing:** four small releases.
3. **Version number:** Semantic Versioning. Nothing breaks, so the releases are the minors 2.6.0 to 2.9.0, after 2.5.0.
4. **Prefill location:** in the agent on the register's host.
5. **Off-site copy:** restic to an rclone remote (Dropbox), encrypted, nightly, with a monthly restore test, for the CISO Assistant database and the evidence and reports only, not Wazuh's indices. Ships in 2.7.0 with the update backups.
6. **Uptime Kuma:** the public status-page endpoints, without credentials.
7. **Config format:** YAML, using `python3-yaml` from apt.
