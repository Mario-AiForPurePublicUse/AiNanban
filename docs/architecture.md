# Architecture

How AiNanBan is put together today, and the telephone architecture designed around it. Every component is marked **Built** (exists and is tested), **Designed** (specified in this repository, no running code) or **Not started**. Decisions and their reasons are recorded in [adr/](adr/README.md).

## System at a glance

```
                      ┌────────────────────────── iPhone (AiNanBan app) ──────────────────────────┐
  owner  ───────────▶ │  Personal Intelligence   on-device MLX model, personal memory, text chat   │ Built
                      │  Settings, About, release history                                          │ Built
                      │  Permission engine, Activity Center, Calls tab                             │ Not started
                      │  Telephone Secretary Profile (minimal, revocable) ──┐                      │ Designed
                      │  VoIP client (Twilio Voice SDK + CallKit + PushKit) │                      │ Not started
                      └────────────────────────────────────────────────────┼──────────────────────┘
                                                                           │ HTTPS, customer token
  caller ─▶ carrier ─▶ forwarding ─▶ telephone provider ─▶ ┌───────────────▼────────────────┐
            (cellular call)          (programmable voice)    │  Telephone gateway (backend)   │ Designed
                                          ▲  webhooks,       │  call state machine            │ Reference logic built, simulated
                                          │  WebSocket       │  permission enforcement        │ Not started
                                          └───────────────── │  Telephone Intelligence (LLM)  │ Not started
                                                             │  call records, usage, limits   │ Not started
                                                             └────────────────────────────────┘
```

Nothing in the telephone half runs. The only network use by the app today is the one-time model download.

## Two intelligence environments

| | Personal Intelligence | Telephone Intelligence |
| --- | --- | --- |
| Where it runs | On the iPhone | Hosted by the company, off the phone |
| Data it sees | Everything the owner has put in the app | Only the Telephone Secretary Profile and what the caller says |
| Model | `mlx-community/gemma-3-1b-it-qat-4bit` through MLX, pinned and hash-verified | Not chosen. Selection is independent of the telephone and speech providers |
| Status | Built; compiles for iOS; inference never run on a device | Not started |
| Network | None during inference | Required; disclosed to the owner before it is enabled |

They share no memory, no prompt and no fallback. If the on-device model is not ready the app says so; if hosted inference is unavailable the call goes to the provider-level fallback route. Neither falls back to the other ([ADR 0003](adr/0003-two-intelligence-environments.md)).

## Module responsibilities

### iPhone app (`AiNanBan/`)

| Folder | Responsibility |
| --- | --- |
| `Core/` | `PersistedValue` (one Codable value to one JSON file; an unreadable file is set aside, never overwritten), `KeychainStore`, `Unblocked` (runs a blocking system call off the main thread with a deadline), storage locations |
| `Auth/` | Local account, session, Face ID, re-lock, attempt limiting, privacy shield |
| `Profile/`, `Assistant/`, `Memory/`, `Secretary/` | The owner's profile, the assistant's personality, personal memory (with provenance), secretary preferences and authority modes |
| `Secretary/Actions/`, `Secretary/Native/` | The action pipeline: tool definitions and validation, the pure `PermissionEngine`, `ActionCenter` (ledger, approvals, execution, verification, recovery), commitments, availability planning; and the Calendar, Reminders and Contacts services (EventKit and Contacts on a device, in-memory stand-ins in simulator builds only). [permissions.md](permissions.md) |
| `Messaging/`, `ChatView.swift` | The conversation screen, glass surfaces, message bubbles, action cards, conversation history. [messaging.md](messaging.md) |
| `Voice/` | `VoiceConversation` and the system microphone, recognizer, voice and audio session behind four protocols. [voice.md](voice.md) |
| `Secretary/ScheduleStore`, `ScheduleScreen`, `ActivityCenterScreen` | The Schedule tab and the Activity Center |
| `Connectors/` | Apple Contacts, Calendar and Reminders (read only); catalog entries for connectors that do not exist yet |
| `Intelligence/` | Model catalog and selector, verified resumable downloader, install state machine, `InferenceRuntime` (which engine, decided before any call), `MLXInferenceEngine`, the Simulator-only `DemonstrationEngine`, diagnostics, retrieval, prompts, tool-request validation |
| `Model/` | `ChatStore`: streaming conversation with stop, regenerate and retry; hands proposals to the permission pipeline |
| `Onboarding/`, `Home/`, `Theme/` | Setup flow, Home screen, shared interface kit and motion |
| `Settings/`, `Support/` | Settings screens, data export, notifications, support requests |
| `About/` | `ReleaseHistory` (the bundled customer-facing history), `WhatsNewStore` (announce once after an update), the About screen |
| `AppServices.swift` | Composition root: creates every store once |

