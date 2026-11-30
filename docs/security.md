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
| | **Re-lock:** with Face ID on, the app locks again after the owner's chosen delay (immediately, 1, 5, 15 minutes, or only when opened; default 60 s). Time spent inactive (a Face ID prompt, Notification Center) does not count | `AuthStore.lockIfAway`, `AppRoot`, `SecurityScreen` | `AutoLockRuleTests`, `testRelocksOnlyWhen…` |
| | **Change password** checks the current password, counts towards the attempt limit, and re-salts and re-hashes | `AuthStore.changePassword` | `PasswordChangeTests` |
| **Screen** | **Privacy shield:** the app is covered with the orb whenever it is not the active scene (switchable in Settings → Security), so the app switcher snapshot shows no messages, calendar or memory. It does not cover system permission prompts | `PrivacyShield`, `AppRoot` | Simulator: app switcher card shows only the orb; notification prompt unobstructed |
| **Data at rest** | Customer files are JSON under `Application Support/AiNanBan` written with complete file protection | `PersistedValue` | Existing |
| | **An unreadable file is set aside and never overwritten**; if it cannot be set aside, nothing is written over it. The profile picture is a small JPEG kept in the same protected folder and erased with the account | `PersistedValue`, `AvatarStore` | `PersistedValueSafetyTests`, `AvatarStoreTests` |
| **Responsiveness** | **A stuck system service cannot freeze the app:** blocking calls (the speech voice list and voice lookup) run on a background queue and are abandoned after a deadline | `Unblocked`, `VoiceCatalog` | `UnblockedTests`, `VoiceCatalogTests` |
| **Data rights** | The export contains the owner's information only: never the password hash, salt, session or Face ID flag. Earlier exports are deleted so personal data is not left in temporary storage | `DataExporter` | `DataExportTests` |
| **Notifications** | The daily reminder's text is fixed and carries no personal details, so nothing private appears on a locked screen. Permission is requested only when the owner switches it on | `BriefingNotifier` | `BriefingNotifierTests` |
| **Support** | A request contains only what the owner wrote, their contact details and, if ticked and shown first, technical diagnostics. No memory, calendar, contacts, calls or conversations are ever added, and nothing is sent until the owner presses Send in their own Mail app | `SupportComposer` | `SupportTests` |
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
| **Model output** | Tool requests are parsed and validated (name, arguments, types, ranges, length, date format, call count); invalid ones are rejected with a reason. A validated request is only a proposal | `ToolRegistry` | `ToolRegistryTests` |
| **Actions** | A pure permission engine decides Allowed, Requires approval or Denied; text from a caller, email or document can never ask for an action; a partial voice transcript never acts; approvals are bound to the exact parameters, account and expiry and used once; the action is rechecked and persisted before it runs and verified after; an uncertain outcome is never retried blindly. [permissions.md](permissions.md) | `PermissionEngine`, `ActionCenter` | `PermissionEngineTests`, `ActionCenterTests` (in-memory services; real Calendar and Reminders not tried) |
| **Account isolation** | Memory, conversations, actions and commitments are stamped with a hash of the account and a different account's data is set aside, never shown or deleted | `AccountKey`, `PersistedValue` | `PersistenceMigrationTests`, `ConversationStoreTests` |
| **Conversations** | Kept only on the device under complete file protection; retention is the owner's choice (until deleted, 30 days, 7 days, not at all); spoken conversations are stored as text and audio is never recorded | `ConversationStore` | `ConversationStoreTests` |
| **Voice** | The microphone is open only while a voice session is open and closes on leaving the app, a call, Siri or any failure; recognition requires on-device processing and never falls back to a server; partial transcripts never act | `VoiceConversation` | `VoiceTests` (hardware faked; not run on a device) |
| **Simulator stand-in** | The demonstration engine and in-memory services are compiled out of device builds; a build validator refuses a device build that contains them or a stub, or lacks the real engine | `InferenceRuntime`, `scripts/validate_build.py` | `RuntimeSelectionTests`, `test_validate_build.py` |
| **Repository** | No credential, token, private key or `.env` file is committed; secret scan and the other checks run before every commit | `scripts/check_repo.py` | `test_check_repo.py` |
| **Release information** | Customer-facing release text is checked for file names, paths, code formatting, web addresses and long hexadecimal strings; engineering notes never enter the file bundled in the app | `scripts/release.py` | `scripts/test_release.py`, `BundledReleaseHistoryTests` |
| **Telephone logic (simulated)** | The call state machine lets only provider events mark a call answered, bridged or completed and absorbs duplicate, late and reordered events. Verified against simulated events only; this is not evidence of how a provider behaves | `telephony/gateway/call_machine.py` | `test_call_machine.py` (22 tests, including randomized delivery) |

## Not covered yet

