"""Steps for features/stack.feature: scripts/stack/compose.py, which install.sh runs with python3 -I."""

import json
import subprocess
import sys
from pathlib import Path
from typing import Any

import pytest
from pytest_bdd import given, parsers, scenarios, then, when

scenarios("stack.feature")

COMPOSE = Path(__file__).parents[2] / "skills/mamori/scripts/stack/compose.py"
DIGEST = "sha256:" + "a" * 64


class World:
    def __init__(self, tmp: Path) -> None:
        self.tmp = tmp
        self.base: dict[str, Any] = {}
        self.pins = tmp / "pins"
        self.old: dict[str, Any] = {}
        self.new: dict[str, Any] = {}
        self.done: subprocess.CompletedProcess[str] | None = None


@pytest.fixture
def world(tmp_path: Path) -> World:
    return World(tmp_path)


def names(text: str) -> list[str]:
    return [name.strip() for name in text.split(",")]


def run(*args: str, stdin: str = "") -> subprocess.CompletedProcess[str]:
    command = [sys.executable, "-I", str(COMPOSE), *args]
    return subprocess.run(command, input=stdin, capture_output=True, text=True, check=False)


@given(parsers.parse('a base with the services "{services}" and the named volume "{volume}"'))
def base(world: World, services: str, volume: str) -> None:
    world.base = {
        "name": "example",
        "services": {
            name: {"image": f"example/{name}:latest", "volumes": [{"type": "volume", "source": volume}]}
            for name in names(services)
        },
        "volumes": {volume: {"name": f"example_{volume}"}},
    }


@given(parsers.parse('pins for "{services}"'))
def pins(world: World, services: str) -> None:
    world.pins.write_text("".join(f"{name}=example/{name}:1.2.3@{DIGEST}\n" for name in names(services)))


@when(parsers.parse("the overlay is written for {kind} install"))
def overlay(world: World, kind: str) -> None:
    mode = "fresh" if kind == "a fresh" else "adopt"
    world.done = run("overlay", "example", str(world.tmp), str(world.pins), mode, stdin=json.dumps(world.base))


def written(world: World) -> dict[str, Any]:
    assert world.done is not None
    assert world.done.returncode == 0, world.done.stderr
    lines = [line for line in world.done.stdout.split("\n") if not line.startswith("#")]
    found: dict[str, Any] = json.loads("\n".join(lines))
    return found


@then(parsers.parse('every service runs its pinned image with pull_policy "{policy}"'))
def pinned(world: World, policy: str) -> None:
    found = written(world)
    assert found["name"] == "example"
    for name, service in found["services"].items():
        assert service == {"image": f"example/{name}:1.2.3@{DIGEST}", "pull_policy": policy}


@then(parsers.parse('the volume "{volume}" is bound to the folder "{folder}" in the stack folder, which exists'))
def bound(world: World, volume: str, folder: str) -> None:
    options = written(world)["volumes"][volume]["driver_opts"]
    assert options == {"type": "none", "o": "bind", "device": str(world.tmp / folder)}
    assert (world.tmp / folder).is_dir()


@then("no volume is redefined")
def no_volumes(world: World) -> None:
    assert "volumes" not in written(world)


@then(parsers.parse('it fails naming "{name}"'))
def fails(world: World, name: str) -> None:
    assert world.done is not None
    assert world.done.returncode != 0
    assert name in world.done.stderr


def configuration(image: str, environment: dict[str, str], policy: str | None = None) -> dict[str, Any]:
    service: dict[str, Any] = {"image": image, "environment": environment}
    if policy:
        service["pull_policy"] = policy
    return {"name": "example", "services": {"app": service}}


@given("an old configuration and a new one that differ only in image digests and pull policy")
def only_pins(world: World) -> None:
    world.old = configuration("example/app:1.2.3", {"A": "1"})
    world.new = configuration(f"example/app:1.2.3@{DIGEST}", {"A": "1"}, "missing")


@given(parsers.parse('an old configuration with the environment value "{pair}" that the new one lacks'))
def secret_lost(world: World, pair: str) -> None:
    key, value = pair.split("=")
    world.old = configuration("example/app:1.2.3", {"A": "1", key: value})
    world.new = configuration(f"example/app:1.2.3@{DIGEST}", {"A": "1"}, "missing")


@when("they are compared")
def compared(world: World) -> None:
    old, new = world.tmp / "old.json", world.tmp / "new.json"
    old.write_text(json.dumps(world.old))
    new.write_text(json.dumps(world.new))
    world.done = run("diff", str(old), str(new))


@then("there is no difference")
def no_difference(world: World) -> None:
    assert world.done is not None
    assert world.done.returncode == 0, world.done.stdout + world.done.stderr
    assert world.done.stdout == ""


@then(parsers.parse('the difference "{path}" is named'))
def difference(world: World, path: str) -> None:
    assert world.done is not None
    assert world.done.returncode == 1
    assert path in world.done.stdout


@then(parsers.parse('"{value}" is not printed'))
def not_printed(world: World, value: str) -> None:
    assert world.done is not None
    assert value not in world.done.stdout + world.done.stderr
