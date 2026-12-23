# Home machines

A Raspberry Pi or a home server behind the owner's router gets the same baseline as a public server. NAT is no firewall: other devices on the LAN, a compromised IoT gadget, or a forwarded port reach it.

## Arguments

- Trusted: the LAN and the WireGuard network in CIDR form (`setup.sh` takes them comma-separated), and every machine that connects to it (backups, monitoring hubs).
- Open ports: usually `none`. A DNS server for the LAN needs no open port, because the LAN is trusted. A port forwarded on the router is open to everyone and belongs in the list.
- Reboot time: staggered with the machines that depend on it, for example after the public servers.

## Raspberry Pi

- Raspberry Pi OS is Debian. `harden.sh` installs CrowdSec from its own repository; on a 32-bit system (`dpkg --print-architecture` says `armhf`) check first that `apt-cache policy crowdsec` offers a candidate from `packagecloud.io`.
- The default user may still have a password and passwordless sudo. Add the admin key, run `setup.sh`, which refuses to start until a key login works, and check `sudo -l` afterwards.
- CrowdSec's local API defaults to port 8080, which a home machine often serves already (a radio, a dashboard). `harden.sh` then moves the API to `127.0.0.1:6464`; otherwise CrowdSec cannot start and the bouncer fails with `invalid character '<'`, reading the other program's web page.
- SD cards wear out: keep Docker data and Dokku storage on an SSD where possible, and keep `journald` small (see [clean-up](clean-up.md)).
- 4 GB fits Dokku and a handful of apps. Check `free -h` and swap before migrating more.

## Machines that are often off

A GPU server or a lab machine that is switched off most of the time still gets every rule. Its uptime check expects it to be off: alert on the services it should run while it is on, not on the machine being down (see [monitoring](monitoring.md)).
