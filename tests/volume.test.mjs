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

const VOLUME = new URL(
  "../skills/mamori/scripts/stack/secure-volume.sh",
  import.meta.url,
);
const UUID = "11111111-2222-3333-4444-555555555555";
const THP = "Qx5bMZOkIAy1-ahs4iJn-M0rGvCeFY3LHkyhzb_Lnh4";
const TANG = "http://tang.example.com";
const PASSPHRASE = "correct horse battery staple";
// Each fake answers like the real tool; SIGNED devices carry a signature, LUKS devices are LUKS, BOUND ones have Clevis.
const FAKES = `
log() { printf '%s\\n' "$*" >>"\${CALLS}"; }
has() { [[ " $1 " == *" $2 "* ]]; }
blkid() { log "blkid $*"; has "\${SIGNED}" "\${@: -1}"; }
cryptsetup() {
    log "cryptsetup $*"
    case "$1" in
    isLuks) has "\${LUKS}" "\${@: -1}" ;;
    luksFormat) cat >"\${ROOT}/format-key" ;;
    luksUUID) echo ${UUID} ;;
    esac
}
clevis() {
    log "clevis $*"
    case "$2" in
    bind) cat >"\${ROOT}/bind-key" ;;
    list) [[ -z "\${BOUND}" ]] || echo "1: tang '{\\"url\\":\\"${TANG}\\"}'" ;;
    esac
}
mkfs.ext4() { log "mkfs.ext4 $*"; }
losetup() { log "losetup $*"; echo /dev/loop7; }
fallocate() { log "fallocate $*"; : >"\${@: -1}"; }
chattr() { log "chattr $*"; }
lsattr() { if [[ -n "\${IMMUTABLE}" ]]; then echo "----i---------e------- $2"; else echo "--------------e------- $2"; fi; }
# Starting a mount unit mounts it.
mountpoint() { [[ -n "\${STARTED:-}" ]] || has "\${MOUNTED}" "\${@: -1}"; }
systemctl() { log "systemctl $*"; [[ "$1" != start ]] || STARTED=yes; }
apt-get() { log "apt-get $*"; }
`;

function machine() {
  const root = mkdtempSync(join(tmpdir(), "mamori-volume-"));
  const script = readFileSync(VOLUME, "utf8").replace(
    /(?<![\w./-])\/etc\//g,
    `${root}/etc/`,
  );
  writeFileSync(join(root, "secure-volume.sh"), script);
  mkdirSync(join(root, "etc"), { recursive: true });
  mkdirSync(join(root, "data"), { recursive: true });
  writeFileSync(join(root, "etc/crypttab"), "# existing\n");
  writeFileSync(join(root, "etc/fstab"), "UUID=root / ext4 defaults 0 1\n");
  return root;
}

function volume(
  root,
  args,
  {
    input = `${PASSPHRASE}\n`,
    signed = "",
    luks = "",
    bound = "",
    mounted = "",
    immutable = "",
  } = {},
) {
  const done = spawnSync(
    "bash",
    [
      "-c",
      `source "${root}/secure-volume.sh"\n${FAKES}\nmain "$@"`,
      "-",
      ...args,
    ],
    {
      encoding: "utf8",
      input,
      env: {
        PATH: "/usr/bin:/bin",
        CALLS: join(root, "calls"),
        ROOT: root,
        SIGNED: signed,
        LUKS: luks,
        BOUND: bound,
        MOUNTED: mounted,
        IMMUTABLE: immutable,
      },
    },
  );
  const calls = existsSync(join(root, "calls"))
    ? readFileSync(join(root, "calls"), "utf8")
    : "";
  return { ...done, calls };
}

const read = (root, path) => readFileSync(join(root, path), "utf8");
const create = (root, target, options) =>
  volume(
    root,
    ["create", "vault", target, join(root, "srv/vault"), TANG, THP],
    options,
  );

