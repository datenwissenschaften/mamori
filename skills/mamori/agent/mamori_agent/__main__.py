"""mamori-agent.service: python3 -s -m mamori_agent. With --resume (the unit's ExecStopPost) it only resumes the
workloads a killed run left paused."""

import logging
import signal
import sys
from types import FrameType

from . import config
from .api import serve
from .jobs import JOBS
from .runner import Paths, Runner


def main(argv: list[str]) -> int:
    logging.basicConfig(level=logging.INFO, format="%(levelname)s %(name)s: %(message)s")
    try:
        loaded = config.load()
    except (OSError, config.ConfigError) as error:
        logging.error("%s", error)
        return 1
    paths = Paths()
    runner = Runner(loaded, paths, JOBS)
    runner.recover()
    if argv == ["--resume"]:
        return 0
    server = serve(runner, paths.socket)

    def stop(_signal: int, _frame: FrameType | None) -> None:
        raise SystemExit(0)

    signal.signal(signal.SIGTERM, stop)
    try:
        server.serve_forever()
    finally:
        server.server_close()
        paths.socket.unlink(missing_ok=True)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
