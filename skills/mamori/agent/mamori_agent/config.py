"""/etc/mamori/agent.yaml as frozen dataclasses: unknown keys, missing values and wrong types stop the start."""

import dataclasses
import os
import types
from pathlib import Path
from typing import Any, TypeVar, Union, get_args, get_origin, get_type_hints

import yaml

PATH = Path("/etc/mamori/agent.yaml")
Argv = tuple[str, ...]


class ConfigError(ValueError):
    pass


@dataclasses.dataclass(frozen=True)
class Hook:
    """A workload paused around a job: argv lists, no shell. ready must exit 0 before stop runs."""

    name: str
    ready: Argv
    stop: Argv
    start: Argv
    max_wait_minutes: int = 60


@dataclasses.dataclass(frozen=True)
class TrivyJob:
    pass


@dataclasses.dataclass(frozen=True)
class Peer:
    """Another machine that checks this fleet's public ports and prints nmap XML (a forced-command ssh key)."""

    name: str
    command: Argv


@dataclasses.dataclass(frozen=True)
class NetscanJob:
    targets_file: str
    nuclei_rate: int = 30
    peers: tuple[Peer, ...] = ()


@dataclasses.dataclass(frozen=True)
class GreenboneJob:
    targets_file: str
    watchdog_gb: float = 2
    max_hours: int = 18
    pause: tuple[str, ...] = ()


@dataclasses.dataclass(frozen=True)
class Jobs:
    trivy: TrivyJob | None = None
    netscan: NetscanJob | None = None
    greenbone: GreenboneJob | None = None


@dataclasses.dataclass(frozen=True)
class Config:
    version: int
    name: str
    stack_root: str
    memory_gate_gb: float = 4
    pause: tuple[Hook, ...] = ()
    jobs: Jobs = Jobs()


T = TypeVar("T")


def _value(kind: Any, value: Any, where: str) -> Any:
    origin, args = get_origin(kind), get_args(kind)
    if origin in (Union, types.UnionType):
        return None if value is None else _value(next(a for a in args if a is not type(None)), value, where)
    if origin is tuple:
        if not isinstance(value, list):
            raise ConfigError(f"{where} must be a list")
        return tuple(_value(args[0], item, f"{where}[{i}]") for i, item in enumerate(value))
    if dataclasses.is_dataclass(kind):
        return build(kind, value, where)  # type: ignore[arg-type]
    if kind is float and isinstance(value, int) and not isinstance(value, bool):
        return float(value)
    if not isinstance(value, kind) or (kind is int and isinstance(value, bool)):
        raise ConfigError(f"{where} must be {kind.__name__}")
    return value


def build(cls: type[T], data: Any, where: str = "config") -> T:
    if not isinstance(data, dict):
        raise ConfigError(f"{where} must be a mapping")
    fields = {field.name: field for field in dataclasses.fields(cls)}  # type: ignore[arg-type]
    hints = get_type_hints(cls)
    for key in data:
        if key not in fields:
            raise ConfigError(f"unknown key {key} in {where}")
    values = {}
    for name, field in fields.items():
        if name in data:
            values[name] = _value(hints[name], data[name], f"{where}.{name}" if where != "config" else name)
        elif field.default is dataclasses.MISSING:
            raise ConfigError(f"{name} is required in {where}" if where != "config" else f"{name} is required")
    return cls(**values)


def load(path: Path = PATH, owner: int = 0) -> Config:
    """The configuration names no secrets itself, but it says what runs as root: only root may write or read it."""
    info = path.stat()
    if info.st_uid != owner or info.st_mode & 0o777 != 0o600:
        raise ConfigError(f"{path} must belong to root with mode 600")
    config = build(Config, yaml.safe_load(path.read_text(encoding="utf-8")))
    if config.version != 1:
        raise ConfigError("version must be 1")
    if not os.path.isabs(config.stack_root):
        raise ConfigError("stack_root must be an absolute path")
    names = [hook.name for hook in config.pause]
    if len(set(names)) != len(names):
        raise ConfigError("pause hooks need unique names")
    if config.jobs.greenbone and set(config.jobs.greenbone.pause) - set(names):
        raise ConfigError("jobs.greenbone.pause names a hook that pause does not define")
    return config
