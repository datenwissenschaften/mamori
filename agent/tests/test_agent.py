"""Steps for features/agent.feature: a real agent on a temporary Unix socket, jobs that are test doubles."""

import fcntl
import http.client
import json
import os
import socket
import threading
import time
from collections.abc import Iterator
from pathlib import Path
from typing import Any

import pytest
from pytest_bdd import given, parsers, scenarios, then, when

from mamori_agent.api import serve
from mamori_agent.config import Config, ConfigError, Hook, load
from mamori_agent.runner import Context, Job, Outcome, Paths, Runner

scenarios("agent.feature")

VALID = """\
version: 1
name: host-a
stack_root: /srv/mamori
pause:
  - name: app
    ready: [/bin/true]
    stop: [/bin/true]
    start: [/bin/true]
    max_wait_minutes: 5
jobs:
  trivy: {}
"""


class UnixConnection(http.client.HTTPConnection):
    def __init__(self, path: str) -> None:
        super().__init__("agent", timeout=10)
        self.path = path

    def connect(self) -> None:
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.connect(self.path)


class World:
    def __init__(self, tmp: Path) -> None:
        self.tmp = tmp
        self.paths = Paths(state=tmp / "state", lock=tmp / "maintenance.lock", socket=tmp / "agent.sock")
        self.log = tmp / "hooks.log"
        self.jobs: dict[str, Job] = {}
        self.hooks: tuple[Hook, ...] = ()
        self.mounted = True
        self.ran: list[str] = []
        self.release = threading.Event()
        self.saw_shared = False
        self.error: Exception | None = None
        self.answer: tuple[int, dict[str, Any]] = (0, {})
        self.runner: Runner | None = None
        self.held: int | None = None

    def hook(self, words: str, fails: bool = False) -> list[str]:
        return ["/bin/sh", "-c", f"echo '{words}' >>'{self.log}'" + ("; exit 1" if fails else "")]

    def config(self) -> Config:
        return Config(version=1, name="host-a", stack_root=str(self.tmp), pause=self.hooks)

    def start(self) -> None:
        self.runner = Runner(self.config(), self.paths, self.jobs, mounted=lambda _: self.mounted, poll_seconds=0)
        self.runner.recover()
        server = serve(self.runner, self.paths.socket)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.server = server

    def request(self, method: str, path: str) -> tuple[int, dict[str, Any]]:
        connection = UnixConnection(str(self.paths.socket))
        connection.request(method, path)
        response = connection.getresponse()
        body = json.loads(response.read() or b"{}")
        connection.close()
        return response.status, body

    def hooks_ran(self) -> str:
        return ", ".join(self.log.read_text().split("\n")[:-1]) if self.log.exists() else ""


@pytest.fixture
def world(tmp_path: Path) -> Iterator[World]:
    found = World(tmp_path)
    yield found
    if hasattr(found, "server"):
        found.server.shutdown()
        found.server.server_close()
    if found.held is not None:
        os.close(found.held)


def config_file(world: World, text: str, mode: int = 0o600) -> Path:
    path = world.tmp / "agent.yaml"
    path.write_text(text)
    path.chmod(mode)
    return path


@given("a valid configuration file with mode 644", target_fixture="config_path")
def readable_config(world: World) -> Path:
    return config_file(world, VALID, 0o644)


@given(parsers.parse('a configuration file with the key "{key}"'), target_fixture="config_path")
def unknown_key(world: World, key: str) -> Path:
    return config_file(world, VALID.replace("stack_root:", f"{key}:"))


@given(parsers.parse('a configuration file without "{key}"'), target_fixture="config_path")
def missing_key(world: World, key: str) -> Path:
    return config_file(world, "\n".join(line for line in VALID.split("\n") if not line.startswith(key)))


@given(parsers.parse('a configuration file from 2.6.0 with "{key}"'), target_fixture="config_path")
def greenbone_key(world: World, key: str) -> Path:
    line = {"memory_gate_gb": "memory_gate_gb: 4\n", "jobs.greenbone": "  greenbone:\n    targets_file: /x\n"}[key]
    return config_file(world, VALID + line)


@when("the agent loads it")
def loads(world: World, config_path: Path) -> None:
    try:
        load(config_path, owner=os.getuid())
    except ConfigError as error:
        world.error = error


@then(parsers.parse('it refuses with "{message}"'))
def refuses(world: World, message: str) -> None:
    assert world.error is not None
    assert message in str(world.error)


def test_a_valid_configuration_loads(tmp_path: Path) -> None:
    path = tmp_path / "agent.yaml"
    path.write_text(VALID)
    path.chmod(0o600)
    config = load(path, owner=os.getuid())
    assert config.name == "host-a"
    assert config.pause[0].stop == ("/bin/true",)
    assert config.pause[0].max_wait_minutes == 5
    assert config.jobs.trivy is not None
    assert config.jobs.netscan is None


