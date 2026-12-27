"""The host-wide maintenance lock, the same flock(2) lock as flock(1) in maintenance.sh's units.

Scans and backups hold it shared, updates and reboots exclusively. Nothing waits: a busy lock is an answer.
The kernel releases it when the process dies, so a crash never leaves it held.
"""

import fcntl
import os
from collections.abc import Iterator
from contextlib import contextmanager
from pathlib import Path

PATH = Path("/run/mamori/maintenance.lock")


class Busy(RuntimeError):
    pass


@contextmanager
def held(path: Path, exclusive: bool = False) -> Iterator[None]:
    descriptor = os.open(path, os.O_RDWR | os.O_CREAT | os.O_CLOEXEC, 0o600)
    try:
        try:
            fcntl.flock(descriptor, (fcntl.LOCK_EX if exclusive else fcntl.LOCK_SH) | fcntl.LOCK_NB)
        except BlockingIOError as error:
            raise Busy("the maintenance lock is held by an update, a reboot or apt") from error
        yield
    finally:
        os.close(descriptor)


def free(path: Path) -> bool:
    try:
        with held(path, exclusive=True):
            return True
    except Busy:
        return False
