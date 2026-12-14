import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";

const HARDEN = new URL("../skills/mamori/scripts/harden.sh", import.meta.url);
const SERVER_PATHS = ["/etc/", "/var/log/"];
const ADMIN_NETWORK = "198.51.100.0/24";
const PEERS = ["203.0.113.10", "203.0.113.20"];
const ALLOWED = [ADMIN_NETWORK, ...PEERS];
const WHITELISTED = "parser success, ignored by whitelist (fleet peer)";
const NOT_WHITELISTED = "parser success";
const FAKES = `
apt-get() { echo "apt-get $*" >>"\${CALLS}"; }
curl() { echo "curl $*" >>"\${CALLS}"; }
sh() { echo sh >>"\${CALLS}"; touch "\${REPOSITORY}"; }
dpkg-query() { [[ -n "\${CROWDSEC_VERSION}" ]] && printf %s "\${CROWDSEC_VERSION}"; }
systemctl() {
    case "$1" in is-active) [[ "\${NGINX}" == active ]] ;; *) echo "systemctl $*" >>"\${CALLS}" ;; esac
}
cscli() {
    case "$1 $2" in
    "collections list") printf 'name,status\\n'; sed 's/$/,enabled/' "\${INSTALLED}" ;;
    "collections install") echo "cscli $*" >>"\${CALLS}"; printf '%s\\n' "\${@:3}" >>"\${INSTALLED}" ;;
    "bouncers list") echo "cs-firewall-bouncer-1,2026-12-14T09:08:42Z,crowdsec-firewall-bouncer" ;;
    "explain --type") echo "\${EXPLAIN}" ;;
    esac
}
fail2ban-client() {
    case "$1" in
    reload) echo "fail2ban-client reload" >>"\${CALLS}" ;;
    get) echo "These IP addresses/networks are ignored:"; printf '|- %s\\n' \${IGNORED} ;;
    esac
}
nft() { :; }
`;

function server() {
  const root = mkdtempSync(join(tmpdir(), "mamori-"));
  let script = readFileSync(HARDEN, "utf8");
  for (const path of SERVER_PATHS)
    script = script.replaceAll(path, `${root}${path}`);
  writeFileSync(join(root, "harden.sh"), script);
  mkdirSync(join(root, "etc/crowdsec/acquis.d"), { recursive: true });
  mkdirSync(join(root, "etc/apt/sources.list.d"), { recursive: true });
  mkdirSync(join(root, "var/log"), { recursive: true });
  writeFileSync(join(root, "installed"), "");
  return root;
}

function harden(root, { args, nginx, ignored, explain, version }) {
  const calls = join(root, "calls");
  rmSync(calls, { force: true });
  const done = spawnSync(
    "bash",
    ["-c", `source "${root}/harden.sh"\n${FAKES}\nmain "$@"`, "-", ...args],
    {
      encoding: "utf8",
      env: {
        PATH: "/usr/bin:/bin",
        CALLS: calls,
        INSTALLED: join(root, "installed"),
        NGINX: nginx,
        IGNORED: ignored.join(" "),
        EXPLAIN: explain,
        CROWDSEC_VERSION: version,
      },
    },
  );
  const lines = existsSync(calls)
    ? readFileSync(calls, "utf8").trim().split("\n")
    : [];
  return { status: done.status, stderr: done.stderr, calls: lines };
}

const healthy = {
  args: ALLOWED,
  nginx: "inactive",
  ignored: ALLOWED,
  explain: WHITELISTED,
  version: "",
};
const read = (root, path) => readFileSync(join(root, path), "utf8");

