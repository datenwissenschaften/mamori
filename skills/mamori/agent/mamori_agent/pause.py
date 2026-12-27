"""Workloads paused around a job, for example an app that needs the memory a scan takes.

A marker is written before a stop hook runs and removed only after its start hook succeeded, so a run killed in
between leaves the marker, and the next agent start (or the unit's ExecStopPost) resumes the workload.
"""

import logging
import subprocess
import time
from collections.abc import Callable, Iterator, Sequence
from contextlib import contextmanager
from pathlib import Path

from .config import Hook

log = logging.getLogger(__name__)
HOOK_TIMEOUT = 600


class NotReady(RuntimeError):
    pass


def _ok(argv: Sequence[str]) -> bool:
    return subprocess.run(argv, check=False, timeout=HOOK_TIMEOUT, stdin=subprocess.DEVNULL).returncode == 0


class Pauser:
    def __init__(self, hooks: Sequence[Hook], markers: Path, poll_seconds: float = 60,
                 clock: Callable[[], float] = time.monotonic) -> None:  # fmt: skip
        self.hooks = {hook.name: hook for hook in hooks}
        self.markers = markers
        self.poll_seconds = poll_seconds
        self.clock = clock

    def _wait_ready(self, hook: Hook) -> None:
        deadline = self.clock() + hook.max_wait_minutes * 60
        while not _ok(hook.ready):
            if self.clock() >= deadline:
                raise NotReady(f"{hook.name} was not ready within {hook.max_wait_minutes} minutes")
            time.sleep(self.poll_seconds)

    def _stop(self, hook: Hook) -> None:
        self._wait_ready(hook)
        self.markers.mkdir(parents=True, exist_ok=True)
        (self.markers / hook.name).touch()
        if not _ok(hook.stop):
            self.resume(hook.name)
            raise RuntimeError(f"the stop hook of {hook.name} failed")

    def resume(self, name: str) -> bool:
        if _ok(self.hooks[name].start):
            (self.markers / name).unlink(missing_ok=True)
            return True
        log.error("the start hook of %s failed; its marker stays for the next try", name)
        return False

    @contextmanager
    def paused(self, names: Sequence[str]) -> Iterator[None]:
        stopped: list[str] = []
        try:
            for name in names:
                self._stop(self.hooks[name])
                stopped.append(name)
            yield
        finally:
            for name in reversed(stopped):
                self.resume(name)

    def resume_all(self) -> list[str]:
        """Every workload a killed run left paused."""
        left = sorted(marker.name for marker in self.markers.glob("*")) if self.markers.exists() else []
        for name in left:
            if name in self.hooks:
                self.resume(name)
            else:
                log.error("a pause marker names %s, which the configuration no longer defines", name)
        return left
