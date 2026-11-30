# Telephone secretary

How AiNanBan is meant to answer calls, what exists, and what must be true before a real call is made. **Nothing here has touched a telephone provider.** No number has been bought, no forwarding turned on, no account created, and no call placed. Behaviour attributed to the provider comes from its documentation and is marked **documented** (read on 2026-11-29), **summarised** (taken from a model-generated summary of a long page) or **unverified** (must be confirmed with a real call).

Related: [architecture](architecture.md) · [API contract and message formats](api/README.md) · [decisions](adr/README.md) · [Phase B requirements](phase-b-requirements.md) · [security and privacy](security.md).

## What exists

| Piece | State |
| --- | --- |
| Call state machine specification (`telephony/spec/call-state-machine.json`, 0.1.0) | Written |
| Reference implementation, simulated provider and 33 tests (`telephony/gateway/`) | Built, run with simulated events only. Not evidence of real-world behaviour |
| FastAPI gateway (`telephony/gateway/ainanban_gateway`): signature-verified webhooks, the conversation over WebSocket, SQLite persistence, deadlines and recovery, idempotency, rate limits, the Telephone Secretary Profile, a deterministic scripted secretary | **Built locally in 0.5.0.** 153 further tests, including a run over a real loopback socket. **No provider has been contacted** ([README](../telephony/gateway/README.md)) |
| API contract (`docs/api/openapi.json`, 0.2.0) | Written, checked against the specification and against the gateway's routes by tests |
| Hosted model, provider account, number, VoIP client, Calls tab, deployment | Not started |

## Gateway acceptance (local, simulated)

What was run, all in this repository with a made-up signing secret and no external network:

| Scenario | Result |
| --- | --- |
| Incoming call to a customer's number: signed webhook, instructions that start the conversation, call recorded in `received`, the same call delivered twice | Passed (one record, the same instructions) |
| Forged, unsigned, re-targeted or tampered requests, including a proxy that rewrites `Host` | All refused with `signature_invalid`, nothing stored |
| Unknown number, paused or suspended customer, minutes used up | Rejected or sent to the fallback route |
| A whole call: greeting, name and reason, callback number, confirmation, message and callback follow-ups, call ended by the provider with a duration | Passed, also over a real loopback socket with uvicorn |
| Interruption mid-reply, a split utterance, a dropped connection resumed by a new one, a failing intelligence, the conversation limit | Passed |
| Transfer: request, hand-off, dial instructions, ringing, answered, failed and returned to the secretary, limit of two | Passed against simulated provider callbacks |
| Restart: a call and its conversation continue; replayed events stay duplicates; overdue deadlines fire at start | Passed with a temporary database file |
| A scam-looking caller, an emergency, a question the profile does not answer, a revoked item mid-call | Passed |

These show the gateway's logic is consistent and its failures are reported honestly. **They are not evidence of how a real provider, carrier or caller behaves**; every statement above about the provider's parameters, ordering, retries and handshake signing stays *unverified* until milestone B.

## Operating modes

| Mode | What happens | Status |
| --- | --- | --- |
| Dedicated number | Callers dial an AiNanBan number directly. The first mode to test | Milestone B |
| Conditional forwarding | The owner's carrier forwards unanswered, busy or unreachable calls to the AiNanBan number | Milestone D |
| Unconditional forwarding | The carrier forwards every call, so AiNanBan screens before the owner's phone rings | Milestone D |

Carriers differ. The GSM standard defines the codes `**21*` (unconditional), `**61*` (no answer), `**62*` (unreachable), `**67*` (busy) and `##002#` (cancel all), but plan support and behaviour vary and none was tested on any carrier here. Carrier-specific activation, deactivation and voicemail behaviour is documented only after a real test on an approved line.

## Provider setup (to do in milestone B, after approval)

