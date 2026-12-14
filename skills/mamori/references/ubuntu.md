# Ubuntu

## Ubuntu Pro ships an old CrowdSec

With Ubuntu Pro attached, the ESM archive offers CrowdSec 1.4.x at pin priority 510. That outranks the current release from the CrowdSec repository at the default 500, so `apt-get install crowdsec` installs the old version.

Pin the CrowdSec repository above it:

```text
Package: crowdsec*
Pin: origin packagecloud.io
Pin-Priority: 600
```

Check with `apt-cache policy crowdsec` that the candidate comes from `packagecloud.io`.

An existing 1.4 install upgraded in place keeps dangling hub links, and collections fail to load. Purge it and start clean:

```sh
apt-get purge --yes crowdsec
rm -rf /etc/crowdsec /var/lib/crowdsec
```

Purging drops local decisions and any hand-made configuration, so copy what you need first. `harden.sh` writes the pin and stops with these steps when it finds a 1.4 install.

## Ubuntu 26.04 ships Rust coreutils

Ubuntu 26.04 replaces GNU coreutils with uutils. Most commands behave the same. `install` reading from `/dev/stdin` does not:

```sh
install -D --mode=0644 /dev/stdin /etc/example.conf <<<"$content"   # No such file or directory
```

Write with a redirect, then set mode and group:

```sh
mkdir -p /etc/example
printf '%s\n' "$content" >/etc/example.conf
chmod 0640 /etc/example.conf
chgrp nsd /etc/example.conf
```

For a secret, set `umask 077` before the redirect so the file is never readable by others, even briefly. The same applies to remote writes: `ssh <alias> "sudo sh -c 'umask 077 && cat >/path'"` instead of `sudo install /dev/stdin /path`.
