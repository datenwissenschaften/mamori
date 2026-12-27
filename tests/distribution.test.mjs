import assert from "node:assert/strict";
import { readFileSync, readdirSync, statSync } from "node:fs";
import test from "node:test";

const root = new URL("../", import.meta.url);
const read = (path) => readFileSync(new URL(path, root), "utf8");
const json = (path) => JSON.parse(read(path));
const expectFile = (path) =>
  assert.ok(statSync(new URL(path, root)).isFile(), path);
const pkg = json("package.json");

test("host manifests match the package version and canonical skill", () => {
  assert.equal(pkg.name, "mamori-skill");
  assert.match(pkg.version, /^\d+\.\d+\.\d+$/);
  assert.ok(pkg.files.includes("skills/mamori/"));
  assert.match(read("skills/mamori/SKILL.md"), /^---\r?\nname: mamori\r?\n/);
  for (const path of [
    ".claude-plugin/plugin.json",
    ".codex-plugin/plugin.json",
    ".github/plugin/plugin.json",
  ]) {
    const plugin = json(path);
    assert.equal(plugin.name, "mamori", path);
    assert.equal(plugin.version, pkg.version, path);
    assert.equal((plugin.skills ?? "skills/").replace(/^\.\//, ""), "skills/");
  }
});

test("each marketplace resolves its plugin at the repository root", () => {
  for (const path of [
    ".agents/plugins/marketplace.json",
    ".claude-plugin/marketplace.json",
    ".github/plugin/marketplace.json",
  ]) {
    const marketplace = json(path);
    assert.equal(marketplace.name, "mamori", path);
    assert.equal(marketplace.plugins.length, 1, path);
    const [plugin] = marketplace.plugins;
    assert.equal(plugin.name, "mamori", path);
    assert.equal(plugin.source.path ?? plugin.source, "./", path);
  }
});

test("the Codex plugin ships its artwork", () => {
  const plugin = json(".codex-plugin/plugin.json");
  expectFile(plugin.interface.composerIcon);
  expectFile(plugin.interface.logo);
});

test("SKILL.md links every reference and script", () => {
  const skill = read("skills/mamori/SKILL.md");
  for (const folder of [
    "references",
    "scripts",
    "scripts/nameserver",
    "scripts/stack",
  ]) {
    for (const entry of readdirSync(
      new URL(`skills/mamori/${folder}/`, root),
    )) {
      if (!statSync(new URL(`skills/mamori/${folder}/${entry}`, root)).isFile())
        continue;
      const path = `${folder}/${entry}`;
      assert.ok(skill.includes(`](${path})`), `unlinked ${path}`);
    }
  }
});

test("the status report carries the package version", () => {
  assert.match(
    read("skills/mamori/scripts/status.sh"),
    new RegExp(`^readonly VERSION=${pkg.version.replaceAll(".", "\\.")}$`, "m"),
  );
});

test("the agent carries the package version", () => {
  assert.match(
    read("skills/mamori/agent/mamori_agent/__init__.py"),
    new RegExp(`^VERSION = "${pkg.version.replaceAll(".", "\\.")}"$`, "m"),
  );
});
