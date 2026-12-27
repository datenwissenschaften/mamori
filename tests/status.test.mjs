import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";

const STATUS = new URL("../skills/mamori/scripts/status.sh", import.meta.url);
const VERSION = JSON.parse(
  readFileSync(new URL("../package.json", import.meta.url), "utf8"),
).version;
const MACHINE_PATHS = ["/etc/", "/var/", "/proc/", "/sys/"];
const BOOT = 1766700000;
const TOKEN = "not-a-real-token";
const ALL_ACTIVE =
  "apt-daily-upgrade.timer fail2ban crowdsec crowdsec-firewall-bouncer";
const EVERY_TOOL = "ufw fail2ban-client sshd apt-config";
// A run its start condition skipped (a prune while a deploy builds) ends with exec-condition.
const TIMERS = "apt-daily:success certs:exit-code prune:exec-condition";
const HELD = "example-driver example-agent";
// Each fake answers like the real command on a hardened machine; a tool named in MISSING is not installed.
const FAKES = `
missing() { [[ " \${MISSING} " == *" $1 "* ]]; }
systemctl() {
    local timer
    case "$1" in
    is-active) [[ "$2" == --quiet && " \${ACTIVE} " == *" $3 "* ]] ;;
    list-timers) for timer in \${TIMERS}; do echo "n/a n/a Sat 2026-12-26 15:51:09 UTC 9h ago \${timer%%:*}.timer \${timer%%:*}.service"; done ;;
    show) for timer in \${TIMERS}; do [[ " $* " != *" \${timer%%:*}.service "* ]] || printf '%s\\n\\n' "\${timer#*:}"; done ;;
    esac
}
uname() { case "$1" in -n) echo "\${HOST}" ;; -r) echo 6.8.0-90-generic ;; esac; }
apt() {
    echo "Listing..."
    echo "openssl/noble-security 3.0.13 amd64 [upgradable from: 3.0.12]"
    echo "curl/noble-updates 8.5.0 amd64 [upgradable from: 8.4.0]"
    echo "vim/noble-updates 9.1 amd64 [upgradable from: 9.0]"
}
apt-config() {
    missing apt-config && return 127
    echo 'APT::Periodic::Unattended-Upgrade "1";'
    echo 'Unattended-Upgrade::Automatic-Reboot "true";'
    echo 'Unattended-Upgrade::Automatic-Reboot-Time "04:00";'
}
ufw() {
    missing ufw && return 127
    printf 'Status: active\\n\\n     To      Action      From\\n     --      ------      ----\\n'
    printf '[ 1] 22/tcp      ALLOW IN    Anywhere\\n[ 2] 80      ALLOW IN    Anywhere\\n'
}
fail2ban-client() {
    missing fail2ban-client && return 127
    if (($# == 1)); then printf 'Status\\n|- Number of jail:\\t2\\n\`- Jail list:\\tsshd, recidive\\n'; return; fi
    printf 'Status for the jail: %s\\n\`- Actions\\n   |- Currently banned:\\t3\\n' "$2"
}
sshd() { missing sshd && return 127; printf 'passwordauthentication no\\n'; seq 100000; }
stat() { echo "\${ENV_OWNER_MODE}"; }
apt-mark() { [[ "$1" == showhold && -n "\${HELD}" ]] && printf '%s\\n' \${HELD}; return 0; }
modinfo() { [[ "$*" == "-F version nvidia" && -n "\${NVIDIA_BUILT}" ]] && echo "\${NVIDIA_BUILT}"; }
curl() {
    local arg previous=""
    echo "curl $*" >>"\${CALLS}"
    for arg in "$@"; do [[ "\${previous}" == --config ]] && cat "\${arg}" >"\${CURL_CONFIG}"; previous="\${arg}"; done
    cat >"\${POSTED}"
}
`;

function machine({
  reportEnv,
  rebootRequired = true,
  nvidiaLoaded,
  rebootGuard,
} = {}) {
  const root = mkdtempSync(join(tmpdir(), "mamori-status-"));
  let script = readFileSync(STATUS, "utf8");
  for (const path of MACHINE_PATHS)
    script = script.replaceAll(path, `${root}${path}`);
  writeFileSync(join(root, "status.sh"), script);
  for (const folder of ["etc/mamori", "var/run", "proc"])
    mkdirSync(join(root, folder), { recursive: true });
  writeFileSync(
    join(root, "etc/os-release"),
    'NAME="Example"\nPRETTY_NAME="Example Linux 13"\nID=debian\n',
  );
  writeFileSync(join(root, "proc/stat"), `cpu 1 2 3\nbtime ${BOOT}\n`);
  if (rebootRequired) writeFileSync(join(root, "var/run/reboot-required"), "");
  if (nvidiaLoaded) {
    mkdirSync(join(root, "sys/module/nvidia"), { recursive: true });
    writeFileSync(
      join(root, "sys/module/nvidia/version"),
      `${nvidiaLoaded}
`,
    );
  }
  if (rebootGuard)
    writeFileSync(
      join(root, "etc/mamori/reboot-guard"),
      `${rebootGuard}
`,
    );
  if (reportEnv) writeFileSync(join(root, "etc/mamori/report.env"), reportEnv);
  return root;
}