1. A provider account on a paid plan, with the provider's predictive and generative AI/ML features addendum accepted in its console (documented as required for ConversationRelay).
2. One dedicated development number. Separate development, testing and production accounts or subaccounts, as the provider advises.
3. A voice application whose incoming-call URL is the gateway's `/v1/provider/voice` endpoint.
4. A public `wss://` URL for the conversation WebSocket and public HTTPS URLs for the webhooks.
5. Signing secrets stored only on the backend. The app never holds a provider credential.

## Backend configuration

Copy `telephony/.env.example` to a file for each environment and fill it from a secret manager. Real values are never committed and never shipped in the app. The variables are listed in the template; `.gitignore` excludes every `telephony/.env*` file except the template.

Environments: **development** (one test number, synthetic customer data, no real people), **testing** (automated and simulated), **production** (real customers; needs the legal and privacy steps in [phase-b-requirements.md](phase-b-requirements.md)).

## Call handling

The gateway follows nine steps for each call: answer, identify the caller, understand the purpose, determine the category, retrieve authorized information, evaluate permissions, then resolve, take a message, propose scheduling or transfer, confirm the outcome, and record the activity and follow-up. The language model proposes; deterministic code validates; the permission engine decides ([architecture](architecture.md#permission-boundaries)).

- **Categories:** general information, meeting request, callback request, message for the owner, direct conversation request, suspicious or unknown.
- **Greeting:** "Hello, I'm [owner's name]'s AI secretary. May I have your name and the reason for your call?" The AI disclosure is part of the greeting, built from the owner's approved profile. Callers who do not want to speak to an AI are offered an alternative (message, or a transfer where permitted).
- **Never:** treat caller ID as verified identity; ask for authentication codes, passwords, financial credentials or unnecessary personal data; make financial, legal or contractual commitments; confirm an appointment from stale or unavailable calendar information; move or cancel an existing appointment without the owner's explicit approval.
- **Scheduling:** at first the secretary only collects requirements and creates a pending request. Automatic creation needs authorized calendar access, verifiable availability, satisfied scheduling preferences, the permission engine's approval and duplicate prevention. A calendar that exists only on the iPhone gets queued requests while the phone is unavailable.
- **Recording:** raw audio is not recorded by default and not at all in milestone B. See [security.md](security.md#recording-and-transcription).

## Call state machine

Defined in [call-state-machine.json](../telephony/spec/call-state-machine.json). Thirteen states:

```
received ─▶ connected ─▶ conversing ─┬─▶ ending ─────────────────────────▶ completed
   │            │             ▲      │                                       ▲
   │            │             │      └─▶ transferPending ─▶ transferRinging ─▶ bridged ─▶ ending
   │            │             │                │                  │
   │            │             └── transferFailed ◀────────────────┘   (back to the secretary,
   │            ▼                       │                              at most two transfers)
   │         fallback ◀─────────────────┘ (no session in time, session failed, service paused)
   ├─▶ missed (caller hung up before answer)     any state ─▶ failed (provider reports failure)
   └─▶ rejected (policy refused the call)
```

- Only provider events can establish **answered**, **bridged** and **completed**. A timer or a decision can only ask, wait or give up.
- Duplicate, delayed and out-of-order events are absorbed: each ends as `applied`, `duplicate`, `ignored`, `refused`, `anomaly` or `terminal`, and only `applied` changes anything.
- Provider status callbacks map onto events as follows (**unverified** until a real call): `in-progress` → `provider.callAnswered`; `completed`, `busy`, `no-answer`, `failed`, `canceled` → `provider.callEnded` with that outcome; the conversation `setup` message → `provider.relaySetup`; the `<Connect>` action callback → `provider.relayEnded` (`handoff` when hand-off data is present, `failed` on an error, otherwise `completed`); client-leg statuses → `provider.transferRinging`, `provider.transferAnswered`, `provider.transferEnded`.
- A call record also keeps the transfer outcome (`none`, `requested`, `ringing`, `bridged`, `completed`, `interrupted`, `failed`, `abandoned`), so a failed transfer is never shown as completed.

## Real-time conversation

Documented provider behaviour the design relies on: the provider transcribes the caller and speaks our text; it detects the end of a turn; the caller can interrupt; an `interrupt` message reports what had been spoken; text can be streamed token by token. The gateway cancels generation and speech that an interruption made obsolete, keeps what the caller actually heard, and continues a call over a reconnection: implemented and tested with simulated messages ([gateway README](../telephony/gateway/README.md#the-conversation)). Silence handling is not implemented, and latency, interruption quality and recognition accuracy are unmeasured.

## VoIP registration and transfer

Design in [ADR 0007](adr/0007-voip-handover.md). In short: the backend issues a short-lived access token bound to the authenticated customer; the app registers with the provider's Voice SDK using the PushKit token; the registration is removed on sign-out, account deletion and credential revocation; an incoming transferred call is reported to CallKit; AiNanBan never promises to customise the native incoming-call screen.

Documented SDK requirements: a VoIP push credential created from a VoIP Services certificate (a regular push certificate fails silently), the `voip` background mode, a token with a voice grant that lasts at most 24 hours, and re-registration when the push token changes. Whether a `.p8` key can replace the certificate is **unverified**.

## Failure handling

| Failure | Designed behaviour |
| --- | --- |
| Backend unreachable | The provider-level fallback route, independent of the gateway: verified fallback destination, message service or voicemail. Configured at the provider, not in the gateway |
| Conversation session never starts or fails | `fallback`; the call keeps going on the fallback route |
| Model unavailable | The secretary takes a message from a fixed script; no other model is used |
| Caller silent | Prompt twice, then take a message or end politely; bounded |
| Transfer busy, declined, unanswered, failed | `transferFailed`, then back to the secretary to take a message; maximum two transfers |
| Owner's device unavailable or token expired | Treated as a failed transfer |
| Usage limit exhausted, account suspended | `fallback` immediately |
| Duplicate, delayed or reordered events | Absorbed by the state machine |
| Long call | Ends at the conversation limit (design value 600 seconds) |

Calls are never trapped in repeated transfers, retries are bounded, and AiNanBan does not interfere with emergency calling and is not an emergency service.

## Cost model

Estimated and measured figures are kept apart. **No cost has been measured.**

| Component | Estimate | Measured |
| --- | --- | --- |
| Conversation relay (speech recognition and synthesis) | From $0.07 per minute in the United States, from the provider's pricing page (read 2026-11-29) | — |
| Voice minutes, number rental, VoIP transfer minutes | Not read | — |
| Hosted inference | Depends on the model, not chosen | — |
| Hosting, storage, monitoring | Not designed in detail | — |
| Cost per completed call | Sum of the above over the call length | — |

Subscription pricing is not set until real costs are measured. The backend is designed to track provisioned numbers, incoming minutes, voice usage, inference usage, transfer minutes, hosting cost, response latency, error rates, transfer success rate and cost per completed call, with configurable per-customer limits and a safe fallback when a quota is exhausted.

## Physical-device test matrix (milestone C)

Each condition is tested on a physical iPhone with a transferred call and recorded as observed. VoIP behaviour is not assumed identical across conditions.

| Condition | Result |
| --- | --- |
| App in the foreground | Not run |
| App backgrounded | Not run |
| Device locked | Not run |
| App terminated by the system | Not run |
| App force-quit by the user | Not run |
| Network lost during ring | Not run |
| Network lost during the call | Not run |
| Device unavailable (off, airplane mode) | Not run |
| Transfer declined | Not run |
| Owner busy on another call | Not run |
| Expired access token | Not run |
| Sign-out then incoming transfer | Not run |

Before claiming that screening works for an existing number, an approved cellular test number must be shown to forward to AiNanBan before the owner's phone rings.