test("a new server gets CrowdSec with the bouncer and allows every peer in both tools", () => {
  const root = server();
  const { status, calls } = harden(root, healthy);
  assert.equal(status, 0);
  assert.ok(calls.includes("sh"));
  assert.ok(
    calls.includes(
      "apt-get install --yes --quiet --no-upgrade crowdsec-firewall-bouncer-nftables",
    ),
  );
  assert.ok(
    calls.includes(
      "cscli collections install crowdsecurity/linux crowdsecurity/sshd",
    ),
  );
  assert.deepEqual(calls.slice(-2), [
    "systemctl restart crowdsec",
    "fail2ban-client reload",
  ]);
  const whitelist = read(
    root,
    "etc/crowdsec/parsers/s02-enrich/mamori-allowlist.yaml",
  );
  for (const entry of ALLOWED)
    assert.ok(whitelist.includes(`"${entry}"`), entry);
  assert.equal(
    read(root, "etc/fail2ban/jail.d/mamori-allowlist.local"),
    `[DEFAULT]\nignoreip = 127.0.0.1/8 ::1 ${ALLOWED.join(" ")}\n`,
  );
});

test("the CrowdSec repository outranks the old Ubuntu Pro package", () => {
  const root = server();
  harden(root, healthy);
  const pin = read(root, "etc/apt/preferences.d/crowdsec");
  assert.match(pin, /Pin: origin packagecloud\.io/);
  assert.match(pin, /Pin-Priority: 600/);
});

test("an old CrowdSec 1.4 stops the run before anything is installed over it", () => {
  const root = server();
  const { status, stderr, calls } = harden(root, {
    ...healthy,
    version: "1.4.6-6~pro",
  });
  assert.equal(status, 1);
  assert.match(stderr, /purge crowdsec/);
  assert.ok(!calls.some((call) => /^apt-get install .*crowdsec/.test(call)));
});

test("a second run changes nothing", () => {
  const root = server();
  harden(root, { ...healthy, nginx: "active" });
  const { status, calls } = harden(root, { ...healthy, nginx: "active" });
  assert.equal(status, 0);
  assert.ok(calls.every((call) => call.startsWith("apt-get install")));
});

test("a server with nginx also watches its access logs", () => {
  const root = server();
  const { calls } = harden(root, { ...healthy, nginx: "active" });
  const collections =
    "crowdsecurity/linux crowdsecurity/sshd crowdsecurity/nginx crowdsecurity/base-http-scenarios";
  assert.ok(calls.includes(`cscli collections install ${collections}`));
  assert.ok(existsSync(join(root, "etc/crowdsec/acquis.d/nginx.yaml")));
});

test("nginx logs that are already read are not read twice", () => {
  const root = server();
  writeFileSync(
    join(root, "etc/crowdsec/acquis.d/setup.nginx.yaml"),
    `filenames:\n  - ${root}/var/log/nginx/*.log\n`,
  );
  harden(root, { ...healthy, nginx: "active" });
  assert.ok(!existsSync(join(root, "etc/crowdsec/acquis.d/nginx.yaml")));
});

test("without auth.log CrowdSec reads sshd from the journal", () => {
  const root = server();
  harden(root, healthy);
  assert.ok(existsSync(join(root, "etc/crowdsec/acquis.d/ssh-journal.yaml")));
  rmSync(join(root, "etc/crowdsec/acquis.d/ssh-journal.yaml"));
  writeFileSync(join(root, "var/log/auth.log"), "");
  harden(root, healthy);
  assert.ok(!existsSync(join(root, "etc/crowdsec/acquis.d/ssh-journal.yaml")));
});

for (const [tool, broken] of [
  ["fail2ban", { ignored: PEERS }],
  ["CrowdSec", { explain: NOT_WHITELISTED }],
]) {
  test(`a peer that ${tool} could ban fails the run`, () => {
    const { status, stderr } = harden(server(), { ...healthy, ...broken });
    assert.equal(status, 1);
    assert.match(stderr, new RegExp(`${tool} could ban ${ADMIN_NETWORK}`));
  });
}

test("a host name is rejected before anything changes", () => {
  const { status, stderr, calls } = harden(server(), {
    ...healthy,
    args: ["jump.example.com"],
  });
  assert.equal(status, 1);
  assert.match(stderr, /without host bits/);
  assert.deepEqual(calls, []);
});
