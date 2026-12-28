# Evidence API, contract v1

Mamori's status report, and from 3.2.0 its collectors, post evidence to an API the owner runs. This is the whole contract a receiver must meet. The schema is [contracts/evidence-v1.schema.json](../contracts/evidence-v1.schema.json), and [contracts/examples](../contracts/examples) holds one conformance fixture per category.

## Request

`POST <url>` with `Authorization: Bearer <upload token>` and `Content-Type: application/json`. The URL is `https://`, or `http://` to a private address such as a WireGuard network, which encrypts it.

| Field      | Rule                                                                                     |
| ---------- | ---------------------------------------------------------------------------------------- |
| `category` | `^[a-z][a-z0-9_-]{0,31}$`                                                                |
| `date`     | `YYYY-MM-DD`, the day the evidence is about                                              |
| `host`     | optional, same pattern                                                                   |
| `counts`   | at most 20 entries of `name → integer ≥ 0`, names in the category pattern                |
| `targets`  | at most 500 entries of `{name: 1-200 characters, counts}`, one per scanned image or host |
| `summary`  | Markdown, at most 200,000 characters                                                     |
| `facts`    | required for the status categories below, and only there                                 |

Senders add no other field.

## Responses and retries

- `201`: stored.
- `401`: bad token. `422`: invalid payload. Senders never retry these; they report them.
- Timeouts, refused connections and `5xx`: senders retry 3 times, 20 seconds apart.

## Storage

- Evidence keeps one row per `(category, date)`, and the last post wins, so a retried post is harmless.
- Status categories keep one latest report per `(category, host)`.
- Senders post a payload only when its SHA-256 changed since its last successful post.
- A sender without an evidence URL keeps its payloads locally, in `/var/lib/mamori/evidence/<category>/<date>.json`.

Receivers render `summary` as untrusted Markdown: no raw HTML, and no link or image is fetched on its own.

## Categories

| Category               | Kind     | Cadence                                      | Counts or facts                                                          |
| ---------------------- | -------- | -------------------------------------------- | ------------------------------------------------------------------------ |
| `patching`             | evidence | daily                                        | `security`, `other`                                                      |
| `backup-<job>`         | evidence | daily, dated by the last successful snapshot | `last_run_failed`, `restore_test_ok` (when tested)                       |
| `uptime`               | evidence | daily                                        | `monitors`, one count per status                                         |
| `uptime-monitors`      | status   | hourly                                       | facts `{monitors: [{name, domain, status, day_percent, month_percent}]}` |
| `wazuh`                | evidence | daily, while alerts are written              | `alerts`, `events`                                                       |
| `wazuh-alerts`         | status   | hourly                                       | facts `{since, total, events, by_level, by_agent, rules, per_agent}`     |
| `trivy`                | evidence | weekly                                       | counts by severity; targets per image                                    |
| `nmap`, `nuclei`       | evidence | monthly                                      | counts by severity; targets per host                                     |
| `mamori-status-<name>` | evidence | every 6 hours                                | from `status.sh`: every number and flag of the report                    |
| `updates-<name>`       | evidence | per update run                               | `updated`, `held`, `rolled_back`, `broken`, `deferred`, `up_to_date`     |

Severity counts use `critical`, `high`, `medium`, `low`, `info` and `unknown`.

`nmap` and `nuclei` together are the monthly external vulnerability check. Until 3.0.0 Mamori also sent `greenbone` (monthly, the same shape); it sends it no more, and a receiver keeps the rows it stored. The schema names no categories, so dropping one needs no receiver change and the contract stays v1.

## Versioning

- v1 is frozen. A change that needs no receiver change, a new evidence category, may come in any release.
- A breaking change gets a new path, `/api/v2/evidence`, and v1 stays served.
- A receiver copies the fixtures at a pinned Mamori tag into its own tests and must store each one with a `201`.
