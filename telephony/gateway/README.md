# Telephone gateway

An isolated service that answers a telephone provider's webhooks and real-time conversation connection for one AiNanBan customer, holds the provider credentials the app must not have, and takes a message when the owner cannot. **It runs locally against a simulated provider. It has never been connected to a real provider, no number exists, and nothing is deployed.** See [docs/telephony.md](../../docs/telephony.md) for the design and what must be true before a real call, [docs/api/README.md](../../docs/api/README.md) for the contract, and [ADR 0001](../../docs/adr/0001-gateway-framework.md) for why FastAPI.

## Layout

| Path | Purpose |
| --- | --- |
| `call_machine.py`, `simulator.py`, `../spec/call-state-machine.json` | The call state machine as shared data, its reference implementation and a simulated provider (since 0.4.0). The gateway uses them unchanged; `restore()` rebuilds a call from saved fields |
| `ainanban_gateway/app.py` | The FastAPI application: routes, middleware, error handlers, the deadline sweeper |
| `ainanban_gateway/calls.py` | Opens calls, applies events atomically, keeps deadlines, recovers after a restart |
| `ainanban_gateway/store.py` | SQLite persistence with numbered migrations |
| `ainanban_gateway/provider.py`, `signature.py` | The provider adapter (Twilio) and signature verification |
| `ainanban_gateway/relay.py` | One real-time conversation: message formats, interruption by generation, reconnection |
| `ainanban_gateway/secretary.py` | The telephone intelligence interface and the deterministic scripted secretary |
| `ainanban_gateway/profile.py` | The Telephone Secretary Profile |
| `ainanban_gateway/auth.py`, `limits.py`, `config.py`, `errors.py`, `logging_setup.py` | Customer tokens (development verifier only), rate limits, configuration, one error shape, redacted JSON logs |
| `test_*.py`, `gateway_testkit.py` | The tests (below) |
| `requirements.txt` | Exact versions of every dependency, as installed and tested |

## Run it

```bash
python3 -m venv telephony/gateway/.venv
telephony/gateway/.venv/bin/pip install -r telephony/gateway/requirements.txt
cp telephony/.env.example telephony/.env.development     # then edit: placeholders only, no real credentials
cd telephony/gateway && .venv/bin/python -m ainanban_gateway --env-file ../.env.development
```

It binds to `127.0.0.1:8080` and refuses to start, listing every problem, if the configuration is unsafe (no signing secret, a PostgreSQL URL it cannot use, `RECORD_AUDIO=true`, or `production` without an identity verifier, which does not exist). `development` seeds the number-to-customer map from `DEV_NUMBER_ASSIGNMENTS`; there is no purchased number. The `.venv` and local databases are git-ignored.

## Test it

```bash
python3 scripts/check_repo.py          # includes the gateway tests; fails if the environment above is missing
telephony/gateway/.venv/bin/python -m unittest discover -s telephony/gateway -v
```

| File | Tests | What it covers |
| --- | --- | --- |
| `test_call_machine.py`, `test_contract.py` | 33 | The state machine against simulated and perturbed provider events; the API contract's own consistency and agreement with the specification |
| `test_gateway_unit.py` | 83 | Configuration, signatures, tokens, limits, log redaction, storage, the call service (restore, deadlines, recovery, finalization, policy), the provider adapter, the profile, the secretary |
| `test_gateway_http.py` | 66 | The running app in-process: webhook trust, incoming calls and fallback routing, status callbacks, the whole conversation over WebSocket (message-taking, interruption, reconnection, failing intelligence, conversation limit), transfer, restarts, customer endpoints, agreement with `openapi.json` |
| `test_gateway_live.py` | 4 | The app behind **uvicorn on a real loopback socket**, played by a real HTTP and WebSocket client: a whole call, a forged request, the deadline sweeper in real time, clean shutdown |

Every test uses a made-up signing secret, a fake clock where time matters, and an in-memory or temporary database. They show the logic is consistent and its failures are reported honestly; they are **not evidence of how a real provider, carrier or caller behaves**.

## What it implements

| Operation | |
| --- | --- |
| `GET /v1/health`, `GET /v1/ready` | Health, and readiness that names each failing check |
| `POST /v1/provider/voice`, `call-status`, `relay-action`, `transfer-status` | Provider webhooks, all signature-verified before the body is used |
| `WebSocket /v1/relay` | The conversation |
| `GET`, `PUT`, `DELETE /v1/telephone/profile` | The profile (needs a customer token and an `Idempotency-Key` on writes) |
| `GET /v1/calls`, `GET`, `DELETE /v1/calls/{id}` | Call records |

Not built, and answered with 404 until their milestones: VoIP access token and registration, usage, account deletion, screening preference, test sessions, telephone status. A test lists them so the contract and the code cannot drift apart silently.

## Trust: the provider's signature

Every webhook carries `X-Twilio-Signature`: the base64 of an HMAC-SHA1, keyed by the account's auth token, over the full request URL followed by each form parameter sorted by name as `name` then `value`. The gateway recomputes it, compares in constant time and refuses with `403 signature_invalid` (stage `authentication`) **before** reading anything else, storing nothing. Details that matter:

