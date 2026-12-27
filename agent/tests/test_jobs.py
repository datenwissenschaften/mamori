"""Steps for features/jobs.feature: the scan jobs against a fake shell."""

import json
from collections.abc import Iterator, Sequence
from contextlib import contextmanager
from datetime import date
from pathlib import Path
from typing import Any

import pytest
from pytest_bdd import given, parsers, scenarios, then, when

from mamori_agent.config import Config, Jobs, NetscanJob, Peer, TrivyJob
from mamori_agent.jobs import netscan, trivy
from mamori_agent.jobs.common import CommandError
from mamori_agent.jobs.common import targets as read_targets
from mamori_agent.runner import Context, Outcome

scenarios("jobs.feature")

DAY = date(2026, 12, 20)
NMAP = """<nmaprun><host><address addr="192.0.2.10"/><ports>
<port protocol="tcp" portid="22"><state state="open"/><service name="ssh" product="OpenSSH" version="9.6"/>
<script id="vulners"><table key="cpe"><table><elem key="id">CVE-1</elem><elem key="cvss">9.8</elem>
<elem key="type">cve</elem><elem key="is_exploit">false</elem></table></table></script></port>
<port protocol="tcp" portid="23"><state state="closed"/></port></ports></host></nmaprun>"""
PEER = """<nmaprun><host><address addr="203.0.113.5"/><ports>
<port protocol="tcp" portid="443"><state state="open"/><service name="https"/></port></ports></host></nmaprun>"""
NUCLEI = json.dumps(
    {"template-id": "t", "info": {"severity": "high"}, "host": "192.0.2.10:22", "extracted-results": ["SECRET"]}
)
TRIVY = {"Results": [{"Vulnerabilities": [{"Severity": "HIGH"}, {"Severity": "LOW"}]}]}


class World:
    def __init__(self, tmp: Path) -> None:
        self.root = tmp / "srv"
        self.root.mkdir()
        (self.root / "trivy").mkdir()  # what install.sh leaves
        (self.root / "trivy" / "compose.mamori.yaml").write_text("{}")
        self.calls: list[list[str]] = []
        self.images: list[str] = []
        self.broken = ""
        self.targets: str | None = None
        self.peers: tuple[Peer, ...] = ()
        self.outcome: Outcome | None = None

    def shell(
        self, argv: Sequence[str], *, stdin: str | None = None, output: Path | None = None, timeout: float | None = None
    ) -> str:
        args = [str(arg) for arg in argv]
        self.calls.append(args)
        compose = args[:2] == ["docker", "compose"]
        if args[:2] == ["docker", "images"]:
            # docker images --digests rows: repository, tag, digest; a pull by digest leaves the tag <none>.
            rows = [image.replace("@", " <none> ") if "@" in image else image.replace(":", " ") + " <none>"
                    for image in self.images]  # fmt: skip
            return "\n".join([*rows, "<none> <none> <none>"]) + "\n"
        if args[:2] == ["docker", "save"]:
            Path(args[args.index("-o") + 1]).write_text("archive")
            return ""
        if compose and "--input" in args:
            if self.broken and self.broken.replace(":", "_") in args[args.index("--input") + 1]:
                raise CommandError(args, 1, "scan failed")
            return json.dumps({"ArtifactName": args[args.index("--input") + 1], **TRIVY})
        if args[0] == "nmap":
            Path(args[args.index("-oX") + 1]).write_text(NMAP)
            return ""
        if args[0] == "peer-outside" and output:
            output.write_text(PEER)
            return ""
        if args[0] == "peer-broken":
            raise CommandError(args, 255, "connection refused")
        if args[:2] == ["docker", "run"] and "-l" in args:
            work = Path(next(a.split(":")[0] for a in args if a.endswith(":/work")))
            (work / "nuclei.raw.jsonl").write_text(NUCLEI + "\n")
            return ""
        return ""

    def config(self) -> Config:
        targets = str(self.root.parent / "scan-targets")
        if self.targets is not None:
            Path(targets).write_text(self.targets)
        return Config(
            version=1,
            name="host-a",
            stack_root=str(self.root),
            jobs=Jobs(
                trivy=TrivyJob(),
                netscan=NetscanJob(targets_file=targets, peers=self.peers),
            ),
        )

    def context(self) -> Context:
        @contextmanager
        def paused(_names: Sequence[str]) -> Iterator[None]:
            yield

        return Context(self.config(), paused)

    def report(self, category: str) -> dict[str, Any]:
        found: dict[str, Any] = json.loads((self.folder(category) / f"{category}.json").read_text())
        return found

    def folder(self, category: str) -> Path:
        return self.root / "reports" / category / DAY.isoformat()


@pytest.fixture
def world(tmp_path: Path) -> World:
    return World(tmp_path)