function report(
  root,
  {
    active = ALL_ACTIVE,
    missingTools = "",
    host = "Web_1",
    ownerMode = "0 600",
    timers = TIMERS,
    held = HELD,
    nvidiaBuilt = "",
  } = {},
) {
  const file = (name) => join(root, name);
  const done = spawnSync(
    "bash",
    ["-c", `source "${root}/status.sh"\n${FAKES}\nmain`],
    {
      encoding: "utf8",
      env: {
        PATH: "/usr/bin:/bin",
        CALLS: file("calls"),
        CURL_CONFIG: file("curl-config"),
        POSTED: file("posted"),
        ACTIVE: active,
        MISSING: missingTools,
        HOST: host,
        ENV_OWNER_MODE: ownerMode,
        TIMERS: timers,
        HELD: held,
        NVIDIA_BUILT: nvidiaBuilt,
      },
    },
  );
  const read = (name) =>
    existsSync(file(name)) ? readFileSync(file(name), "utf8") : null;
  const status = read("var/lib/mamori/status.json");
  return {
    status: done.status,
    stderr: done.stderr,
    report: status && JSON.parse(status),
    calls: read("calls"),
    config: read("curl-config"),
    posted: read("posted") && JSON.parse(read("posted")),
  };
}

const env = (url) => `MAMORI_REPORT_URL=${url}\nMAMORI_REPORT_TOKEN=${TOKEN}\n`;

test("the report holds the baseline of the machine", () => {
  const { status, stderr, report: found } = report(machine());
  assert.equal(status, 0, stderr);
  assert.match(found.generated_at, /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/);
  assert.deepEqual(
    { ...found, generated_at: undefined },
    {
      generated_at: undefined,
      mamori_version: VERSION,
      hostname: "Web_1",
      os: "Example Linux 13",
      kernel: "6.8.0-90-generic",
      last_boot: new Date(BOOT * 1000).toISOString().replace(".000", ""),
      pending_updates: 3,
      security_updates: 1,
      reboot_required: true,
      unattended_upgrades_active: true,
      ufw_active: true,
      ufw_rules: 2,
      fail2ban_active: true,
      fail2ban_banned: 6,
      crowdsec_active: true,
      crowdsec_bouncer_active: true,
      sshd_password_auth_off: true,
      reboot_time: "04:00",
      reboot_guard: null,
      timers_failed: 1,
      timers_skipped: 1,
      held_packages: 2,
      held_package_names: "example-driver,example-agent",
    },
  );
});

test("missing tools read as inactive with 0 and the report still runs", () => {
  const {
    status,
    stderr,
    report: found,
  } = report(machine(), {
    active: "",
    missingTools: EVERY_TOOL,
    timers: "",
  });
  assert.equal(status, 0, stderr);
  for (const flag of [
    "unattended_upgrades_active",
    "ufw_active",
    "fail2ban_active",
    "crowdsec_active",
    "crowdsec_bouncer_active",
    "sshd_password_auth_off",
  ])
    assert.equal(found[flag], false, flag);
  assert.equal(found.ufw_rules, 0);
  assert.equal(found.fail2ban_banned, 0);
  assert.equal(found.timers_failed, 0);
  assert.equal(found.timers_skipped, 0);
  assert.equal(found.reboot_time, null);
});

test("a loaded NVIDIA driver older than the one built for the kernel needs a reboot", () => {
  for (const [built, needed] of [
    ["580.20.01", true],
    ["580.10.01", false],
    ["", false],
  ]) {
    const {
      status,
      stderr,
      report: found,
    } = report(machine({ rebootRequired: false, nvidiaLoaded: "580.10.01" }), {
      nvidiaBuilt: built,
    });
    assert.equal(status, 0, stderr);
    assert.equal(found.reboot_required, needed, built);
  }
  const { report: plain } = report(machine({ rebootRequired: false }));
  assert.equal(plain.reboot_required, false);
});

test("a machine with its own reboot timer names it in reboot-guard", () => {
  const guarded = (active) =>
    report(machine({ rebootGuard: "reboot-guard.timer" }), { active }).report
      .reboot_guard;
  assert.equal(
    guarded(`${ALL_ACTIVE} reboot-guard.timer`),
    "reboot-guard.timer",
  );
  assert.equal(guarded(ALL_ACTIVE), "reboot-guard.timer inactive");
});

