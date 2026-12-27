"""Runs jobs safely and keeps a journal of every run.

The runner owns the rules every job shares: the stack root must be mounted (an unmounted volume would let a job
write to the bare root disk), the maintenance lock is held for the whole run, and one job never runs twice at once.
"""

import dataclasses
import json
import logging
import os
import threading
import uuid
from collections.abc import Callable, Sequence
from contextlib import AbstractContextManager
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

from . import lock
from .config import Config
from .pause import Pauser

log = logging.getLogger(__name__)
KEPT_RUNS = 200


@dataclasses.dataclass(frozen=True)
class Paths:
    state: Path = Path("/var/lib/mamori/agent")
    lock: Path = lock.PATH
    socket: Path = Path("/run/mamori/agent.sock")


@dataclasses.dataclass(frozen=True)
class Outcome:
    ok: bool
    message: str
    details: dict[str, Any] = dataclasses.field(default_factory=dict)


@dataclasses.dataclass(frozen=True)
class Context:
    config: Config
    paused: Callable[[Sequence[str]], AbstractContextManager[None]]


@dataclasses.dataclass(frozen=True)
class Job:
    run: Callable[[Context], Outcome]
    exclusive: bool = False


class Refused(RuntimeError):
    """A run that did not start; status is the HTTP answer."""

    def __init__(self, status: int, message: str) -> None:
        super().__init__(message)
        self.status = status


def now() -> str:
    return datetime.now(UTC).isoformat(timespec="seconds")


class Runner:
    def __init__(self, config: Config, paths: Paths, jobs: dict[str, Job],
                 mounted: Callable[[str], bool] = os.path.ismount, poll_seconds: float = 60) -> None:  # fmt: skip
        self.config = config
        self.paths = paths
        self.jobs = jobs
        self.mounted = mounted
        self.pauser = Pauser(config.pause, paths.state / "paused", poll_seconds)
        self.journal = paths.state / "runs.jsonl"
        self.running: set[str] = set()
        self.guard = threading.Lock()

    def recover(self) -> None:
        """At start: resume what a killed run left paused."""
        self.paths.state.mkdir(parents=True, exist_ok=True)
        for name in self.pauser.resume_all():
            log.warning("resumed %s, which a killed run left paused", name)

    def _record(self, run: dict[str, Any]) -> dict[str, Any]:
        self.paths.state.mkdir(parents=True, exist_ok=True)
        with self.journal.open("a", encoding="utf-8") as journal:
            journal.write(json.dumps(run, sort_keys=True) + "\n")
            journal.flush()
            os.fsync(journal.fileno())
        log.info("%s %s: %s", run["job"], run["result"], run["message"])
        return run

    def runs(self, limit: int = 50) -> list[dict[str, Any]]:
        if not self.journal.exists():
            return []
        lines = self.journal.read_text(encoding="utf-8").splitlines()[-min(limit, KEPT_RUNS) :]
        return [json.loads(line) for line in lines]

    def last(self) -> dict[str, dict[str, Any]]:
        return {run["job"]: run for run in self.runs(KEPT_RUNS)}

    def claim(self, name: str) -> Job:
        """Checks what must hold before a run starts, and marks the job running."""
        job = self.jobs.get(name)
        if job is None:
            raise Refused(404, f"no job named {name}")
        if not self.mounted(self.config.stack_root):
            self._refused(name, f"{self.config.stack_root} is not mounted: the encrypted volume is locked or missing")
            raise Refused(503, f"{self.config.stack_root} is not mounted")
        with self.guard:
            if name in self.running:
                raise Refused(409, f"{name} runs already")
            self.running.add(name)
        return job

    def _refused(self, name: str, message: str) -> dict[str, Any]:
        at = now()
        return self._record({"id": uuid.uuid4().hex, "job": name, "started": at, "ended": at,
                             "result": "refused", "message": message, "details": {}})  # fmt: skip

    def run(self, name: str, job: Job) -> dict[str, Any]:
        """Runs a claimed job to its end; never raises."""
        run: dict[str, Any] = {"id": uuid.uuid4().hex, "job": name, "started": now()}
        try:
            with lock.held(self.paths.lock, exclusive=job.exclusive):
                outcome = job.run(Context(self.config, self.pauser.paused))
            run |= {"result": "ok" if outcome.ok else "failed", "message": outcome.message,
                    "details": outcome.details}  # fmt: skip
        except lock.Busy as error:
            run |= {"result": "refused", "message": str(error), "details": {}}
        except Exception as error:  # a job's bug must not kill the agent
            log.exception("%s failed", name)
            run |= {"result": "failed", "message": f"{type(error).__name__}: {error}", "details": {}}
        finally:
            with self.guard:
                self.running.discard(name)
        return self._record(run | {"ended": now()})

    def status(self) -> dict[str, Any]:
        return {
            "name": self.config.name,
            "stack_root": self.config.stack_root,
            "mounted": self.mounted(self.config.stack_root),
            "lock": "free" if lock.free(self.paths.lock) else "busy",
            "running": sorted(self.running),
            "jobs": self.last(),
            "paused": sorted(p.name for p in (self.paths.state / "paused").glob("*")),
        }
