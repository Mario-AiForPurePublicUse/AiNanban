"""Shared helpers for the gateway tests. Not a test module itself.

Everything here is simulated: a fake clock, an in-memory or temporary database, signatures made with a
made-up auth token, and a test client that never opens a socket. Nothing contacts a telephone provider.
"""

from __future__ import annotations

import faulthandler
import warnings
import json
import tempfile
import unittest
from pathlib import Path
from urllib.parse import urlencode

# FastAPI's test client now prefers httpx2 over the pinned httpx; the pinned one works and is what is installed.
warnings.filterwarnings("ignore", message=".*httpx.*starlette.testclient.*")

try:
    from fastapi.testclient import TestClient
except ModuleNotFoundError as missing:  # pragma: no cover - depends on the machine
    raise unittest.SkipTest(
        f"{missing.name} is not installed; create the gateway's environment with: "
        "python3 -m venv telephony/gateway/.venv && telephony/gateway/.venv/bin/pip install -r telephony/gateway/requirements.txt"
    ) from None

from ainanban_gateway import auth, signature
from ainanban_gateway.app import create_app
from ainanban_gateway.config import Settings

# A hung WebSocket test would otherwise block forever: end the process with a traceback instead.
faulthandler.enable()
faulthandler.dump_traceback_later(240, repeat=True, exit=True)

PROVIDER_TOKEN = "test-provider-auth-token"
BASE = "https://gateway.example.test"
WSS = "wss://gateway.example.test/v1/relay"
DEV_SECRET = "development-only-secret-for-tests"
AUDIENCE = "ainanban-gateway"
OWNER_NUMBER = "+15550100"
CALLER_NUMBER = "+15550142"
FORM = {"content-type": "application/x-www-form-urlencoded"}


class FakeClock:
    def __init__(self, now: float = 1_800_000_000.0):
        self.now = now

    def __call__(self) -> float:
        return self.now

    def advance(self, seconds: float) -> None:
        self.now += seconds


def settings(**overrides) -> Settings:
    values = dict(
        environment="testing", provider_auth_token=PROVIDER_TOKEN, public_base_url=BASE, public_websocket_url=WSS,
        database_path=":memory:", customer_token_secret=DEV_SECRET, customer_token_audience=AUDIENCE, minimum_app_version="0.5.0",
    )
    values.update(overrides)
    return Settings(**values)


class Conversation:
    """The provider's side of one real-time conversation connection."""

    def __init__(self, websocket, call_id: str, call_sid: str):
        self.ws, self.call_id, self.call_sid = websocket, call_id, call_sid

    def setup(self, *, session: str = "SESSION1", connection: str = "initial", attempt: int = 0, extra: dict | None = None) -> None:
        parameters = {"callReference": self.call_id, **(extra or {})}
        self.ws.send_text(json.dumps({
            "type": "setup", "sessionId": session, "callSid": self.call_sid, "from": CALLER_NUMBER, "to": OWNER_NUMBER,
            "direction": "inbound", "callType": "PSTN", "connectionType": connection, "reconnectAttempt": attempt, "customParameters": parameters,
        }))

    def say(self, text: str) -> str:
        """The caller speaks; returns everything the secretary says in reply (until its last token)."""
        self.ws.send_text(json.dumps({"type": "prompt", "voicePrompt": text, "lang": "en-US", "last": True}))
        return self.hear()

    def hear(self) -> str:
        spoken = []
        while True:
            message = self.ws.receive_json()
            assert message["type"] == "text", f"expected speech, got {message}"
            spoken.append(message["token"])
            if message["last"]:
                return "".join(spoken)

    def interrupt(self, heard: str, milliseconds: int = 300) -> None:
        self.ws.send_text(json.dumps({"type": "interrupt", "utteranceUntilInterrupt": heard, "durationUntilInterruptMs": milliseconds}))

    def expect_end(self) -> dict:
        message = self.ws.receive_json()
        assert message["type"] == "end", f"expected the session to end, got {message}"
        return message


