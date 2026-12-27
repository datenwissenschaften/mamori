"""Trivy over every local image, weekly. Each image is saved to an archive in the Trivy stack's scan folder and
scanned with --input, so the scanner's container never gets the Docker socket. Vulnerabilities only: Trivy's secret
scanner would copy secrets into the report."""

import json
import re
from collections.abc import Callable
from datetime import date
from pathlib import Path

from ..runner import Context, Outcome
from . import reports
from .common import CommandError, Shell, compose, report_folder, shell

SAFE = re.compile(r"[^A-Za-z0-9._-]")
IMAGE_TIMEOUT = 3600


def image_name(row: str) -> str:
    """repository:tag, or repository@digest for an image pulled by digest only (docker lists its tag as <none>,
    and every image Mamori pins is one); a dangling image has neither and is skipped."""
    repository, tag, digest = (row.split() + ["<none>"] * 3)[:3]
    if repository == "<none>":
        return ""
    if tag != "<none>":
        return f"{repository}:{tag}"
    return f"{repository}@{digest}" if digest.startswith("sha256:") else ""


class Trivy:
    def __init__(self, run: Shell = shell, today: Callable[[], date] = date.today) -> None:
        self.shell = run
        self.today = today

    def run(self, context: Context) -> Outcome:
        stack = compose(context.config, "trivy")
        listed = self.shell(["docker", "images", "--digests", "--format", "{{.Repository}} {{.Tag}} {{.Digest}}"])
        images = sorted({name for row in listed.splitlines() if (name := image_name(row))})
        scan = Path(context.config.stack_root) / "trivy" / "scan"
        scan.mkdir(parents=True, exist_ok=True)
        folder = report_folder(context.config, "trivy", self.today())
        (folder / "images").mkdir(exist_ok=True)
        self.shell([*stack, "run", "--rm", "-T", "trivy", "image", "--download-db-only", "--quiet"])
        failed = []
        for image in images:
            name = SAFE.sub("_", image)
            archive = scan / f"{name}.tar"
            try:
                self.shell(["docker", "save", "-o", str(archive), image], timeout=IMAGE_TIMEOUT)
                found = json.loads(
                    self.shell(
                        [
                            *stack,
                            "run",
                            "--rm",
                            "-T",
                            "trivy",
                            "image",
                            "--input",
                            f"/scan/{archive.name}",
                            "--skip-db-update",
                            "--scanners",
                            "vuln",
                            "--format",
                            "json",
                            "--quiet",
                        ],
                        timeout=IMAGE_TIMEOUT,
                    )
                )
                found["ArtifactName"] = image
                (folder / "images" / f"{name}.json").write_text(json.dumps(found), encoding="utf-8")
            except (CommandError, ValueError) as error:
                failed.append(f"{image} ({error})")
            finally:
                archive.unlink(missing_ok=True)
        counts = reports.trivy(folder)
        message = f"{len(images)} images: {dict(counts)}"
        if failed:
            return Outcome(ok=False, message=f"{message}; not scanned: {', '.join(failed)}", details={"counts": counts})
        return Outcome(ok=True, message=message, details={"counts": counts})
