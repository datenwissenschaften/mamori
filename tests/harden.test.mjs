import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  statSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";

const HARDEN = new URL("../skills/mamori/scripts/harden.sh", import.meta.url);
const STATUS = new URL("../skills/mamori/scripts/status.sh", import.meta.url);
const SERVER_PATHS = ["/etc/", "/var/log/", "/usr/local/"];
const ADMIN_NETWORK = "198.51.100.0/24";
const PEERS = ["203.0.113.10", "203.0.113.20"];
const ALLOWED = [ADMIN_NETWORK, ...PEERS];
const REBOOT_TIME = "04:00";
const OPEN_PORTS = "80,443";
const ARGS = [REBOOT_TIME, OPEN_PORTS, ...ALLOWED];
const WHITELISTED = "parser success, ignored by whitelist (fleet peer)";
const NOT_WHITELISTED = "parser success";
const FAKES = `
apt-get() { echo "apt-get $*" >>"\${CALLS}"; }
curl() { echo "curl $*" >>"\${CALLS}"; }
sh() { echo sh >>"\${CALLS}"; touch "\${REPOSITORY}"; }
dpkg-query() { [[ -n "\${CROWDSEC_VERSION}" ]] && printf %s "\${CROWDSEC_VERSION}"; }
systemctl() {
    case "$1 \${3:-}" in
    "is-active nginx") [[ "\${NGINX}" == active ]] ;;
    "is-active docker") [[ "\${DOCKER}" == active ]] ;;
    "is-active fail2ban") [[ "\${FAIL2BAN}" != inactive ]] ;;
    *) echo "systemctl $*" >>"\${CALLS}" ;;
    esac
}
ufw() {
    case "$1" in status) echo "Status: \${UFW}"; echo "Default: deny (incoming), allow (outgoing), disabled (routed)"; [[ -z "\${UFW_RULES}" ]] || echo "\${UFW_RULES}"; seq 100000 ;; *) echo "ufw $*" >>"\${CALLS}" ;; esac
}
sshd() {
    case "$1" in
    -V) echo "OpenSSH_\${SSHD_VERSION} Ubuntu-3ubuntu13.20, OpenSSL 3.0.13 30 Jan 2024" >&2 ;;
    -t)
        echo "sshd -t" >>"\${CALLS}"
        [[ "\${SSHD_VALID}" == yes ]] && { [[ ! -e "\${SSHD_PENALTY_EXEMPT}" ]] || [[ "\${PENALTY_VALID}" == yes ]]; }
        ;;
    -T)
        printf 'passwordauthentication %s\\nkbdinteractiveauthentication no\\npermitrootlogin %s\\n' "\${PASSWORDS}" "\${ROOT_LOGIN}"
        printf 'clientaliveinterval %s\\nclientalivecountmax %s\\n' \${CLIENT_ALIVE}
        sed -n 's/^PerSourcePenaltyExemptList /persourcepenaltyexemptlist /p' "\${SSHD_PENALTY_EXEMPT}" 2>/dev/null
        seq 100000
        ;;
    esac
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
    ping) [[ "\${FAIL2BAN}" != inactive || -n "\$(grep -x "systemctl restart fail2ban" "\${CALLS}")" ]] ;;
    get) echo "These IP addresses/networks are ignored:"; printf '|- %s\\n' \${IGNORED} ;;
    esac
}
nft() { [[ "\${FORWARD_HOOK}" == yes ]]; }
sysctl() {
    case "$1" in
    --system) echo "sysctl --system" >>"\${CALLS}" ;;
    -n) [[ "\${SYSCTL_APPLIED}" == yes ]] && sed -n "s/^$2 = //p" "\${SYSCTL_FILE}" ;;
    esac
}
ss() {
    [[ "$1" != -tnH ]] || { [[ -z "\${SSH_PEERS}" ]] || echo "\${SSH_PEERS}"; return 0; }
    [[ "\${PORT_8080}" == taken ]] && echo 'LISTEN 0 511 0.0.0.0:8080 0.0.0.0:* users:(("niwa",pid=7,fd=3))'; return 0; }
`;

