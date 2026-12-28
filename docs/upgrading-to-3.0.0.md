# Upgrading to 3.0.0

3.0.0 removes Greenbone Community Edition: the `install.sh greenbone` stack, the agent's `greenbone` job with its memory gate, watchdog and pause, `mamori-greenbone.timer`, the `memory_gate_gb` and `jobs.greenbone` configuration keys, and the `greenbone` evidence category. Nothing else changes for a host, except that `netscan` now runs on the first Sunday of the month instead of every Sunday.

Why: Mamori uses the smallest tool that meets the need. Greenbone needed about 7 GB of memory, a feed sync of about an hour on every run and a pause of other workloads, and its community images carried the most critical findings of the stack. ISO/IEC 27001 A.8.8 asks for a vulnerability management process, not a particular scanner. Vulnerability coverage stays with:

- Wazuh's vulnerability detection on the agents, for endpoints and servers;
- Trivy over every container image, weekly;
- `netscan`, nmap with vulners and then nuclei on the open ports, as the external check of the internet-facing hosts, monthly. Its `nmap` and `nuclei` reports are the monthly evidence the `greenbone` report was.

## A host without Greenbone

Update the skill and run `agent.sh` again. That is all. To keep `netscan` weekly, add a drop-in with `systemctl edit mamori-netscan.timer`:

```ini
[Timer]
OnCalendar=
OnCalendar=Sun *-*-* 02:00:00
```

## A host that installed Greenbone with 2.6.0

Run these as root on the stack host, with the encrypted volume mounted, while no Greenbone scan runs: `curl --silent --unix-socket /run/mamori/agent.sock http://agent/v1/status` shows no `running` job and no `paused` workload. A restart during a scan would leave its paused workloads to hooks that step 1 may delete.

1. **Configuration.** Delete `memory_gate_gb` and the whole `jobs.greenbone` section from `/etc/mamori/agent.yaml`. A 3.0.0 agent refuses to start while either is there and names both, so the upgrade cannot half-happen. `pause` hooks that only Greenbone used may stay or go; nothing in 3.0.0 runs them.
2. **Agent.** Update the skill and run `agent.sh`. It installs the 3.0.0 agent, stops and deletes `mamori-greenbone.timer`, and proves the API answers.
3. **Look first.** Run `retire-greenbone.sh <stack-root>`. It stops Greenbone's containers (300 s grace) and lists the images, volumes, the folder `<stack-root>/greenbone` with its size, and `/etc/mamori/secrets/greenbone-admin`. It removes nothing.
4. **Remove.** When the list is right, run `retire-greenbone.sh <stack-root> --delete`. It runs `docker compose down --volumes --rmi all`, deletes the stack folder with its data and the admin password file. A second run says Greenbone is retired already.
5. **Vault.** Delete the Greenbone admin password from the vault.

`retire-greenbone.sh` refuses to start while `mamori-greenbone.timer` is still installed, while the stack root is not mounted, and for a folder without `compose.mamori.yaml` (a stack Mamori did not install or adopt: remove that one by hand).

## What stays

- **Exported reports.** `<stack-root>/reports/greenbone/<date>/` (`greenbone.xml`, `greenbone.json`, `summary.md`, `containers.log`) is outside the stack folder, and neither step touches it. Keep it as the evidence of the scans that ran, under the retention your ISMS sets for scan reports.
- **Evidence already posted.** A receiver keeps its `greenbone` rows. The evidence contract stays v1: its schema lists no categories, so a sender that stops sending one needs no receiver change.
- **Pause hooks** in the agent, for the updates planned in 3.1.0.