test("Scenario: A volume that already holds data is never formatted", () => {
  const root = machine();
  const done = create(root, "/dev/sdx", { signed: "/dev/sdx" });
  assert.notEqual(done.status, 0);
  assert.match(done.stderr, /already holds a signature/);
  assert.doesNotMatch(done.calls, /luksFormat|mkfs/);
  assert.equal(read(root, "etc/crypttab"), "# existing\n");
});

test("Scenario: An existing container file is never formatted", () => {
  const root = machine();
  writeFileSync(join(root, "data/vault.luks"), "data");
  const done = create(root, `file:${root}/data/vault.luks:1G`);
  assert.notEqual(done.status, 0);
  assert.doesNotMatch(done.calls, /luksFormat|fallocate/);
});

test("Scenario: A disk becomes a LUKS2 volume bound to Tang, with the recovery passphrase only on stdin", () => {
  const root = machine();
  const done = create(root, "/dev/sdx");
  assert.equal(done.status, 0, done.stderr);
  assert.match(
    done.calls,
    /cryptsetup luksFormat --type luks2 --batch-mode --label vault --key-file=- \/dev\/sdx/,
  );
  assert.equal(read(root, "format-key"), PASSPHRASE);
  assert.equal(read(root, "bind-key"), PASSPHRASE);
  assert.ok(
    !done.calls.includes(PASSPHRASE),
    "the passphrase is in an argument",
  );
  assert.match(
    done.calls,
    new RegExp(
      `clevis luks bind -y -k - -d /dev/sdx tang \\{"url":"${TANG}","thp":"${THP}"\\}`,
    ),
  );
  assert.match(done.calls, /mkfs\.ext4 -q -L vault \/dev\/mapper\/vault/);
  assert.match(
    read(root, "etc/crypttab"),
    new RegExp(
      `^vault UUID=${UUID} none luks,_netdev,nofail,x-systemd.device-timeout=180s$`,
      "m",
    ),
  );
  assert.match(
    read(root, "etc/fstab"),
    /^\/dev\/mapper\/vault \S+\/srv\/vault ext4 defaults,_netdev,nofail,x-systemd.device-timeout=180s 0 2$/m,
  );
  assert.match(read(root, "etc/fstab"), /^UUID=root \/ ext4/m);
});

test("Scenario: Nothing writes to an unmounted mountpoint", () => {
  const root = machine();
  const done = create(root, "/dev/sdx");
  const immutable = done.calls.indexOf(`chattr +i ${root}/srv/vault`);
  const mounted = done.calls.indexOf("systemctl start");
  assert.ok(immutable >= 0, done.calls);
  assert.ok(
    immutable < mounted,
    "the mountpoint is immutable before the mount",
  );
  assert.match(
    read(root, "etc/systemd/system/docker.service.d/50-mamori-vault.conf"),
    /^After=\S*srv-vault\.mount$/m,
  );
});

test("Scenario: A file container is attached by its loop unit before it unlocks", () => {
  const root = machine();
  const done = create(root, `file:${root}/data/vault.luks:2G`);
  assert.equal(done.status, 0, done.stderr);
  assert.match(
    done.calls,
    new RegExp(`fallocate -l 2G ${root}/data/vault.luks`),
  );
  assert.match(done.calls, /cryptsetup luksFormat .* \/dev\/loop7/);
  const loop = read(
    root,
    "etc/systemd/system/mamori-loop@vault.service.d/file.conf",
  );
  assert.match(
    loop,
    new RegExp(`^Environment=MAMORI_LOOP_FILE=${root}/data/vault.luks$`, "m"),
  );
  assert.match(loop, new RegExp(`^RequiresMountsFor=${root}/data$`, "m"));
  const unlock = read(
    root,
    "etc/systemd/system/systemd-cryptsetup@vault.service.d/50-mamori-loop.conf",
  );
  assert.match(unlock, /^Requires=mamori-loop@vault\.service$/m);
  assert.match(unlock, /^After=mamori-loop@vault\.service$/m);
  assert.match(
    read(root, "etc/systemd/system/mamori-loop@.service"),
    /losetup --find --nooverlap/,
  );
});

