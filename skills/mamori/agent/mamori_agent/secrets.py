"""Secrets are root-only files in /etc/mamori/secrets/, written through a pipe from the vault."""

from pathlib import Path

FOLDER = Path("/etc/mamori/secrets")


def secret(name: str, folder: Path = FOLDER, owner: int = 0) -> str:
    path = folder / name
    info = path.stat()
    if info.st_uid != owner or info.st_mode & 0o777 != 0o600:
        raise PermissionError(f"{path} must belong to root with mode 600")
    return path.read_text(encoding="utf-8").strip()
