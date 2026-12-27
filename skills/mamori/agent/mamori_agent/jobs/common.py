"""What the scan jobs share: running commands, the report folders, a stack's compose files and the scan targets."""

import ipaddress
import re
import subprocess
from collections.abc import Sequence
from datetime import date
from pathlib import Path
from typing import Protocol

from ..config import Config

HOST_NAME = re.compile(r"^[A-Za-z0-9][A-Za-z0-9.-]{0,252}$")


class CommandError(RuntimeError):
    def __init__(self, argv: Sequence[str], status: int, error: str) -> None:
        super().__init__(f"{argv[0]} exited {status}: {error.strip()[-300:]}")
        self.status = status


class Shell(Protocol):
    def __call__(
        self, argv: Sequence[str], *, stdin: str | None = None, output: Path | None = None, timeout: float | None = None
    ) -> str: ...


def shell(
    argv: Sequence[str], *, stdin: str | None = None, output: Path | None = None, timeout: float | None = None
) -> str:
    """Runs argv without a shell; stdout goes to output when given, else it is returned."""
    if output is not None:
        with output.open("w", encoding="utf-8") as target:
            done = subprocess.run(
                argv, input=stdin, stdout=target, stderr=subprocess.PIPE, text=True, timeout=timeout, check=False
            )
    else:
        done = subprocess.run(argv, input=stdin, capture_output=True, text=True, timeout=timeout, check=False)
    if done.returncode != 0:
        raise CommandError(argv, done.returncode, done.stderr or "")
    return done.stdout or ""


def report_folder(config: Config, category: str, day: date) -> Path:
    folder = Path(config.stack_root) / "reports" / category / day.isoformat()
    folder.mkdir(parents=True, exist_ok=True)
    return folder


def compose(config: Config, stack: str) -> list[str]:
    """docker compose for a stack install.sh wrote; compose.mamori.yaml names the project."""
    folder = Path(config.stack_root) / stack
    files = [folder / name for name in ("compose.base.yaml", "compose.mamori.yaml", "compose.host.yaml")]
    if not files[1].exists():
        raise FileNotFoundError(f"{files[1]} is missing: run install.sh {stack} first")
    return [
        "docker",
        "compose",
        "--project-directory",
        str(folder),
        *[arg for file in files if file.exists() for arg in ("-f", str(file))],
    ]


def targets(path: str) -> list[str]:
    """One address, network or host name per line; # starts a comment. Nothing that could pass as an option."""
    found = []
    for line in Path(path).read_text(encoding="utf-8").splitlines():
        target = line.split("#", 1)[0].strip()
        if not target:
            continue
        try:
            ipaddress.ip_network(target, strict=False)
        except ValueError:
            if not HOST_NAME.match(target):
                raise ValueError(f"{path} holds {target!r}, which is no address, network or host name") from None
        found.append(target)
    if not found:
        raise ValueError(f"{path} names no target")
    return found
