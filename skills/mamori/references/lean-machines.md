# Lean machines

Every installed package is something to patch, and every running service is something to attack and to wait for at boot. A server or a home server runs its base layer and its apps, nothing else.

## Remove what a server never needs

`slim.sh plan` lists, without changing anything:

- desktops, display servers and managers, VNC servers, browsers and desktop apps, which a server never needs, even while their services run;
- printing, Bluetooth and modem packages, which go only while their service does not run;
- everything that only those packages pulled in.

`slim.sh apply` removes them and boots the machine into `multi-user.target`. It refuses before changing anything when the removal would take the package of a running service; keep such a package by naming it (`slim.sh apply bluez`), or stop its service first. A kept package stays with everything it needs: apt marks it as manually installed. When it depends on a package that goes, `slim.sh` refuses and names it; keep that package too. A failed `apt-get -s` stops the run with apt's message.

- Check what still uses a device before removing it. A home controller can drive Bluetooth devices through the host's D-Bus without anything being paired: look for containers that mount `/run/dbus` or use the host network (`docker inspect --format '{{.HostConfig.NetworkMode}} {{range .Mounts}}{{.Source}} {{end}}' <container>`).
- Reboot after a large removal and prove a fresh login, DNS, and every app, as after a catch-up upgrade (see [updates and reboots](updates-and-reboots.md)).

## Services

List what runs and what starts at boot: `systemctl list-units --type=service --state=running` and `systemd-analyze blame`. Disable what nothing uses with `systemctl disable --now <unit>`, after checking nothing depends on it (`systemctl list-dependencies --reverse <unit>`). Keep the base layer (see [Docker and Dokku](docker-and-dokku.md)).

## Raspberry Pi

- Headless: `gpu_mem=16` in `/boot/firmware/config.txt` gives the memory back to the system.
- A wired Pi that uses neither radio can turn them off with `dtoverlay=disable-wifi` and `dtoverlay=disable-bt`. Check for Bluetooth users first, as above.
- Keep logs small (`SystemMaxUse=200M` in a `journald.conf.d` drop-in) and Docker data on an SSD where possible, so the SD card lasts.

## Verify

`dpkg-query --show | wc -l` and `systemctl list-units --type=service --state=running | wc -l` before and after, `systemd-analyze` for the boot time, and `free -h` for the memory given back.
