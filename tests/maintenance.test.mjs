import assert from "node:assert/strict";
import { spawn, spawnSync } from "node:child_process";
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

const SCRIPTS = new URL("../skills/mamori/scripts/", import.meta.url);
// Absolute machine paths only, so /var/run/ moves once and never inside another path.
const MACHINE_PATHS = /(?<![\w./-])\/(etc|run|usr\/local|var)\//g;
const FAKES = `
systemctl() {
    echo "systemctl $*" >>"\${CALLS}"
    [[ "$1" != is-active ]] || [[ " \${ACTIVE} " == *" \${@: -1} "* ]]
}
systemd-tmpfiles() { echo "systemd-tmpfiles $*" >>"\${CALLS}"; mkdir -p "\${ROOT}/run/mamori"; }
`;

// A copy of the stack scripts (and status.sh, which the guard sources) that writes under a temporary root.
function machine({ status = true } = {}) {
  const root = mkdtempSync(join(tmpdir(), "mamori-maintenance-"));
  const copy = (from, to) => {
    let script = readFileSync(new URL(from, SCRIPTS), "utf8");
    script = script.replace(MACHINE_PATHS, `${root}/$1/`);
    mkdirSync(join(root, to, ".."), { recursive: true });
    writeFileSync(join(root, to), script);
  };
  copy("stack/maintenance.sh", "skill/stack/maintenance.sh");
  copy("stack/reboot-guard.sh", "skill/stack/reboot-guard.sh");
  if (status) copy("status.sh", "usr/local/lib/mamori/status.sh");
  mkdirSync(join(root, "var/run"), { recursive: true });
  return root;
}

function run(root, script, args = [], { active = "" } = {}) {
  const done = spawnSync(
    "bash",
    ["-c", `source "${script}"\n${FAKES}\nmain "$@"`, "-", ...args],
    {
      encoding: "utf8",
      env: {
        PATH: "/usr/bin:/bin",
        CALLS: join(root, "calls"),
        ROOT: root,
        ACTIVE: active,
      },
    },
  );
  const calls = existsSync(join(root, "calls"))
    ? readFileSync(join(root, "calls"), "utf8")
    : "";
  return { ...done, calls };
}

const maintenance = (root, args, options) =>
  run(root, join(root, "skill/stack/maintenance.sh"), args, options);
const read = (root, path) => readFileSync(join(root, path), "utf8");
const lock = (root) => join(root, "run/mamori/maintenance.lock");
const setting = (unit, key) =>
  unit
    .split("\n")
    .find((line) => line.startsWith(`${key}=`))
    .slice(key.length + 1);
const APT_DROP_IN =
  "etc/systemd/system/apt-daily-upgrade.service.d/50-mamori-lock.conf";

// Holds the maintenance lock like a running scan (shared) or update (exclusive) until released.
async function holding(root, mode, during) {
  const holder = spawn("flock", [
    "--no-fork",
    `--${mode}`,
    lock(root),
    "sleep",
    "30",
  ]);
  try {
    for (let i = 0; i < 100; i++) {
      if (
        spawnSync("flock", ["--nonblock", "--exclusive", lock(root), "true"])
          .status !== 0
      )
        break;
      await new Promise((resolve) => setTimeout(resolve, 20));
    }
    return during();
  } finally {
    holder.kill();
  }
}

const condition = (root) =>
  spawnSync(
    "sh",
    [
      "-c",
      setting(read(root, APT_DROP_IN), "ExecCondition").replace(
        /^\/bin\/sh -c '(.*)'$/,
        "$1",
      ),
    ],
    {
      encoding: "utf8",
    },
  ).status;

test("Scenario: apt waits for a scan", async () => {
  const root = machine();
  const done = maintenance(root);
  assert.equal(done.status, 0, done.stderr);
  assert.match(done.calls, /systemd-tmpfiles --create/);
  assert.match(
    read(root, "etc/tmpfiles.d/mamori.conf"),
    /^d .*\/run\/mamori 0700 root root -$/m,
  );
  assert.equal(condition(root), 0);
  assert.equal(await holding(root, "shared", () => condition(root)), 1);
  assert.equal(await holding(root, "exclusive", () => condition(root)), 1);
});

