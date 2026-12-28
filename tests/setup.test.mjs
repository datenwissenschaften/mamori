import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { chmodSync, mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import test from "node:test";

const SETUP = fileURLToPath(
  new URL("../skills/mamori/scripts/setup.sh", import.meta.url),
);

// Every ssh call succeeds and is logged; ssh -G names the peer's address.
function setup(...args) {
  const bin = mkdtempSync(join(tmpdir(), "mamori-setup-"));
  const calls = join(bin, "calls");
  writeFileSync(calls, "");
  writeFileSync(
    join(bin, "ssh"),
    `#!/bin/bash
[[ "$1" == -G ]] && { echo "hostname 203.0.113.10"; exit 0; }
cat >/dev/null
echo "ssh $*" >>"${calls}"
`,
  );
  chmodSync(join(bin, "ssh"), 0o755);
  const done = spawnSync("bash", [SETUP, ...args], {
    encoding: "utf8",
    input: "",
    env: { PATH: `${bin}:/usr/bin:/bin` },
  });
  return {
    status: done.status,
    stderr: done.stderr,
    harden: readFileSync(calls, "utf8")
      .split("\n")
      .find((call) => call.includes("harden.sh '")),
  };
}

const RUN = ["server", "04:00", "80,443", "198.51.100.0/24", "peer"];

test("setup.sh passes --ssh-from on to harden.sh", () => {
  const { status, stderr, harden } = setup("--ssh-from=trusted", ...RUN);
  assert.equal(status, 0, stderr);
  assert.match(
    harden,
    /harden\.sh '--ssh-from=trusted' '04:00' '80,443' '198\.51\.100\.0\/24' '203\.0\.113\.10'$/,
  );
});

test("setup.sh without --ssh-from runs harden.sh as before", () => {
  const { status, stderr, harden } = setup(...RUN);
  assert.equal(status, 0, stderr);
  assert.match(
    harden,
    /harden\.sh '04:00' '80,443' '198\.51\.100\.0\/24' '203\.0\.113\.10'$/,
  );
});

test("setup.sh passes --ssh-only-from on to harden.sh", () => {
  const { status, stderr, harden } = setup(
    "--ssh-only-from=198.51.100.0/24",
    ...RUN,
  );
  assert.equal(status, 0, stderr);
  assert.match(
    harden,
    /harden\.sh '--ssh-only-from=198\.51\.100\.0\/24' '04:00' '80,443' '198\.51\.100\.0\/24' '203\.0\.113\.10'$/,
  );
});