class Harness:
    """A running gateway app with a test client, a fake clock and helpers to play the provider."""

    def __init__(self, *, database: str = ":memory:", clock: FakeClock | None = None, token_delay: float = 0.0, intelligence=None, sweep_interval: float = 0, **overrides):
        self.clock = clock or FakeClock()
        self.settings = settings(database_path=database, **overrides)
        self.app = create_app(self.settings, clock=self.clock, sweep_interval=sweep_interval, token_delay=token_delay, intelligence=intelligence)
        self.client = TestClient(self.app, raise_server_exceptions=False)

    def __enter__(self) -> "Harness":
        self.client.__enter__()
        self.store.assign_number(OWNER_NUMBER, "customer-a")
        return self

    def __exit__(self, *exc) -> None:
        self.client.__exit__(*exc)

    @property
    def gateway(self):
        return self.app.state.gateway

    @property
    def store(self):
        return self.gateway.store

    @property
    def service(self):
        return self.gateway.service

    # The provider

    def signed_post(self, path: str, params: dict[str, str], *, token: str = PROVIDER_TOKEN, base: str = BASE, headers: dict | None = None):
        pairs = list(params.items())
        sig = signature.compute(token, base + path, pairs)
        return self.client.post(path, content=urlencode(pairs), headers={**FORM, "X-Twilio-Signature": sig, **(headers or {})})

    def incoming(self, sid: str = "CA0001", *, caller: str = CALLER_NUMBER, called: str = OWNER_NUMBER):
        return self.signed_post("/v1/provider/voice", {"CallSid": sid, "From": caller, "To": called, "CallStatus": "ringing", "Direction": "inbound"})

    def status(self, sid: str, status: str, **extra: str):
        return self.signed_post("/v1/provider/call-status", {"CallSid": sid, "CallStatus": status, **extra})

    def relay_action(self, sid: str, **extra: str):
        return self.signed_post("/v1/provider/relay-action", {"CallSid": sid, **extra})

    def transfer_status(self, sid: str, **extra: str):
        return self.signed_post("/v1/provider/transfer-status", {"CallSid": sid, **extra})

    def call(self, sid: str):
        return self.store.call_by_provider_id(sid)

    def answered_call(self, sid: str = "CA0001"):
        """An incoming call that the provider has answered, ready for its conversation connection."""
        assert self.incoming(sid).status_code == 200
        assert self.status(sid, "in-progress").status_code == 204
        return self.call(sid)

    def conversation(self, sid: str = "CA0001", *, signature_header: str | None = ""):
        call = self.call(sid)
        header = signature.compute(PROVIDER_TOKEN, WSS, []) if signature_header == "" else signature_header
        headers = {"X-Twilio-Signature": header} if header else {}
        return _OpenConversation(self.client, call.id, sid, headers)

    # Customers

    def token(self, customer: str = "customer-a", **kwargs) -> str:
        return auth.issue_dev_token(DEV_SECRET, customer, AUDIENCE, now=self.clock(), **kwargs)

    def headers(self, customer: str = "customer-a", *, version: str = "0.5.0", **extra: str) -> dict:
        return {"Authorization": f"Bearer {self.token(customer)}", "X-AiNanBan-App-Version": version, **extra}


class _OpenConversation:
    def __init__(self, client, call_id: str, sid: str, headers: dict):
        self._manager = client.websocket_connect("/v1/relay", headers=headers)
        self._call_id, self._sid = call_id, sid

    def __enter__(self) -> Conversation:
        return Conversation(self._manager.__enter__(), self._call_id, self._sid)

    def __exit__(self, *exc) -> None:
        self._manager.__exit__(*exc)


def temporary_database() -> tuple[tempfile.TemporaryDirectory, str]:
    directory = tempfile.TemporaryDirectory()
    return directory, str(Path(directory.name) / "gateway.sqlite3")


def profile_body(customer: str = "customer-a", *, version: int = 1, items: list[dict] | None = None, revoked: bool = False, expires: str | None = None) -> dict:
    body = {"customerId": customer, "version": version, "updatedAt": "2026-11-29T12:00:00Z", "revoked": revoked, "items": items if items is not None else [
        item("preferredName", "Alex", id_="00000000-0000-4000-8000-000000000001"),
        item("workingHours", "Monday to Friday, nine to five", id_="00000000-0000-4000-8000-000000000002"),
    ]}
    if expires:
        body["expiresAt"] = expires
    return body


def item(kind: str, value: str, *, id_: str, revoked: bool = False, expires: str | None = None, version: int = 1) -> dict:
    entry = {"id": id_, "kind": kind, "scope": "telephoneSecretary", "version": version, "updatedAt": "2026-11-29T12:00:00Z", "revoked": revoked, "value": value}
    if expires:
        entry["expiresAt"] = expires
    return entry
