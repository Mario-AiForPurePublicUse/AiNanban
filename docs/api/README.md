# Backend API

The contract between the iPhone app, the telephone provider and the telephone gateway. **Contract 0.2.0. The gateway in [`telephony/gateway`](../../telephony/gateway/README.md) implements the milestone B and E operations and the call-record operations of F locally, against a simulated provider; nothing is deployed and no real provider has called it.** The machine-readable contract is [openapi.json](openapi.json) (OpenAPI 3.1); this page covers what OpenAPI cannot: the WebSocket, the mapping from provider events, errors, retries and compatibility.

Every operation in the contract carries `x-phase`, the milestone that builds it (B to F), and `x-verification` where it depends on provider behaviour that no real call has confirmed.

## Authentication

| Caller | Scheme | Notes |
| --- | --- | --- |
| iPhone app | `customerBearer`: a short-lived JWT from the identity provider (not yet chosen) | The customer identifier comes from the verified token, never from a request field |
| Telephone provider | `providerSignature`: the `X-Twilio-Signature` header | Verified over the full URL and form parameters, in constant time, before the body is used. The provider's onboarding page also asks for it on the WebSocket handshake (**documented**); how it is computed for a handshake is **unverified** |
| Health check | None | `/v1/health` only; reveals no customer data |

Provider credentials, signing secrets and model credentials live only on the backend. The app holds none.

## Endpoints

| Operation | Path | Milestone |
| --- | --- | --- |
| Health and readiness | `GET /v1/health`, `GET /v1/ready` | B |
| Incoming call, call status | `POST /v1/provider/voice`, `/v1/provider/call-status` | B |
| Conversation ended, transfer status | `POST /v1/provider/relay-action`, `/v1/provider/transfer-status` | C |
| VoIP access token, remove registration | `POST /v1/voip/access-token`, `DELETE /v1/voip/registration` | C |
| Pause or resume screening, test session | `PUT /v1/telephone/screening`, `POST /v1/telephone/test-sessions` | D |
| Telephone Secretary Profile | `GET`, `PUT`, `DELETE /v1/telephone/profile` | E |
| Status, calls, usage, account deletion | `GET /v1/telephone/status`, `/v1/calls`, `/v1/calls/{callId}`, `/v1/usage`; `DELETE /v1/calls/{callId}`, `/v1/account` | F |

The service never places an outbound call. A setup test is armed with `POST /v1/telephone/test-sessions` and the owner then dials the assigned number from the verified number.

## Conversation WebSocket

Not expressible in OpenAPI. The provider connects to a `wss://` URL named in the call instructions. Message shapes below are **documented** (provider reference read 2026-11-29); unknown or invalid messages we send are answered with error 64107 and, after ten in a row, the session closes with 1007 (error 64105).

From the provider:

```json
{ "type": "setup", "sessionId": "…", "callSid": "…", "from": "+1…", "to": "+1…", "direction": "inbound", "callType": "PSTN", "customParameters": { "callReference": "…" } }
{ "type": "prompt", "voicePrompt": "Can I leave a message?", "lang": "en-US", "last": true }
{ "type": "interrupt", "utteranceUntilInterrupt": "Of course, I can take a", "durationUntilInterruptMs": 460 }
{ "type": "dtmf", "digit": "1" }
{ "type": "error", "description": "…" }
```

To the provider:

```json
{ "type": "text", "token": "Of course. ", "last": false }
{ "type": "text", "token": "What is your name?", "last": true }
{ "type": "end", "handoffData": "{\"reasonCode\":\"owner-transfer\",\"callReference\":\"…\"}" }
```

- `setup` with `applicationReconnect` also carries `connectionType` (`initial` or `reconnect`) and `reconnectAttempt`; after a drop the provider buffers up to 500 events or 10 seconds and replays them to a new connection, so the gateway restores session state from the call record.
- `interrupt.utteranceUntilInterrupt` is the text the caller actually heard; the gateway keeps it as the true end of that reply and discards unsent tokens.
- `end` returns control of the call to the provider without hanging up. `handoffData` is a JSON string returned in the `<Connect>` action callback; it must not contain card or other regulated data.
- Other messages the gateway may send: `play`, `sendDigits`, `language`, `config`, `hints`.

A representative instruction answering an incoming call (attribute names **documented**; values are placeholders):

```xml
<Response>
  <Connect action="https://REPLACE_ME.invalid/v1/provider/relay-action">
    <ConversationRelay url="wss://REPLACE_ME.invalid/v1/relay"
                       welcomeGreeting="Hello, I'm Alex's AI secretary. May I have your name and the reason for your call?"
                       language="en-US" interruptible="any" applicationReconnect="true">
      <Parameter name="callReference" value="REPLACE_ME"/>
    </ConversationRelay>
  </Connect>
</Response>
```

