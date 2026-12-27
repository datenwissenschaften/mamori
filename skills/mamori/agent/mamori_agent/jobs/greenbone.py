"""Greenbone on demand, monthly: started only with enough memory, workloads paused around it, the feeds synced, a
Full and fast scan of the targets, the report exported, and the stack stopped again with a 300 s grace.

A watchdog stops the stack when available memory falls below watchdog_gb, so a scan never pushes the host into the
OOM killer. The admin password comes from /etc/mamori/secrets/greenbone-admin and reaches gvmd on stdin only.
"""

import dataclasses
import socket
import threading
import time
import xml.etree.ElementTree as ET
from collections.abc import Callable
from datetime import date
from pathlib import Path
from xml.sax.saxutils import escape

from ..runner import Context, Outcome
from ..secrets import secret
from . import reports
from .common import CommandError, Shell, compose, report_folder, shell, targets

FULL_AND_FAST = "daba56c8-73ec-11df-a475-002264764cea"
OPENVAS_SCANNER = "08b69003-5fc2-4037-a479-93b440211c73"
XML_REPORT = "a994b278-1f62-11e1-96ac-406186ea4fc5"
PORT_LIST = "All IANA assigned TCP"
MIN_NVTS = 1000
GIGABYTE_KB = 1024 * 1024
Gmp = Callable[[str], ET.Element]


@dataclasses.dataclass(frozen=True)
class Timing:
    poll: float = 30  # feed checks
    quiet: int = 20  # checks in a row with the feeds complete
    settle: float = 900  # gvmd starts its feed update a while after its start
    sync_limit: float = 8 * 3600
    scan_poll: float = 60
    watchdog: float = 10
    grace: int = 300


class Watchdog(RuntimeError):
    pass


def available_gb() -> float:
    for line in Path("/proc/meminfo").read_text(encoding="utf-8").splitlines():
        if line.startswith("MemAvailable:"):
            return int(line.split()[1]) / GIGABYTE_KB
    raise RuntimeError("/proc/meminfo has no MemAvailable")


def gmp_client(path: Path, password: str) -> Gmp:
    """GMP straight on gvmd's socket, one authenticated connection per command."""

    def exchange(connection: socket.socket, command: str) -> ET.Element:
        connection.sendall(command.encode())
        parser: ET.XMLPullParser[ET.Element] = ET.XMLPullParser(["start", "end"])
        depth, data = 0, b""
        while True:
            chunk = connection.recv(65536)
            if not chunk:
                raise ConnectionError("gvmd closed the connection")
            data += chunk
            parser.feed(chunk)
            for event in parser.read_events():
                depth += 1 if event[0] == "start" else -1
                if depth == 0:
                    return ET.fromstring(data)

    def call(command: str) -> ET.Element:
        with socket.socket(socket.AF_UNIX) as connection:
            connection.settimeout(600)
            connection.connect(str(path))
            login = exchange(
                connection,
                "<authenticate><credentials><username>admin</username>"
                f"<password>{escape(password)}</password></credentials></authenticate>",
            )
            if login.get("status") != "200":
                raise PermissionError(f"GMP login failed: {login.get('status_text', '')}")
            answer = exchange(connection, command)
        if not answer.get("status", "").startswith("2"):
            raise RuntimeError(f"GMP {ET.fromstring(command).tag} failed: {answer.get('status_text', '')}")
        return answer

    return call