function server(os = "debian") {
  const root = mkdtempSync(join(tmpdir(), "mamori-"));
  let script = readFileSync(HARDEN, "utf8");
  for (const path of SERVER_PATHS)
    script = script.replaceAll(path, `${root}${path}`);
  writeFileSync(join(root, "harden.sh"), script);
  writeFileSync(join(root, "status.sh"), readFileSync(STATUS, "utf8"));
  mkdirSync(join(root, "etc/crowdsec/acquis.d"), { recursive: true });
  mkdirSync(join(root, "etc/apt/sources.list.d"), { recursive: true });
  mkdirSync(join(root, "var/log"), { recursive: true });
  writeFileSync(join(root, "installed"), "");
  writeFileSync(
    join(root, "etc/os-release"),
    `NAME="Example"
ID=${os}
`,
  );
  writeFileSync(
    join(root, "etc/crowdsec/local_api_credentials.yaml"),
    "url: http://127.0.0.1:8080\nlogin: machine\n",
  );
  return root;
}

function harden(
  root,
  {
    args,
    nginx,
    ignored,
    explain,
    version,
    docker,
    forwardHook,
    ufwState,
    sshdValid,
    passwords,
    port8080,
    sysctlApplied,
    fail2ban,
    sshdVersion,
    penaltyValid,
    rootLogin,
    clientAlive,
    sshPeers,
    ufwRules,
  },
) {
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
        DOCKER: docker,
        FORWARD_HOOK: forwardHook,
        UFW: ufwState,
        SSHD_VALID: sshdValid,
        PASSWORDS: passwords,
        PORT_8080: port8080,
        SYSCTL_APPLIED: sysctlApplied,
        FAIL2BAN: fail2ban,
        SSHD_VERSION: sshdVersion,
        PENALTY_VALID: penaltyValid,
        ROOT_LOGIN: rootLogin,
        CLIENT_ALIVE: clientAlive,
        SSH_PEERS: sshPeers,
        UFW_RULES: ufwRules,
        SYSCTL_FILE: join(root, "etc/sysctl.d/90-mamori.conf"),
      },
    },
  );
  const lines = existsSync(calls)
    ? readFileSync(calls, "utf8").trim().split("\n")
    : [];
  return { status: done.status, stderr: done.stderr, calls: lines };
}

const healthy = {
  args: ARGS,
  nginx: "inactive",
  ignored: ALLOWED,
  explain: WHITELISTED,
  version: "",
  docker: "inactive",
  forwardHook: "no",
  ufwState: "active",
  sshdValid: "yes",
  passwords: "no",
  port8080: "free",
  sysctlApplied: "yes",
  fail2ban: "active",
  sshdVersion: "10.2p1",
  penaltyValid: "yes",
  rootLogin: "no",
  clientAlive: "300 2",
  sshPeers: "0      0      192.0.2.5:22 198.51.100.7:50422",
  ufwRules: "",
};
const PENALTY_EXEMPT = "etc/ssh/sshd_config.d/00-mamori-penalty-exempt.conf";
const read = (root, path) => readFileSync(join(root, path), "utf8");

test("a new server gets CrowdSec with the bouncer and allows every peer in both tools", () => {
  const root = server();
  const { status, stderr, calls } = harden(root, healthy);
  assert.equal(status, 0, stderr);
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
  assert.ok(calls.includes("systemctl restart crowdsec"));
  assert.ok(calls.includes("fail2ban-client reload"));
  const whitelist = read(
    root,
    "etc/crowdsec/parsers/s02-enrich/mamori-allowlist.yaml",
  );
  for (const entry of ALLOWED)
    assert.ok(whitelist.includes(`"${entry}"`), entry);
  assert.equal(
    read(root, "etc/fail2ban/jail.d/zz-mamori-allowlist.local"),
    `[DEFAULT]\nignoreip = 127.0.0.1/8 ::1 ${ALLOWED.join(" ")}\n`,
  );
});

