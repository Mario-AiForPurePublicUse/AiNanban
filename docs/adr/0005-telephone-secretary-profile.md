# 0005. A minimal, revocable Telephone Secretary Profile

**Status:** Accepted. The gateway side is implemented and tested with simulated calls (0.5.0): storage, versioning, revocation and expiry, and use during a call. The iPhone side (choosing and syncing items) is not built, and nothing has been sent to any server.

## Decision

The owner's complete personal memory stays on the iPhone. For external telephone use the owner selects items for a separate **Telephone Secretary Profile**, which may hold only: preferred name, greeting, working hours, shareable professional information, frequently asked questions, scheduling preferences, priority-contact rules, interruption and callback preferences, and limited availability.

Every synchronized item carries an owner (the profile's customer, taken from the signed-in token, never from the body), a permission scope (`telephoneSecretary`), a version, an update time, an optional expiry and a revocation flag. The profile has the same version, time, expiry and revocation. The owner can review, change, revoke and delete them. Contact databases, calendars, conversations, email and private memories are never uploaded. A revoked or outdated item is rejected when the gateway evaluates a new action, and a stale device cannot overwrite a newer profile (the server answers 409).

## Reasons

- Data minimization: a call needs a handful of facts, not the owner's life.
- Revocation has to be enforceable on the next action, not on the next sync, so the revocation state lives with the item.
- Keeping the profile separate means turning telephone screening off cannot expose, or require, anything else the app holds.

## How the gateway applies it

- The server sets the update time itself. An older version, or the same version with different content, is refused with `version_conflict` (409), and the answer says which version is stored.
- A revoked item, an expired item, a revoked or expired profile and a deleted profile are all read the same way by the secretary: that knowledge does not exist. The profile is re-read at each turn, so revoking an item takes effect during a call already in progress (tested).
- The greeting names the AI always and the owner only if an authorized preferred-name item exists.
- A payment card number in an item is refused.
- The secretary shares only items of the right kind that answer the question, and records which ones it used on the call record.

## Consequences

- The owner must be told, before enabling it, which items leave the phone and that a hosted model processes them.
- The contract is in [openapi.json](../api/openapi.json) (`/v1/telephone/profile`, contract 0.2.0 adds `expiresAt`).
- Retention and deletion rules for the backend copy are stated in [security.md](../security.md) as proposals pending counsel.