- **Behind a reverse proxy** the URL the application sees is not the URL the provider signed. The signed URL is the one configured at the provider, so the gateway builds it from `PUBLIC_BASE_URL` plus the request's path and query, **never** from `Host` or `X-Forwarded-*`, which a client could set. A URL is also tried with and without its default port.
- Form bodies only; a body larger than 64 KiB is refused with 413 before it is parsed.
- The WebSocket handshake carries the same header. The provider's onboarding page says to verify it; **how it is formed for a handshake is unverified**, so the gateway accepts the configured `wss://` URL or its `https://` form with no parameters and refuses the connection (1008) otherwise. `RELAY_REQUIRE_SIGNATURE` may be turned off for local experiments but never in production.
- Retried webhooks are deduplicated by call id (voice), event id (status) or session (relay action), and the same callback gets the same instructions back, stored the first time.
- The signature test pins this implementation's output for a fixed request; it has not been checked against a request from the real provider.

## The conversation

Message shapes are in [docs/api/README.md](../../docs/api/README.md#conversation-websocket). Behaviour implemented and tested:

- **Setup** names the call by the `callReference` parameter the gateway put in its own instructions; the call sid must match, and an unknown or mismatched call is refused. Setup is the only message that can start the conversation (`provider.relaySetup`).
- **Prompt** (the caller's words). The provider may split an utterance; only the last part (`last: true`) starts a reply.
- **Interrupt.** Each reply has a generation number. An interruption or a new utterance supersedes it: tokens not yet sent are dropped, and the history keeps only `utteranceUntilInterrupt`, what the caller actually heard. What a caller said that changes the call (a "yes" that confirms a message) is saved even if they interrupt the reply to it.
- **Reconnect.** The conversation state is saved after every turn, so a new connection for the same call (`applicationReconnect`) continues where it was.
- **Error.** The provider's description is recorded on the call's audit trail.
- **Failure of the intelligence.** If the configured intelligence raises, the real error (class and message) is recorded and the **fixed script** takes over for the rest of the call. The caller is never dropped, and no other model is used.
- **Hand-off.** With `TRANSFER_ENABLED=true` and the state machine's approval (`secretary.transferRequested`, at most two per call), the session ends with `{"type":"end","handoffData":"{…}"}`; the next callback answers with instructions that dial the owner's registered client (identity `customer-<id>`, a **placeholder** until VoIP registration exists), and a failed transfer returns the caller to the secretary with a "couldn't reach them" greeting. Only the provider's events can mark the call answered, bridged or completed.
- **Limits.** `MAX_CONVERSATION_SECONDS`, `RELAY_SETUP_TIMEOUT_SECONDS` and `TRANSFER_WATCHDOG_SECONDS` become persisted deadlines, fired by a sweeper once a second. When the conversation limit is reached the secretary says it must end the call and ends it.
- **Not implemented:** silence handling (prompting twice, then taking a message) because the provider's events for silence are unverified; DTMF is recorded as "a key was pressed" and nothing else; voice and language selection beyond a configurable default (`en-US`).

## The secretary

`TelephoneIntelligence` is an interface, independent of the provider and of any hosted model. The only implementation is `ScriptedSecretary`: a deterministic script with keyword rules, **not a language model**. It takes a name and a reason, offers a callback number, confirms, and saves a message, a callback and (for meeting requests) a scheduling request as follow-ups. Rules enforced and tested: the greeting always says it is an AI; it never asks for passwords, codes, card or account numbers; it never books anything, it only passes a meeting request on (`requiresApproval`); a scam-looking caller gets no information and a flagged message; an emergency gets the emergency-number message and the call ends; information is shared only from the active profile; every proposal is recorded as `allowed`, `requiresApproval` or `denied` with its reason on the call record.

## Persistence, recovery and privacy

- SQLite, write-ahead mode, numbered migrations; a database from a newer version is refused. Every change to a call is one transaction: state, audit entry and deadlines together.
- After a restart the state, the audit trail and the already-applied event ids are restored, so a replayed event is still a duplicate. At start, deadlines that passed while it was down are fired, and calls still open long after they should have ended are listed as **stale** (the audit trail says only the provider can say how they ended; reconciling against the provider's own record is a milestone B task).
- What a caller said is kept only while the call is open, for reconnection, and erased when the record is finalized. It is never logged: logs are JSON lines in which phone numbers keep only their last four digits and anything that looks like a credential is replaced. Raw audio is never recorded and the gateway refuses to start with `RECORD_AUDIO=true`.
- Caller ID and the name a caller gives are recorded as presented, never as verified identity. The call record carries no model reasoning and no audio.

## Dependencies

FastAPI 0.165.0, Starlette 1.10.0, pydantic 2.14.4, uvicorn 0.55.0, websockets 17.4 and httpx 0.29.0, with their dependencies, pinned in `requirements.txt` as installed from PyPI on 2026-11-29. FastAPI's test client prints a notice that it now prefers a newer `httpx2` package; the pinned `httpx` works and the notice is silenced in the tests. Nothing else was installed.

## Not verified

Everything about a real provider: parameter names and order of the relay and client-leg callbacks, how the handshake is signed, what the provider sends on retries, timing, latency, interruption quality and recognition accuracy. Load and concurrency. Anything about carrier forwarding. A hosted model. Deployment, TLS termination and a production database.
