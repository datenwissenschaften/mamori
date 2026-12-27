import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { chmodSync, mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";

const ROOT = new URL("../", import.meta.url).pathname;

// A fake gitleaks that prints the given version and records its arguments.
function scanner(version, exit = 0) {
  const folder = mkdtempSync(join(tmpdir(), "mamori-make-"));
  const path = join(folder, "gitleaks");
  writeFileSync(
    path,
    `#!/usr/bin/env bash\nif [[ "$1" == version ]]; then echo ${version}; exit 0; fi\necho "$*" >>"${folder}/calls"\nexit ${exit}\n`,
  );
  chmodSync(path, 0o755);
  return { path, folder };
}

function make(target, variables = {}) {
  const args = [
    "--no-print-directory",
    "-C",
    ROOT,
    target,
    ...Object.entries(variables).map(([k, v]) => `${k}=${v}`),
  ];
  return spawnSync("make", args, { encoding: "utf8" });
}

const calls = (folder) => {
  try {
    return readFileSync(join(folder, "calls"), "utf8");
  } catch {
    return "";
  }
};

test("Scenario: a missing scanner blocks the push like a finding", () => {
  const done = make("scan-secrets", { GITLEAKS: "/nonexistent/gitleaks" });
  assert.notEqual(done.status, 0);
  assert.match(done.stderr + done.stdout, /gitleaks 8\.30\.1 is required/);
});

test("Scenario: a scanner of another version blocks the push", () => {
  const { path, folder } = scanner("8.29.0");
  const done = make("scan-secrets", { GITLEAKS: path });
  assert.notEqual(done.status, 0);
  assert.match(done.stderr + done.stdout, /gitleaks 8\.30\.1 is required/);
  assert.equal(calls(folder), "");
});

test("Scenario: the scan reads only the outgoing commits", () => {
  const { path, folder } = scanner("8.30.1");
  const done = make("scan-secrets", { GITLEAKS: path });
  assert.equal(done.status, 0, done.stderr);
  assert.match(calls(folder), /git --redact --log-opts=HEAD --not --remotes/);
});

test("Scenario: a finding stops the push before git runs", () => {
  const { path } = scanner("8.30.1", 1);
  const git = scanner("unused");
  const done = make("push", { GITLEAKS: path, GIT: git.path });
  assert.notEqual(done.status, 0);
  assert.equal(calls(git.folder), "");
});

test("Scenario: a clean scan pushes", () => {
  const { path } = scanner("8.30.1");
  const git = scanner("unused");
  const done = make("push", { GITLEAKS: path, GIT: git.path });
  assert.equal(done.status, 0, done.stderr);
  assert.match(calls(git.folder), /^push/);
});