@given(parsers.parse('the images "{images}" on the host'))
def images(world: World, images: str) -> None:
    world.images = [image.strip() for image in images.split(",")]


@given(parsers.parse('Trivy fails on "{image}"'))
def trivy_fails(world: World, image: str) -> None:
    world.broken = image


@given(parsers.parse('the scan targets "{targets}"'))
def targets(world: World, targets: str) -> None:
    world.targets = "# fleet\n" + "\n".join(target.strip() for target in targets.split(",")) + "\n"


@given("no scan targets file")
def no_targets(world: World) -> None:
    world.targets = None


@given(parsers.parse('the peers "{good}" that answers and "{bad}" that fails'))
def peers(world: World, good: str, bad: str) -> None:
    world.peers = (Peer(name=good, command=(f"peer-{good}",)), Peer(name=bad, command=(f"peer-{bad}",)))


@when("the trivy job runs")
def run_trivy(world: World) -> None:
    world.outcome = trivy.Trivy(world.shell, today=lambda: DAY).run(world.context())


@when("the netscan job runs")
def run_netscan(world: World) -> None:
    world.outcome = netscan.Netscan(world.shell, today=lambda: DAY).run(world.context())


@then("each image was saved to the scan folder and scanned with --input, without the Docker socket")
def saved_and_scanned(world: World) -> None:
    saved = [call for call in world.calls if call[:2] == ["docker", "save"]]
    assert [call[-1] for call in saved] == world.images
    assert all(call[3].startswith(str(world.root / "trivy" / "scan")) for call in saved)
    scans = [call for call in world.calls if "--input" in call]
    assert len(scans) == len(world.images)
    assert not any("docker.sock" in arg for call in world.calls for arg in call)


@then("the trivy report counts 1 high and 1 low per image")
def trivy_counts(world: World) -> None:
    report = world.report("trivy")
    assert report["counts"] == {"high": len(world.images), "low": len(world.images)}
    assert [image["image"] for image in report["images"]] == world.images
    assert (world.folder("trivy") / "summary.md").exists()


@then("no image archive is left")
def no_archive(world: World) -> None:
    assert list((world.root / "trivy" / "scan").glob("*.tar")) == []


@then(parsers.parse('the run failed naming "{name}"'))
def failed(world: World, name: str) -> None:
    assert world.outcome is not None
    assert not world.outcome.ok
    assert name in world.outcome.message


@then(parsers.parse('the trivy report holds "{image}"'))
def trivy_holds(world: World, image: str) -> None:
    assert [found["image"] for found in world.report("trivy")["images"]] == [image]


@then("nmap scanned the targets with the vulners script")
def nmap_scanned(world: World) -> None:
    call = next(call for call in world.calls if call[0] == "nmap")
    assert call[1:4] == ["-sV", "--script", "vulners"]
    assert call[-2:] == ["192.0.2.10", "198.51.100.0/30"]


@then(parsers.parse('nuclei ran from its pinned image on "{target}"'))
def nuclei_ran(world: World, target: str) -> None:
    call = next(call for call in world.calls if call[:2] == ["docker", "run"] and "-l" in call)
    assert netscan.NUCLEI_IMAGE in call
    assert "@sha256:" in netscan.NUCLEI_IMAGE
    assert (world.folder("nuclei") / "targets.txt").read_text() == f"{target}\n"


@then("the nmap report counts 1 critical and the nuclei report counts 1 high")
def netscan_counts(world: World) -> None:
    assert world.report("nmap")["counts"] == {"critical": 1}
    assert world.report("nuclei")["counts"] == {"high": 1}


@then("the nuclei report holds no extracted results")
def no_secrets(world: World) -> None:
    assert "SECRET" not in (world.folder("nuclei") / "nuclei.json").read_text()
    assert not (world.folder("nuclei") / "nuclei.raw.jsonl").exists()


@then(parsers.parse('the nmap summary lists the public ports checked from "{peer}"'))
def peer_listed(world: World, peer: str) -> None:
    assert f"203.0.113.5 (from {peer}): 443/tcp https" in (world.folder("nmap") / "summary.md").read_text()


@then(parsers.parse('the run says the check from "{peer}" failed'))
def peer_failed(world: World, peer: str) -> None:
    assert world.outcome is not None
    assert world.outcome.ok
    assert f"public port check from {peer} failed" in world.outcome.message


def test_a_target_that_could_pass_as_an_option_is_refused(tmp_path: Path) -> None:
    path = tmp_path / "scan-targets"
    path.write_text("192.0.2.10\n-oX /etc/passwd\n")
    with pytest.raises(ValueError, match="no address"):
        read_targets(str(path))
    path.write_text("# nothing\n")
    with pytest.raises(ValueError, match="names no target"):
        read_targets(str(path))