test("an allowlist another tool wrote is kept in Mamori's file, which sorts last, and Mamori 1's file goes", () => {
  const root = server();
  mkdirSync(join(root, "etc/fail2ban/jail.d"), { recursive: true });
  writeFileSync(
    join(root, "etc/fail2ban/jail.d/mamori-allowlist.local"),
    "[DEFAULT]\nignoreip = 127.0.0.1/8\n",
  );
  writeFileSync(
    join(root, "etc/fail2ban/jail.d/suite-allowlist.local"),
    `[DEFAULT]\nignoreip = 127.0.0.1/8 ::1 ${PEERS[0]} 192.0.2.7\n`,
  );
  const { status, stderr } = harden(root, healthy);
  assert.equal(status, 0, stderr);
  assert.ok(
    !existsSync(join(root, "etc/fail2ban/jail.d/mamori-allowlist.local")),
  );
  assert.match(
    read(root, "etc/fail2ban/jail.d/zz-mamori-allowlist.local"),
    new RegExp(
      `^ignoreip = 127.0.0.1/8 ::1 ${ALLOWED.join(" ")} 192.0.2.7$`,
      "m",
    ),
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
  const { status, stderr, calls } = harden(root, {
    ...healthy,
    nginx: "active",
  });
  assert.equal(status, 0, stderr);
  assert.ok(
    calls.every((call) => call.startsWith("apt-get install")),
    calls.join("\n"),
  );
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
    args: [REBOOT_TIME, OPEN_PORTS, "jump.example.com"],
  });
  assert.equal(status, 1);
  assert.match(stderr, /without host bits/);
  assert.deepEqual(calls, []);
});

test("passwords are switched off in a drop-in that sorts first, and sshd checks it before the reload", () => {
  const root = server();
  const { status, stderr, calls } = harden(root, healthy);
  assert.equal(status, 0, stderr);
  const dropIn = read(root, "etc/ssh/sshd_config.d/00-mamori.conf");
  assert.match(dropIn, /^PasswordAuthentication no$/m);
  assert.match(dropIn, /^KbdInteractiveAuthentication no$/m);
  assert.match(dropIn, /^PermitRootLogin no$/m);
  assert.match(dropIn, /^ClientAliveInterval 300$/m);
  assert.match(dropIn, /^ClientAliveCountMax 2$/m);
  assert.match(dropIn, /^LoginGraceTime 60$/m);
  assert.match(dropIn, /^MaxStartups 10:30:60$/m);
  assert.match(
    dropIn,
    /^MACs -umac-64@openssh\.com,umac-64-etm@openssh\.com,umac-128-etm@openssh\.com$/m,
  );
  assert.ok(
    calls.indexOf("sshd -t") < calls.indexOf("systemctl reload ssh"),
    calls.join("\n"),
  );
});

test("an sshd config that does not check out is removed again and nothing is reloaded", () => {
  const root = server();
  const { status, stderr, calls } = harden(root, {
    ...healthy,
    sshdValid: "no",
  });
  assert.equal(status, 1);
  assert.match(stderr, /sshd refused/);
  assert.ok(!existsSync(join(root, "etc/ssh/sshd_config.d/00-mamori.conf")));
  assert.ok(!calls.includes("systemctl reload ssh"));
});

test("sshd still accepting passwords fails the run", () => {
  const { status, stderr } = harden(server(), { ...healthy, passwords: "yes" });
  assert.equal(status, 1);
  assert.match(stderr, /still accepts passwords/);
});

test("the firewall denies by default, opens SSH and the given ports to everyone and every port to trusted addresses", () => {
  const { status, stderr, calls } = harden(server(), healthy);
  assert.equal(status, 0, stderr);
  for (const rule of [
    "ufw default deny incoming",
    "ufw default allow outgoing",
    "ufw allow 22/tcp",
    "ufw allow 80",
    "ufw allow 443",
    ...ALLOWED.map((entry) => `ufw allow from ${entry}`),
    "ufw --force enable",
  ])
    assert.ok(calls.includes(rule), rule);
});

test("none opens only SSH to everyone", () => {
  const { status, stderr, calls } = harden(server(), {
    ...healthy,
    args: [REBOOT_TIME, "none", ...ALLOWED],
  });
  assert.equal(status, 0, stderr);
  const open = calls.filter((call) => /^ufw allow \d/.test(call));
  assert.deepEqual(open, ["ufw allow 22/tcp"]);
});

