# Persistence, migrations and account isolation

What the app keeps on the iPhone, in what shape, how an update reads older files, and what stops one account from seeing another's data. Code: `AiNanBan/Core/PersistedValue.swift`, `AiNanBan/Auth/AccountKey.swift`; tests: `PersistenceMigrationTests`, `PersistedValueSafetyTests`, `ConversationStoreTests`. Related: [permissions](permissions.md#what-is-recorded-where) · [security](security.md) · [architecture](architecture.md).

## Where things live

| Location | Contents | Erased with the account |
| --- | --- | --- |
| `Application Support/AiNanBan/` | One JSON file per store: `profile`, `assistant`, `secretary`, `settings`, `memory`, `connectors`, `onboarding`, `support`, `conversations`, `actions`, `commitments` | Yes |
| `Application Support/AiNanBanDevice/` | The downloaded language model and its install record. Belongs to the device, not a person, and is excluded from backups | No: the next account does not download it again |
| Keychain | The password hash and salt and the session | Yes |

Files are written atomically with complete file protection, so they are encrypted at rest whenever the iPhone is locked. Nothing in them is uploaded.

## One file, one value

`PersistedValue<Value>` keeps one `Codable` value in one file and writes when it changes.

- **Large values never block the interface.** Stores that can grow (conversations, the action ledger) write on a background queue; `flush()` waits for the queue (used before the file is read back and in tests). Checked by a test that saves a 1000-message conversation 50 times and measures only the main thread.
- **A file that cannot be read is never overwritten.** It is moved aside as `<name>.unreadable-<time>`, the store starts from its defaults, `loadError` says what happened (with the decoder's reason) and the owner is told. If it cannot be moved aside, writes to that store are blocked rather than destroy it.
- **Decoding is tolerant.** Newer stores decode every key optionally with a default, so a file written by an older or a newer version loads instead of failing. `SettingsPreferences` and the secretary preferences do; the older assistant, onboarding and connector files are still strict (audit D2).

## Versions and migrations

| File | Version | Change | Reading earlier files |
| --- | --- | --- | --- |
| `memory.json` | 2 | Version 1 was a bare array of entries. Version 2 is `{schema, ownerKey, entries}`; each entry gained `provenance` (entered by you, confirmed from a conversation, or inferred) and a source note | Both shapes are read; entries without provenance count as entered by the owner. The first save writes version 2 |
| `conversations.json` | 1 | New in 0.5.0 | n/a |
| `actions.json`, `commitments.json` | 1 | New in 0.5.0 | n/a |
| `settings.json` | tolerant | `conversationRetention` added in 0.5.0 | A file without it gets "keep" |

There is no general migration framework and none is needed yet: each change so far was additive and read by tolerant decoding. The first change that is not additive needs a stored schema number and a step per version; `MemoryFile` shows the shape.

## Account isolation

Customer data is owned by an account. `AccountKey` is the first 20 hex characters of the SHA-256 of the normalised (trimmed, lower-cased) sign-in email: stable, case-insensitive, and not the email. The account-owned files (memory, conversations, actions, commitments) store it as `ownerKey`.

When an owner signs in, each store *adopts* the account:

| The file's owner | Result |
| --- | --- |
| none (an older file) | **Claimed** by the signed-in account |
| the same key | Matched |
| another key | **Set aside** as `<name>.other-account-<time>` and the store starts empty. Nothing is deleted |

So a second person signing in on the same iPhone never sees the first person's memory, conversations or activity, and the first person gets them back on signing in again. Signing out keeps everything on the device for the next sign-in (existing behaviour); deleting the account erases it.

## Retention

Settings → Privacy and data sets how long conversations are kept: until deleted, 30 days, 7 days, or not saved. The limit is applied on sign-in and whenever it is changed; "don't save" keeps nothing and clears what was kept. Conversations are text only, capped at 1000 messages each (the oldest are dropped); spoken conversations are saved as text and the audio is never recorded. Commitments and the Activity Center ledger are not conversations and are not affected by this setting; they are cleared when the account is deleted. The data export includes saved conversations.

## Not verified

On-device behaviour on a physical iPhone (file protection while locked, backgrounding mid-write) is **unverified**. There is no schema-migration test for a version that does not exist yet. The old strict stores can still fail on a future change.