class Greenbone:
    def __init__(
        self,
        run: Shell = shell,
        *,
        memory: Callable[[], float] = available_gb,
        gmp: Callable[[Path, str], Gmp] = gmp_client,
        password: Callable[[], str] = lambda: secret("greenbone-admin"),
        today: Callable[[], date] = date.today,
        timing: Timing = Timing(),
    ) -> None:
        self.shell = run
        self.memory = memory
        self.gmp_factory = gmp
        self.password = password
        self.today = today
        self.timing = timing

    def run(self, context: Context) -> Outcome:
        config, job = context.config, context.config.jobs.greenbone
        if job is None:
            return Outcome(ok=False, message="jobs.greenbone is not configured")
        available = self.memory()
        if available <= config.memory_gate_gb:
            return Outcome(
                ok=True,
                message=f"Greenbone not started: {available:.1f} GB available, the gate is {config.memory_gate_gb} GB",
                details={"skipped": "memory"},
            )
        try:
            hosts = targets(job.targets_file)
        except (OSError, ValueError) as error:
            return Outcome(ok=False, message=f"no scan targets: {error}")
        stack = compose(config, "greenbone")
        folder = report_folder(config, "greenbone", self.today())
        low = threading.Event()
        lowest = [available]
        with context.paused(job.pause):
            done = threading.Event()
            try:
                self.shell([*stack, "up", "-d", "--quiet-pull"], timeout=3600)
                watchdog = threading.Thread(
                    target=self._watch, args=(stack, job.watchdog_gb, low, done, lowest), daemon=True
                )
                watchdog.start()
                password = self.password()
                self._set_password(stack, password, low)
                gmp = self.gmp_factory(Path(config.stack_root) / "greenbone/data/gvmd_socket_vol/gvmd.sock", password)
                self._wait_for_feeds(gmp, low)
                state = self._scan(gmp, hosts, job.max_hours, folder, low)
                counts = reports.greenbone(folder)
            except Watchdog:
                return Outcome(
                    ok=False,
                    message=f"watchdog: available memory fell to {lowest[0]:.1f} GB, under "
                    f"{job.watchdog_gb} GB, and the stack was stopped",
                )
            finally:
                done.set()
                self._stop(stack, folder)
        return Outcome(ok=state == "Done", message=f"scan {state}: {dict(counts)}", details={"counts": counts})

    def _watch(
        self, stack: list[str], limit: float, low: threading.Event, done: threading.Event, lowest: list[float]
    ) -> None:
        while not done.wait(self.timing.watchdog):
            available = self.memory()
            lowest[0] = min(lowest[0], available)
            if available < limit:
                low.set()
                self.shell([*stack, "stop", "-t", str(self.timing.grace)], timeout=self.timing.grace + 60)
                return

    def _sleep(self, seconds: float, low: threading.Event) -> None:
        if low.wait(seconds):
            raise Watchdog

    def _set_password(self, stack: list[str], password: str, low: threading.Event) -> None:
        gvmd = [*stack, "exec", "-T", "-u", "gvmd", "gvmd"]
        deadline = time.monotonic() + self.timing.sync_limit
        while True:
            try:
                if "admin" in self.shell([*gvmd, "gvmd", "--get-users"], timeout=120).split():
                    break
            except CommandError:
                pass
            if time.monotonic() > deadline:
                raise TimeoutError("gvmd never listed its admin user")
            self._sleep(self.timing.poll, low)
        self.shell(
            [*gvmd, "sh", "-c", 'read -r p; gvmd --user=admin --new-password="$p"'], stdin=password + "\n", timeout=120
        )

    def _feeds_complete(self, gmp: Gmp) -> bool:
        try:
            if gmp("<get_feeds/>").findall(".//currently_syncing"):
                return False
            nvts = int(gmp(f'<get_configs config_id="{FULL_AND_FAST}"/>').findtext(".//config/nvt_count") or 0)
            cves = int(gmp('<get_info type="cve" filter="rows=1"/>').findtext(".//info_count/filtered") or 0)
        except (OSError, RuntimeError):
            return False
        return nvts > MIN_NVTS and cves > 0

    def _wait_for_feeds(self, gmp: Gmp, low: threading.Event) -> None:
        start, quiet = time.monotonic(), 0
        while True:
            quiet = quiet + 1 if self._feeds_complete(gmp) else 0
            waited = time.monotonic() - start
            if quiet >= self.timing.quiet and waited >= self.timing.settle:
                return
            if waited > self.timing.sync_limit:
                raise TimeoutError(f"the feed sync was not done after {self.timing.sync_limit / 3600:.0f} h")
            self._sleep(self.timing.poll, low)

    def _scan(self, gmp: Gmp, hosts: list[str], max_hours: int, folder: Path, low: threading.Event) -> str:
        day, stamp = self.today().isoformat(), int(time.time())
        port_list = gmp(f'<get_port_lists filter="name=&quot;{PORT_LIST}&quot;"/>').find("port_list")
        if port_list is None:
            raise RuntimeError(f"gvmd has no port list {PORT_LIST}")
        target = gmp(
            f"<create_target><name>mamori {day} {stamp}</name><hosts>{escape(','.join(hosts))}</hosts>"
            f'<port_list id="{port_list.get("id")}"/><alive_tests>Consider Alive</alive_tests>'
            "</create_target>"
        ).get("id")
        task = gmp(
            f'<create_task><name>mamori {day}</name><target id="{target}"/><config id="{FULL_AND_FAST}"/>'
            f'<scanner id="{OPENVAS_SCANNER}"/></create_task>'
        ).get("id")
        report = gmp(f'<start_task task_id="{task}"/>').findtext("report_id")
        deadline, state = time.monotonic() + max_hours * 3600, ""
        while state not in ("Done", "Stopped", "Interrupted"):
            if time.monotonic() > deadline:
                gmp(f'<stop_task task_id="{task}"/>')
                state = f"stopped after {max_hours} h"
                break
            self._sleep(self.timing.scan_poll, low)
            state = gmp(f'<get_tasks task_id="{task}"/>').findtext(".//task/status") or ""
        answer = gmp(
            f'<get_reports report_id="{report}" format_id="{XML_REPORT}" details="1" ignore_pagination="1" '
            'filter="apply_overrides=1 min_qod=70 rows=-1"/>'
        )
        (folder / "greenbone.xml").write_bytes(ET.tostring(answer))
        return state

    def _stop(self, stack: list[str], folder: Path) -> None:
        """Logs first: down removes the containers and their logs."""
        steps = [
            ([*stack, "logs", "--no-color", "-t"], folder / "containers.log"),
            ([*stack, "stop", "-t", str(self.timing.grace)], None),
            ([*stack, "down"], None),
        ]
        for argv, output in steps:
            try:
                self.shell(argv, output=output, timeout=self.timing.grace + 600)
            except (CommandError, OSError):
                continue