test("Scenario: Bad arguments change nothing", () => {
  for (const [args, input] of [
    [
      ["create", "vault", "/dev/sdx", "/srv/vault", TANG, "short"],
      `${PASSPHRASE}\n`,
    ],
    [
      ["create", "vault", "/dev/sdx", "/srv/vault", "ftp://x", THP],
      `${PASSPHRASE}\n`,
    ],
    [
      ["create", "Vault!", "/dev/sdx", "/srv/vault", TANG, THP],
      `${PASSPHRASE}\n`,
    ],
    [["create", "vault", "/dev/sdx", "srv", TANG, THP], `${PASSPHRASE}\n`],
    [["create", "vault", "/dev/sdx", "/srv/vault", TANG, THP], ""],
    [["format", "vault"], ""],
  ]) {
    const root = machine();
    const done = volume(root, args, { input });
    assert.notEqual(done.status, 0, args.join(" "));
    assert.doesNotMatch(done.calls, /luksFormat|mkfs/, args.join(" "));
  }
});

test("Scenario: Adopt writes only what is missing and never formats", () => {
  const root = machine();
  const mount = join(root, "srv/vault");
  const done = volume(root, ["adopt", "vault", "/dev/sdx", mount], {
    luks: "/dev/sdx",
    bound: "yes",
    mounted: mount,
  });
  assert.equal(done.status, 0, done.stderr);
  assert.doesNotMatch(done.calls, /luksFormat|mkfs|clevis luks bind|chattr/);
  assert.match(done.stdout, /\+vault UUID=/);
  assert.match(done.stdout, /unmount it in a maintenance window/);
  assert.match(read(root, "etc/crypttab"), /^vault UUID=/m);
  const again = volume(root, ["adopt", "vault", "/dev/sdx", mount], {
    luks: "/dev/sdx",
    bound: "yes",
    mounted: mount,
  });
  assert.equal(again.status, 0, again.stderr);
  assert.equal(read(root, "etc/crypttab").match(/^vault /gm).length, 1);
});

test("Scenario: Adopt keeps the host's own crypttab line", () => {
  const root = machine();
  writeFileSync(
    join(root, "etc/crypttab"),
    `vault UUID=${UUID} none luks,_netdev\n`,
  );
  const done = volume(
    root,
    ["adopt", "vault", "/dev/sdx", join(root, "srv/vault")],
    {
      luks: "/dev/sdx",
      bound: "yes",
    },
  );
  assert.equal(done.status, 0, done.stderr);
  assert.equal(
    read(root, "etc/crypttab"),
    `vault UUID=${UUID} none luks,_netdev\n`,
  );
  assert.match(done.stdout, /keeps its crypttab line/);
  assert.match(done.calls, /chattr \+i/);
});

test("Scenario: Adopt refuses a device without LUKS or without a Clevis binding", () => {
  const plain = volume(machine(), ["adopt", "vault", "/dev/sdx", "/srv/vault"]);
  assert.match(plain.stderr, /is not a LUKS device/);
  const unbound = volume(
    machine(),
    ["adopt", "vault", "/dev/sdx", "/srv/vault"],
    {
      luks: "/dev/sdx",
    },
  );
  assert.match(unbound.stderr, /no Clevis binding/);
});

test("Scenario: check fails on a bare mountpoint that is not immutable", () => {
  const root = machine();
  const mount = join(root, "srv/vault");
  mkdirSync(mount, { recursive: true });
  assert.notEqual(volume(root, ["check", mount]).status, 0);
  assert.equal(volume(root, ["check", mount], { immutable: "yes" }).status, 0);
  assert.equal(volume(root, ["check", mount], { mounted: mount }).status, 0);
});
