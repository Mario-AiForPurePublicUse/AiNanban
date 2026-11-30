"""Customer authentication for the endpoints the iPhone app calls.

The identity provider is not chosen yet (docs/adr/0008-authentication-providers.md), so the only
verifier built is a development one: an HS256 token signed with a shared secret. It exists so the
customer endpoints can be built and tested; the gateway refuses to start in production with it.

The customer identifier always comes from the verified token's `sub`, never from the request.
"""

from __future__ import annotations

import base64
import hashlib
import hmac
import json
import time
from typing import Protocol

from .errors import GatewayError

#: A token may not live longer than this, whatever its `exp` says.
MAXIMUM_LIFETIME_SECONDS = 24 * 3600


class TokenVerifier(Protocol):
    def verify(self, token: str, now: float) -> str:
        """Returns the customer identifier, or raises `GatewayError('unauthenticated', ...)`."""


def _b64(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def _unb64(text: str) -> bytes:
    return base64.urlsafe_b64decode(text + "=" * (-len(text) % 4))


def issue_dev_token(secret: str, customer_id: str, audience: str, *, now: float | None = None, lifetime: int = 900) -> str:
    """A development token for tests and local runs. Never used with a real identity provider."""
    issued = int(now if now is not None else time.time())
    header = _b64(json.dumps({"alg": "HS256", "typ": "JWT"}, separators=(",", ":")).encode())
    claims = _b64(json.dumps({"sub": customer_id, "aud": audience, "iat": issued, "exp": issued + lifetime}, separators=(",", ":")).encode())
    signature = hmac.new(secret.encode(), f"{header}.{claims}".encode(), hashlib.sha256).digest()
    return f"{header}.{claims}.{_b64(signature)}"


class DevHS256Verifier:
    def __init__(self, secret: str, audience: str):
        if not secret:
            raise ValueError("a development verifier needs a secret")
        self._secret = secret.encode()
        self._audience = audience

    def verify(self, token: str, now: float) -> str:
        def refuse(reason: str) -> GatewayError:
            return GatewayError("unauthenticated", "authentication", reason)

        try:
            header_part, claims_part, signature_part = token.split(".")
            header = json.loads(_unb64(header_part))
            claims = json.loads(_unb64(claims_part))
            signature = _unb64(signature_part)
        except (ValueError, json.JSONDecodeError):
            raise refuse("the token is not a well-formed JWT") from None
        # Only the one algorithm this verifier was built for; "none" and others are refused outright.
        if header.get("alg") != "HS256":
            raise refuse("the token's algorithm is not accepted")
        expected = hmac.new(self._secret, f"{header_part}.{claims_part}".encode(), hashlib.sha256).digest()
        if not hmac.compare_digest(signature, expected):
            raise refuse("the token's signature does not verify")
        if claims.get("aud") != self._audience:
            raise refuse("the token was issued for a different audience")
        expires, issued = claims.get("exp"), claims.get("iat")
        if not isinstance(expires, (int, float)) or not isinstance(issued, (int, float)):
            raise refuse("the token has no valid issue and expiry times")
        if now >= expires:
            raise refuse("the token has expired")
        if expires - issued > MAXIMUM_LIFETIME_SECONDS:
            raise refuse("the token lives longer than the 24 hours allowed")
        subject = claims.get("sub")
        if not isinstance(subject, str) or not subject:
            raise refuse("the token names no customer")
        return subject
