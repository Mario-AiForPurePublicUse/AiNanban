"""Configuration from the environment (telephony/.env.example lists every variable).

The gateway refuses to start with a configuration it cannot run safely, and says every problem at
once. Real values come from a secret manager and are never committed; nothing here has a default for
a secret.
"""

from __future__ import annotations

import copy
from dataclasses import dataclass, field
from pathlib import Path
from typing import Mapping
from urllib.parse import urlparse

import call_machine
from .errors import ConfigurationError

ENVIRONMENTS = ("development", "testing", "production")
PLACEHOLDER = "REPLACE_ME"


@dataclass(frozen=True)
class Settings:
    environment: str = "development"
    public_base_url: str = "https://gateway.example.invalid"
    public_websocket_url: str = "wss://gateway.example.invalid/v1/relay"
    #: The provider's auth token. It signs and verifies webhook and WebSocket requests.
    provider_auth_token: str = ""
    #: Development-only secret for the HS256 customer token verifier. Production needs the identity
    #: provider's keys (a JWKS verifier), which is not built; see docs/adr/0008-authentication-providers.md.
    customer_token_secret: str | None = None
    customer_token_audience: str = "ainanban-gateway"
    database_path: str = "telephony/gateway/gateway.sqlite3"
    max_transfer_attempts: int | None = None
    max_conversation_seconds: int | None = None
    relay_setup_timeout_seconds: int | None = None
    transfer_watchdog_seconds: int | None = None
    per_customer_incoming_minutes: int | None = None
    fallback_destination: str | None = None
    record_audio: bool = False
    transfer_enabled: bool = False
    minimum_app_version: str = "0.5.0"
    rate_limit_per_minute: int = 120
    max_body_bytes: int = 65_536
    relay_require_signature: bool = True
    #: Development only: "E.164=customerId" pairs that seed the number-to-customer map at start.
    dev_number_assignments: tuple[tuple[str, str], ...] = field(default_factory=tuple)

    @classmethod
    def from_env(cls, env: Mapping[str, str]) -> "Settings":
        def text(name: str, default: str | None = None) -> str | None:
            value = env.get(name, default)
            return None if value is None or value.strip() == "" else value.strip()

        def number(name: str) -> int | None:
            value = text(name)
            if value is None or value == PLACEHOLDER:
                return None
            try:
                return int(value)
            except ValueError:
                raise ConfigurationError([f"{name} must be a whole number, got {value!r}"]) from None

        def flag(name: str, default: bool) -> bool:
            value = text(name)
            return default if value is None else value.lower() in ("1", "true", "yes", "on")

        database_url = text("DATABASE_URL", "sqlite:///telephony/gateway/gateway.sqlite3") or ""
        if database_url.startswith("sqlite:///"):
            database_path = database_url.removeprefix("sqlite:///")
        elif database_url.startswith("postgresql"):
            raise ConfigurationError(["DATABASE_URL names PostgreSQL, which this gateway does not implement yet; use sqlite:///path (see docs/adr/0001-gateway-framework.md)"])
        else:
            raise ConfigurationError([f"DATABASE_URL must start with sqlite:///, got {database_url.split('://')[0]}://…"])

        assignments = []
        for pair in (text("DEV_NUMBER_ASSIGNMENTS") or "").split(","):
            if pair.strip():
                number_part, _, customer = pair.partition("=")
                assignments.append((number_part.strip(), customer.strip()))

        return cls(
            environment=text("AINANBAN_ENVIRONMENT", "development") or "development",
            public_base_url=text("PUBLIC_BASE_URL", cls.public_base_url) or cls.public_base_url,
            public_websocket_url=text("PUBLIC_WEBSOCKET_URL", cls.public_websocket_url) or cls.public_websocket_url,
            provider_auth_token=text("TWILIO_AUTH_TOKEN", "") or "",
            customer_token_secret=text("CUSTOMER_TOKEN_DEV_SECRET"),
            customer_token_audience=text("IDENTITY_AUDIENCE", "ainanban-gateway") or "ainanban-gateway",
            database_path=database_path,
            max_transfer_attempts=number("MAX_TRANSFER_ATTEMPTS"),
            max_conversation_seconds=number("MAX_CONVERSATION_SECONDS"),
            relay_setup_timeout_seconds=number("RELAY_SETUP_TIMEOUT_SECONDS"),
            transfer_watchdog_seconds=number("TRANSFER_WATCHDOG_SECONDS"),
            per_customer_incoming_minutes=number("PER_CUSTOMER_INCOMING_MINUTES"),
            fallback_destination=None if text("FALLBACK_DESTINATION") in (None, PLACEHOLDER) else text("FALLBACK_DESTINATION"),
            record_audio=flag("RECORD_AUDIO", False),
            transfer_enabled=flag("TRANSFER_ENABLED", False),
            minimum_app_version=text("MINIMUM_APP_VERSION", "0.5.0") or "0.5.0",
            rate_limit_per_minute=number("RATE_LIMIT_PER_MINUTE") or 120,
            relay_require_signature=flag("RELAY_REQUIRE_SIGNATURE", True),
            dev_number_assignments=tuple(assignments),
        )

    # MARK: Validation

    def validate(self) -> "Settings":
        problems: list[str] = []
        if self.environment not in ENVIRONMENTS:
            problems.append(f"AINANBAN_ENVIRONMENT must be one of {ENVIRONMENTS}, got {self.environment!r}")
        if self.record_audio:
            problems.append("RECORD_AUDIO=true: raw audio is never recorded by this gateway; recording needs legal review and is not built")
        for name, value, schemes in (
            ("PUBLIC_BASE_URL", self.public_base_url, ("https",)),
            ("PUBLIC_WEBSOCKET_URL", self.public_websocket_url, ("wss",)),
        ):
            parsed = urlparse(value)
            if parsed.scheme not in schemes or not parsed.hostname:
                problems.append(f"{name} must be an {'/'.join(schemes)}:// URL with a host, got {value!r}")
        if self.max_body_bytes <= 0 or self.rate_limit_per_minute <= 0:
            problems.append("limits must be positive")
        if self.environment == "production":
            for name, value in (("PUBLIC_BASE_URL", self.public_base_url), ("PUBLIC_WEBSOCKET_URL", self.public_websocket_url)):
                host = urlparse(value).hostname or ""
                if host.endswith(".invalid") or host in ("localhost", "127.0.0.1"):
                    problems.append(f"{name} points at {host}, which is not a production host")
            if not self.provider_auth_token or self.provider_auth_token == PLACEHOLDER:
                problems.append("TWILIO_AUTH_TOKEN is not set")
            if self.customer_token_secret:
                problems.append("CUSTOMER_TOKEN_DEV_SECRET is a development verifier; production needs the identity provider's keys, which are not built (docs/adr/0008-authentication-providers.md)")
            else:
                problems.append("no customer token verifier is available for production: the identity provider is not chosen and a JWKS verifier is not built")
            if not self.relay_require_signature:
                problems.append("RELAY_REQUIRE_SIGNATURE=false is not allowed in production")
            if self.dev_number_assignments:
                problems.append("DEV_NUMBER_ASSIGNMENTS is for development only")
        elif not self.provider_auth_token:
            problems.append("TWILIO_AUTH_TOKEN is empty: webhooks cannot be verified without a signing secret (use any placeholder value for a local test)")
        if problems:
            raise ConfigurationError(problems)
        return self

    # MARK: The call state machine with this deployment's limits

    def machine_spec(self) -> dict:
        """The shared specification with the limits from the environment applied."""
        spec = copy.deepcopy(call_machine.load_spec())
        for key, value in (
            ("maxTransferAttempts", self.max_transfer_attempts),
            ("maxConversationSeconds", self.max_conversation_seconds),
            ("relaySetupSeconds", self.relay_setup_timeout_seconds),
            ("transferWatchdogSeconds", self.transfer_watchdog_seconds),
        ):
            if value is not None:
                if value <= 0:
                    raise ConfigurationError([f"{key} must be positive, got {value}"])
                spec["defaults"][key] = value
        return spec

    @property
    def database_file(self) -> Path:
        return Path(self.database_path)


def load_env_file(path: Path) -> dict[str, str]:
    """Reads KEY=VALUE lines. Comments and blank lines are ignored; nothing is expanded."""
    values: dict[str, str] = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, _, value = line.partition("=")
        values[key.strip()] = value.strip().strip('"').strip("'")
    return values
