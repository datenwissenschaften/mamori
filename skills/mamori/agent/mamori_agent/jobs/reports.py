"""Raw scanner output to <folder>/<tool>.json and <folder>/summary.md: severity counts, and nothing that can hold
secrets (no nuclei extracted results, no raw requests, no Trivy secret scan)."""

import json
import xml.etree.ElementTree as ET
from collections import Counter
from pathlib import Path
from typing import Any

SEVERITIES = ["critical", "high", "medium", "low", "info", "unknown"]
FINDINGS = ("critical", "high", "medium")
Item = dict[str, Any]


def cvss_severity(score: float) -> str:
    if score >= 9:
        return "critical"
    if score >= 7:
        return "high"
    if score >= 4:
        return "medium"
    return "low" if score > 0 else "info"


def _table(column: str, rows: dict[str, Counter[str]], total: Counter[str]) -> list[str]:
    def row(title: str, counts: Counter[str]) -> str:
        return f"| {title} | " + " | ".join(str(counts.get(s, 0)) for s in SEVERITIES) + " |"

    header = [f"| {column} | " + " | ".join(SEVERITIES) + " |", "|---|" + "---|" * len(SEVERITIES)]
    return header + [row(title, counts) for title, counts in rows.items()] + [row("**total**", total)]


def _by(items: list[Item], key: str) -> dict[str, Counter[str]]:
    found: dict[str, Counter[str]] = {}
    for item in items:
        found.setdefault(str(item[key]), Counter())[str(item["severity"])] += 1
    return dict(sorted(found.items()))


def _write(folder: Path, tool: str, data: Item, lines: list[str]) -> Counter[str]:
    (folder / f"{tool}.json").write_text(json.dumps(data, indent=1), encoding="utf-8")
    (folder / "summary.md").write_text("\n".join(lines) + "\n", encoding="utf-8")
    counts: Counter[str] = data["counts"]
    return counts


def _open(port: ET.Element) -> bool:
    state = port.find("state")
    return state is not None and state.get("state") == "open"


def _service(port: ET.Element) -> tuple[str | None, str | None]:
    service = port.find("service")
    if service is None:
        return None, None
    product = " ".join(filter(None, [service.get("product"), service.get("version")]))
    return service.get("name"), product or None


def _address(host: ET.Element) -> str:
    address = host.find("address")
    return address.get("addr", "") if address is not None else ""


def _vulns(port: ET.Element) -> list[Item]:
    found = []
    for script in port.findall("script[@id='vulners']"):
        for table in script.iter("table"):
            elements = {e.get("key"): e.text or "" for e in table.findall("elem")}
            if elements.get("cvss") and elements.get("id"):
                score = float(elements["cvss"])
                found.append(
                    {
                        "id": elements["id"],
                        "cvss": score,
                        "severity": cvss_severity(score),
                        "type": elements.get("type"),
                        "exploit": elements.get("is_exploit") == "true",
                    }
                )
    return found


def nmap(folder: Path) -> Counter[str]:
    """nmap.xml (-sV --script vulners), plus peer-<name>.xml: another machine's check of the public ports."""
    hosts: list[Item] = []
    for host in ET.parse(folder / "nmap.xml").getroot().findall("host"):
        ports = []
        for port in filter(_open, host.findall("ports/port")):
            name, product = _service(port)
            ports.append(
                {
                    "port": int(port.get("portid", "0")),
                    "proto": port.get("protocol"),
                    "service": name,
                    "product": product,
                    "vulns": _vulns(port),
                }
            )
        hosts.append({"host": _address(host), "open_ports": ports})
    vulns = [{"host": h["host"], **v} for h in hosts for p in h["open_ports"] for v in p["vulns"]]
    total = Counter(str(v["severity"]) for v in vulns)
    checks: list[Item] = []
    for peer in sorted(folder.glob("peer-*.xml")):
        for host in ET.parse(peer).getroot().findall("host"):
            opened = [
                f"{p.get('portid')}/{p.get('protocol')} {_service(p)[0] or ''}".strip()
                for p in filter(_open, host.findall("ports/port"))
            ]
            checks.append({"host": _address(host), "from": peer.stem.removeprefix("peer-"), "open_ports": opened})
    tcp = [f"{h['host']}:{p['port']}\n" for h in hosts for p in h["open_ports"] if p["proto"] == "tcp"]
    (folder / "open-tcp.txt").write_text("".join(tcp), encoding="utf-8")
    rows = {str(h["host"]): Counter(str(v["severity"]) for v in vulns if v["host"] == h["host"]) for h in hosts}
    lines = [
        f"# nmap -sV --script vulners ({folder.name})",
        "",
        *_table("host", rows, total),
        "",
        "Severity from the vulners CVSS score: version matches, so false positives occur.",
        "",
        "## Open ports",
        "",
    ]
    for h in hosts:
        listed = [
            f"{p['port']}/{p['proto']} {p['service'] or ''} {p['product'] or ''}".strip() for p in h["open_ports"]
        ]
        lines.append(f"- {h['host']}: {', '.join(listed) or 'none'}")
    if checks:
        lines += ["", "## Public ports, checked from outside", ""]
        lines += [f"- {c['host']} (from {c['from']}): {', '.join(c['open_ports']) or 'none'}" for c in checks]
    return _write(folder, "nmap", {"tool": "nmap", "hosts": hosts, "public_checks": checks, "counts": total}, lines)


