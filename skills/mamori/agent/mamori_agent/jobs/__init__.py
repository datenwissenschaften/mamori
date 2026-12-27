"""The jobs the agent can run, by name: POST /v1/jobs/<name>."""

from ..runner import Job

JOBS: dict[str, Job] = {}
