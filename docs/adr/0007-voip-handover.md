# 0007. Hand a call to the owner through the provider's client leg

**Status:** Proposed. The sequence is designed from documentation; none of it has been run against a real call.

## Decision

Transfer by routing the caller's existing telephone connection to the owner's registered VoIP client, never by dialing a phone number:

1. The secretary tells the caller a transfer is starting.
2. The gateway ends the conversation session with an `end` message carrying hand-off data. This returns control of the call to the provider; it does not hang up the caller.
3. The provider's `<Connect>` action callback asks the gateway what to do next. The gateway answers with instructions that dial the owner's client identity.
4. The provider sends a VoIP push; the app reports the call to CallKit as Apple requires for every VoIP push, and shows it.
5. On answer the provider bridges the two legs. Only the provider's confirmation marks the transfer answered.
6. On busy, decline, no answer, failure or timeout the gateway returns the caller to the secretary (a new conversation session) or the fallback route, and records the transfer as failed.

Transfers are limited to two per call. The gateway never dials the cellular number that forwards to AiNanBan.

## What the provider documentation says

The Voice iOS SDK (7.0.0, installable with Swift Package Manager) needs a VoIP push credential (documented as a certificate and private key), the `voip` background mode, an access token with a voice grant that expires within 24 hours, and a client identity that the call instructions dial. Custom parameters can be passed with the dial and read from the invite. With CallKit the app owns the audio device and must enable it only after CallKit activates the audio session. The documentation lists no ring-timeout setting; one changelog entry says CallKit may dismiss a call after one minute on iOS 16 and later.

## Prepared in 0.5.0 (gateway side only)

The parts of steps 2, 3 and 6 that belong to the gateway are implemented and tested against simulated provider callbacks: the conversation ends with `end` and hand-off data, the next callback answers with instructions that dial the owner's client with a ring time shorter than the transfer watchdog, a status callback is attached to the client leg, a failed transfer returns the caller to the secretary with a new session, and the limit is two. The client identity (`customer-<id>`) is a **placeholder**.

What milestone C must still build: the access-token endpoint (a short-lived token bound to the authenticated customer, a voice grant, 24 hours at most), the VoIP registration and its removal on sign-out, account deletion and revocation, the app's PushKit registration with the `voip` background mode, CallKit reporting for every VoIP push, and the audio-session activation rule. None of that exists, no VoIP push credential or Apple account step was taken, and nothing in the app registers for pushes today.

## Not verified

Whether the callback reply may continue with a dial instruction, the callback parameter names, the order of status events for the client leg, whether a token-based (.p8) push credential is accepted, and the real behaviour with the app locked, backgrounded, terminated or force-quit. Each is a milestone C test.
