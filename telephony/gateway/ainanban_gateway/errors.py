"""One error shape for every failure, keeping the stage, the provider's own code and the reason.

A refusal is never reported as a timeout and a provider failure is never turned into a generic one
(docs/api/README.md, "Errors"). Messages never contain credentials or what a caller said.
"""

from __future__ import annotations

from dataclasses import dataclass

# code -> (HTTP status, retryable). The table in docs/api/README.md is checked against this by the tests.
CODES: dict[str, tuple[int, bool]] = {
    "unauthenticated": (401, False),
    "forbidden": (403, False),
    "signature_invalid": (403, False),
    "validation_failed": (422, False),
    "not_found": (404, False),
    "idempotency_conflict": (409, False),
    "version_conflict": (409, False),
    "profile_revoked": (409, False),
    "payload_too_large": (413, False),
    "app_version_unsupported": (426, False),
    "rate_limited": (429, True),
    "usage_limit_reached": (429, False),
    "provider_error": (502, True),
    "internal_error": (500, True),
    "not_ready": (503, True),
}


@dataclass
class GatewayError(Exception):
    code: str
    stage: str
    message: str
    provider_code: str | None = None
    retry_after_seconds: int | None = None
    #: For the few cases (405) where the HTTP status is not the one the code usually carries.
    status_override: int | None = None

    def __post_init__(self) -> None:
        if self.code not in CODES:
            raise ValueError(f"unknown error code {self.code!r}")
        Exception.__init__(self, f"{self.code} ({self.stage}): {self.message}")

    @property
    def status(self) -> int:
        return self.status_override or CODES[self.code][0]

    @property
    def retryable(self) -> bool:
        return CODES[self.code][1]

    def envelope(self, request_id: str) -> dict:
        return {
            "error": {
                "code": self.code,
                "stage": self.stage,
                "providerCode": self.provider_code,
                "message": self.message,
                "requestId": request_id,
                "retryable": self.retryable,
            }
        }


class ConfigurationError(Exception):
    """The gateway was configured in a way it refuses to run with. Lists every problem found."""

    def __init__(self, problems: list[str]):
        self.problems = problems
        super().__init__("; ".join(problems))
