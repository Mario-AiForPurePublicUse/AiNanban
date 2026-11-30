"""Request limits: a token bucket per client, and the app-version floor."""

from __future__ import annotations

import re
import threading
from dataclasses import dataclass

from .errors import GatewayError


@dataclass
class _Bucket:
    tokens: float
    updated: float


class RateLimiter:
    """`per_minute` requests per key, refilled continuously. Memory is bounded: idle keys are dropped."""

    def __init__(self, per_minute: int, *, max_keys: int = 10_000):
        self._capacity = float(per_minute)
        self._rate = per_minute / 60.0
        self._max_keys = max_keys
        self._buckets: dict[str, _Bucket] = {}
        self._lock = threading.Lock()

    def check(self, key: str, now: float) -> None:
        with self._lock:
            bucket = self._buckets.get(key)
            if bucket is None:
                if len(self._buckets) >= self._max_keys:
                    self._evict(now)
                bucket = self._buckets[key] = _Bucket(self._capacity, now)
            bucket.tokens = min(self._capacity, bucket.tokens + (now - bucket.updated) * self._rate)
            bucket.updated = now
            if bucket.tokens < 1:
                wait = max(1, int((1 - bucket.tokens) / self._rate) + 1)
                raise GatewayError("rate_limited", "authorization", "too many requests; try again shortly", retry_after_seconds=wait)
            bucket.tokens -= 1

    def _evict(self, now: float) -> None:
        full_again = [key for key, bucket in self._buckets.items() if bucket.tokens + (now - bucket.updated) * self._rate >= self._capacity]
        for key in full_again or list(self._buckets)[: len(self._buckets) // 2]:
            del self._buckets[key]


_VERSION = re.compile(r"^(\d+)\.(\d+)\.(\d+)$")


def parse_version(text: str) -> tuple[int, int, int] | None:
    match = _VERSION.match(text or "")
    return tuple(int(part) for part in match.groups()) if match else None  # type: ignore[return-value]


def check_app_version(header: str | None, minimum: str) -> None:
    version = parse_version(header or "")
    if version is None:
        raise GatewayError("validation_failed", "validation", "X-AiNanBan-App-Version must look like 1.2.3")
    floor = parse_version(minimum)
    assert floor is not None
    if version < floor:
        raise GatewayError("app_version_unsupported", "authorization", f"this app version is older than the minimum, {minimum}; update the app")
