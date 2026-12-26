# Status report: implementation plan

Every hardened machine writes a small JSON report of its baseline and, only when its owner configures it, posts the report to an evidence API. Version 2.2.0, a minor feature.

## Scope

- `scripts/status.sh` runs as root from a systemd timer, reads only cheap local commands and writes `/var/lib/mamori/status.json`.
- When `/etc/mamori/report.env` (root, mode 600) sets `MAMORI_REPORT_URL` and `MAMORI_REPORT_TOKEN`, it posts the report with `Authorization: Bearer <token>`. Without the file nothing leaves the machine.
- `harden.sh` installs `status.sh` from its own folder to `/usr/local/lib/mamori/`, writes `mamori-status.service` and `mamori-status.timer` (5 minutes after boot, then every 6 hours) and enables the timer.
- `setup.sh` copies `status.sh` next to `harden.sh`. With `MAMORI_REPORT_URL` set it reads the token from stdin, never from its arguments, writes `report.env`, and runs the report once to prove the push.

Experiment: none, an operator tool without users to measure.

## Report

`generated_at`, `mamori_version`, `hostname`, `os`, `kernel`, `last_boot`, `pending_updates`, `security_updates`, `reboot_required`, `unattended_upgrades_active`, `ufw_active`, `ufw_rules`, `fail2ban_active`, `fail2ban_banned`, `crowdsec_active`, `crowdsec_bouncer_active`, `sshd_password_auth_off`, `reboot_time`. A tool that is missing reads as inactive with 0, never as a failed run.

## Push

The payload is what the evidence API takes: `{"category", "date", "counts", "summary"}`. The counts are every number and flag of the report (flags as 0 or 1); the summary is Markdown with the full report as a JSON block, because the API keeps no other field.

Plain `http` only to a private IPv4 address (10/8, 172.16/12, 192.168/16, for example a WireGuard network that encrypts it); anything else needs `https`. Host names over `http` are refused, since they may resolve to a public address.

## Decisions and conflicts

- The evidence API keeps one row per category and date, so a fleet sharing the category `mamori-status` would keep only the last machine's report. The category is `mamori-status-<host>` (lower case, other characters as `-`, cut to the API's 32 characters), so every machine keeps its own row and its own freshness. An optional `MAMORI_REPORT_NAME` in `report.env` replaces the host name there, since provider host names are long and could collide once cut; `setup.sh` writes the ssh alias.
- Tokens never reach an argument list: `status.sh` hands curl the header through a config on a file descriptor, `setup.sh` reads the token from stdin.
- `report.env` is parsed, not sourced, so it cannot run code.

## Acceptance

```gherkin
Feature: Status report

  Scenario: The report holds the baseline of the machine
    Given a hardened machine
    When the status report runs
    Then status.json holds every field with its type

  Scenario: Missing tools read as inactive
    Given a machine without CrowdSec, fail2ban or ufw
    When the status report runs
    Then it succeeds and reports them inactive with 0

  Scenario: Nothing leaves the machine without report.env
    Given no report.env
    When the status report runs
    Then nothing is posted

  Scenario: The report is posted with the token kept out of the arguments
    Given a root-only report.env with a URL and a token
    When the status report runs
    Then the evidence payload is posted with the bearer token in a curl config, not in its arguments

  Scenario Outline: Only private addresses take plain http
    Given report.env sets MAMORI_REPORT_URL to <url>
    When the status report runs
    Then it is <result>

    Examples:
      | url                                  | result  |
      | https://evidence.example.com/api     | posted  |
      | http://10.0.0.1:8000/api/evidence    | posted  |
      | http://192.168.1.10/api/evidence     | posted  |
      | http://203.0.113.10/api/evidence     | refused |
      | http://evidence.example.com/api      | refused |

  Scenario: A report.env others can read is refused
    Given report.env with mode 644
    When the status report runs
    Then nothing is posted, the run fails and status.json is still written

  Scenario: harden.sh installs the report and its timer
    Given a new machine
    When harden.sh runs
    Then status.sh, the service and the timer are installed and the timer is enabled
    And a second run changes nothing
```

## Verification

- `node --test tests/*.test.mjs` (RED before the scripts, then GREEN), shellcheck, prettier, gitleaks.

## Open

- After merge: tag `v2.2.0`.
