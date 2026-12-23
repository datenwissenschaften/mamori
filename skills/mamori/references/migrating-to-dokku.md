# Migrating to Dokku

A service started by Docker Compose, `docker run`, or a stack manager becomes a Dokku app, so deploys, restarts, logs, storage, and backups work the same way for every service. Dokku runs on amd64 and arm64, including a Raspberry Pi 4 or 5 with 4 GB.

## One service at a time

1. Read the Compose file: image, environment, volumes, ports, network mode, devices, and dependencies.
2. Create the app from the same image, so nothing changes but who runs it:

   ```sh
   dokku apps:create <app>
   dokku storage:ensure-directory <app>
   dokku storage:mount <app> /var/lib/dokku/data/storage/<app>:/data
   dokku config:set --no-restart <app> KEY=value   # secrets through a pipe, see secrets.md
   dokku git:from-image <app> <image>:<tag>
   ```

3. Ports: `dokku ports:set <app> http:80:<container-port>` behind Dokku's nginx, with a domain or on the LAN. A port that must not be public is not published at all; see [Docker and Dokku](docker-and-dokku.md).
4. A service that needs the host network (multicast discovery, DLNA, streaming to LAN devices) gets `dokku docker-options:add <app> deploy,run "--network host"` and no proxy: `dokku proxy:disable <app>`.
5. Databases become Dokku services (`dokku postgres:create`, with a custom image such as pgvector through `--image` and `--image-version`), then `dokku postgres:link`. Move the data with a dump and restore, not by copying the data directory between versions.
6. Move the data: stop the old container, copy its volume into the app's storage directory with ownership preserved (`rsync -aHAX`), start the app, and check it serves the old data.
7. Remove the old container and its Compose stack only after the app runs, and after the owner confirms (see [clean-up](clean-up.md)).

## What stays on the host

DNS for a home network (Pi-hole, Unbound), the firewall, CrowdSec, fail2ban, WireGuard, and the monitoring agent stay on the host, so the network keeps working when Docker or Dokku breaks.

## Verify

Per app: `dokku ps:report <app>` shows it running, its URL or port answers, its data is the old data, and it survives `dokku ps:restart <app>` and a reboot.
