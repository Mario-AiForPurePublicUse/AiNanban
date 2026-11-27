# Security

What protects the customer at each stage of the app today, how each control is tested, and what is deliberately not covered yet. A control listed under "Planned" does not exist.

## Principles

- Least data off the device. Personal memory, conversations and the model run on the phone. The only outbound connection in the app today is the one-time model download.
- Nothing is trusted because of where it came from. Downloaded bytes are checked against hashes built into the app. Text produced by the model, or arriving from a caller or email, is a proposal that must pass validation and (later) the permission engine.
- Errors say what failed. Failures carry the stage, the underlying code and the reason; credentials are never included.
- No secrets in the app. There are no API keys, client secrets or tokens in the source or the bundle.

## By stage

| Stage | Control | Where | Tested |
| --- | --- | --- | --- |
| **Account** | Password stored only as a salted PBKDF2-HMAC-SHA256 hash (600,000 iterations, 16-byte random salt), compared in constant time, hashed off the main thread | `PasswordHasher`, `AuthStore` | Existing, plus lockout tests |
| | Account record, session token and the Face ID flag in the Keychain, accessible only while unlocked and never migrated to another device | `KeychainStore` | Existing |
| | **Attempt limiting:** five wrong passwords are allowed, then 30 s, doubling to 15 min; a correct password clears it; kept in the Keychain so quitting or reinstalling does not reset it. Applies to sign-in and to the password check before deleting an account | `AttemptLimiter`, `AuthStore.verify` | `AttemptLimiterTests`, `AuthSecurityTests` |
| | Sign-out removes the session. Deleting an account removes credentials, session, Face ID flag, attempt counter and every customer file | `AuthStore`, `AppServices.eraseEverything` | Existing, simulator |
| **Session** | 30-day random session token; Face ID (device passcode as the system fallback) on cold launch | `AuthStore.restore` | Simulator |
| | **Re-lock:** with Face ID on, the app locks again after 60 s in the background. Time spent inactive (a Face ID prompt, Notification Center) does not count | `AuthStore.lockIfAway`, `AppRoot` | `testRelocksOnlyWhen…`, `testLockIfAway…` |
| **Screen** | **Privacy shield:** the app is covered with the orb whenever it is not the active scene, so the app switcher snapshot shows no messages, calendar or memory | `PrivacyShield`, `AppRoot` | Simulator: app switcher card shows only the orb |
| **Data at rest** | Customer files are JSON under `Application Support/AiNanBan` written with complete file protection | `PersistedValue` | Existing |
| | The model and its install state live in a separate device-level folder (`AiNanBanDevice`), so customer data can be erased without touching them and vice versa. Excluded from backups; encrypted until first unlock | `ModelStorage`, `LocalStorage` | `testDeviceModelStorageIsOutsideCustomerData`, `testModelFilesAreExcludedFromBackup` |
| **Model download** | HTTPS only: iOS App Transport Security is left at its default and there are no exceptions; the downloader also refuses any redirect to a non-HTTPS address and reports only the host (the full address carries a signed token) | `ResumableDownload` | `testRefusesARedirectToAnUnencrypted…` |
| | **Integrity:** a pinned Git commit and a SHA-256 for every file, verified before a file gets its final name; corrupt bytes are deleted. The transport is therefore untrusted; there is no certificate pinning because the hashes make it unnecessary | `ModelCatalog`, `ModelDownloader` | `testRejectsAndDeletesCorruptBytes`, `testFullCheckFindsOnlyTheDamagedFile` |
| | No identity on the wire: no cookies sent or stored, no credential storage, no authorisation header, TLS 1.2 minimum | `ModelDownloader.defaultConfiguration` | `testTheDownloadSessionCarriesNoIdentity…` |
| | File names from the catalog are checked to stay inside the model folder | `ModelFileSpec.hasSafePath` | `testRefusesFileNamesThatEscape…` |
| | Large downloads wait for Wi-Fi; mobile data only on the owner's request | `IntelligenceStore`, `NetworkMonitor` | `testWaitsForWiFiOnAMetered…` |
| | Disclosure: the install screen names the source host, the size and the integrity check before anything is downloaded | `IntelligencePanel` | Simulator |
| **Inference** | Runs on the device with no network access; no silent fallback to a cloud model. The conversation lives in memory only and is cleared on sign-out and account deletion | `MLXInferenceEngine`, `ChatStore` | `testClearingDropsTheConversation…` |
| | Only notes relevant to the message reach the prompt, and only into the local model | `KnowledgeRetriever` | `KnowledgeRetrieverTests` |
| | Prompts and replies are never written to logs. Log lines carry error descriptions only | `Logger` calls | Code review |
| **Model output** | Tool requests are parsed and validated (name, arguments, types, ranges, length, date format, call count); invalid ones are rejected with a reason. Validated requests execute nothing | `ToolRegistry` | `ToolRegistryTests` |

## Not covered yet

- **Permission engine.** Every action a tool could take (send, book, share, change) must pass a central engine that can allow, require the owner's approval, or deny, and that treats text from callers, emails and documents as untrusted. It does not exist, which is why no tools are exposed to the model.
- **Connector credentials.** Google and Microsoft sign-in will use OAuth 2.0 with PKCE in `ASWebAuthenticationSession`, least-privilege scopes requested per capability, and tokens in the Keychain. Gmail's read and compose scopes are Google "restricted" scopes: production use needs Google's OAuth verification and a security assessment.
- **Cloud account.** See [roadmap.md](roadmap.md). A server-side account store means a new trust boundary, transport security, server-side verification of identity tokens, App Attest, and a privacy disclosure of what leaves the phone.
- **Support submissions.** Must send only what the customer includes, to a dedicated endpoint, with nothing about memory, calls or calendars attached by default.
- **Telephony.** Call recording and AI-disclosure rules vary by jurisdiction; get legal review before any live number or forwarding.

## Known limits of what exists

- Attempt limiting and the lock timer use the device clock. Someone with the unlocked phone who changes the clock can shorten a wait. The Keychain record itself cannot be read or edited by other apps.
- Face ID falls back to the device passcode by design (`.deviceOwnerAuthentication`), so anyone who knows the passcode can unlock the app.
- Accounts are local: there is no password recovery and no cross-device sign-in. Backups that restore customer files to a new phone do not restore the Keychain, so the restored data has no account to unlock it.
- The privacy shield covers the app when it is inactive; it does not detect screen recording or mirroring.
- No jailbreak detection and no certificate pinning, on purpose: neither adds protection the controls above do not already provide for the data this app handles today.
- Real model loading and inference have not been run (see [local-intelligence.md](local-intelligence.md)), so the memory-related behaviour on device is untested.