test("an inactive firewall fails the run", () => {
  const { status, stderr } = harden(server(), {
    ...healthy,
    ufwState: "inactive",
  });
  assert.equal(status, 1);
  assert.match(stderr, /firewall is not active/);
});

test("security updates install by themselves and reboot the machine at the given time", () => {
  const root = server();
  harden(root, healthy);
  const reboot = read(root, "etc/apt/apt.conf.d/52mamori-reboot");
  assert.match(reboot, /Unattended-Upgrade::Automatic-Reboot "true";/);
  assert.match(reboot, /Unattended-Upgrade::Automatic-Reboot-Time "04:00";/);
  const periodic = read(root, "etc/apt/apt.conf.d/20auto-upgrades");
  assert.match(periodic, /APT::Periodic::Unattended-Upgrade "1";/);
});

test("a machine without Docker needs no forward hook", () => {
  const { status, stderr } = harden(server(), {
    ...healthy,
    forwardHook: "no",
  });
  assert.equal(status, 0, stderr);
});

test("a Docker host whose bouncer does not filter forwarded traffic fails the run", () => {
  const { status, stderr } = harden(server(), {
    ...healthy,
    docker: "active",
    forwardHook: "no",
  });
  assert.equal(status, 1);
  assert.match(stderr, /forwarded traffic/);
});

for (const [what, args] of [
  ["a reboot time that is no time of day", ["4am", OPEN_PORTS, ...ALLOWED]],
  ["ports that are no port numbers", [REBOOT_TIME, "80,https", ...ALLOWED]],
  ["no trusted address", [REBOOT_TIME, OPEN_PORTS]],
]) {
  test(`${what} is rejected before anything changes`, () => {
    const { status, stderr, calls } = harden(server(), { ...healthy, args });
    assert.equal(status, 1);
    assert.deepEqual(calls, []);
  });
}

test("another program on port 8080 moves CrowdSec's local API before CrowdSec and its bouncer are installed", () => {
  const root = server();
  const { status, stderr } = harden(root, { ...healthy, port8080: "taken" });
  assert.equal(status, 0, stderr);
  assert.match(
    read(root, "etc/crowdsec/config.yaml.local"),
    /listen_uri: 127\.0\.0\.1:6464/,
  );
  assert.match(
    read(root, "etc/crowdsec/bouncers/crowdsec-firewall-bouncer.yaml.local"),
    /^api_url: http:\/\/127\.0\.0\.1:6464\/$/m,
  );
  assert.match(
    read(root, "etc/crowdsec/local_api_credentials.yaml"),
    /^url: http:\/\/127\.0\.0\.1:6464$/m,
  );
});

test("a free port 8080 leaves CrowdSec's local API where it is", () => {
  const root = server();
  harden(root, healthy);
  assert.ok(!existsSync(join(root, "etc/crowdsec/config.yaml.local")));
  assert.match(
    read(root, "etc/crowdsec/local_api_credentials.yaml"),
    /^url: http:\/\/127\.0\.0\.1:8080$/m,
  );
});

test("the kernel hides its addresses and logs, refuses redirects and source routes, and keeps forwarding for Docker", () => {
  const root = server();
  const { status, stderr, calls } = harden(root, healthy);
  assert.equal(status, 0, stderr);
  const settings = read(root, "etc/sysctl.d/90-mamori.conf");
  for (const line of [
    "kernel.kptr_restrict = 2",
    "kernel.dmesg_restrict = 1",
    "kernel.unprivileged_bpf_disabled = 1",
    "fs.protected_regular = 2",
    "fs.suid_dumpable = 0",
    "net.ipv4.conf.all.accept_redirects = 0",
    "net.ipv4.conf.all.send_redirects = 0",
    "net.ipv4.conf.all.accept_source_route = 0",
    "net.ipv4.tcp_syncookies = 1",
    "net.ipv4.conf.all.secure_redirects = 0",
    "net.ipv4.conf.default.secure_redirects = 0",
    "net.ipv4.conf.default.accept_source_route = 0",
    "net.ipv6.conf.default.accept_source_route = 0",
    "net.ipv4.conf.default.log_martians = 1",
  ])
    assert.ok(settings.includes(line), line);
  assert.ok(!/ip_forward|rp_filter/.test(settings), settings);
  assert.ok(calls.includes("sysctl --system"));
});

