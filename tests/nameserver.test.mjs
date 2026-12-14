import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import test from "node:test";

const REWRITE = fileURLToPath(
  new URL(
    "../skills/mamori/scripts/nameserver/zones-to-secondary.awk",
    import.meta.url,
  ),
);
const INCLUDE = 'include: "/etc/nsd/nsd.conf.d/*.conf"';
const PATTERN = '    include-pattern: "to-secondary"';
const CONFIG = `server:
    ip-address: 192.0.2.1
    zonesdir: "/etc/nsd/zones"
zone:
    name: "example.com"
    zonefile: "example.com.zone"
zone:
    name: "example.org"
    zonefile: "example.org.zone"
`;

const awk = (config, ...options) =>
  execFileSync("awk", [...options, "-f", REWRITE], {
    input: config,
    encoding: "utf8",
  });

test("every zone notifies and transfers to the secondary", () => {
  const lines = awk(CONFIG).split("\n");
  assert.equal(lines[0], INCLUDE);
  assert.equal(lines.filter((line) => line === PATTERN).length, 2);
  assert.equal(
    lines[lines.indexOf('    zonefile: "example.org.zone"') + 1],
    PATTERN,
  );
});

test("a second rewrite changes nothing", () => {
  const once = awk(CONFIG);
  assert.equal(awk(once), once);
});

test("the zones are listed for the secondary", () => {
  assert.deepEqual(awk(CONFIG, "-v", "list=1").trim().split("\n"), [
    "example.com",
    "example.org",
  ]);
});