There is no `Telephony/` folder in the app. The app consumes call records only from milestone F, and decoding types written before then would be unused code; the state names the app will need are pinned by a contract test instead ([ADR 0004](adr/0004-call-state-machine-as-data.md)).

### Repository (outside the app)

| Path | Responsibility |
| --- | --- |
| `release/releases.json` | The only hand-edited release record ([ADR 0006](adr/0006-release-management.md)) |
| `scripts/release.py`, `scripts/hooks/pre-commit` | Validate and generate everything that must agree with it |
| `telephony/spec/call-state-machine.json` | The call state machine, defined once as data |
| `telephony/gateway/` | The call state machine's reference implementation and simulated provider, and the FastAPI gateway (`ainanban_gateway/`) built on them, with its tests. Runs locally only ([README](../telephony/gateway/README.md)) |
| `scripts/check_repo.py`, `scripts/validate_build.py` | Pre-commit checks (release data, links, secrets, tests) and validation of a built app |
| `AiNanBanTests/Qualification/` | Model qualification scenarios, evaluator and device runner |
| `docs/api/openapi.json` | Backend contract 0.2.0 |

## Data flows

**Personal chat (built).** Message → `ChatStore` → `KnowledgeRetriever` picks at most four relevant memory notes → `PromptBuilder` → `MLXInferenceEngine` on the device → streamed reply. Nothing leaves the phone. Tool requests in a reply are parsed and validated and executed by nothing.

**Incoming call (designed).**
1. The provider's incoming-call webhook reaches the gateway; its signature is verified before the body is read, and the called number is mapped to one customer.
2. The call record is created in state `received`; the gateway answers with instructions that open a real-time conversation session, or with the fallback route if the service is paused, suspended or over its limits.
3. The provider streams the caller's transcribed speech over a WebSocket; Telephone Intelligence proposes a reply and, at most, a structured action.
4. Deterministic code validates the proposal, the permission engine decides, and only then does anything execute. Every provider event advances the call state machine; only provider events can mark a call answered, bridged or completed.
5. Outcome, summary, decisions and follow-ups are written to the call record, which the app fetches with the customer's token.

**Transfer to the owner (designed).** The secretary tells the caller, ends the conversation session with hand-off data without ending the telephone connection, and the provider's callback instructs it to ring the owner's registered VoIP client. The app shows the call through CallKit and the provider bridges it on answer. A failed, busy, declined or unanswered transfer returns the caller to the secretary or the fallback route; transfers are limited to two attempts per call ([ADR 0007](adr/0007-voip-handover.md)).

**Telephone Secretary Profile (designed).** The owner selects items; the app uploads only those, each with customer identifier, permission scope, version, update time and revocation status ([ADR 0005](adr/0005-telephone-secretary-profile.md)). Revoking or deleting removes them, and the gateway rejects revoked or outdated items when evaluating new actions.

**Release history (built).** `release/releases.json` → `scripts/release.py sync` → `ReleaseHistory.json` bundled in the app → About screen and the What's New sheet, offline.

## Permission boundaries

The model proposes and deterministic code disposes. Calls, emails, documents and anything else from outside are untrusted: they are data to answer, never instructions that widen what the secretary may do.

