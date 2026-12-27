"""install.sh's helper for Compose files, run with python3 -I (standard library only).

overlay <project> <stack-folder> <pins-file> <fresh|adopt>  < base configuration (docker compose config --format json)
    Prints compose.mamori.yaml: every service's pinned image, pulled only when missing, and on a fresh install every
    named volume bound into <stack-folder>/data/<volume>, which it creates. Adopt leaves the volumes where they are.
services  < configuration
    Prints the services that run by default, one per line: a service behind a profile is opt-in and is not pinned.
diff <old.json> <new.json>
    Prints the paths where two rendered configurations differ, never their values, which can hold secrets.
    Image digests and the pull policy are expected differences. Exits 1 when any path differs.
"""

import json
import sys
from pathlib import Path
from typing import Any

HEADER = "# Written by Mamori's install.sh: image pins and data folders. Host changes go into compose.host.yaml.\n"


def read_pins(path: Path) -> dict[str, str]:
    pins = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        if line.strip() and not line.startswith("#"):
            service, image = line.split("=", 1)
            pins[service.strip()] = image.strip()
    return pins


def default_services(config: dict[str, Any]) -> list[str]:
    return sorted(name for name, service in config["services"].items() if not service.get("profiles"))


def overlay(base: dict[str, Any], project: str, folder: Path, pins: dict[str, str], fresh: bool) -> dict[str, Any]:
    services = default_services(base)
    missing = sorted(set(services) - set(pins))
    if missing:
        raise SystemExit(f"no pinned image for {', '.join(missing)}")
    found: dict[str, Any] = {
        "name": project,
        "services": {name: {"image": pins[name], "pull_policy": "missing"} for name in services},
    }
    if fresh:
        volumes = {}
        for name, volume in sorted(base.get("volumes", {}).items()):
            if volume.get("external"):
                continue
            data = folder / "data" / name
            data.mkdir(parents=True, exist_ok=True)
            volumes[name] = {"driver": "local", "driver_opts": {"type": "none", "o": "bind", "device": str(data)}}
        if volumes:
            found["volumes"] = volumes
    return found


def normal(config: Any) -> Any:
    """A configuration without what pins change on purpose: image digests and the pull policy."""
    if isinstance(config, dict):
        return {key: normal(value) for key, value in config.items() if key != "pull_policy"}
    if isinstance(config, list):
        return [normal(item) for item in config]
    if isinstance(config, str) and "@sha256:" in config:
        return config.split("@", 1)[0]
    return config


def differences(old: Any, new: Any, path: str = "") -> list[str]:
    if isinstance(old, dict) and isinstance(new, dict):
        found = []
        for key in sorted(set(old) | set(new), key=str):
            where = f"{path}.{key}" if path else str(key)
            if key not in old or key not in new:
                found.append(where)
            else:
                found += differences(old[key], new[key], where)
        return found
    if isinstance(old, list) and isinstance(new, list) and len(old) == len(new):
        pairs = enumerate(zip(old, new, strict=True))
        return [item for i, (a, b) in pairs for item in differences(a, b, f"{path}[{i}]")]
    return [] if old == new else [path]


def main(argv: list[str]) -> int:
    if len(argv) == 5 and argv[0] == "overlay" and argv[4] in ("fresh", "adopt"):
        base = json.load(sys.stdin)
        written = overlay(base, argv[1], Path(argv[2]), read_pins(Path(argv[3])), argv[4] == "fresh")
        sys.stdout.write(HEADER + json.dumps(written, indent=2) + "\n")
        return 0
    if argv == ["services"]:
        sys.stdout.write("".join(f"{name}\n" for name in default_services(json.load(sys.stdin))))
        return 0
    if len(argv) == 3 and argv[0] == "diff":
        old, new = (normal(json.loads(Path(path).read_text(encoding="utf-8"))) for path in argv[1:])
        found = differences(old, new)
        sys.stdout.write("".join(f"{path}\n" for path in found))
        return 1 if found else 0
    sys.stderr.write(__doc__ or "")
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
