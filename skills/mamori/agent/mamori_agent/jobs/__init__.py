"""The jobs the agent can run, by name: POST /v1/jobs/<name>. Scans hold the maintenance lock shared."""

from ..runner import Job
from .greenbone import Greenbone
from .netscan import Netscan
from .trivy import Trivy

JOBS: dict[str, Job] = {
    "trivy": Job(run=Trivy().run),
    "netscan": Job(run=Netscan().run),
    "greenbone": Job(run=Greenbone().run),
}
