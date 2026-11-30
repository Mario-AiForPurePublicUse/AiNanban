# 0002. Twilio Programmable Voice and ConversationRelay behind a provider interface

**Status:** Proposed, for a dedicated development number only. This is an evaluation, not a commitment.

## Context

iOS does not let a third-party app answer or intercept cellular calls, so screening needs programmable telephony: the carrier forwards to a number the provider answers, and a server handles the conversation.

## Decision

Evaluate Twilio Programmable Voice with ConversationRelay for the first prototype, and keep every provider-specific detail behind an interface in the gateway so the provider can be replaced.

## What ConversationRelay does, from the provider's documentation (read 2026-11-29)

- It performs speech recognition and speech synthesis. It does **not** provide the language model: Twilio sends the caller's transcribed speech to the gateway over a WebSocket and the gateway sends text back to be spoken. Model choice therefore stays with the gateway.
- Messages from the provider: `setup`, `prompt`, `interrupt`, `dtmf`, `error` (and `info` when subscribed). To the provider: `text` (streamable with `last`), `play`, `sendDigits`, `language`, `config`, `hints`, `end`.
- `interrupt` carries `utteranceUntilInterrupt`, the text spoken before the caller cut in. That is how the gateway knows what the caller actually heard.
- `end` accepts an optional `handoffData` string that is returned to the application in the `<Connect>` action callback.
- With `applicationReconnect="true"` the provider buffers up to 500 events or 10 seconds, reconnects and replays; without it a dropped connection fails the call.
- Use requires accepting the provider's predictive and generative AI/ML features addendum in the console. The page lists PCI and HIPAA conditions and says `turnDetection` is neither PCI-compliant nor HIPAA-eligible.
- The WebSocket handshake should be validated with `X-Twilio-Signature`.
- Price: the provider's pricing page lists ConversationRelay from $0.07 per minute in the United States, with standard voice charges separate. Voice and number charges were not read.

## Not verified (confirm with a real call in milestone B)

- The parameters and HTTP method of the `<Connect>` action callback, and whether its reply can continue with a dial instruction. The reference page was read only in part and the rest came from a model-generated summary.
- Whether the provider sends an idempotency header on webhook retries, and the ordering guarantees of status callbacks.
- Languages and voices available per provider, regional availability and any disclosure or consent duty the provider imposes.
- Latency, interruption behaviour and cost in practice.

## Consequences

- The gateway defines its own events (see the [call state machine](../../telephony/spec/call-state-machine.json)) and a translation layer per provider, so replacing the provider means rewriting that layer.
- A paid account, a purchased number and the AI/ML addendum are required before milestone B. None exists; see [phase-b-requirements.md](../phase-b-requirements.md).

## Alternatives

Other programmable-voice providers were not evaluated in depth. If milestone B shows an unacceptable latency, cost or terms problem, the interface is the point where a second provider is assessed.
