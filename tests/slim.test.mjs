import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { existsSync, mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";

const SLIM = new URL("../skills/mamori/scripts/slim.sh", import.meta.url);
const DESKTOP = [
  "lightdm",
  "raspberrypi-ui-mods",
  "chromium",
  "cups",
  "wayvnc",
];
const BASE = ["openssh-server", "docker-ce", "network-manager", "unbound"];
// apt-get -s prints one "Purg" line per package it would remove, dependencies included. A real purge
// removes them from what dpkg-query lists, and set-default changes what get-default answers.
const FAKES = `
dpkg-query() {
    local p
    for p in \${INSTALLED}; do grep -qxF "\${p}" "\${GONE}" 2>/dev/null || echo "\${p}"; done
}
apt-get() {
    local p
    echo "apt-get $*" >>"\${CALLS}"
    if [[ "$1" == -s ]]; then
        for p in \${REMOVED}; do echo "Purg \${p} [1.0]"; done
    else
        for p in \${REMOVED}; do echo "\${p}" >>"\${GONE}"; done
    fi
}
systemctl() {
    case "$1" in
    list-units) for u in \${ACTIVE}; do echo "\${u}.service loaded active running \${u}"; done ;;
    show) echo "/lib/systemd/system/\${2%.service}.service" ;;
    get-default) cat "\${TARGET_FILE}" 2>/dev/null || echo "\${TARGET}" ;;
    set-default) echo "systemctl $*" >>"\${CALLS}"; echo "$2" >"\${TARGET_FILE}" ;;
    *) echo "systemctl $*" >>"\${CALLS}" ;;
    esac
}
owner() {
    case "\${1##*/}" in
    NetworkManager.service) echo network-manager ;;
    ssh.service) echo openssh-server ;;
    docker.service) echo docker-ce ;;
    bluetooth.service) echo bluez ;;
    plymouth-start.service) echo plymouth ;;
    accounts-daemon.service) echo accountsservice ;;
    *) basename "$1" .service ;;
    esac
}
dpkg() { [[ "$1" == -S ]] && echo "$(owner "$2"): $2"; }
`;

function slim(
  args,
  { installed, removed, active, target = "graphical.target" },
) {
  const root = mkdtempSync(join(tmpdir(), "mamori-slim-"));
  const calls = join(root, "calls");
  const done = spawnSync(
    "bash",
    ["-c", `source "${SLIM.pathname}"\n${FAKES}\nmain "$@"`, "-", ...args],
    {
      encoding: "utf8",
      env: {
        PATH: "/usr/bin:/bin",
        CALLS: calls,
        INSTALLED: installed.join(" "),
        REMOVED: removed.join(" "),
        ACTIVE: active.join(" "),
        TARGET: target,
        GONE: join(root, "gone"),
        TARGET_FILE: join(root, "target"),
      },
    },
  );
  const lines = existsSync(calls)
    ? readFileSync(calls, "utf8").trim().split("\n")
    : [];
  return {
    status: done.status,
    stdout: done.stdout,
    stderr: done.stderr,
    calls: lines,
  };
}

const machine = {
  installed: [...DESKTOP, ...BASE, "libgtk-3-0"],
  removed: [...DESKTOP, "libgtk-3-0"],
  active: ["ssh", "docker", "NetworkManager", "unbound", "lightdm"],
};

test("plan lists what would go and changes nothing", () => {
  const { status, stdout, stderr, calls } = slim(["plan"], machine);
  assert.equal(status, 0, stderr);
  for (const name of [...DESKTOP, "libgtk-3-0"])
    assert.match(stdout, new RegExp(name));
  assert.ok(
    calls.every((call) => call.startsWith("apt-get -s")),
    calls.join("\n"),
  );
});

test("apply purges the unneeded packages with what only they needed, and boots without a desktop", () => {
  const { status, stderr, calls } = slim(["apply"], machine);
  assert.equal(status, 0, stderr);
  const purge = calls.find((call) =>
    /^apt-get --yes --quiet --autoremove purge /.test(call),
  );
  assert.ok(purge, calls.join("\n"));
  for (const name of DESKTOP) assert.ok(purge.includes(` ${name}`), name);
  for (const name of BASE) assert.ok(!purge.includes(` ${name}`), name);
  assert.ok(calls.includes("systemctl set-default multi-user.target"));
});

test("a package to keep stays", () => {
  const { calls } = slim(["apply", "cups"], {
    ...machine,
    removed: machine.removed.filter((name) => name !== "cups"),
  });
  const purge = calls.find((call) => call.includes("--autoremove purge"));
  assert.ok(!purge.includes(" cups"), purge);
});

test("a removal that would take a running service's package is refused before anything changes", () => {
  const { status, stderr, calls } = slim(["apply"], {
    ...machine,
    removed: [...machine.removed, "network-manager"],
    active: [...machine.active, "NetworkManager"],
  });
  assert.equal(status, 1);
  assert.match(stderr, /network-manager/);
  assert.ok(
    calls.every((call) => call.startsWith("apt-get -s")),
    calls.join("\n"),
  );
});

test("a machine without anything unneeded changes nothing", () => {
  const { status, stdout, calls } = slim(["apply"], {
    installed: BASE,
    removed: [],
    active: ["ssh"],
    target: "multi-user.target",
  });
  assert.equal(status, 0);
  assert.match(stdout, /nothing to remove/i);
  assert.deepEqual(calls, []);
});

test("an unknown mode is rejected", () => {
  const { status, calls } = slim(["purge"], machine);
  assert.equal(status, 1);
  assert.deepEqual(calls, []);
});

test("Bluetooth that still runs stops the removal, because something may drive devices through it", () => {
  const { status, stderr, calls } = slim(["apply"], {
    ...machine,
    installed: [...machine.installed, "bluez"],
    removed: [...machine.removed, "bluez"],
    active: [...machine.active, "bluetooth"],
  });
  assert.equal(status, 1);
  assert.match(stderr, /bluez bluetooth\.service/);
  assert.ok(
    calls.every((call) => call.startsWith("apt-get -s")),
    calls.join("\n"),
  );
});

test("the desktop's helpers go even while they run: a boot splash, the account service, the graphical package manager", () => {
  const { status, stderr } = slim(["apply"], {
    ...machine,
    removed: [...machine.removed, "plymouth", "accountsservice", "packagekit"],
    active: [
      ...machine.active,
      "plymouth-start",
      "accounts-daemon",
      "packagekit",
    ],
  });
  assert.equal(status, 0, stderr);
});
