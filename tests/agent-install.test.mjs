import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import {
  cpSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";

const SKILL = new URL("../skills/mamori/", import.meta.url).pathname;
const MACHINE_PATHS = /(?<![\w./-])\/(etc|run|usr\/lib)\//g;
const FAKES = `
log() { printf '%s\\n' "$*" >>"\${CALLS}"; }
apt-get() { log "apt-get $*"; }
systemctl() { log "systemctl $*"; }
curl() { log "curl $*"; [[ -z "\${UNHEALTHY}" ]]; }
sleep() { :; }
`;

// A copy of the skill whose agent installer writes under a temporary root.
function machine({ lock = true, config = true } = {}) {
  const root = mkdtempSync(join(tmpdir(), "mamori-agent-"));
  cpSync(SKILL, join(root, "skill"), { recursive: true });
  const script = join(root, "skill/scripts/stack/agent.sh");
  if (existsSync(script))
    writeFileSync(
      script,
      readFileSync(script, "utf8").replace(MACHINE_PATHS, `${root}/$1/`),
    );
  mkdirSync(join(root, "etc/mamori"), { recursive: true });
  if (lock) {
    mkdirSync(join(root, "etc/tmpfiles.d"), { recursive: true });
    writeFileSync(
      join(root, "etc/tmpfiles.d/mamori.conf"),
      "d /run/mamori 0700 root root -\n",
    );
  }
  if (config)
    writeFileSync(
      join(root, "etc/mamori/agent.yaml"),
      "version: 1\nname: host-a\nstack_root: /srv/example\n",
    );
  return root;
}

function install(root, { unhealthy = "" } = {}) {
  const done = spawnSync(
    "bash",
    ["-c", `source "${root}/skill/scripts/stack/agent.sh"\n${FAKES}\nmain`],
    {
      encoding: "utf8",
      env: {
        PATH: "/usr/bin:/bin",
        CALLS: join(root, "calls"),
        UNHEALTHY: unhealthy,
      },
    },
  );
  const calls = existsSync(join(root, "calls"))
    ? readFileSync(join(root, "calls"), "utf8")
    : "";
  return { ...done, calls };
}

const read = (root, path) => readFileSync(join(root, path), "utf8");

test("Scenario: the agent needs the maintenance lock and its configuration first", () => {
  assert.match(
    install(machine({ lock: false })).stderr,
    /run maintenance\.sh first/,
  );
  assert.match(install(machine({ config: false })).stderr, /agent\.yaml/);
});

test("Scenario: the agent installs from the skill and proves it answers", () => {
  const root = machine();
  const done = install(root);
  assert.equal(done.status, 0, done.stderr);
  assert.ok(existsSync(join(root, "usr/lib/mamori/agent/mamori_agent/api.py")));
  assert.match(
    read(root, "etc/systemd/system/mamori-agent.service"),
    /^ExecStart=\/usr\/bin\/python3 -s -m mamori_agent$/m,
  );
  assert.match(
    read(root, "etc/systemd/system/mamori-job@.service"),
    /--unix-socket \S+agent\.sock/,
  );
  assert.match(
    read(root, "etc/systemd/system/mamori-job@.service.d/50-mamori-mount.conf"),
    /^RequiresMountsFor=\/srv\/example$/m,
  );
  assert.match(done.calls, /apt-get install -y -q python3 python3-yaml curl/);
  assert.match(done.calls, /systemctl enable --quiet mamori-agent\.service/);
  assert.match(done.calls, /systemctl restart mamori-agent\.service/);
  assert.match(done.calls, /curl .*\/v1\/health/);
});

test("Scenario: an agent that does not answer fails the install", () => {
  const done = install(machine(), { unhealthy: "yes" });
  assert.notEqual(done.status, 0);
  assert.match(done.stderr, /journalctl -u mamori-agent/);
});

test("Scenario: the timers of the configured jobs run, and the others stay off", () => {
  const root = machine();
  writeFileSync(
    join(root, "etc/mamori/agent.yaml"),
    "version: 1\nname: host-a\nstack_root: /srv/example\njobs:\n  netscan:\n    targets_file: /etc/mamori/scan-targets\n",
  );
  const done = install(root);
  assert.equal(done.status, 0, done.stderr);
  assert.match(
    done.calls,
    /systemctl enable --quiet --now mamori-netscan\.timer/,
  );
  assert.match(
    done.calls,
    /systemctl disable --quiet --now mamori-trivy\.timer/,
  );
});

test("Scenario: netscan runs monthly", () => {
  const root = machine();
  assert.equal(install(root).status, 0);
  const timer = read(root, "etc/systemd/system/mamori-netscan.timer");
  assert.match(timer, /^OnCalendar=Sun \*-\*-01\.\.07 02:00:00$/m);
  assert.match(timer, /^Unit=mamori-job@netscan\.service$/m);
});

test("Scenario: the agent installer removes the Greenbone timer of 2.6.0", () => {
  const root = machine();
  const timer = join(root, "etc/systemd/system/mamori-greenbone.timer");
  mkdirSync(join(timer, ".."), { recursive: true });
  writeFileSync(timer, "[Timer]\nUnit=mamori-job@greenbone.service\n");
  const done = install(root);
  assert.equal(done.status, 0, done.stderr);
  assert.match(
    done.calls,
    /systemctl disable --quiet --now mamori-greenbone\.timer\n(.*\n)*systemctl daemon-reload/,
  );
  assert.ok(!existsSync(timer));
});
