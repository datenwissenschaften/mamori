import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { readdirSync, readFileSync } from "node:fs";
import test from "node:test";

const ROOT = new URL("../", import.meta.url);
const SCHEMA = new URL("contracts/evidence-v1.schema.json", ROOT).pathname;
const EXAMPLES = new URL("contracts/examples/", ROOT);
const INVALID = new URL("tests/fixtures/evidence-invalid/", ROOT);
const CHECKER = ["--from", "check-jsonschema==0.39.0", "check-jsonschema"];

const files = (folder) =>
  readdirSync(folder)
    .filter((name) => name.endsWith(".json"))
    .map((name) => new URL(name, folder).pathname);

// One file per run, so each verdict belongs to one payload.
const valid = (path) =>
  spawnSync("uvx", [...CHECKER, "--schemafile", SCHEMA, path], {
    encoding: "utf8",
  });

test("Scenario: every conformance fixture meets the contract", () => {
  const examples = files(EXAMPLES);
  assert.ok(examples.length >= 11, examples.join("\n"));
  for (const path of examples) {
    const done = valid(path);
    assert.equal(done.status, 0, `${path}\n${done.stdout}${done.stderr}`);
  }
});

test("Scenario: a payload that breaks the contract is rejected", () => {
  for (const path of files(INVALID)) {
    const done = valid(path);
    assert.equal(done.status, 1, `${path} passed\n${done.stdout}`);
    assert.match(done.stdout + done.stderr, /Schema validation errors/, path);
  }
});

test("Scenario: every category the contract names has a fixture", () => {
  const documented = readFileSync(new URL("docs/evidence-api.md", ROOT), "utf8")
    .split("## Categories")[1]
    .split("\n")
    .filter((line) => /^\| `/.test(line))
    .flatMap((line) =>
      [...line.split("|")[1].matchAll(/`([^`]+)`/g)].map((m) => m[1]),
    );
  const fixtures = files(EXAMPLES).map(
    (path) => JSON.parse(readFileSync(path, "utf8")).category,
  );
  assert.ok(documented.length >= 11, documented.join(", "));
  for (const category of documented) {
    const pattern = new RegExp(
      `^${category.replace(/<[^>]+>/g, "[a-z0-9-]+")}$`,
    );
    assert.ok(
      fixtures.some((name) => pattern.test(name)),
      `no fixture for ${category}`,
    );
  }
});
