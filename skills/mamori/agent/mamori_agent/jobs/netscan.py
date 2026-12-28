"""nmap with the vulners script over the scan targets, then nuclei on the open ports nmap found, monthly: the
external vulnerability check of the internet-facing hosts.

Peers are other machines that check this fleet's public ports from outside (a forced-command ssh key that prints
nmap XML), so a scan from inside never trips the targets' own CrowdSec or fail2ban. nuclei runs from an image pinned
by digest, which changes only with a Mamori release; nmap updates with the distribution.
"""

import shutil
from collections.abc import Callable
from datetime import date
from pathlib import Path

from ..runner import Context, Outcome
from . import reports
from .common import CommandError, Shell, report_folder, shell, targets

NUCLEI_IMAGE = (
    "docker.io/projectdiscovery/nuclei:v3.11.1@sha256:582d5546902e67052097cb2d07296c642d50a1afc5e44623cb038845df9a32eb"
)
NMAP_TIMEOUT = 6 * 3600
PEER_TIMEOUT = 1800
NUCLEI_TIMEOUT = 4 * 3600


class Netscan:
    def __init__(self, run: Shell = shell, today: Callable[[], date] = date.today) -> None:
        self.shell = run
        self.today = today

    def run(self, context: Context) -> Outcome:
        job = context.config.jobs.netscan
        if job is None:
            return Outcome(ok=False, message="jobs.netscan is not configured")
        try:
            hosts = targets(job.targets_file)
        except (OSError, ValueError) as error:
            return Outcome(ok=False, message=f"no scan targets: {error}")
        notes: list[str] = []
        nm = report_folder(context.config, "nmap", self.today())
        self.shell(
            [
                "nmap",
                "-sV",
                "--script",
                "vulners",
                "-T3",
                "--max-retries",
                "2",
                "-oX",
                str(nm / "nmap.xml"),
                "-oN",
                str(nm / "nmap.txt"),
                *hosts,
            ],
            timeout=NMAP_TIMEOUT,
        )
        for peer in job.peers:
            part = nm / f"peer-{peer.name}.xml.part"
            try:
                self.shell(peer.command, output=part, timeout=PEER_TIMEOUT)
                part.rename(nm / f"peer-{peer.name}.xml")
            except (CommandError, OSError):
                part.unlink(missing_ok=True)
                notes.append(f"the public port check from {peer.name} failed")
        found = reports.nmap(nm)
        nu = report_folder(context.config, "nuclei", self.today())
        shutil.copyfile(nm / "open-tcp.txt", nu / "targets.txt")
        templates = Path(context.config.stack_root) / "netscan" / "nuclei-templates"
        templates.mkdir(parents=True, exist_ok=True)
        nuclei = [
            "docker",
            "run",
            "--rm",
            "--network",
            "host",
            "-v",
            f"{nu}:/work",
            "-v",
            f"{templates}:/root/nuclei-templates",
            NUCLEI_IMAGE,
        ]
        try:
            self.shell([*nuclei, "-update-templates", "-silent"], timeout=PEER_TIMEOUT)
        except CommandError:
            notes.append("the nuclei template update failed, the cached templates were used")
        if (nu / "targets.txt").read_text(encoding="utf-8").strip():
            try:
                self.shell(
                    [
                        *nuclei,
                        "-l",
                        "/work/targets.txt",
                        "-rl",
                        str(job.nuclei_rate),
                        "-c",
                        "10",
                        "-timeout",
                        "10",
                        "-omit-raw",
                        "-jsonl",
                        "-silent",
                        "-no-color",
                        "-disable-update-check",
                        "-o",
                        "/work/nuclei.raw.jsonl",
                    ],
                    timeout=NUCLEI_TIMEOUT,
                )
            except CommandError as error:
                notes.append(f"nuclei: {error}")
        findings = reports.nuclei(nu)
        message = f"nmap {dict(found)}, nuclei {dict(findings)}" + "".join(f"; {note}" for note in notes)
        return Outcome(ok=True, message=message, details={"nmap": found, "nuclei": findings})