def _findings(items: list[Item], line: str, score: str | None = None) -> list[str]:
    def rank(item: Item) -> tuple[int, float]:
        return SEVERITIES.index(item["severity"]), -float(item[score]) if score else 0.0

    ranked = sorted((i for i in items if i["severity"] in FINDINGS), key=rank)
    return ["", "## Findings (critical to medium)", ""] + ([line.format(**i) for i in ranked] or ["- none"])


def nuclei(folder: Path) -> Counter[str]:
    """nuclei.raw.jsonl, deleted afterwards: extracted results and raw requests can hold secrets."""
    raw = folder / "nuclei.raw.jsonl"
    findings = []
    for line in raw.read_text(encoding="utf-8").splitlines() if raw.exists() else []:
        result = json.loads(line)
        info = result.get("info", {})
        findings.append(
            {
                "template": result.get("template-id"),
                "name": info.get("name"),
                "severity": info.get("severity", "unknown"),
                "host": result.get("host"),
                "matched_at": result.get("matched-at"),
                "type": result.get("type"),
                "timestamp": result.get("timestamp"),
            }
        )
    raw.unlink(missing_ok=True)
    total = Counter(str(f["severity"]) for f in findings)
    lines = [f"# nuclei ({folder.name})", "", *_table("host", _by(findings, "host"), total)]
    lines += _findings(findings, "- {severity}: {template} on {host}")
    return _write(folder, "nuclei", {"tool": "nuclei", "findings": findings, "counts": total}, lines)


def trivy(folder: Path) -> Counter[str]:
    """images/*.json, one Trivy vulnerability report per image."""
    images, total = [], Counter[str]()
    for path in sorted((folder / "images").glob("*.json")):
        result = json.loads(path.read_text(encoding="utf-8"))
        found = [v for r in result.get("Results") or [] for v in r.get("Vulnerabilities") or []]
        severities = [v.get("Severity", "UNKNOWN") for v in found]
        counts = Counter(str(s).lower() for s in severities)
        total.update(counts)
        images.append({"image": result.get("ArtifactName"), "file": str(path.relative_to(folder)), "counts": counts})
    rows = {str(i["image"]): i["counts"] for i in images}
    lines = [f"# trivy image scan ({folder.name})", "", *_table("image", rows, total)]
    return _write(folder, "trivy", {"tool": "trivy", "images": images, "counts": total}, lines)


def greenbone(folder: Path) -> Counter[str]:
    """greenbone.xml, a GMP report export."""
    results = []
    for result in ET.parse(folder / "greenbone.xml").getroot().iter("result"):
        nvt, host = result.find("nvt"), result.findtext("host")
        if nvt is None or host is None:
            continue
        score = float(result.findtext("severity") or 0)
        results.append(
            {
                "host": host.strip(),
                "port": result.findtext("port"),
                "oid": nvt.get("oid"),
                "name": result.findtext("nvt/name") or result.findtext("name"),
                "cvss": score,
                "severity": cvss_severity(score),
            }
        )
    total = Counter(str(r["severity"]) for r in results)
    lines = [f"# Greenbone full and fast ({folder.name})", "", *_table("host", _by(results, "host"), total)]
    lines += _findings(results, "- {severity} ({cvss}): {name} on {host} {port}", "cvss")
    return _write(folder, "greenbone", {"tool": "greenbone", "results": results, "counts": total}, lines)