test("kernel settings the kernel did not take fail the run", () => {
  const { status, stderr } = harden(server(), {
    ...healthy,
    sysctlApplied: "no",
  });
  assert.equal(status, 1);
  assert.match(stderr, /kernel/);
});

test("Raspberry Pi OS 32-bit installs updates from Raspbian and the Raspberry Pi Foundation", () => {
  const root = server("raspbian");
  harden(root, healthy);
  const origins = read(root, "etc/apt/apt.conf.d/51mamori-raspbian-origins");
  assert.match(
    origins,
    /"origin=Raspbian,codename=\$\{distro_codename\},label=Raspbian";/,
  );
  assert.match(
    origins,
    /"origin=Raspberry Pi Foundation,codename=\$\{distro_codename\},label=Raspberry Pi Foundation";/,
  );
  const debian = server();
  harden(debian, healthy);
  assert.ok(
    !existsSync(join(debian, "etc/apt/apt.conf.d/51mamori-raspbian-origins")),
  );
});

test("a second run on Raspberry Pi OS changes nothing", () => {
  const root = server("raspbian");
  harden(root, healthy);
  const { status, stderr, calls } = harden(root, healthy);
  assert.equal(status, 0, stderr);
  assert.ok(
    calls.every((call) => call.startsWith("apt-get install")),
    calls.join("\n"),
  );
});

test("without auth.log fail2ban reads sshd from the journal", () => {
  const root = server();
  harden(root, healthy);
  assert.equal(
    read(root, "etc/fail2ban/jail.d/mamori-sshd-journal.local"),
    "[sshd]\nbackend = systemd\n",
  );
  const other = server();
  writeFileSync(join(other, "var/log/auth.log"), "");
  harden(other, healthy);
  assert.ok(
    !existsSync(join(other, "etc/fail2ban/jail.d/mamori-sshd-journal.local")),
  );
});

test("a fail2ban that could not start is restarted instead of reloaded", () => {
  const { status, stderr, calls } = harden(server(), {
    ...healthy,
    fail2ban: "inactive",
  });
  assert.equal(status, 0, stderr);
  assert.ok(calls.includes("systemctl restart fail2ban"), calls.join("\n"));
  assert.ok(!calls.includes("fail2ban-client reload"));
});

test("the status report is installed with a timer 5 minutes after boot and every 6 hours", () => {
  const root = server();
  const { status, stderr, calls } = harden(root, healthy);
  assert.equal(status, 0, stderr);
  assert.equal(
    read(root, "usr/local/lib/mamori/status.sh"),
    readFileSync(STATUS, "utf8"),
  );
  const service = read(root, "etc/systemd/system/mamori-status.service");
  assert.match(service, /^Type=oneshot$/m);
  assert.ok(
    service.includes(`ExecStart=${root}/usr/local/lib/mamori/status.sh`),
  );
  const timer = read(root, "etc/systemd/system/mamori-status.timer");
  assert.match(timer, /^OnBootSec=5min$/m);
  assert.match(timer, /^OnUnitActiveSec=6h$/m);
  assert.match(timer, /^WantedBy=timers\.target$/m);
  assert.ok(
    calls.indexOf("systemctl daemon-reload") <
      calls.indexOf("systemctl enable --quiet --now mamori-status.timer"),
    calls.join("\n"),
  );
});

test("a sshd that still lets root in fails the run", () => {
  const { status, stderr } = harden(server(), {
    ...healthy,
    rootLogin: "prohibit-password",
  });
  assert.equal(status, 1);
  assert.match(stderr, /root/);
});

for (const version of ["9.8p1", "10.2p1"]) {
  test(`OpenSSH ${version} exempts the trusted addresses from penalties in its own drop-in, checked before the reload`, () => {
    const root = server();
    const { status, stderr, calls } = harden(root, {
      ...healthy,
      sshdVersion: version,
    });
    assert.equal(status, 0, stderr);
    assert.equal(
      read(root, PENALTY_EXEMPT),
      `PerSourcePenaltyExemptList ${ALLOWED.join(",")}\n`,
    );
    assert.ok(
      calls.lastIndexOf("sshd -t") < calls.indexOf("systemctl reload ssh"),
      calls.join("\n"),
    );
  });
}

