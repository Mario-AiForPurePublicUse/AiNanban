"""The HTTP and WebSocket application.

Routes follow docs/api/openapi.json. Provider webhooks are verified by signature before anything in
them is used; customer endpoints need a verified token and carry the app version, a rate limit and,
for writes, an idempotency key. Blocking storage work runs in worker threads, never on the event loop.

Not built here (later milestones, see docs/telephony.md): VoIP access tokens, usage and account
endpoints, screening preference, test sessions and the telephone status. They return 404 until then.
"""

from __future__ import annotations

import asyncio
import base64
import hashlib
import json
import logging
import re
import time
import uuid
from contextlib import asynccontextmanager
from dataclasses import dataclass, field
from datetime import datetime, timezone
from typing import Callable

from fastapi import Depends, FastAPI, Request, Response, WebSocket, WebSocketDisconnect
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse
from pydantic import ValidationError
from starlette.exceptions import HTTPException as StarletteHTTPException

import call_machine
from call_machine import Event

from . import API_VERSION, signature
from .auth import DevHS256Verifier, TokenVerifier
from .calls import CallService
from .config import Settings
from .errors import GatewayError
from .limits import RateLimiter, check_app_version
from .logging_setup import log
from .profile import ProfileService, TelephoneProfile
from .provider import TelephoneProvider, TwilioProvider
from .relay import RelayRejected, RelaySession
from .secretary import ScriptedSecretary, TelephoneIntelligence, greeting_for
from .store import Call, Store, StoreError

logger = logging.getLogger("ainanban.gateway")
_REQUEST_ID = re.compile(r"^[A-Za-z0-9_-]{8,64}$")
IDEMPOTENCY_TTL_SECONDS = 24 * 3600


class _NoVerifier:
    def verify(self, token: str, now: float) -> str:
        raise GatewayError("unauthenticated", "authentication", "this gateway has no customer token verifier configured")


@dataclass
class Gateway:
    settings: Settings
    store: Store
    service: CallService
    profiles: ProfileService
    provider: TelephoneProvider
    intelligence: TelephoneIntelligence
    verifier: TokenVerifier
    limiter: RateLimiter
    clock: Callable[[], float]
    token_delay: float = 0.0
    relays: dict[str, RelaySession] = field(default_factory=dict)


def create_app(
    settings: Settings, *, store: Store | None = None, provider: TelephoneProvider | None = None,
    intelligence: TelephoneIntelligence | None = None, verifier: TokenVerifier | None = None,
    clock: Callable[[], float] = time.time, sweep_interval: float = 1.0, token_delay: float = 0.0,
) -> FastAPI:
    settings.validate()
    owns_store = store is None
    store = store or Store(settings.database_path)
    for number, customer in settings.dev_number_assignments:
        store.assign_number(number, customer)
    service = CallService(store, settings, clock)
    if verifier is None:
        verifier = DevHS256Verifier(settings.customer_token_secret, settings.customer_token_audience) if settings.customer_token_secret else _NoVerifier()
    gateway = Gateway(
        settings=settings, store=store, service=service, profiles=ProfileService(store),
        provider=provider or TwilioProvider(
            auth_token=settings.provider_auth_token, public_base_url=settings.public_base_url,
            public_websocket_url=settings.public_websocket_url, fallback_destination=settings.fallback_destination,
        ),
        intelligence=intelligence or ScriptedSecretary(), verifier=verifier, limiter=RateLimiter(settings.rate_limit_per_minute),
        clock=clock, token_delay=token_delay,
    )

    @asynccontextmanager
    async def lifespan(app: FastAPI):
        report = await asyncio.to_thread(service.recover)
        app.state.recovery = report
        task = asyncio.create_task(_sweeper(gateway, sweep_interval)) if sweep_interval else None
        try:
            yield
        finally:
            if task is not None:
                task.cancel()
                try:
                    await task
                except asyncio.CancelledError:
                    pass
            if owns_store:
                store.close()

    app = FastAPI(title="AiNanBan telephone gateway", version=API_VERSION, lifespan=lifespan, docs_url=None, redoc_url=None, openapi_url=None)
    app.state.gateway = gateway
    _install_middleware(app, gateway)
    _install_error_handlers(app)
    _install_provider_routes(app, gateway)
    _install_customer_routes(app, gateway)
    _install_operations_routes(app, gateway)
    _install_relay_route(app, gateway)
    return app


# MARK: Cross-cutting

