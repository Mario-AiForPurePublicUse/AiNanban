"""Structured logging: one JSON object per line, with personal data and secrets removed.

Phone numbers keep their last four digits so a call can still be found by its owner, and everything
that looks like a credential is replaced. What a caller said is never logged.
"""

from __future__ import annotations

import json
import logging
import re
import sys
from datetime import datetime, timezone

_PHONE = re.compile(r"\+?\d[\d\s().-]{6,}\d")
_SENSITIVE_KEYS = ("token", "secret", "signature", "authorization", "password", "auth", "key")
#: Fields that carry caller speech. They are dropped, not masked.
_SPEECH_KEYS = ("voiceprompt", "utterance", "transcript", "text", "token_text")


def mask_phone(value: str) -> str:
    digits = re.sub(r"\D", "", value)
    return f"***{digits[-4:]}" if len(digits) >= 4 else "***"


def redact_value(key: str, value):
    lowered = key.lower()
    if lowered in _SPEECH_KEYS:
        return "[not logged]"
    if any(part in lowered for part in _SENSITIVE_KEYS):
        return "[redacted]"
    if isinstance(value, str):
        return _PHONE.sub(lambda match: mask_phone(match.group(0)), value)
    if isinstance(value, dict):
        return {k: redact_value(k, v) for k, v in value.items()}
    if isinstance(value, (list, tuple)):
        return [redact_value(key, item) for item in value]
    return value


class JsonFormatter(logging.Formatter):
    def format(self, record: logging.LogRecord) -> str:
        entry = {
            "ts": datetime.fromtimestamp(record.created, tz=timezone.utc).isoformat(timespec="milliseconds"),
            "level": record.levelname.lower(),
            "logger": record.name,
            "event": record.getMessage(),
        }
        for key, value in getattr(record, "fields", {}).items():
            entry[key] = redact_value(key, value)
        if record.exc_info:
            entry["exception"] = f"{record.exc_info[0].__name__}: {record.exc_info[1]}"
        return json.dumps(entry, ensure_ascii=False, sort_keys=True)


def reset() -> None:
    """Removes the handlers `configure` added, leaving the library's silent default."""
    logger = logging.getLogger("ainanban.gateway")
    for handler in list(logger.handlers):
        if not isinstance(handler, logging.NullHandler):
            logger.removeHandler(handler)


def configure(level: int = logging.INFO, stream=None) -> logging.Logger:
    logger = logging.getLogger("ainanban.gateway")
    reset()
    handler = logging.StreamHandler(stream or sys.stderr)
    handler.setFormatter(JsonFormatter())
    logger.addHandler(handler)
    logger.setLevel(level)
    logger.propagate = False
    return logger


def log(logger: logging.Logger, level: int, event: str, /, **fields) -> None:
    logger.log(level, event, extra={"fields": fields})