for (const version of ["9.6p1", "8.4p1"]) {
  test(`OpenSSH ${version} gets no penalty exemption, and a leftover one goes`, () => {
    const root = server();
    harden(root, healthy);
    assert.ok(existsSync(join(root, PENALTY_EXEMPT)));
    const { status, stderr } = harden(root, {
      ...healthy,
      sshdVersion: version,
    });
    assert.equal(status, 0, stderr);
    assert.ok(!existsSync(join(root, PENALTY_EXEMPT)));
    assert.ok(existsSync(join(root, "etc/ssh/sshd_config.d/00-mamori.conf")));
  });
}

test("a penalty exemption sshd refuses is removed again, and the keys-only rules stay", () => {
  const root = server();
  const { status, stderr } = harden(root, {
    ...healthy,
    penaltyValid: "no",
  });
  assert.equal(status, 0, stderr);
  assert.match(stderr, /exemption/);
  assert.ok(!existsSync(join(root, PENALTY_EXEMPT)));
  assert.match(
    read(root, "etc/ssh/sshd_config.d/00-mamori.conf"),
    /^PasswordAuthentication no$/m,
  );
});

test("a network and a port left out of the next run lose their firewall rules", () => {
  const root = server();
  harden(root, healthy);
  const { status, stderr, calls } = harden(root, {
    ...healthy,
    args: [REBOOT_TIME, "80", ADMIN_NETWORK],
    ignored: [ADMIN_NETWORK],
  });
  assert.equal(status, 0, stderr);
  const deleted = calls.filter((call) => call.startsWith("ufw delete "));
  assert.deepEqual(deleted, [
    "ufw delete allow 443",
    ...PEERS.map((peer) => `ufw delete allow from ${peer}`),
  ]);
});

for (const [values, passes] of [
  ["300 3", true],
  ["900 1", true],
  ["0 3", false],
  ["300 0", false],
  ["901 3", false],
  ["300 4", false],
]) {
  test(`sshd keepalive ${values} ${passes ? "passes" : "fails the run"}`, () => {
    const { status, stderr } = harden(server(), {
      ...healthy,
      clientAlive: values,
    });
    assert.equal(status, passes ? 0 : 1, stderr);
    if (!passes) assert.match(stderr, /ClientAlive/);
  });
}

test("only root reads sshd's and cron's configuration", () => {
  const root = server();
  const files = [
    "etc/ssh/sshd_config",
    "etc/ssh/sshd_config.d/50-cloud-init.conf",
    "etc/crontab",
  ];
  const folders = ["etc/cron.d", "etc/cron.daily"];
  for (const folder of [...folders, "etc/ssh/sshd_config.d"])
    mkdirSync(join(root, folder), { recursive: true, mode: 0o755 });
  for (const file of files)
    writeFileSync(join(root, file), "", { mode: 0o644 });
  const { status, stderr } = harden(root, healthy);
  assert.equal(status, 0, stderr);
  const mode = (path) => statSync(join(root, path)).mode & 0o777;
  for (const file of [...files, "etc/ssh/sshd_config.d/00-mamori.conf"])
    assert.equal(mode(file), 0o600, file);
  for (const folder of folders) assert.equal(mode(folder), 0o700, folder);
});

test("unused network protocols cannot be loaded and core dumps are off", () => {
  const root = server();
  const { status, stderr } = harden(root, healthy);
  assert.equal(status, 0, stderr);
  const modules = read(root, "etc/modprobe.d/90-mamori.conf");
  for (const module of ["dccp", "tipc", "rds", "sctp"]) {
    assert.match(modules, new RegExp(`^install ${module} /bin/false$`, "m"));
    assert.match(modules, new RegExp(`^blacklist ${module}$`, "m"));
  }
  assert.equal(
    read(root, "etc/security/limits.d/90-mamori.conf"),
    "* hard core 0\n",
  );
});

test("a failed status report is retried after 5 minutes, at most 3 times an hour", () => {
  const root = server();
  harden(root, healthy);
  const service = read(root, "etc/systemd/system/mamori-status.service");
  assert.match(service, /^Restart=on-failure$/m);
  assert.match(service, /^RestartSec=5min$/m);
  assert.match(service, /^StartLimitIntervalSec=1h$/m);
  assert.match(service, /^StartLimitBurst=4$/m);
});

