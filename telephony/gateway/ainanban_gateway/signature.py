"""Verifying that a request really came from the telephone provider.

The provider signs each webhook with the account's auth token: the signature is the base64 of an
HMAC-SHA1 over the full request URL followed by every form parameter, sorted by name, as `name` then
`value` with nothing between them. (Documented by the provider; the algorithm is the provider's, not
ours.) The comparison is constant-time and happens before the body is used for anything.

**Behind a reverse proxy** the URL the application sees (internal scheme, host and port) is not the URL
the provider signed. The signed URL is the one configured at the provider, so the gateway builds it
from `PUBLIC_BASE_URL` and the request's path and query, never from the `Host` or `X-Forwarded-*`
headers a client could set. For the same reason a URL is tried with and without its default port,
because the provider's own libraries accept both.
"""

from __future__ import annotations

import base64
import hashlib
import hmac
from typing import Iterable, Mapping, Sequence
from urllib.parse import urlsplit, urlunsplit


def compute(auth_token: str, url: str, params: Iterable[tuple[str, str]] = ()) -> str:
    """The provider's signature for `url` and the form `params`."""
    data = url
    for name, value in sorted(params, key=lambda pair: (pair[0], pair[1])):
        data += name + value
    digest = hmac.new(auth_token.encode("utf-8"), data.encode("utf-8"), hashlib.sha1).digest()
    return base64.b64encode(digest).decode("ascii")


def _with_default_port_variants(url: str) -> list[str]:
    parts = urlsplit(url)
    host = parts.hostname or ""
    default = {"https": 443, "http": 80, "wss": 443, "ws": 80}.get(parts.scheme)
    if default is None:
        return [url]
    userinfo = f"{parts.username}@" if parts.username else ""
    without = urlunsplit((parts.scheme, f"{userinfo}{host}", parts.path, parts.query, ""))
    with_port = urlunsplit((parts.scheme, f"{userinfo}{host}:{parts.port or default}", parts.path, parts.query, ""))
    return [without, with_port] if parts.port in (None, default) else [url]


def public_url(public_base_url: str, path: str, query: str = "") -> str:
    """The URL the provider signed: the configured public base plus this request's path and query."""
    base = public_base_url.rstrip("/")
    return f"{base}{path}" + (f"?{query}" if query else "")


def candidates(url: str) -> list[str]:
    """Every URL spelling the provider may have signed for `url`."""
    return _with_default_port_variants(url)


def is_valid(auth_token: str, url: str, params: Sequence[tuple[str, str]], signature: str | None) -> bool:
    if not signature or not auth_token:
        return False
    return any(hmac.compare_digest(compute(auth_token, candidate, params), signature) for candidate in candidates(url))


def is_valid_for_handshake(auth_token: str, websocket_url: str, query: str, signature: str | None) -> bool:
    """The WebSocket handshake carries the same header. The provider's onboarding page says to verify it;
    how the signature is formed for a handshake is **unverified**, so the gateway accepts the configured
    `wss://` URL or its `https://` form, with no form parameters. Confirm against a real connection."""
    if not signature or not auth_token:
        return False
    full = websocket_url + (f"?{query}" if query else "")
    spellings = list(candidates(full))
    if full.startswith("wss://"):
        spellings += candidates("https://" + full.removeprefix("wss://"))
    return any(hmac.compare_digest(compute(auth_token, spelling, ()), signature) for spelling in spellings)


def form_pairs(body: bytes) -> list[tuple[str, str]]:
    """Form parameters in their original order, duplicates kept, as the provider signed them."""
    from urllib.parse import parse_qsl

    return parse_qsl(body.decode("utf-8", errors="strict"), keep_blank_values=True, strict_parsing=False)


def as_mapping(pairs: Sequence[tuple[str, str]]) -> Mapping[str, str]:
    """The last value for each name (the provider never repeats a name in these webhooks)."""
    return {name: value for name, value in pairs}