def _install_middleware(app: FastAPI, gateway: Gateway) -> None:
    @app.middleware("http")
    async def request_envelope(request: Request, call_next):
        supplied = request.headers.get("x-request-id", "")
        request.state.request_id = supplied if _REQUEST_ID.match(supplied) else str(uuid.uuid4())
        started = time.perf_counter()
        length = request.headers.get("content-length", "")
        if length.isdigit() and int(length) > gateway.settings.max_body_bytes:
            response = _error_response(GatewayError("payload_too_large", "validation", f"the request body is larger than {gateway.settings.max_body_bytes} bytes"), request.state.request_id)
        else:
            response = await call_next(request)
        response.headers["X-Request-ID"] = request.state.request_id
        log(logger, logging.INFO, "request", method=request.method, path=request.url.path, status=response.status_code,
            request_id=request.state.request_id, duration_ms=round((time.perf_counter() - started) * 1000, 1))
        return response


def _error_response(error: GatewayError, request_id: str) -> JSONResponse:
    headers = {"Retry-After": str(error.retry_after_seconds)} if error.retry_after_seconds else None
    return JSONResponse(error.envelope(request_id), status_code=error.status, headers=headers)


def _request_id(request: Request) -> str:
    return getattr(request.state, "request_id", "unknown")


def _install_error_handlers(app: FastAPI) -> None:
    @app.exception_handler(GatewayError)
    async def gateway_error(request: Request, error: GatewayError):
        log(logger, logging.WARNING, "request.refused", code=error.code, stage=error.stage, request_id=_request_id(request))
        return _error_response(error, _request_id(request))

    @app.exception_handler(RequestValidationError)
    async def invalid_request(request: Request, error: RequestValidationError):
        # Field names and what is wrong with them; never the values, which may be personal.
        problems = "; ".join(f"{'.'.join(str(part) for part in item['loc'])}: {item['msg']}" for item in error.errors()[:8])
        return _error_response(GatewayError("validation_failed", "validation", problems or "the request did not match the contract"), _request_id(request))

    @app.exception_handler(StarletteHTTPException)
    async def http_error(request: Request, error: StarletteHTTPException):
        if error.status_code == 404:
            return _error_response(GatewayError("not_found", "routing", "there is no such endpoint or resource"), _request_id(request))
        return _error_response(GatewayError("validation_failed", "routing", str(error.detail), status_override=error.status_code), _request_id(request))

    @app.exception_handler(Exception)
    async def unexpected(request: Request, error: Exception):
        # The class name says what kind of fault it was; the message may contain data, so it is only logged.
        log(logger, logging.ERROR, "request.unexpected_fault", request_id=_request_id(request), error_type=type(error).__name__)
        return _error_response(GatewayError("internal_error", "application", f"an unexpected fault occurred ({type(error).__name__})"), _request_id(request))


def _iso(moment: float | None) -> str | None:
    return None if moment is None else datetime.fromtimestamp(moment, tz=timezone.utc).isoformat().replace("+00:00", "Z")


# MARK: Health and readiness

def _install_operations_routes(app: FastAPI, gateway: Gateway) -> None:
    @app.get("/v1/health")
    def health():
        try:
            gateway.store.ping()
            status = "ok"
        except StoreError:
            status = "down"
        return {"status": status, "apiVersion": API_VERSION, "minimumAppVersion": gateway.settings.minimum_app_version}

    @app.get("/v1/ready")
    def ready(request: Request):
        checks: dict[str, str] = {}
        try:
            gateway.store.ping()
            checks["database"] = f"schema {gateway.store.schema_version()}"
        except StoreError as error:
            checks["database"] = f"failed: {error}"
        checks["providerSigningSecret"] = "set" if gateway.settings.provider_auth_token else "missing"
        checks["customerVerifier"] = "unavailable" if isinstance(gateway.verifier, _NoVerifier) else "available"
        recovery = getattr(request.app.state, "recovery", None)
        checks["recovery"] = "not run" if recovery is None else f"{len(recovery.applied)} deadlines fired, {len(recovery.stale)} stale calls"
        failing = [name for name, value in checks.items() if value.startswith("failed") or value in ("missing", "not run")]
        if failing:
            raise GatewayError("not_ready", "readiness", "not ready: " + ", ".join(f"{name} ({checks[name]})" for name in failing))
        return {"ready": True, "checks": checks}


# MARK: Provider webhooks

