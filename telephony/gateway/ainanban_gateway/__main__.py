"""Runs the gateway locally:  python -m ainanban_gateway --env-file telephony/.env.development

Binds to 127.0.0.1 unless told otherwise. Refuses to start with a configuration it cannot run safely
and lists every problem. Nothing here contacts a telephone provider; it only waits for requests.
"""

from __future__ import annotations

import argparse
import os
import sys
from pathlib import Path

from . import logging_setup
from .config import Settings, load_env_file
from .errors import ConfigurationError


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="ainanban_gateway")
    parser.add_argument("--env-file", type=Path, help="a file of KEY=VALUE lines (see telephony/.env.example)")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8080)
    arguments = parser.parse_args(argv)

    environment = dict(os.environ)
    if arguments.env_file:
        environment = {**load_env_file(arguments.env_file), **environment}
    try:
        settings = Settings.from_env(environment).validate()
    except ConfigurationError as error:
        print("The gateway will not start:", file=sys.stderr)
        for problem in error.problems:
            print(f"  - {problem}", file=sys.stderr)
        return 2

    import uvicorn

    from .app import create_app

    logging_setup.configure()
    uvicorn.run(create_app(settings), host=arguments.host, port=arguments.port, log_config=None, access_log=False)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
