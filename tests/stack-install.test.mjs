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

const INSTALL = new URL(
  "../skills/mamori/scripts/stack/install.sh",
  import.meta.url,
).pathname;
// curl writes CONTENT, so a checksum that does not match it is a tampered or changed upstream file.
const FAKES = `
log() { printf '%s\\n' "$*" >>"\${CALLS}"; }
mountpoint() { [[ -n "\${MOUNTED}" ]]; }
curl() { log "curl $*"; printf '%s' "\${CONTENT}" >"\${@: -1}"; }
docker() { log "docker $*"; }
sysctl() { log "sysctl $*"; }
`;

function install(
  args,
  { mounted = "yes", content = "tampered", files = {} } = {},
) {
  const root = mkdtempSync(join(tmpdir(), "mamori-stack-"));
  for (const [path, text] of Object.entries(files)) {
    mkdirSync(join(root, path, ".."), { recursive: true });
    writeFileSync(join(root, path), text);
  }
  const done = spawnSync(
    "bash",
    [
      "-c",
      `source "${INSTALL}"\n${FAKES}\nmain "$@"`,
      "-",
      ...args.map((arg) => arg.replace("ROOT", root)),
    ],
    {
      encoding: "utf8",
      env: {
        PATH: "/usr/bin:/bin",
        CALLS: join(root, "calls"),
        MOUNTED: mounted,
        CONTENT: content,
      },
    },
  );
  const calls = existsSync(join(root, "calls"))
    ? readFileSync(join(root, "calls"), "utf8")
    : "";
  return { ...done, calls, root };
}

test("Scenario: a stack is installed only on the mounted volume", () => {
  const done = install(["trivy", "ROOT/srv"], { mounted: "" });
  assert.notEqual(done.status, 0);
  assert.match(done.stderr, /is not mounted/);
  assert.doesNotMatch(done.calls, /^docker /m);
});

test("Scenario: only the known stacks and modes", () => {
  assert.match(install(["nextcloud", "ROOT/srv"]).stderr, /Usage/);
  assert.match(install(["greenbone", "ROOT/srv"]).stderr, /Usage/);
  assert.match(install(["trivy", "ROOT/srv", "reinstall"]).stderr, /Usage/);
  assert.match(install(["trivy", "srv"]).stderr, /absolute/);
});

test("Scenario: a hand-built stack is adopted, never installed over", () => {
  const done = install(["wazuh", "ROOT/srv"], {
    files: { "srv/wazuh/docker-compose.yml": "services: {}\n" },
  });
  assert.notEqual(done.status, 0);
  assert.match(done.stderr, /use adopt/);
  assert.doesNotMatch(done.calls, /^(curl|docker) /m);
});

test("Scenario: an upstream file that does not match its checksum is refused", () => {
  const done = install(["ciso-assistant", "ROOT/srv"]);
  assert.notEqual(done.status, 0);
  assert.match(done.stderr, /checksum/);
  assert.ok(
    !existsSync(join(done.root, "srv/ciso-assistant/compose.base.yaml")),
  );
  assert.doesNotMatch(done.calls, /^docker /m);
});