async def _verified_form(request: Request, gateway: Gateway) -> tuple[list[tuple[str, str]], dict[str, str]]:
    body = await request.body()
    if len(body) > gateway.settings.max_body_bytes:
        raise GatewayError("payload_too_large", "validation", f"the request body is larger than {gateway.settings.max_body_bytes} bytes")
    try:
        pairs = signature.form_pairs(body)
    except UnicodeDecodeError:
        raise GatewayError("validation_failed", "validation", "the request body is not valid UTF-8 form data") from None
    url = signature.public_url(gateway.settings.public_base_url, request.url.path, request.url.query)
    gateway.provider.verify_webhook(url, pairs, request.headers.get(gateway.provider.signature_header))
    return pairs, dict(signature.as_mapping(pairs))


def _xml(content: str) -> Response:
    return Response(content=content, media_type="application/xml")


def _duration(params: dict[str, str]) -> int | None:
    value = params.get("CallDuration", "")
    return int(value) if value.isdigit() else None


def _install_provider_routes(app: FastAPI, gateway: Gateway) -> None:
    store, service, provider = gateway.store, gateway.service, gateway.provider

    def incoming(call_sid: str, caller: str, called: str) -> str:
        key = f"voice:{call_sid}"
        with store.transaction():
            seen = store.webhook(key)
            if seen is not None and seen["response"] is not None:
                return seen["response"]  # a retry gets the same instructions, not a second call
            decision = service.decide_incoming(called)
            if decision.action == "reject" or decision.customer_id is None:
                log(logger, logging.WARNING, "incoming.rejected", reason=decision.reason, called=called)
                instructions = provider.reject_instructions()
            else:
                call, _ = service.open_call(provider_call_id=call_sid, customer_id=decision.customer_id, caller_number=caller)
                if decision.action == "fallback":
                    service.apply(call.id, Event("policy.fallbackRequired", event_id=f"fallback:{call_sid}"))
                    log(logger, logging.INFO, "incoming.fallback", call_id=call.id, reason=decision.reason)
                    instructions = provider.fallback_instructions()
                else:
                    view = gateway.profiles.view(decision.customer_id, datetime.fromtimestamp(gateway.clock(), tz=timezone.utc))
                    instructions = provider.connect_instructions(call_id=call.id, greeting=greeting_for(view))
            store.remember_webhook(key, instructions, gateway.clock())
        return instructions

    @app.post("/v1/provider/voice")
    async def receive_incoming_call(request: Request):
        _, params = await _verified_form(request, gateway)
        details = provider.parse_incoming(params)
        return _xml(await asyncio.to_thread(incoming, details.provider_call_id, details.caller, details.called))

    def status(params: dict[str, str]) -> None:
        event = provider.status_event(params)
        call = store.call_by_provider_id(provider.call_reference(params))
        if event is None:
            return
        if call is None:
            log(logger, logging.WARNING, "status.unknown_call", status=params.get("CallStatus", ""))
            return
        service.apply(call.id, event, duration_seconds=_duration(params))

    @app.post("/v1/provider/call-status", status_code=204)
    async def receive_call_status(request: Request):
        _, params = await _verified_form(request, gateway)
        await asyncio.to_thread(status, params)
        return Response(status_code=204)

    def relay_action(params: dict[str, str]) -> str:
        event = provider.relay_action_event(params)
        key = f"relay-action:{event.event_id}"
        with store.transaction():
            seen = store.webhook(key)
            if seen is not None and seen["response"] is not None:
                return seen["response"]  # the same callback answered the same way
            call = store.call_by_provider_id(params["CallSid"])
            if call is None:
                log(logger, logging.WARNING, "relay_action.unknown_call")
                instructions = provider.hangup_instructions()
            else:
                applied = service.apply(call.id, event)
                instructions = _instructions_for(gateway, applied.call, applied.effects)
            store.remember_webhook(key, instructions, gateway.clock())
        return instructions

    @app.post("/v1/provider/relay-action")
    async def receive_relay_action(request: Request):
        _, params = await _verified_form(request, gateway)
        return _xml(await asyncio.to_thread(relay_action, params))

    def transfer_status(params: dict[str, str]) -> str:
        event = provider.transfer_event(params)
        call = store.call_by_provider_id(provider.call_reference(params))
        if event is None or call is None:
            return provider.hangup_instructions() if call is None and event is not None else "<Response/>"
        key = f"transfer:{event.event_id}"
        with store.transaction():
            seen = store.webhook(key)
            if seen is not None and seen["response"] is not None:
                return seen["response"]
            applied = service.apply(call.id, event)
            if "DialCallStatus" in params:
                # This is the call to the owner's device ending: the provider wants to know what to do next.
                instructions = _instructions_for(gateway, applied.call, applied.effects)
            else:
                instructions = "<Response/>"
            store.remember_webhook(key, instructions, gateway.clock())
        return instructions

    @app.post("/v1/provider/transfer-status")
    async def receive_transfer_status(request: Request):
        _, params = await _verified_form(request, gateway)
        return _xml(await asyncio.to_thread(transfer_status, params))


