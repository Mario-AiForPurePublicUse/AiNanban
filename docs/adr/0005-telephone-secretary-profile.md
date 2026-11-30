# 0005. A minimal, revocable Telephone Secretary Profile

**Status:** Accepted as the design. Nothing is implemented.

## Decision

The owner's complete personal memory stays on the iPhone. For external telephone use the owner selects items for a separate **Telephone Secretary Profile**, which may hold only: preferred name, greeting, working hours, shareable professional information, frequently asked questions, scheduling preferences, priority-contact rules, interruption and callback preferences, and limited availability.

Every synchronized item carries a customer identifier, a permission scope (`telephoneSecretary`), a version, an update time and a revocation flag. The owner can review, change, revoke and delete them. Contact databases, calendars, conversations, email and private memories are never uploaded. A revoked or outdated item is rejected when the gateway evaluates a new action, and a stale device cannot overwrite a newer profile (the server answers 409).

## Reasons

- Data minimization: a call needs a handful of facts, not the owner's life.
- Revocation has to be enforceable on the next action, not on the next sync, so the revocation state lives with the item.
- Keeping the profile separate means turning telephone screening off cannot expose, or require, anything else the app holds.

## Consequences

- The owner must be told, before enabling it, which items leave the phone and that a hosted model processes them.
- The contract is in [openapi.json](../api/openapi.json) (`/v1/telephone/profile`).
- Retention and deletion rules for the backend copy are stated in [security.md](../security.md) as proposals pending counsel.