The greeting names the AI and is built from the owner's approved profile.

## From provider events to the state machine

| Provider signal | State machine event | Status |
| --- | --- | --- |
| Call status `in-progress` | `provider.callAnswered` | unverified |
| Call status `completed`, `busy`, `no-answer`, `failed`, `canceled` | `provider.callEnded` with outcome `completed`, `busy`, `noAnswer`, `failed`, `canceled` | unverified |
| Conversation `setup` message | `provider.relaySetup` | documented |
| `<Connect>` action callback | `provider.relayEnded`: `handoff` if hand-off data is present, `failed` on an error, otherwise `completed` | summarised; parameters and method unverified |
| Client-leg status: ringing, answered, ended | `provider.transferRinging`, `provider.transferAnswered`, `provider.transferEnded` | unverified |

Only these provider events can mark a call answered, bridged or completed. Internal events (`policy.*`, `secretary.*`, `timeout.*`, `limit.*`) can request, wait or give up.

## Errors

Every failure uses one shape and keeps the failing stage, the underlying code and the reason. A refusal is never reported as a timeout and a provider failure is never turned into a generic one.

```json
{ "error": { "code": "usage_limit_reached", "stage": "authorization", "providerCode": null, "message": "…", "requestId": "…", "retryable": false } }
```

| Code | Status | Retryable | Meaning |
| --- | --- | --- | --- |
| `unauthenticated` | 401 | no | Missing, expired or invalid customer token |
| `forbidden` | 403 | no | Authenticated but not allowed |
| `signature_invalid` | 403 | no | Provider signature did not verify |
| `validation_failed` | 422 | no | Request did not match the contract |
| `not_found` | 404 | no | No such resource for this customer |
| `idempotency_conflict` | 409 | no | The key was used with a different body |
| `version_conflict` | 409 | no | A profile write carries an older version than the one stored, or the same version with different content |
| `profile_revoked` | 409 | no | The profile item or the whole profile is revoked |
| `payload_too_large` | 413 | no | The request body is larger than the limit (64 KiB) |
| `app_version_unsupported` | 426 | no | The app is older than the backend's minimum |
| `rate_limited` | 429 | yes | Too many requests; retry after the stated delay |
| `usage_limit_reached` | 429 | no | The customer's quota is used up; calls take the fallback route |
| `provider_error` | 502 | maybe | The provider refused or failed; its code is in `providerCode` |
| `internal_error` | 500 | yes | An unexpected server fault; the message names its type, never its content |
| `not_ready` | 503 | yes | `GET /v1/ready` found a dependency failing; the message names each one |

Provider conversation error codes **documented**: 64102, 64105, 64108 and 64114 end the session; 64107, 64111 and 64112 do not.

## Retry and idempotency

- Mutating customer requests (`POST`, `PUT`) carry an `Idempotency-Key`. A repeat with the same key and body returns the first response; with a different body it returns `409 idempotency_conflict`. Keys are kept for 24 hours.
- Provider webhooks are deduplicated by call identifier, status and, where present, sequence number, and then absorbed by the state machine, so a retry cannot repeat an effect. Whether the provider sends its own idempotency header is **unverified**.
- Server-to-provider replies are functions of the call state, so answering the same callback twice returns the same instructions.
- Clients retry only errors marked retryable, with exponential backoff and jitter and a fixed maximum number of attempts. Transfers are never retried by the client.

## Compatibility

| Mechanism | Rule |
| --- | --- |
| Path version | `/v1` is the major version. Additive changes (new optional fields, new endpoints, new enum values the client tolerates) stay in `v1`; anything else needs `/v2` |
| Contract version | `info.version` in the OpenAPI document, recorded in `release/releases.json` and compared by `scripts/release.py check`. While it is 0.x, breaking changes are allowed and listed in [CHANGELOG.md](../../CHANGELOG.md) |
| App version | Every customer request carries `X-AiNanBan-App-Version`. Below the backend's minimum (published in `/v1/health`) the answer is `426 app_version_unsupported` |
| State machine | The version in `telephony/spec/call-state-machine.json`, checked the same way. The API's `CallState` and `TransferStatus` lists must equal it (tested) |
| Profile items | Each carries its own `version`; a stale write is refused with 409 |

The contract is checked by `telephony/gateway/test_contract.py`: every reference resolves, operation IDs are unique, provider endpoints use the signature and customer endpoints use the token, mutating customer requests carry an idempotency key, no real host is baked in, and the state lists match the specification.