def _instructions_for(gateway: Gateway, call: Call, effects: tuple[str, ...]) -> str:
    """The provider's next instructions for a call, decided only by the effects the state machine produced."""
    provider = gateway.provider
    defaults = gateway.service.spec["defaults"]
    if "dialRegisteredClient" in effects:
        # The identity is a placeholder until the VoIP registration exists (milestone C).
        return provider.dial_owner_instructions(identity=f"customer-{call.customer_id}", ring_seconds=max(10, defaults["transferWatchdogSeconds"] - 15))
    if "returnCallerToSecretary" in effects:
        return provider.connect_instructions(call_id=call.id, greeting=greeting_for(gateway.profiles.view(call.customer_id, datetime.fromtimestamp(gateway.clock(), tz=timezone.utc)), resumed_after_failed_transfer=True), resume="transferFailed")
    if "routeToFallback" in effects:
        return provider.fallback_instructions()
    return provider.hangup_instructions()


# MARK: Customer endpoints

def _call_json(call: Call, followups: list) -> dict:
    return {
        "id": call.id, "providerCallId": call.provider_call_id, "customerId": call.customer_id, "state": call.state,
        "transfer": call.transfer, "isTest": call.is_test, "callerNumber": call.caller_number, "callerName": call.caller_name,
        "startedAt": _iso(call.started_at), "durationSeconds": call.duration_seconds, "category": call.category,
        "summary": call.summary, "informationUsed": call.information_used, "actionsProposed": call.actions_proposed,
        "actionsCompleted": call.actions_completed, "permissionDecisions": call.permission_decisions,
        "followUps": [{"id": f.id, "kind": f.kind, "status": f.status, "detail": f.detail} for f in followups],
    }


def _encode_cursor(call: Call) -> str:
    return base64.urlsafe_b64encode(f"{call.started_at!r}|{call.id}".encode()).decode().rstrip("=")


def _decode_cursor(cursor: str) -> tuple[float, str]:
    try:
        text = base64.urlsafe_b64decode(cursor + "=" * (-len(cursor) % 4)).decode()
        started, _, call_id = text.partition("|")
        return float(started), str(uuid.UUID(call_id))
    except (ValueError, UnicodeDecodeError):
        raise GatewayError("validation_failed", "validation", "the cursor is not one this service issued") from None