const TRUSTED_ONLY = ["--ssh-from=trusted", ...ARGS];
const CONTAINERS = "172.17.0.0/16";
const sshOpenToEveryone = (calls) => calls.includes("ufw allow 22/tcp");

test("without --ssh-from SSH stays open to everyone", () => {
  const { status, stderr, calls } = harden(server(), healthy);
  assert.equal(status, 0, stderr);
  assert.ok(sshOpenToEveryone(calls));
});

test("--ssh-from=trusted leaves SSH to the trusted addresses, which reach every port", () => {
  const { status, stderr, calls } = harden(server(), {
    ...healthy,
    args: TRUSTED_ONLY,
  });
  assert.equal(status, 0, stderr);
  assert.ok(!sshOpenToEveryone(calls), calls.join("\n"));
  assert.ok(!calls.some((call) => call.includes("port 22")), calls.join("\n"));
  for (const entry of ALLOWED)
    assert.ok(calls.includes(`ufw allow from ${entry}`), entry);
});

test("an --ssh-from network reaches SSH only and stays bannable", () => {
  const root = server();
  const { status, stderr, calls } = harden(root, {
    ...healthy,
    args: [`--ssh-from=${CONTAINERS}`, ...ARGS],
  });
  assert.equal(status, 0, stderr);
  assert.ok(!sshOpenToEveryone(calls));
  assert.ok(
    calls.includes(`ufw allow from ${CONTAINERS} to any port 22 proto tcp`),
    calls.join("\n"),
  );
  assert.ok(!calls.includes(`ufw allow from ${CONTAINERS}`));
  assert.doesNotMatch(
    read(root, "etc/fail2ban/jail.d/zz-mamori-allowlist.local"),
    /172\.17/,
  );
  assert.doesNotMatch(
    read(root, "etc/crowdsec/parsers/s02-enrich/mamori-allowlist.yaml"),
    /172\.17/,
  );
});

test("a run with --ssh-from deletes the public SSH rule after adding the new rules", () => {
  const root = server();
  harden(root, healthy);
  const { status, stderr, calls } = harden(root, {
    ...healthy,
    args: [`--ssh-from=${CONTAINERS}`, ...ARGS],
  });
  assert.equal(status, 0, stderr);
  const deleted = calls.indexOf("ufw delete allow 22/tcp");
  const added = calls.indexOf(
    `ufw allow from ${CONTAINERS} to any port 22 proto tcp`,
  );
  assert.ok(deleted > added && added >= 0, calls.join("\n"));
  assert.deepEqual(
    calls.filter((call) => call.startsWith("ufw delete ")),
    ["ufw delete allow 22/tcp"],
  );
});

for (const value of ["example.com", "10.0.0.1/8", ""])
  test(`--ssh-from=${value} is rejected before anything changes`, () => {
    const { status, calls } = harden(server(), {
      ...healthy,
      args: [`--ssh-from=${value}`, ...ARGS],
    });
    assert.equal(status, 1);
    assert.deepEqual(calls, []);
  });

test("--ssh-from stops before any change when no SSH session comes from an allowed address", () => {
  const { status, stderr, calls } = harden(server(), {
    ...healthy,
    args: TRUSTED_ONLY,
    sshPeers: "0      0      192.0.2.5:22 192.0.2.99:50422",
  });
  assert.equal(status, 1);
  assert.match(stderr, /lock/);
  assert.deepEqual(calls, []);
});

test("--ssh-from counts an IPv4 client on the IPv6 socket as its IPv4 address", () => {
  const { status, stderr } = harden(server(), {
    ...healthy,
    args: TRUSTED_ONLY,
    sshPeers: [
      "0      0      [::ffff:192.0.2.5]:22 [::ffff:192.0.2.99]:50422",
      "0      0      [::ffff:192.0.2.5]:22 [::ffff:203.0.113.10]:50423",
    ].join("\n"),
  });
  assert.equal(status, 0, stderr);
});