test("Scenario: without the lock folder apt is never held back", () => {
  const root = machine();
  maintenance(root);
  spawnSync("rm", ["-r", join(root, "run/mamori")]);
  assert.equal(condition(root), 0);
});

test("Scenario: --reboot-at moves the reboot from unattended-upgrades to the guarded timer", () => {
  const root = machine();
  const done = maintenance(root, ["--reboot-at=03:30"]);
  assert.equal(done.status, 0, done.stderr);
  assert.equal(
    read(root, "etc/apt/apt.conf.d/53mamori-guarded-reboot").trim(),
    'Unattended-Upgrade::Automatic-Reboot "false";',
  );
  assert.equal(
    setting(read(root, "etc/systemd/system/mamori-reboot.timer"), "OnCalendar"),
    "*-*-* 03:30:00",
  );
  assert.equal(
    read(root, "etc/mamori/reboot-guard").trim(),
    "mamori-reboot.timer",
  );
  assert.ok(existsSync(join(root, "usr/local/lib/mamori/reboot-guard.sh")));
  assert.match(
    done.calls,
    /systemctl enable --quiet --now mamori-reboot.timer/,
  );
});

test("Scenario: a run without --reboot-at removes the guarded reboot", () => {
  const root = machine();
  maintenance(root, ["--reboot-at=03:30"]);
  const done = maintenance(root);
  assert.equal(done.status, 0, done.stderr);
  for (const path of [
    "etc/apt/apt.conf.d/53mamori-guarded-reboot",
    "etc/systemd/system/mamori-reboot.timer",
    "etc/systemd/system/mamori-reboot.service",
    "etc/mamori/reboot-guard",
  ])
    assert.ok(!existsSync(join(root, path)), path);
  assert.match(
    done.calls,
    /systemctl disable --quiet --now mamori-reboot.timer/,
  );
});

test("Scenario: a reboot guard the admin named stays", () => {
  const root = machine();
  mkdirSync(join(root, "etc/mamori"), { recursive: true });
  writeFileSync(
    join(root, "etc/mamori/reboot-guard"),
    "example-reboot-guard.timer\n",
  );
  assert.equal(maintenance(root).status, 0);
  assert.equal(
    read(root, "etc/mamori/reboot-guard"),
    "example-reboot-guard.timer\n",
  );
});

test("Scenario: the guarded reboot needs status.sh and a valid time", () => {
  assert.match(
    maintenance(machine({ status: false }), ["--reboot-at=03:30"]).stderr,
    /run harden\.sh first/,
  );
  for (const bad of ["--reboot-at=3:30", "--reboot-at=24:00", "--later"])
    assert.notEqual(maintenance(machine(), [bad]).status, 0, bad);
});

test("Scenario: the guard reboots only when a reboot is needed and apt is not running", () => {
  const guard = (root, options) =>
    run(root, join(root, "usr/local/lib/mamori/reboot-guard.sh"), [], options);
  const root = machine();
  maintenance(root, ["--reboot-at=03:30"]);
  assert.doesNotMatch(guard(root).calls, /systemctl reboot/);
  writeFileSync(join(root, "var/run/reboot-required"), "");
  assert.doesNotMatch(
    guard(root, { active: "apt-daily-upgrade.service" }).calls,
    /systemctl reboot/,
  );
  const done = guard(root);
  assert.equal(done.status, 0, done.stderr);
  assert.match(done.calls, /systemctl reboot/);
});

test("Scenario: the guarded reboot waits for a scan and then postpones", async () => {
  const root = machine();
  maintenance(root, ["--reboot-at=03:30"]);
  const service = read(root, "etc/systemd/system/mamori-reboot.service");
  assert.equal(setting(service, "SuccessExitStatus"), "75");
  // The real unit waits 3 hours and then runs the guard; the test waits 1 second and never reboots.
  const start = setting(service, "ExecStart")
    .replace("--wait 10800", "--wait 1")
    .replace(/\S*reboot-guard\.sh$/, "/bin/true");
  assert.notEqual(start, setting(service, "ExecStart"));
  const status = await holding(
    root,
    "shared",
    () => spawnSync("sh", ["-c", start]).status,
  );
  assert.equal(status, 75);
});