def _install_customer_routes(app: FastAPI, gateway: Gateway) -> None:
    store, profiles = gateway.store, gateway.profiles

    def authenticate(request: Request) -> str:
        now = gateway.clock()
        host = request.client.host if request.client else "unknown"
        gateway.limiter.check(f"ip:{host}", now)
        header = request.headers.get("authorization", "")
        scheme, _, token = header.partition(" ")
        if scheme.lower() != "bearer" or not token.strip():
            raise GatewayError("unauthenticated", "authentication", "a bearer token is required")
        customer = gateway.verifier.verify(token.strip(), now)
        check_app_version(request.headers.get("x-ainanban-app-version"), gateway.settings.minimum_app_version)
        gateway.limiter.check(f"customer:{customer}", now)
        return customer

    # Telephone Secretary Profile

    @app.get("/v1/telephone/profile")
    def get_profile(customer: str = Depends(authenticate)):
        profile = profiles.get(customer)
        if profile is None:
            raise GatewayError("not_found", "storage", "no telephone profile has been stored for this customer")
        return profile.model_dump(mode="json")

    def replace(customer: str, body: bytes, key: str) -> tuple[int, dict]:
        fingerprint = hashlib.sha256(b"PUT /v1/telephone/profile\n" + body).hexdigest()
        now = datetime.fromtimestamp(gateway.clock(), tz=timezone.utc)
        with store.transaction():
            store.purge_idempotency(gateway.clock() - IDEMPOTENCY_TTL_SECONDS)
            earlier = store.idempotent_response(customer, key)
            if earlier is not None:
                if earlier["fingerprint"] != fingerprint:
                    raise GatewayError("idempotency_conflict", "validation", "this Idempotency-Key was already used with a different request")
                return earlier["status"], earlier["response"]
            try:
                incoming = TelephoneProfile.model_validate_json(body)
            except ValidationError as error:
                problems = "; ".join(f"{'.'.join(str(part) for part in item['loc'])}: {item['msg']}" for item in error.errors()[:8])
                raise GatewayError("validation_failed", "validation", problems) from None
            stored = profiles.replace(customer, incoming, now).model_dump(mode="json")
            store.remember_response(customer, key, fingerprint, 200, stored, gateway.clock())
            return 200, stored

    @app.put("/v1/telephone/profile")
    async def replace_profile(request: Request, customer: str = Depends(authenticate)):
        key = request.headers.get("idempotency-key", "")
        if not 16 <= len(key) <= 128:
            raise GatewayError("validation_failed", "validation", "an Idempotency-Key header of 16 to 128 characters is required")
        status, body = await asyncio.to_thread(replace, customer, await request.body(), key)
        return JSONResponse(body, status_code=status)

    @app.delete("/v1/telephone/profile", status_code=204)
    def delete_profile(customer: str = Depends(authenticate)):
        profiles.delete(customer)
        return Response(status_code=204)

    # Calls

    @app.get("/v1/calls")
    def list_calls(limit: int = 25, cursor: str | None = None, customer: str = Depends(authenticate)):
        if not 1 <= limit <= 100:
            raise GatewayError("validation_failed", "validation", "limit must be between 1 and 100")
        rows = store.calls_for_customer(customer, limit=limit + 1, before=_decode_cursor(cursor) if cursor else None)
        page, more = rows[:limit], len(rows) > limit
        return {"items": [_call_json(call, store.followups(call.id)) for call in page], "nextCursor": _encode_cursor(page[-1]) if more else None}

    def own_call(customer: str, call_id: str) -> Call:
        call = store.call(call_id)
        # Another customer's call is reported exactly like one that does not exist.
        if call is None or call.customer_id != customer:
            raise GatewayError("not_found", "storage", "no such call")
        return call

    @app.get("/v1/calls/{call_id}")
    def get_call(call_id: str, customer: str = Depends(authenticate)):
        call = own_call(customer, call_id)
        return _call_json(call, store.followups(call.id))

    @app.delete("/v1/calls/{call_id}", status_code=204)
    def delete_call(call_id: str, customer: str = Depends(authenticate)):
        own_call(customer, call_id)
        store.delete_call(customer, call_id)
        return Response(status_code=204)


# MARK: Real-time conversation

def _install_relay_route(app: FastAPI, gateway: Gateway) -> None:
    @app.websocket("/v1/relay")
    async def relay(websocket: WebSocket):
        settings = gateway.settings
        if settings.relay_require_signature:
            try:
                gateway.provider.verify_handshake(settings.public_websocket_url, websocket.url.query, websocket.headers.get(gateway.provider.signature_header))
            except GatewayError as error:
                log(logger, logging.WARNING, "relay.handshake_refused", code=error.code, stage=error.stage)
                await websocket.close(code=1008)  # refused before the connection is accepted
                return
        await websocket.accept()
        session = RelaySession(
            service=gateway.service, profiles=gateway.profiles, provider=gateway.provider, send=websocket.send_json,
            intelligence=gateway.intelligence, transfer_enabled=settings.transfer_enabled, token_delay=gateway.token_delay,
        )
        try:
            while True:
                raw = await websocket.receive_text()
                if len(raw) > settings.max_body_bytes:
                    await websocket.close(code=1009)
                    break
                try:
                    message = json.loads(raw)
                except json.JSONDecodeError:
                    log(logger, logging.WARNING, "relay.malformed_message")
                    continue
                if not isinstance(message, dict):
                    continue
                await session.handle(message)
                if session.call_id and gateway.relays.get(session.call_id) is not session:
                    gateway.relays[session.call_id] = session
        except WebSocketDisconnect:
            pass
        except RelayRejected as refusal:
            log(logger, logging.WARNING, "relay.rejected", reason=str(refusal))
            await websocket.close(code=1008)
        finally:
            if session.call_id and gateway.relays.get(session.call_id) is session:
                del gateway.relays[session.call_id]
            await session.close()


# MARK: Background work

async def _sweeper(gateway: Gateway, interval: float) -> None:
    """Fires deadlines that have passed, and speaks the goodbye when a conversation reaches its limit."""
    while True:
        await asyncio.sleep(interval)
        try:
            for applied in await asyncio.to_thread(gateway.service.sweep):
                if "speakGoodbyeAndHangUp" in applied.effects and (relay := gateway.relays.get(applied.call.id)):
                    await relay.say_goodbye_and_end()
        except asyncio.CancelledError:
            raise
        except Exception as error:  # noqa: BLE001 - one bad sweep must not stop the next
            log(logger, logging.ERROR, "sweep.failed", error_type=type(error).__name__, error=str(error)[:200])
