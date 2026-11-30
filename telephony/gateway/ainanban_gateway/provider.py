"""Telephone provider adapters.

The gateway talks to the provider only through `TelephoneProvider`, which turns the provider's
webhooks into state machine events and the gateway's decisions into the provider's instructions.
Everything provider-specific (parameter names, signature scheme, instruction markup) is in the
adapter, so a second provider is a second adapter and nothing else changes.

`TwilioProvider` follows the provider's public documentation. Parameter names marked *unverified*
in docs/api/README.md have not been confirmed against a real call; nothing here has talked to the
provider.
"""

from __future__ import annotations

import xml.etree.ElementTree as ET
from dataclasses import dataclass
from typing import Mapping, Protocol, Sequence

from call_machine import Event

from . import signature
from .errors import GatewayError


@dataclass(frozen=True)
class IncomingCall:
    provider_call_id: str
    caller: str
    called: str
    forwarded_from: str | None = None


class TelephoneProvider(Protocol):
    name: str
    #: The request header that carries the provider's signature.
    signature_header: str

    def verify_webhook(self, url: str, params: Sequence[tuple[str, str]], signature_header: str | None) -> None: ...
    def verify_handshake(self, websocket_url: str, query: str, signature_header: str | None) -> None: ...
    def parse_incoming(self, params: Mapping[str, str]) -> IncomingCall: ...
    def call_reference(self, params: Mapping[str, str]) -> str: ...
    def status_event(self, params: Mapping[str, str]) -> Event | None: ...
    def relay_action_event(self, params: Mapping[str, str]) -> Event: ...
    def transfer_event(self, params: Mapping[str, str]) -> Event | None: ...
    def connect_instructions(self, *, call_id: str, greeting: str, resume: str | None = None) -> str: ...
    def dial_owner_instructions(self, *, identity: str, ring_seconds: int) -> str: ...
    def fallback_instructions(self) -> str: ...
    def reject_instructions(self) -> str: ...
    def hangup_instructions(self) -> str: ...


def _require(params: Mapping[str, str], *names: str) -> None:
    missing = [name for name in names if not params.get(name)]
    if missing:
        raise GatewayError("validation_failed", "validation", f"the request lacks {', '.join(missing)}")


def _document(root: ET.Element) -> str:
    return '<?xml version="1.0" encoding="UTF-8"?>' + ET.tostring(root, encoding="unicode")


class TwilioProvider:
    name = "twilio"
    signature_header = "X-Twilio-Signature"

    # Twilio's call statuses and what each means to the state machine.
    _ENDED = {"completed": "completed", "busy": "busy", "no-answer": "noAnswer", "failed": "failed", "canceled": "canceled"}

    def __init__(self, *, auth_token: str, public_base_url: str, public_websocket_url: str, fallback_destination: str | None = None, language: str = "en-US"):
        self._token = auth_token
        self._base = public_base_url.rstrip("/")
        self._websocket = public_websocket_url
        self._fallback = fallback_destination
        self._language = language

    # MARK: Trust

    def verify_webhook(self, url: str, params: Sequence[tuple[str, str]], signature_header: str | None) -> None:
        if not signature.is_valid(self._token, url, params, signature_header):
            raise GatewayError("signature_invalid", "authentication", "the request's signature did not verify")

    def verify_handshake(self, websocket_url: str, query: str, signature_header: str | None) -> None:
        if not signature.is_valid_for_handshake(self._token, websocket_url, query, signature_header):
            raise GatewayError("signature_invalid", "authentication", "the connection's signature did not verify")

    # MARK: Provider messages to events

    def parse_incoming(self, params: Mapping[str, str]) -> IncomingCall:
        _require(params, "CallSid", "From", "To")
        return IncomingCall(params["CallSid"], params["From"], params["To"], params.get("ForwardedFrom") or None)

    def call_reference(self, params: Mapping[str, str]) -> str:
        """The provider's id for the call a status callback is about (the parent call for a transfer leg)."""
        _require(params, "CallSid")
        return params.get("ParentCallSid") or params["CallSid"]

    def status_event(self, params: Mapping[str, str]) -> Event | None:
        _require(params, "CallSid", "CallStatus")
        status = params["CallStatus"]
        key = f"status:{params['CallSid']}:{status}:{params.get('SequenceNumber', '')}"
        if status == "in-progress":
            return Event("provider.callAnswered", event_id=key)
        if status in self._ENDED:
            return Event("provider.callEnded", outcome=self._ENDED[status], event_id=key)
        return None  # queued, initiated and ringing change nothing the gateway tracks

    def relay_action_event(self, params: Mapping[str, str]) -> Event:
        _require(params, "CallSid")
        failed = params.get("SessionStatus") == "failed" or bool(params.get("ErrorCode"))
        handoff = bool((params.get("HandoffData") or "").strip())
        outcome = "failed" if failed else "handoff" if handoff else "completed"
        return Event("provider.relayEnded", outcome=outcome, event_id=f"relay-action:{params['CallSid']}:{params.get('SessionId', '')}:{outcome}")

    def transfer_event(self, params: Mapping[str, str]) -> Event | None:
        _require(params, "CallSid")
        status = params.get("DialCallStatus") or params.get("CallStatus") or ""
        key = f"transfer:{params['CallSid']}:{status}:{params.get('SequenceNumber', '')}"
        if status == "ringing":
            return Event("provider.transferRinging", event_id=key)
        if status in ("answered", "in-progress"):
            return Event("provider.transferAnswered", event_id=key)
        if status in self._ENDED:
            return Event("provider.transferEnded", outcome=self._ENDED[status], event_id=key)
        return None

    # MARK: Gateway decisions to instructions

    def connect_instructions(self, *, call_id: str, greeting: str, resume: str | None = None) -> str:
        response = ET.Element("Response")
        connect = ET.SubElement(response, "Connect", {"action": f"{self._base}/v1/provider/relay-action"})
        relay = ET.SubElement(connect, "ConversationRelay", {
            "url": self._websocket, "welcomeGreeting": greeting, "language": self._language,
            "interruptible": "any", "applicationReconnect": "true",
        })
        ET.SubElement(relay, "Parameter", {"name": "callReference", "value": call_id})
        if resume:
            ET.SubElement(relay, "Parameter", {"name": "resume", "value": resume})
        return _document(response)

    def dial_owner_instructions(self, *, identity: str, ring_seconds: int) -> str:
        response = ET.Element("Response")
        dial = ET.SubElement(response, "Dial", {"action": f"{self._base}/v1/provider/transfer-status", "timeout": str(ring_seconds)})
        client = ET.SubElement(dial, "Client", {
            "statusCallback": f"{self._base}/v1/provider/transfer-status", "statusCallbackEvent": "initiated ringing answered completed",
        })
        client.text = identity
        return _document(response)

    def fallback_instructions(self) -> str:
        response = ET.Element("Response")
        if self._fallback:
            ET.SubElement(response, "Dial").text = self._fallback
        else:
            ET.SubElement(response, "Say").text = "Sorry, nobody can take this call right now. Please try again later."
            ET.SubElement(response, "Hangup")
        return _document(response)

    def reject_instructions(self) -> str:
        response = ET.Element("Response")
        ET.SubElement(response, "Reject", {"reason": "rejected"})
        return _document(response)

    def hangup_instructions(self) -> str:
        response = ET.Element("Response")
        ET.SubElement(response, "Hangup")
        return _document(response)
