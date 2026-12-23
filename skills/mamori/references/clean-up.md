# Clean-up

Clean-up removes what nobody runs any more, so there is less to patch, back up, and expose. List first, show the owner, and delete only what is safe or confirmed.

## Safe without asking

These rebuild themselves or were never in use:

- Dangling images and build cache: `docker image prune --force`, `docker builder prune --force`. On Dokku also `dokku cleanup`.
- Stopped containers that belong to no app: `docker container prune --force`, after checking `docker ps --all --filter status=exited` names no Dokku app being restarted.
- Packages nothing needs: `apt-get autoremove --purge --yes`, and old kernels with it.
- Journal size: `journalctl --vacuum-size=500M`.

## Only after the owner confirms each one

Each of these can hold data or something someone relies on. List them with what they are, their size, and when they last ran, and ask:

- Volumes and Dokku storage mounts: `docker volume ls --filter dangling=true`, `dokku storage:list <app>`. A volume is data; never prune volumes in bulk.
- Dokku apps that are stopped or unreached: `dokku ps:report`, the app's domains, its last deploy and log lines.
- Containers outside Dokku (Compose stacks, `docker run` leftovers): migrate them (see [migrating to Dokku](migrating-to-dokku.md)) or remove them.
- Services on the host that are not part of the base layer (see [Docker and Dokku](docker-and-dokku.md)).
- Listening ports that nothing should publish: compare `ss -tulpn` and `docker ps --format '{{.Names}} {{.Ports}}'` with what the machine serves.

## Report

Name what was removed, how much space it freed (`df -h`, `docker system df`), and what was left because the owner kept it.
