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

const RETIRE = new URL(
  "../skills/mamori/scripts/stack/retire-greenbone.sh",
  import.meta.url,
).pathname;
const MACHINE_PATHS = /(?<![\w./-])\/etc\//g;
const IMAGE = "registry.example.com/community/gvmd:stable@sha256:1111";
const FAKES = `
log() { printf '%s\\n' "$*" >>"\${CALLS}"; }
mountpoint() { [[ -n "\${MOUNTED}" ]]; }
du() { printf '7.1G\\t%s\\n' "\${@: -1}"; }
docker() {
    log "docker $*"
    case "$*" in
    *"config --images"*) echo "${IMAGE}" ;;
    *"config --volumes"*) echo "gvmd_data_vol" ;;
    esac
}
`;

// A 2.6.0 stack host under a temporary root: the Greenbone stack folder, its secret and one exported report.
function host({ timer = false, stack = true } = {}) {
  const root = mkdtempSync(join(tmpdir(), "mamori-retire-"));
  const files = {
    "srv/reports/greenbone/2026-12-06/summary.md": "# Greenbone\n",
    "etc/mamori/secrets/greenbone-admin": "not-a-real-password\n",
  };
  if (stack) {
    files["srv/greenbone/compose.base.yaml"] = "services: {}\n";
    files["srv/greenbone/compose.mamori.yaml"] = "{}\n";
    files["srv/greenbone/data/gvmd_data_vol/x"] = "data\n";
  }
  if (timer) files["etc/systemd/system/mamori-greenbone.timer"] = "[Timer]\n";
  for (const [path, text] of Object.entries(files)) {
    mkdirSync(join(root, path, ".."), { recursive: true });
    writeFileSync(join(root, path), text);
  }
  const script = join(root, "retire-greenbone.sh");
  writeFileSync(
    script,
    readFileSync(RETIRE, "utf8").replace(MACHINE_PATHS, `${root}/etc/`),
  );
  return { root, script };
}

function retire({ root, script }, args, { mounted = "yes" } = {}) {
  const done = spawnSync(
    "bash",
    [
      "-c",
      `source "${script}"\n${FAKES}\nmain "$@"`,
      "-",
      ...args.map((arg) => arg.replace("ROOT", root)),
    ],
    {
      encoding: "utf8",
      env: {
        PATH: "/usr/bin:/bin",
        CALLS: join(root, "calls"),
        MOUNTED: mounted,
      },
    },
  );
  const calls = existsSync(join(root, "calls"))
    ? readFileSync(join(root, "calls"), "utf8")
    : "";
  return { ...done, calls };
}

const there = (root, path) => existsSync(join(root, path));
const REPORT = "srv/reports/greenbone/2026-12-06/summary.md";

test("Scenario: Retiring without --delete stops the stack and removes nothing", () => {
  const machine = host();
  const done = retire(machine, ["ROOT/srv"]);
  assert.equal(done.status, 0, done.stderr);
  assert.match(
    done.calls,
    /^docker compose --project-directory \S+\/srv\/greenbone -f \S+\/compose\.base\.yaml -f \S+\/compose\.mamori\.yaml stop -t 300$/m,
  );
  assert.doesNotMatch(done.calls, / down /);
  assert.match(done.stdout, new RegExp(`image ${IMAGE}`));
  assert.match(done.stdout, /volume gvmd_data_vol/);
  assert.match(done.stdout, /folder \S+\/srv\/greenbone \(7\.1G\)/);
  assert.match(done.stdout, /greenbone-admin/);
  assert.match(done.stdout, /--delete/);
  for (const path of [
    "srv/greenbone/data/gvmd_data_vol/x",
    "etc/mamori/secrets/greenbone-admin",
    REPORT,
  ])
    assert.ok(there(machine.root, path), path);
});

test("Scenario: Retiring with --delete removes the stack and keeps the reports", () => {
  const machine = host();
  const done = retire(machine, ["ROOT/srv", "--delete"]);
  assert.equal(done.status, 0, done.stderr);
  assert.match(done.calls, / down --volumes --rmi all -t 300$/m);
  assert.ok(!there(machine.root, "srv/greenbone"));
  assert.ok(!there(machine.root, "etc/mamori/secrets/greenbone-admin"));
  assert.equal(
    readFileSync(join(machine.root, REPORT), "utf8"),
    "# Greenbone\n",
  );
  assert.match(done.stdout, /reports/);
  const again = retire(machine, ["ROOT/srv", "--delete"]);
  assert.equal(again.status, 0, again.stderr);
  assert.match(again.stdout, /retired already/);
});

test("Scenario: Retiring waits for the new agent installer", () => {
  const machine = host({ timer: true });
  const done = retire(machine, ["ROOT/srv", "--delete"]);
  assert.notEqual(done.status, 0);
  assert.match(done.stderr, /agent\.sh/);
  assert.equal(done.calls, "");
  assert.ok(there(machine.root, "srv/greenbone/compose.mamori.yaml"));
});

test("Scenario: Retiring needs the mounted volume and a known flag", () => {
  const machine = host();
  const locked = retire(machine, ["ROOT/srv", "--delete"], { mounted: "" });
  assert.notEqual(locked.status, 0);
  assert.match(locked.stderr, /not mounted/);
  assert.match(retire(machine, ["ROOT/srv", "--yes"]).stderr, /Usage/);
  assert.match(retire(machine, ["srv"]).stderr, /absolute/);
  assert.ok(!there(machine.root, "calls"));
  assert.ok(there(machine.root, "srv/greenbone/compose.mamori.yaml"));
});

test("Scenario: A host without Greenbone has nothing to retire", () => {
  const machine = host({ stack: false });
  const done = retire(machine, ["ROOT/srv"]);
  assert.equal(done.status, 0, done.stderr);
  assert.match(done.stdout, /retired already/);
  assert.equal(done.calls, "");
});