test("no held packages read as 0 and null", () => {
  const { report: found } = report(machine(), { held: "" });
  assert.equal(found.held_packages, 0);
  assert.equal(found.held_package_names, null);
});

test("nothing leaves the machine without report.env", () => {
  const { status, stderr, calls } = report(machine());
  assert.equal(status, 0, stderr);
  assert.equal(calls, null);
});

test("the report is posted as evidence with the token kept out of the arguments", () => {
  const url = "http://10.0.0.1:8000/api/evidence";
  const {
    status,
    stderr,
    calls,
    config,
    posted,
    report: found,
  } = report(machine({ reportEnv: env(url) }));
  assert.equal(status, 0, stderr);
  assert.ok(!calls.includes(TOKEN), calls);
  assert.ok(calls.trim().endsWith(url), calls);
  assert.equal(config, `header = "Authorization: Bearer ${TOKEN}"\n`);
  assert.equal(posted.category, "mamori-status-web-1");
  assert.equal(posted.date, found.generated_at.slice(0, 10));
  assert.equal(posted.counts.pending_updates, 3);
  assert.equal(posted.counts.security_updates, 1);
  assert.equal(posted.counts.reboot_required, 1);
  assert.equal(posted.counts.ufw_rules, 2);
  for (const value of Object.values(posted.counts))
    assert.ok(Number.isInteger(value) && value >= 0, value);
  assert.ok(Object.keys(posted.counts).length <= 20);
  const json = posted.summary.match(/```json\n([\s\S]*?)\n```/)[1];
  assert.deepEqual(JSON.parse(json), found);
  const payload = join(
    mkdtempSync(join(tmpdir(), "mamori-payload-")),
    "payload.json",
  );
  writeFileSync(payload, JSON.stringify(posted));
  const schema = new URL(
    "../contracts/evidence-v1.schema.json",
    import.meta.url,
  ).pathname;
  const checked = spawnSync(
    "uvx",
    [
      "--from",
      "check-jsonschema==0.39.0",
      "check-jsonschema",
      "--schemafile",
      schema,
      payload,
    ],
    { encoding: "utf8" },
  );
  assert.equal(checked.status, 0, checked.stdout + checked.stderr);
});

test("a post that times out or is refused is retried 3 times, 20 seconds apart", () => {
  const { status, stderr, calls } = report(
    machine({ reportEnv: env("https://evidence.example.com/api/evidence") }),
  );
  assert.equal(status, 0, stderr);
  assert.match(calls, / --retry 3 --retry-delay 20 --retry-connrefused /);
});

for (const [url, posts] of [
  ["https://evidence.example.com/api/evidence", true],
  ["http://192.168.1.10/api/evidence", true],
  ["http://172.20.0.5:8000/api/evidence", true],
  ["http://203.0.113.10/api/evidence", false],
  ["http://evidence.example.com/api/evidence", false],
  ["http://10.0.0.1.example.com/api/evidence", false],
]) {
  test(`${url} is ${posts ? "posted to" : "refused"}`, () => {
    const { status, stderr, calls } = report(machine({ reportEnv: env(url) }));
    assert.equal(status, posts ? 0 : 1, stderr);
    assert.equal(calls !== null, posts);
    if (!posts) assert.match(stderr, /https, or http to a private address/);
  });
}

test("a report.env others can read is refused, and status.json is still written", () => {
  const {
    status,
    stderr,
    calls,
    report: found,
  } = report(machine({ reportEnv: env("https://evidence.example.com/api") }), {
    ownerMode: "0 644",
  });
  assert.equal(status, 1);
  assert.match(stderr, /root with mode 600/);
  assert.equal(calls, null);
  assert.equal(found.mamori_version, VERSION);
});

test("MAMORI_REPORT_NAME names the category instead of the host name", () => {
  const { status, stderr, posted } = report(
    machine({
      reportEnv: `${env("https://evidence.example.com/api")}MAMORI_REPORT_NAME=web\n`,
    }),
    { host: "a-very-long-host-name-of-the-provider" },
  );
  assert.equal(status, 0, stderr);
  assert.equal(posted.category, "mamori-status-web");
});

test("a report.env without a token is refused", () => {
  const { status, stderr, calls } = report(
    machine({ reportEnv: "MAMORI_REPORT_URL=https://evidence.example.com\n" }),
  );
  assert.equal(status, 1);
  assert.match(stderr, /MAMORI_REPORT_TOKEN/);
  assert.equal(calls, null);
});