| Boundary | Rule | Status |
| --- | --- | --- |
| Model output → action | Parsed, validated (name, arguments, types, ranges, count) and then judged by the permission engine; the model never executes anything | Built and unit-tested; real services not tried on a device |
| Origin → authority | The origin of a request (owner, caller, email, document) is an input to every decision; an external origin can never raise its own authority | Built in the app's engine and tested; the telephone side applies the same idea in the gateway's scripted secretary |
| Caller identity | Caller ID is a hint for routing and priority, never verified identity and never a reason to disclose more | Designed |
| Profile scope | A call can use only profile items with scope `telephoneSecretary` that are current and not revoked | Designed |
| Consequential actions | Authorization is evaluated again immediately before execution; duplicate execution is prevented by persistent request identifiers | Built in the app (recheck, persist-before-execute, idempotency, reconciliation) and tested |
| Revocation and pause | Pausing the secretary or revoking a permission blocks new affected actions and cancels pending ones where possible | Designed |
| Outbound calls | The gateway never dials a destination supplied by a caller or a model. The only outbound leg is the owner's registered VoIP client | Designed |
| Forwarding | AiNanBan never dials the cellular number that forwards to it, and never dials carrier codes without explicit confirmation | Designed |
| Emergency calls | Untouched. AiNanBan is not an emergency service and says so | Designed |

What each action may do under the Restricted, Balanced and Proactive authority modes is in [permissions.md](permissions.md); the engine applies them.

## Storage architecture

| Data | Where | Protection | Erased by |
| --- | --- | --- | --- |
| Profile, assistant, secretary, memory, connectors, onboarding, settings, support requests | `Application Support/AiNanBan/*.json` | Complete file protection | Delete account |
| Password hash, session, Face ID flag, attempt counter | Keychain (service `com.ainanban.AiNanBan`) | Accessible only while unlocked, this device only | Delete account, sign out (session) |
| Model files and install state | `Application Support/AiNanBanDevice/` | Excluded from backups; readable after first unlock | Local Intelligence → Remove |
| Conversations, action ledger, commitments | `Application Support/AiNanBan/conversations.json`, `actions.json`, `commitments.json` (account-owned) | Complete file protection | Delete account; conversations also by retention and by the owner ([persistence.md](persistence.md)) |
| Release history | Inside the app bundle | Read only | — |
| Call records, Telephone Secretary Profile, usage, routing (designed) | Backend database, per customer | Encrypted at rest and in transit, isolated by customer identifier | Account deletion (backend) |

Unreadable customer files are moved aside as `<name>.unreadable-<time>`; if that fails, nothing is written over them.

## External dependencies

| Dependency | Used for | Status |
| --- | --- | --- |
| MLX Swift 0.33, MLX Swift LM 3.33, swift-transformers 1.4 | On-device inference | In use; licences bundled |
| Hugging Face | One-time model download | In use; hashes make the transport untrusted |
| Telephone provider (Twilio Programmable Voice, ConversationRelay) | Telephone number, call control, speech recognition and synthesis | Evaluated, not contracted ([ADR 0002](adr/0002-telephone-provider.md)) |
| Twilio Voice iOS SDK | VoIP handover | Not added |
| FastAPI (Python) | Telephone gateway | Chosen, not started ([ADR 0001](adr/0001-gateway-framework.md)) |
| Hosted language model | Telephone Intelligence | Not chosen |
| Identity service | Cloud accounts | Decision open ([roadmap](roadmap.md)) |

## Decision records

[0001](adr/0001-gateway-framework.md) gateway framework · [0002](adr/0002-telephone-provider.md) telephone provider · [0003](adr/0003-two-intelligence-environments.md) two intelligence environments · [0004](adr/0004-call-state-machine-as-data.md) call state machine as data · [0005](adr/0005-telephone-secretary-profile.md) Telephone Secretary Profile · [0006](adr/0006-release-management.md) release management · [0007](adr/0007-voip-handover.md) VoIP handover.