def probe(world: World, kind: str) -> Job:
    def run(context: Context) -> Outcome:
        world.ran.append("probe")
        if kind == "checks the lock":
            exclusive = os.open(world.paths.lock, os.O_RDWR)
            try:
                fcntl.flock(exclusive, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                fcntl.flock(exclusive, fcntl.LOCK_SH | fcntl.LOCK_NB)
                world.saw_shared = True
            finally:
                os.close(exclusive)
        if kind == "waits to be released":
            world.release.wait(10)
        if kind.startswith("pauses"):
            with context.paused(["app"]):
                with world.log.open("a") as log:
                    log.write("job\n")
                if kind.endswith("and fails"):
                    return Outcome(ok=False, message="the job failed")
        return Outcome(ok=kind != "fails", message=kind)

    return Job(run=run)


@given("a running agent")
def running(world: World) -> None:
    world.start()


@given(parsers.parse('a running agent with a job "probe" that {kind}'))
def running_with_job(world: World, kind: str) -> None:
    world.jobs["probe"] = probe(world, kind)
    world.start()


@given(parsers.parse('a running agent whose stack root is not mounted, with a job "probe" that {kind}'))
def running_unmounted(world: World, kind: str) -> None:
    world.mounted = False
    running_with_job(world, kind)


@given(parsers.parse('a running agent with a pause hook "app" and a job "probe" that {kind}'))
def running_with_hook(world: World, kind: str) -> None:
    world.hooks = (
        Hook(name="app", ready=tuple(world.hook("ready app")), stop=tuple(world.hook("stop app")),
             start=tuple(world.hook("start app")), max_wait_minutes=1),
    )  # fmt: skip
    running_with_job(world, kind)


@given(parsers.parse('a running agent with a pause hook "app" that is never ready, and a job "probe" that {kind}'))
def running_never_ready(world: World, kind: str) -> None:
    world.hooks = (
        Hook(name="app", ready=tuple(world.hook("ready app", fails=True)), stop=tuple(world.hook("stop app")),
             start=tuple(world.hook("start app")), max_wait_minutes=0),
    )  # fmt: skip
    running_with_job(world, kind)


@given("an update holds the maintenance lock")
def update_holds(world: World) -> None:
    world.held = os.open(world.paths.lock, os.O_RDWR | os.O_CREAT, 0o600)
    fcntl.flock(world.held, fcntl.LOCK_EX | fcntl.LOCK_NB)


@given(parsers.parse('a pause marker for "{name}" left by a killed run'))
def marker_left(world: World, name: str) -> None:
    world.hooks = (
        Hook(name=name, ready=tuple(world.hook(f"ready {name}")), stop=tuple(world.hook(f"stop {name}")),
             start=tuple(world.hook(f"start {name}")), max_wait_minutes=1),
    )  # fmt: skip
    markers = world.paths.state / "paused"
    markers.mkdir(parents=True)
    (markers / name).write_text("")


@when("the agent starts")
def agent_starts(world: World) -> None:
    world.start()


@when(parsers.parse('the client asks for "{path}"'))
def asks(world: World, path: str) -> None:
    world.answer = world.request("GET", path)


@when(parsers.parse('the client starts the job "{job}" and waits'))
def starts_and_waits(world: World, job: str) -> None:
    world.answer = world.request("POST", f"/v1/jobs/{job}?wait=true")


@when(parsers.parse('the client starts the job "{job}" without waiting'))
def starts(world: World, job: str) -> None:
    status, _ = world.request("POST", f"/v1/jobs/{job}")
    assert status == 202
    for _ in range(100):
        if world.ran:
            return
        time.sleep(0.02)


@then(parsers.parse("the answer is {status:d}"))
def answer_is(world: World, status: int) -> None:
    assert world.answer[0] == status, world.answer


@then(parsers.parse('the answer is {status:d} with result "{result}"'))
def answer_with_result(world: World, status: int, result: str) -> None:
    assert world.answer[0] == status, world.answer
    assert world.answer[1]["result"] == result, world.answer


@then("the socket has mode 600")
def socket_mode(world: World) -> None:
    assert world.paths.socket.stat().st_mode & 0o777 == 0o600


@then(parsers.parse('the runs list holds one "{job}" run with result "{result}"'))
def runs_list(world: World, job: str, result: str) -> None:
    status, body = world.request("GET", "/v1/runs")
    assert status == 200
    assert [(run["job"], run["result"]) for run in body["runs"]] == [(job, result)]


@then(parsers.parse('the status names the last "{job}" run'))
def status_names(world: World, job: str) -> None:
    status, body = world.request("GET", "/v1/status")
    assert status == 200
    assert body["name"] == "host-a"
    assert body["mounted"] is True
    assert body["lock"] == "free"
    assert body["jobs"][job]["result"] == "ok"


@then("the job did not run")
def did_not_run(world: World) -> None:
    assert world.ran == []


@then("the job saw the lock held shared")
def saw_shared(world: World) -> None:
    assert world.saw_shared


@then(parsers.parse('the first run ends "{result}" once released'))
def first_run_ends(world: World, result: str) -> None:
    world.release.set()
    for _ in range(200):
        _, body = world.request("GET", "/v1/runs")
        if body["runs"] and body["runs"][-1]["result"] == result:
            return
        time.sleep(0.02)
    raise AssertionError(body)


@then(parsers.parse('the hooks ran "{order}"'))
def hooks_ran(world: World, order: str) -> None:
    assert world.hooks_ran() == order


@then("no pause marker is left")
def no_marker(world: World) -> None:
    markers = world.paths.state / "paused"
    assert not markers.exists() or not any(markers.iterdir())


def test_the_example_configuration_loads(tmp_path: Path) -> None:
    example = Path(__file__).parents[2] / "skills/mamori/agent/agent.example.yaml"
    path = tmp_path / "agent.yaml"
    path.write_text(example.read_text())
    path.chmod(0o600)
    config = load(path, owner=os.getuid())
    assert config.jobs.netscan is not None
    assert config.pause[0].name == "example-app"