test("--ssh-from from a console, without SSH sessions, goes on", () => {
  const { status, stderr } = harden(server(), {
    ...healthy,
    args: TRUSTED_ONLY,
    sshPeers: "",
  });
  assert.equal(status, 0, stderr);
});

for (const rule of [
  "OpenSSH                    ALLOW       Anywhere",
  "22/tcp (v6)                ALLOW       Anywhere (v6)",
])
  test(`with --ssh-from a foreign rule "${rule.split(" ")[0]}" that keeps SSH public fails the run`, () => {
    const { status, stderr } = harden(server(), {
      ...healthy,
      args: TRUSTED_ONLY,
      ufwRules: rule,
    });
    assert.equal(status, 1);
    assert.match(stderr, /still allows SSH from anywhere/);
    assert.ok(stderr.includes(rule.split(" ")[0]), stderr);
  });

test("a foreign public SSH rule is fine without --ssh-from", () => {
  const { status, stderr } = harden(server(), {
    ...healthy,
    ufwRules: "OpenSSH                    ALLOW       Anywhere",
  });
  assert.equal(status, 0, stderr);
});

const SSH_ONLY = [`--ssh-only-from=${ADMIN_NETWORK}`, ...ARGS];
const sshDenied = (calls, entry) =>
  calls.includes(`ufw prepend deny from ${entry} to any port 22 proto tcp`);

test("--ssh-only-from keeps a trusted address outside the networks off SSH and on every other port", () => {
  const root = server();
  const { status, stderr, calls } = harden(root, {
    ...healthy,
    args: SSH_ONLY,
  });
  assert.equal(status, 0, stderr);
  assert.ok(!sshOpenToEveryone(calls), calls.join("\n"));
  assert.ok(
    calls.includes(`ufw allow from ${ADMIN_NETWORK} to any port 22 proto tcp`),
    calls.join("\n"),
  );
  assert.ok(!sshDenied(calls, ADMIN_NETWORK), calls.join("\n"));
  for (const peer of PEERS) {
    assert.ok(sshDenied(calls, peer), calls.join("\n"));
    assert.ok(calls.includes(`ufw allow from ${peer}`), peer);
  }
  assert.match(
    read(root, "etc/fail2ban/jail.d/zz-mamori-allowlist.local"),
    /203\.0\.113\.10/,
  );
});

test("--ssh-only-from writes no deny for a trusted address inside a listed network", () => {
  const { status, stderr, calls } = harden(server(), {
    ...healthy,
    args: [`--ssh-only-from=${ADMIN_NETWORK},203.0.113.0/24`, ...ARGS],
  });
  assert.equal(status, 0, stderr);
  assert.ok(
    !calls.some((call) => call.startsWith("ufw prepend deny")),
    calls.join("\n"),
  );
});

test("--ssh-only-from stops before any change when the only session comes from a trusted peer outside the networks", () => {
  const { status, stderr, calls } = harden(server(), {
    ...healthy,
    args: SSH_ONLY,
    sshPeers: "0      0      192.0.2.5:22 203.0.113.10:50422",
  });
  assert.equal(status, 1);
  assert.match(stderr, /lock/);
  assert.deepEqual(calls, []);
});

test("a run without --ssh-only-from rolls it back: the deny rules go and SSH is public again", () => {
  const root = server();
  harden(root, { ...healthy, args: SSH_ONLY });
  const { status, stderr, calls } = harden(root, healthy);
  assert.equal(status, 0, stderr);
  assert.ok(sshOpenToEveryone(calls));
  assert.deepEqual(
    calls.filter((call) => call.startsWith("ufw delete ")),
    [
      `ufw delete allow from ${ADMIN_NETWORK} to any port 22 proto tcp`,
      ...PEERS.map(
        (peer) => `ufw delete deny from ${peer} to any port 22 proto tcp`,
      ),
    ],
  );
});

for (const value of ["trusted", "example.com", "10.0.0.1/8", ""])
  test(`--ssh-only-from=${value} is rejected before anything changes`, () => {
    const { status, calls } = harden(server(), {
      ...healthy,
      args: [`--ssh-only-from=${value}`, ...ARGS],
    });
    assert.equal(status, 1);
    assert.deepEqual(calls, []);
  });