- **Permission engine on a device.** The engine exists and is tested ([permissions.md](permissions.md)), but only against in-memory services. It has not been run against the real Calendar, Reminders or Contacts, and has not been reviewed by anyone independent. (Earlier text here said no tools were exposed to the model; the model now sees the tool definitions and its proposals go through the engine.)l. The design is below and in [architecture.md](architecture.md#permission-boundaries).
- **Connector credentials.** Google and Microsoft sign-in will use OAuth 2.0 with PKCE in `ASWebAuthenticationSession`, least-privilege scopes requested per capability, and tokens in the Keychain. Gmail's read and compose scopes are Google "restricted" scopes: production use needs Google's OAuth verification and a security assessment.
- **Cloud account.** See [roadmap.md](roadmap.md). A server-side account store means a new trust boundary, transport security, server-side verification of identity tokens, App Attest, and a privacy disclosure of what leaves the phone.
- **Support submissions.** Must send only what the customer includes, to a dedicated endpoint, with nothing about memory, calls or calendars attached by default.
- **Telephony.** Everything in the sections below is **design**. No telephone provider, backend or hosted model exists, and no control in them has been tested against a real call. The simulated state machine tests are not evidence of real-world behaviour.

## Telephone secretary: threat model (design)

A telephone secretary adds an attack surface the app has never had: strangers, speaking to a hosted model, can try to make it act for the owner. This is the first version of the model. It must be reviewed when the permission engine exists and again before any real customer data is used, and an independent test is still needed (audit finding S1).

**Assets:** the owner's private memory, calendar and contacts (which the gateway never holds); the Telephone Secretary Profile; call records and summaries; provider and model credentials; the telephone number and the owner's VoIP registration; the owner's money (usage charges); the owner's reputation (what the secretary says).

**Actors:** an anonymous or spoofed caller; a caller attempting prompt injection; a forged request to the gateway pretending to be the provider; another customer; a person with a lost token or phone; a compromised backend or dependency; a curious insider.

| Threat | Mitigation (design) | Verified |
| --- | --- | --- |
| A caller instructs the secretary to override its rules, reveal private information, or transfer without permission | Caller speech is untrusted data. The model only proposes; deterministic code validates arguments and the permission engine decides; the secretary has no access to anything beyond the Telephone Secretary Profile, so there is nothing else to leak | No |
| Caller ID spoofing | Caller ID is a hint for priority and routing, never verified identity, and never unlocks more disclosure | No |
| A forged webhook or WebSocket connection | Provider signature checked before the body is read, in constant time; unsigned requests rejected with `signature_invalid` | No |
| Replayed, duplicated or reordered provider events | Idempotency and the state machine: a duplicate cannot repeat an effect, and only provider events can mark a call answered, bridged or completed | Simulated only |
| Toll fraud or arbitrary dialing | The gateway never dials a destination from a caller or a model; the only outbound leg is the owner's registered VoIP client identity; per-customer minute limits and call-length limits; spending alerts | No |
| A transfer loop or a caller trapped in transfers | Never dial the cellular number that forwards to AiNanBan; at most two transfers per call; every failed transfer returns the caller to the secretary or the fallback route | Simulated only |
| Provider or model credentials stolen from the app | The app holds none. Credentials exist only on the backend, in a secret store, rotated on suspicion. The app receives short-lived, customer-bound tokens | No |
| One customer's data reaching another | The customer identifier comes from the verified token or the called number's routing, never from request content; every query is scoped to it; tests with two customers are required | No |
| A lost phone or a revoked device keeps ringing | Registration removed on sign-out, account deletion and revocation; tokens are short-lived | No |
| Excess cost or denial of service | Rate limits, per-customer usage limits, a conversation length limit, safe fallback when quotas run out | No |
| Hosted model sees private data | Only the minimal profile is sent; the owner is told, before enabling, what leaves the phone; synthetic data in development; the model's data-use terms are read before any real data | No |
| Misleading or harmful speech by the model | Fixed greeting with AI disclosure; no financial, legal or contractual commitments; a model that cannot confirm availability does not confirm appointments | No |
| Emergency situations | AiNanBan is not an emergency service, does not interfere with the phone's native emergency calling, and says so | No |

## Permission model (design)

Decision: **allowed**, **requires approval**, or **denied**, from the customer's identity, the requested action, the request's origin, the secretary authority mode, connector permissions, information sensitivity, current preferences and approval requirements.

Rules, all pending the milestone E engine:

- Calls, emails, documents and other external content are untrusted inputs and can never widen the secretary's authority.
- Tool arguments are validated before execution (built for the on-device chat; the same registry will serve the gateway), and authorization is evaluated again immediately before any consequential action.
- Every action carries a persistent request identifier so a repeat cannot execute twice.
- Pausing the secretary or revoking a permission stops new affected actions and cancels pending ones where possible.
- Decisions are recorded concisely with the verified outcome. The model's reasoning is not stored.
- During a live call "requires approval" means the action is not done now: the secretary takes a message or records a pending request for the owner.
- Never allowed from a call: credentials, financial or legal commitments, moving or cancelling an existing appointment, sharing anything outside the profile.

## Credential management (design)

| Credential | Held by | Notes |
| --- | --- | --- |
| Provider auth token, API keys, push credential | Backend secret store | Per environment; rotated on suspicion; never in the repository, the app or logs. `telephony/.env.example` lists the names and no values |
| Hosted model key | Backend secret store | Separate from the provider's |
| Customer access token | The app, in the Keychain | Short-lived; issued after server-side verification of identity |
| VoIP access token | The app, in memory | At most one hour by design; never stored beyond its life |
| Password hash, session | The device Keychain | As built today |

## Customer isolation (design)

Every row the backend holds (profile items, call records, usage, routing, registrations) carries the customer identifier and every query filters by it. The identifier is derived server-side. There is no endpoint that accepts another customer's identifier. Isolation tests with two synthetic customers cover telephone numbers, call records, profiles, credentials and activity before any real data is used.

## Data retention (proposal, pending counsel)

| Data | Proposal |
| --- | --- |
| Call record: metadata, category, summary, decisions, follow-ups | Kept until the owner deletes it or for 90 days by default, whichever is first; the owner can change the period and delete any record |
| Verbatim transcript | Not stored by default |
| Raw audio | Not recorded |
| Telephone Secretary Profile | Until the owner deletes or revokes it |
| Usage counters | Kept for billing and abuse prevention only |
| Provider-side call logs | **Not yet read.** The provider retains its own records; what and for how long must be documented before milestone B |

## Recording and transcription

Raw audio recording is off by default and is not used in milestone B. Recording and transcription duties differ by country and state (consent of one or all parties, disclosure wording), and the provider transcribes speech to run the conversation. Before any caller outside a small group of informed testers, counsel reviews these duties for the places involved. The greeting always discloses that the caller is speaking with an AI and offers an alternative for callers who do not want that.

## External processing disclosures

Today the only network use is the one-time model download. Enabling the telephone secretary changes that, and the app must not claim that all data stays on the device once it is enabled. Before enabling, the owner is shown, in plain language: which Telephone Secretary Profile items leave the phone; that callers' speech is processed by a telephone provider and a hosted model; what is stored and for how long; and how to pause, revoke and delete. Apple's App Review rule 5.1.2(i) on sharing personal data with third-party AI, the privacy policy and the App Store privacy label are updated at the same time (audit findings L1, L7).

## Account deletion and credential revocation (design)

Signing out removes the session and the VoIP registration. Deleting the account removes, in order: the VoIP registration, the profile, call records, routing and the assigned number, then (when cloud accounts exist) the identity record and any Sign in with Apple token. Revoking a device removes its registration immediately. The deletion contract is `DELETE /v1/account`; the provider's own retention of records it holds is documented separately.

## Regulatory review still to do

Telecommunications rules for answering and forwarding calls, AI-interaction disclosure (EU AI Act Article 50 applies from 2 August 2026), recording and transcription consent, data-protection impact assessment, provider terms, and App Store guidelines 4.2, 5.1.1, 5.1.2(i) and 2.3. None has been reviewed by counsel.

## Known limits of what exists

- Attempt limiting and the lock timer use the device clock. Someone with the unlocked phone who changes the clock can shorten a wait. The Keychain record itself cannot be read or edited by other apps.
- Face ID falls back to the device passcode by design (`.deviceOwnerAuthentication`), so anyone who knows the passcode can unlock the app.
- Accounts are local: there is no password recovery and no cross-device sign-in. Backups that restore customer files to a new phone do not restore the Keychain, so the restored data has no account to unlock it.
- The privacy shield covers the app when it is inactive; it does not detect screen recording or mirroring.
- No jailbreak detection and no certificate pinning, on purpose: neither adds protection the controls above do not already provide for the data this app handles today.
- The on-device model engine now compiles for iOS, but loading and inference have not been run on any device (see [local-intelligence.md](local-intelligence.md)), so memory behaviour on device is untested.
- **App-store declarations.** The app declares a privacy manifest (no tracking, no collected data, one required-reason API: free disk space for the model download, reason E174.1) and usage descriptions for Face ID, Contacts, Calendar (full and write-only), Reminders, the microphone and speech recognition, each stating what the app actually does. `ITSAppUsesNonExemptEncryption` is set to false. These are the project's own reading of Apple's rules; **counsel must confirm the export-compliance declaration, and the manifest has not been checked against the manifests of the packages it links**. The system's speech-recognition prompt says speech is "sent to Apple": that is Apple's generic wording, while the app requires on-device recognition.
- **Licensing.** The Gemma notice and the MIT and Apache texts of the three directly used packages are shown in the app; the transitive packages' licences have not been checked. No privacy policy or terms are published.
- **Support independence.** The support flow prepares an email the owner sends; it needs no account, no server and nothing from conversations, memory or actions. No support server exists.
