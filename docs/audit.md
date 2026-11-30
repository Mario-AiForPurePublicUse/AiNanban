# Production-readiness audit

| | |
| --- | --- |
| **Product** | AiNanBan (working name), iPhone personal AI secretary |
| **Version audited** | 0.2.0 (build 2), commit `d8de1b0` on `main`, 2026-11-28. The register below is kept current: last updated at **0.5.0 (build 5), 2026-11-29**. Sections 1 to 14 are the original audit, unchanged; sections 15 to 17 record 0.3.0, 0.4.0 and 0.5.0 |
| **Question** | What stands between the app as it is today and a public App Store release, and what do mainstream apps have that this one does not? |
| **Verdict** | **Not ready for public production.** It is ready for an internal build and, once real inference is verified on a phone, a small closed TestFlight of the onboarding and chat. |

## Status register

One row per finding. The register is updated with every version; the narrative sections that follow are the original audit of 0.2.0 and are kept as history. A finding is not marked resolved because related code exists.

**Statuses.** *Open*: nothing relevant exists. *Partially implemented*: some of the fix exists, with the gap stated. *Implemented*: code written and unit-tested, not run on a device. *Simulated*: exercised only with simulated inputs (no row qualifies yet on its own). *Physically verified*: observed working on a physical device (no row qualifies). *Production-ready*: verified, documented and operated (no row qualifies).

**Severity** is the current one. It changes only when a mitigation removes the original harm; the original is shown when it changed.

| | Blocker | High | Medium | Low | Total |
| --- | --- | --- | --- | --- | --- |
| Original audit (0.2.0) | 12 | 23 | 21 | 5 | 61 |
| Now (0.5.0), including N1 to N4 found after the audit | 10 | 29 | 21 | 5 | 65 |

By status now: **39 open**, **20 partially implemented**, **6 implemented**, 0 physically verified, 0 production-ready.

**Launch blockers now (10):** P1, E1, L1, L2, L3, L4, I1, I2, R1, R2. P2 (no permission engine) was a blocker and is now High: the engine exists and is unit-tested but has not run against a real calendar. D1 was a blocker and is now High. P1, E1, L2, L3, L4 and R2 are blockers that are partially addressed, not resolved.

**Verdict:** not ready for public production, as in the original audit.

| ID | Finding | Severity | Status | Version | Implementation evidence | Test evidence | Remaining |
| --- | --- | --- | --- | --- | --- | --- | --- |
| P1 | Placeholder tabs ship in the UI | Blocker | Partially implemented | 0.5.0 | Schedule tab built (`ScheduleScreen`, `ScheduleStore`); the Calls tab is still a placeholder (`MainTabView.swift`) | Checked in the Simulator; the screens have no unit tests | Replace the Calls placeholder (milestone F) |
| P2 | The assistant cannot act; no permission engine | High (was Blocker) | Implemented | 0.5.0 | `PermissionEngine`, `ActionCenter`, `SecretaryTools`, EventKit and Contacts services, `AvailabilityPlanner`, Activity Center ([permissions.md](permissions.md)) | `PermissionEngineTests`, `ActionCenterTests`, `SecretaryToolTests`, `AvailabilityPlannerTests`; in-memory services only | Run against the real Calendar, Reminders and Contacts on a device; independent review; reversing an action |
| P3 | No notifications or background execution | High | Partially implemented | 0.3.0 | Daily briefing reminder (`BriefingNotifier`) | `BriefingNotifierTests` | Assistant-initiated notifications, background execution, Keychain accessibility (S2) |
| P4 | No conversation history | High | Partially implemented | 0.5.0 | `ConversationStore`: saved history, retention (until deleted, 30 days, 7 days, none), review, delete, included in the export; complete file protection | `ConversationStoreTests`, `ChatConversationTests` | Not run on a device; no search; no separate key beyond iOS file protection |
| P5 | No system integrations (App Intents, widgets, Siri) | High | Open | — | — | — | Everything |
| P6 | First-run friction | High | Open | — | — | — | Fewer steps, earlier first conversation |
| P7 | Memory is minimal | Medium | Partially implemented | 0.5.0 | Provenance (entered, confirmed, inferred) and source note; versioned `MemoryFile` | `PersistenceMigrationTests`, `MessagingTests` | Search, non-English retrieval, a way to confirm an inferred note |
| P8 | No data export | Medium | Implemented | 0.3.0 | `DataExporter`, Privacy and data | `DataExportTests` | Simulator only; cloud data will need to be included once it exists |
| E1 | Real inference never run | Blocker | Partially implemented | 0.5.0 | Release device build validated (`scripts/validate_build.py`); `InferenceRuntime` means the Simulator never reaches MLX; the Simulator shows a labelled demonstration | `RuntimeSelectionTests`, `test_validate_build.py`; no inference test on any device | Run the first-run checklist and the qualification run on a physical iPhone; measure |
| E2 | Model may be too small; newer generation exists | High | Open | — | — | — | Evaluate a larger on-device model against a golden set |
| E3 | No content safety or accuracy disclosure | High | Open | — | — | — | Notice, report control, refusal prompt |
| E4 | No evaluation harness | High | Partially implemented | 0.5.0 | 57 scenarios with expected outcomes, an evaluator that executes nothing and a device-only runner (`AiNanBanTests/Qualification`, [model-qualification.md](model-qualification.md)) | `QualificationTests` (16): the suite only, no model | Never run against the model; no results; telephone intelligence has no set |
| E5 | Context handling is minimal | Medium | Open | — | — | — | Measure, then decide |
| E6 | Model delivery depends on Hugging Face | Medium | Open | — | Options written up in `docs/local-intelligence.md` | — | Own hosting or Background Assets |
| E7 | Download stops when the app is backgrounded | High | Open | — | — | — | Background session or Background Assets |
| D1 | Silent data loss after a format change | High (was Blocker) | Partially implemented | 0.3.0 | `PersistedValue` sets an unreadable file aside and blocks writes if it cannot | `PersistedValueSafetyTests` | No stored schema version or migrations; the app runs on defaults until one exists |
| D2 | No schema versioning or migrations | High | Partially implemented | 0.5.0 | Tolerant decoding for profile, secretary, settings, conversations and the ledgers; `MemoryFile` versioned and reads the old array ([persistence.md](persistence.md)) | `PersistenceMigrationTests`, `SettingsFormatTests` | Assistant, onboarding and connector files still strict; no general migration framework |
| D3 | A file write on every keystroke | High | Partially implemented | 0.5.0 | Profile and assistant names commit on finish; conversations and the ledgers write on a background queue | `SettingsTests`, `ConversationStoreTests` | About-you fields and memory entries still write as you type; those writes are on the main thread |
| D4 | Backups, restore and new phones | Medium | Open | — | — | — | Decide exclusion or encrypted sync (I2) |
| D5 | Onboarding step persisted by integer | Medium | Open | — | — | — | Persist by name |
| L1 | No privacy policy or terms of use | Blocker | Open | — | About and Legal state "Not published yet" | — | Counsel-written documents, hosting, metadata |
| L2 | No privacy manifest | Blocker | Partially implemented | 0.5.0 | `PrivacyInfo.xcprivacy`: no tracking, no collected data, free disk space (E174.1) | `validate_build.py` checks the usage descriptions, not the manifest | Check against the packages' manifests and the final build; complete the privacy label |
| L3 | Gemma licence obligations not met | Blocker | Partially implemented | 0.3.0 | Notice sentence, current links and Prohibited Use Policy in Legal and licences | `LicenseTests` | Use restrictions in the app's own terms; counsel's confirmation |
| L4 | No export-compliance declaration | Blocker | Partially implemented | 0.5.0 | `ITSAppUsesNonExemptEncryption` is false in `Info.plist` | `validate_build.py` checks the usage descriptions only | Counsel to confirm the declaration; the App Store Connect answers |
| L5 | No open-source notices | High | Partially implemented | 0.3.0 | Licence texts for MLX Swift, MLX Swift LM, swift-transformers bundled and shown | `LicenseTests` | Transitive packages (eight more resolved in 0.4.0) not yet verified or shown |
| L6 | EU AI Act transparency | High | Open | — | Telephone greeting wording that discloses the AI is specified in `docs/telephony.md` | — | In-app notice; telephone disclosure not implemented |
| L7 | Privacy label, age rating, AI data-sharing rule | High | Open | — | Rule analysis in `docs/security.md` | — | Complete the label and questionnaire; permission flow before any third-party AI |
| L8 | Third-party data and DPIA | Medium | Open | — | — | — | Data-protection impact assessment |
| I1 | Cloud accounts | Blocker | Open | — | — | — | Build after decision I2 |
| I2 | Identity decisions open | Blocker | Open | — | — | — | Owner decision |
| I3 | Sign in with Apple becomes mandatory | High | Open | — | — | — | With I1 |
| I4 | Deletion must reach server and Apple | High | Open | — | Backend deletion contract drafted (`DELETE /v1/account`) | — | Identity-side deletion and token revocation |
| I5 | Linking and duplicate accounts | High | Open | — | — | — | With I1 |
| I6 | Email and password mechanics | Medium | Open | — | — | — | With I1 |
| I7 | Protect the Firebase project (App Check) | Medium | Open | — | — | — | With I1 |
| I8 | Cost and disclosures of the identity service | Medium | Open | — | — | — | With I1 |
| S1 | No threat model or independent test | High | Partially implemented | 0.4.0 | Telephone threat model drafted in `docs/security.md` | — | On-device threat model, review after the permission engine exists, independent penetration test |
| S2 | Keychain accessibility will block background features | Medium | Open | — | — | — | Split by item |
| S3 | Lockout can be shortened by changing the clock | Medium | Open | — | — | — | Monotonic clock for re-lock |
| S4 | Concurrent password checks can race the limiter | Low | Open | — | — | — | Serialise in the store |
| S5 | Supply chain | Medium | Open | — | Resolved packages and versions recorded in `docs/local-intelligence.md` | — | Update process, SBOM |
| S6 | Privacy shield on a device | Medium | Open | — | Verified in the simulator in 0.2.0 | — | Check on a phone |
| S7 | Telephony and email are an attack surface | High | Partially implemented | 0.5.0 | Gateway: signature verified before the body is read and from the configured URL, not from headers; idempotent webhooks; rate limits and body limit; customer tokens (development verifier only); profile scope and revocation; logs without caller speech; the state machine lets only provider events confirm answer, bridge and completion | `test_gateway_unit.py`, `test_gateway_http.py`, `test_gateway_live.py`, `test_call_machine.py` (simulated provider) | No provider contact; handshake signing unverified; no penetration test; no production verifier |
| T1 | No crash or performance telemetry | High | Open | — | — | — | Choose and disclose |
| T2 | No battery, thermal or low-power handling | Medium | Open | — | — | — | Throttle or warn |
| T3 | Memory pressure risk | Medium | Open | — | Unload on memory warning exists | — | Measure on the oldest phone; set a device floor |
| O1 | No support channel in the app | High | Partially implemented | 0.3.0 | Help and support with a mail hand-off and reference numbers | `SupportTests` | No server, no attachments, no automatic acknowledgement |
| U1 | Contrast failures in the palette | High | Open | — | — | — | Darken secondary and status colours |
| U2 | VoiceOver unaudited | High | Partially implemented | 0.5.0 | Labels, hints and announcements on the chat, cards and voice controls; state never conveyed by colour or motion alone | Manual, Simulator only | Audit with VoiceOver and `XCUIAccessibilityAudit` on a device |
| U3 | English only | Medium | Open | — | — | — | String Catalog, right-to-left check |
| U4 | Landscape and larger devices untested | Low | Open | — | — | — | Check or restrict |
| U5 | Temporary icon and blank launch screen | Low | Open | — | — | — | Final artwork |
| U6 | Skip row jump on the last onboarding step | Low | Open | — | — | — | Fixed button position |
| U7 | Dynamic Type not rechecked on new screens | Low | Partially implemented | 0.5.0 | About, What's New and the chat checked at the largest accessibility size and in dark mode in the Simulator (the chat's banner and send button were fixed) | Manual, Simulator only | Install card, Local Intelligence, Schedule, Activity Center and the voice panel not rechecked |
| R1 | No signing team, final identity or name clearance | Blocker | Open | — | — | — | Owner decision and enrolment |
| R2 | No CI or release pipeline | Blocker | Partially implemented | 0.5.0 | `scripts/check_repo.py` (release data, links, secrets, tests), `scripts/validate_build.py`, the hand-over command rehearsed in temporary repositories, generated changelog and in-app history | `test_release.py`, `test_check_repo.py`, `test_validate_build.py`, `test_handover.py` (76 in total) | No CI, signing, TestFlight or crash-free metric; checks run by hand and in the commit hook |
| R3 | No monetisation | High | Open | — | — | — | StoreKit, paywall, restore |
| R4 | Repository hygiene | Medium | Open | — | — | — | LICENSE, SECURITY.md, templates, linter |
| R5 | Test depth | Medium | Partially implemented | 0.5.0 | 393 Swift tests (one more is device-only) and 262 Python tests | — | Older stores and views untested; coverage not re-measured since 0.2.0 (29.6%) |
| R6 | Store listing and web presence | Medium | Open | — | — | — | Listing, screenshots, public site |
| R7 | Strategic: the platform overlaps | Medium | Open | — | — | — | Make the differentiator demonstrable |
| N1 | Main thread blocked by the speech-voice lookup (found after the audit) | High | Implemented | 0.3.0 | `Unblocked`, `VoiceCatalog`: lookup on a background queue with a 3-second deadline | `UnblockedTests`, `VoiceCatalogTests` | Simulator only; not run on a device |
| N2 | A throwaway stub build could be installed over the real app and reported as a model failure (found 2026-11-29) | High | Implemented | 0.5.0 | `InferenceRuntime`, `scripts/validate_build.py` ([root cause](local-intelligence.md#the-mlx-is-not-linked-error)) | `test_validate_build.py` (13), `RuntimeSelectionTests` (22) | The validator is run by hand and by the check script; there is no CI |
| N3 | MLX aborts the whole process in the iOS Simulator (found 2026-11-29) | High | Implemented | 0.5.0 | The runtime is assessed before any model call and `MLXInferenceEngine.load` refuses to run off a device ([ADR 0009](adr/0009-inference-runtime-selection.md)) | `RuntimeSelectionTests` | Observed on one Simulator runtime (iOS 27.2) only |
| N4 | A system callback made inside a main-actor method traps when the system calls it elsewhere (found in the Simulator: speech permission) | High | Implemented | 0.5.0 | The permission, recognition and audio callbacks are built in non-isolated helpers (`SystemVoice.swift`) | None automated: it needs the system to make the call | Audit the other system callbacks on a device |

---

## 1. Summary

> Sections 1 to 14 describe the state audited, 0.2.0. Where a statement there has since changed, the register above and sections 15 and 16 are authoritative.


### Is Firebase authentication the only gap?

No. Firebase Authentication is one item, and it brings work of its own (Sign in with Apple becomes mandatory, account deletion becomes a server-side operation, the privacy disclosures change). This audit found **61 findings**: **12 launch blockers**, 23 high, 21 medium and 5 low. The identity work accounts for 2 of the blockers. The rest fall into five groups:

1. **The core feature has never run.** The on-device model has not been loaded or run on a phone, so latency, memory, battery and answer quality are unknown (E1, E2).
2. **The assistant cannot do anything yet.** There is no permission engine and no tools, so the product today is a chat window to a small model plus a briefing. Two of five tabs are placeholders that will fail App Review (P1, P2).
3. **Compliance paperwork and manifests are missing.** No privacy policy, terms, privacy manifest, export-compliance declaration or open-source notices, and the Gemma licence obligations are not met (L1 to L5).
4. **A data-integrity bug.** Any future update that changes a saved data format can silently wipe a customer's memory and preferences (D1).
5. **Production operations do not exist.** No crash reporting, support channel, CI, monetisation, legal entity, signing team or final name (O1, R1 to R4, B1 to B4).

### The twelve blockers

| ID | Blocker | Area | Size |
| --- | --- | --- | --- |
| E1 | Real inference never run | Blocker | Partially implemented | 0.5.0 | Release device build validated (`scripts/validate_build.py`); `InferenceRuntime` means the Simulator never reaches MLX; the Simulator shows a labelled demonstration | `RuntimeSelectionTests`, `test_validate_build.py`; no inference test on any device | Run the first-run checklist and the qualification run on a physical iPhone; measure |
| D1 | Silent data loss when a saved file cannot be decoded after an update | Data | S |
| P1 | Placeholder tabs ship in the UI | Blocker | Partially implemented | 0.5.0 | Schedule tab built (`ScheduleScreen`, `ScheduleStore`); the Calls tab is still a placeholder (`MainTabView.swift`) | Checked in the Simulator; the screens have no unit tests | Replace the Calls placeholder (milestone F) |
| P2 | The assistant cannot act; no permission engine | High (was Blocker) | Implemented | 0.5.0 | `PermissionEngine`, `ActionCenter`, `SecretaryTools`, EventKit and Contacts services, `AvailabilityPlanner`, Activity Center ([permissions.md](permissions.md)) | `PermissionEngineTests`, `ActionCenterTests`, `SecretaryToolTests`, `AvailabilityPlannerTests`; in-memory services only | Run against the real Calendar, Reminders and Contacts on a device; independent review; reversing an action |
| L1 | No privacy policy or terms of use, in the app or in metadata | Legal | M |
| L2 | No privacy manifest | Blocker | Partially implemented | 0.5.0 | `PrivacyInfo.xcprivacy`: no tracking, no collected data, free disk space (E174.1) | `validate_build.py` checks the usage descriptions, not the manifest | Check against the packages' manifests and the final build; complete the privacy label |
| L3 | Gemma licence obligations not met (use-restriction flow-down, notice, copy of terms) | Legal | S |
| L4 | No export-compliance declaration | Blocker | Partially implemented | 0.5.0 | `ITSAppUsesNonExemptEncryption` is false in `Info.plist` | `validate_build.py` checks the usage descriptions only | Counsel to confirm the declaration; the App Store Connect answers |
| I1 | Cloud accounts with Sign in with Apple, deletion and token revocation | Identity | L |
| I2 | Identity decisions open: what data goes to the cloud, how accounts link | Identity | S |
| R1 | No Apple Developer team, final bundle identifier, name or trademark clearance | Release | M |
| R2 | No CI or release pipeline | Blocker | Partially implemented | 0.5.0 | `scripts/check_repo.py` (release data, links, secrets, tests), `scripts/validate_build.py`, the hand-over command rehearsed in temporary repositories, generated changelog and in-app history | `test_release.py`, `test_check_repo.py`, `test_validate_build.py`, `test_handover.py` (76 in total) | No CI, signing, TestFlight or crash-free metric; checks run by hand and in the commit hook |

Sizes are rough, for one experienced iOS engineer: **S** a few days, **M** one to three weeks, **L** about a month, **XL** several months.

### What is already solid

- A clean module structure with one store per concern, strict Swift 6 concurrency, and a swappable inference engine.
- A model installer that verifies a pinned commit file by file, resumes by byte range, waits for Wi-Fi and reports real failures (stage, code, reason).
- Sound local security basics: salted PBKDF2 hashing, Keychain storage, Face ID, attempt limiting, re-lock, a privacy shield.
- Honest in-app status ("What works today"), no hardcoded identities, no secrets in the source, no tracking, and the only network call is the model download.
- 79 unit tests, a changelog, and documentation that distinguishes working, untested and not built.
- A distinctive, polished interface with motion that was checked frame by frame.

### Recommended path

Ship a **narrower first public release** instead of waiting for every briefed feature: verified on-device chat, memory, Apple Contacts, Calendar and Reminders, a briefing, permission-gated creation of reminders and events, cloud accounts, a paywall, legal pages, support and crash reporting. Defer telephone screening, Google and Microsoft connectors, voice and commitments to later versions. Section 8 sequences the work.

## 2. Scope and method

**Inspected:** all 54 Swift files (6,839 lines), the 8 test files (1,351 lines, 79 tests), the Xcode project, `Info.plist`, the docs, and the app running in the iPhone 17 simulator. Colour contrast was computed from the real palette. Test coverage was measured by running the suite with coverage on (Appendix B). Current Apple, Google, Firebase and EU requirements were checked against the sources listed in Appendix G.

**Not assessed, because it could not be:** real inference on a device (the Metal Toolchain would not install); App Store Connect; a VoiceOver pass on a phone; a penetration test; performance and battery on hardware; legal advice. Findings that depend on these say so.

**Severity:** *Blocker* would cause App Review rejection, legal exposure, data loss or real harm at launch. *High* is a serious gap to close before public release unless the owner accepts it. *Medium* should be fixed within the first releases. *Low* is polish.

| Area (finding prefix) | Blocker | High | Medium | Low |
| --- | --- | --- | --- | --- |
| Product completeness (P) | 2 | 4 | 2 | 0 |
| AI and model (E) | 1 | 4 | 2 | 0 |
| Data integrity (D) | 1 | 2 | 2 | 0 |
| Legal and compliance (L) | 4 | 3 | 1 | 0 |
| Identity (I) | 2 | 3 | 3 | 0 |
| Security and privacy (S) | 0 | 2 | 4 | 1 |
| Reliability and performance (T) | 0 | 1 | 2 | 0 |
| Accessibility, localisation, UX (U) | 0 | 2 | 1 | 4 |
| Operations and support (O) | 0 | 1 | 0 | 0 |
| Release and engineering (R) | 2 | 1 | 4 | 0 |
| **Total** | **12** | **23** | **21** | **5** |

The findings below are numbered within their area; the counts above are the totals for that area.

## 3. Product completeness against mainstream apps

What users and App Review expect of a mainstream assistant app, and where AiNanBan stands. Status: ✅ built, 🟡 partial, ❌ absent.

| Expectation | Status | Note |
| --- | --- | --- |
| Account creation and sign-in with Apple, Google, email | 🟡 | Local email and password only |
| Account recovery, multi-device sign-in | ❌ | None by design today |
| First-run value in under a few minutes | 🟡 | 7 steps plus a 767 MB download before the first answer |
| Conversation with an assistant | 🟡 | Written and tested with a fake engine; never run on a phone |
| Conversation history, search, delete | ❌ | The chat is memory-only and cleared on sign-out |
| Voice input and output | ❌ | Orb opens a text chat |
| Takes actions for you (reminders, events, email, calls) | ❌ | No permission engine, no tools |
| Reads your calendar and reminders | ✅ | Read only |
| Creates events and reminders | ❌ | |
| Email (Gmail, Outlook) | ❌ | |
| Notifications and reminders from the assistant | ❌ | No notification permission, no background tasks |
| Widgets, Lock Screen, Siri, Shortcuts, App Intents | ❌ | |
| Activity log, undo, approvals | ❌ | Home shows an empty state |
| Memory you can see and edit | ✅ | No search, provenance or confirmed-versus-inferred |
| Personal data export | ❌ | |
| Delete account and data | ✅ | Local only today |
| Settings: help, feedback, legal, licences, version | 🟡 | Version only, under "What works today" |
| Purchases, trial, restore | ❌ | |
| Localised interface | ❌ | English only |
| Accessibility support | 🟡 | Dynamic Type and Reduce Motion; contrast and VoiceOver not audited |
| Dark mode, haptics, motion polish | ✅ | |
| Offline behaviour | 🟡 | Inference is local; nothing else needs the network |
| Backup and restore to a new phone | ❌ | Data is local; the Keychain does not migrate |

### Findings

**P1. Placeholder tabs ship in the UI** — *Blocker, S.* `MainTabView.swift` shows Calls and Schedule as `ContentUnavailableView` screens saying "isn't available yet" and "isn't built yet", and Home's "See all" for activity jumps to the Calls placeholder. App Review Guideline 2.1 (App Completeness) rejects placeholder content. Remove the tabs until the features exist, or ship only built features.

**P2. The assistant cannot act, and there is no permission engine** — *Blocker, XL.* The briefings repeatedly describe a permission engine, Activity Center and enforced secretary preferences. None exists: preferences are saved and not applied (`Secretary/`), `ToolRegistry` validates proposals but executes nothing, and the chat prompt tells the model it cannot take actions. A chatbot over a 1B model is thin for Guideline 4.2 (minimum functionality) and for marketing as a "secretary" (2.3, accurate metadata). Build the engine (allow, require approval, deny; untrusted-origin rules), the activity log and the first two actions (create a reminder, create an event) before launch.

**P3. No notifications or background execution** — *High, M.* A secretary that cannot remind or follow up when the app is closed is missing a core behaviour. There are no local notifications, no `BGTaskScheduler` use and no background modes. The Keychain items use `WhenUnlockedThisDeviceOnly`, which also blocks background work and needs revisiting (S2).

**P4. No conversation history** — *High, M.* Chats are held in memory and lost on sign-out and relaunch. Mainstream chat apps keep, search and let users delete history. Decide retention, storage (encrypted, local) and a delete control.

**P5. No system integrations** — *High, M to L.* No App Intents, Siri, Shortcuts, widgets or Lock Screen presence. For an iPhone assistant these are how people reach it without opening the app, and how the daily briefing becomes a habit.

**P6. First-run friction** — *High, M.* Account creation is three screens, then seven setup steps, then a 767 MB download before the assistant can answer. Mainstream apps reach value first (try a message, then ask for more) and use one-tap sign-in. Consider moving setup after a first conversation, trimming steps, and starting the download earlier (it is step 6 of 7 by design).

**P7. Memory is minimal** — *Medium, M.* No provenance, confirmed versus inferred, search, or conflict handling. Retrieval is word overlap with an English stop-word list, so it will miss synonyms and other languages. Entries are unbounded.

**P8. No data export** — *Medium, S to M.* Customers cannot download what the app holds. This is a data-subject right under the GDPR and CCPA once accounts exist, and a normal expectation.

## 4. AI and model

**E1. Real inference has never run** — *Blocker, M.* The MLX target has not been compiled in this project because the Metal Toolchain could not be installed. Loading, generating, stopping, memory (`Memory.cacheLimit`), thermal behaviour and offline use are all unverified on hardware. The API use was checked against the 3.33.0 sources and the loader calls `LLMModelFactory` directly, but this is untested code on the most important path. Do the first-run checklist in [local-intelligence.md](local-intelligence.md) on a physical iPhone before anything else.

**E2. The model may be too small, and a newer generation exists** — *High, M.* Gemma 3 1B was chosen as a lightweight benchmark. Google's current documentation now describes **Gemma 4** (E2B, E4B, 12B and larger; E2B and E4B are described as built for on-device and edge use, with a 128K context), under a separate licence, and `mlx-swift-lm` 3.33 already contains Gemma 4 model code. Expect a 1B model to be weak at reasoning, instruction following and structured tool calls. Evaluate at least one larger on-device model before launch, with a fixed set of prompts and a pass bar (E4). Also note that the Gemma 3 1B model card is access-gated, so its language list could not be read here; the app offers 12 assistant languages, which should be verified against the model.

**E3. No content safety or accuracy disclosure** — *High, S to M.* Nothing tells users the assistant can be wrong, nothing filters or refuses harmful requests beyond the model's own tuning, and there is no way to report a bad answer. Add a visible "may make mistakes" notice, a report control on each reply, a refusal and safety prompt, and the AI-interaction disclosure the EU now requires (L6).

**E4. No evaluation harness** — *High, M.* There is no fixed prompt set, scoring, or regression check for answer quality, tool-call validity, language coverage or latency. Without it, model or prompt changes cannot be judged. Build a small golden set and run it on device.

**E5. Context handling is minimal** — *Medium, S.* History is trimmed to about 4,000 characters (roughly 1,000 tokens) although the model has a far larger window, and there is no summarisation. The KV cache is rebuilt each turn, which is simple but should be measured.

**E6. Model delivery depends on Hugging Face** — *Medium, M.* The download comes from `huggingface.co` and its CDN, so availability and rate limits are outside the product's control, the catalog is compiled into the app (a new model needs an app release), and the transfer is foreground only. For production, host the pinned files on infrastructure you control, or evaluate Apple Background Assets; keep the hash checks either way. Add a signed remote catalog so models can be updated without a release.

**E7. The download stops when the app is backgrounded** — *High, M.* `ModelDownloader` uses a foreground `URLSession`; there is no background configuration, no `UIBackgroundModes` and no `beginBackgroundTask`. iOS suspends the app within seconds of leaving it, so a 767 MB download that a customer starts and then walks away from does not finish. It resumes correctly on return, but expect high drop-off. Use a background session or Background Assets.

## 5. Data integrity and persistence

**D1. Silent data loss after a format change** — *Blocker, S.* `PersistedValue.init` decodes with synthesized `Codable`. If decoding fails it falls back to the default value, records `loadError`, and leaves the unreadable file where it is. The next change then calls `save()`, which overwrites the file with the default-based value. Adding a required property to `MemoryEntry`, `AssistantPreferences` or `SecretaryPreferences` in any future update would therefore wipe a customer's data the first time they change anything. The `OnboardingStep` renumbering in 0.2.0 shows the hazard is real. Fix before the first public build: a versioned envelope, tolerant decoding with defaults for new fields, migrations, and quarantine (rename the unreadable file) instead of overwriting.

**D2. No schema versioning or migration path** — *High, M.* There is no stored schema version anywhere in `Core`, `Profile`, `Assistant`, `Memory`, `Secretary`, `Onboarding` or `Connectors`. Part of D1's fix.

**D3. Every keystroke writes a file on the main thread** — *High, S.* `TextInput` is bound straight to store values (`AssistantPanel.swift:19`, `SettingsView.swift:116` and `:122`), and `PersistedValue.didSet` encodes and atomically writes the JSON synchronously with complete file protection each time. That is jank on slower phones and needless flash wear. Debounce and write off the main actor.

**D4. Backups, restore and new phones** — *Medium, M.* Customer files live in Application Support and are included in device backups, but the Keychain items are `ThisDeviceOnly` and do not restore. After restoring to a new phone the app finds data but no account: it shows Welcome, and creating an account reuses the restored profile and memory. Cloud accounts fix the identity half; decide whether personal data should be excluded from backups or synced encrypted (I2).

**D5. Two stores of truth during a rename** — *Medium, S.* `OnboardingStep` is persisted by integer raw value, so reordering steps changes the meaning of saved progress. Persist by name.

## 6. Legal and compliance

**L1. No privacy policy or terms of use** — *Blocker, M.* The app has neither, in Settings or in App Store Connect. A privacy policy URL is required for submission and must also be reachable in the app; the Gemma terms (L3) must be flowed down into your own terms. Write them with counsel, covering on-device processing, the model download, Firebase, the support mailbox and retention.

**L2. No privacy manifest** — *Blocker, S.* There is no `PrivacyInfo.xcprivacy`. The app reads free disk space (`ModelCatalog.swift:85`, `volumeAvailableCapacityForImportantUsage`), which is a required-reason API (disk space). The likely reason is **E174.1** (checking space before downloading an asset), which requires that behaviour changes visibly and the value is not sent off the device; the app meets that. Add the manifest with that declaration and no tracking, add collected-data types once accounts exist, and check every Swift package for its own manifest, since SDK use of these APIs must also be declared (see Apple's guidance and sources in Appendix G).

**L3. Gemma licence obligations are not met** — *Blocker, S.* The Gemma Terms of Use (last modified 1 April 2026) require, for anyone who distributes the model: the use restrictions included as an enforceable provision in the agreement governing its use, with notice to users; a copy of the terms for all recipients; prominent notices on modified files; and, for distribution other than through a hosted service, a `Notice` file reading "Gemma is provided under and subject to the Gemma Terms of Use found at gemma.ai/resources/terms". The app has none of these. The links it shows (`ai.google.dev/gemma/terms` and `.../prohibited_use_policy`) now redirect to `gemma.ai`, so update them. Google also reserves the right to restrict use it believes violates the terms. If the model is hosted on your own servers (E6), you are the distributor. Counsel should confirm the exact duties.

**L4. No export-compliance declaration** — *Blocker, S.* `Info.plist` lacks `ITSAppUsesNonExemptEncryption`. The app uses standard encryption (HTTPS, CryptoKit and CommonCrypto for hashing) which typically qualifies for an exemption, but it must be declared on each upload or answered in App Store Connect.

**L5. No open-source notices** — *High, S.* The app ships MLX Swift and MLX Swift LM (MIT), swift-transformers (Apache 2.0) and further transitive packages whose licences require their notices to be reproduced. There is no acknowledgements screen. Generate one from the resolved packages and verify each licence.

**L6. EU AI Act transparency** — *High, S.* Article 50 transparency duties, including telling people when they are interacting with an AI system, became applicable on 2 August 2026 and the Digital Omnibus did not delay them. A chat window is obviously AI, but the notice should be explicit, and it matters far more for telephone screening, where the other party is a third person.

**L7. Privacy label, age rating and AI data-sharing rule** — *High, S.* Complete the App Privacy details and the age-rating questionnaire, and re-read App Review Guideline 5.1.2(i): since November 2025 it requires disclosure and explicit permission before sharing personal data with third parties, including third-party AI. Processing here is on the device, so the rule should not be triggered by chat, but it will be by any future cloud model, support attachment or telephony service, and the answer to reviewers should be written down now.

**L8. Third-party data and DPIA** — *Medium, M.* Contacts and calendar attendees are other people's personal data. Even processed locally, a data-protection impact assessment is expected for an assistant that reads them, and Google's Limited Use rules (Gmail) and Microsoft's publisher verification apply when those connectors are built.

## 7. Identity and accounts

You are right that cloud accounts are needed. Details and decisions follow.

**I1. Cloud accounts** — *Blocker, L.* Today's accounts are local: a password hash in the Keychain, no server, no recovery, no second device. Moving to Firebase Authentication (Identity Platform) provides email, Apple, Google and Microsoft sign-in, account linking, ID tokens and optional multi-factor without operating password storage. It does not hold customer memory unless you also add storage.

**I2. Decisions needed before building** — *Blocker, S.*

1. **What goes to the cloud.** Identity and basic profile only keeps memory, conversations and connector tokens on the phone, in line with the on-device promise. Encrypted sync would give new-phone restore (D4) but sends personal knowledge off the device, with a customer-held key. Full server storage contradicts the pitch.
2. **Local-only mode.** Whether anyone may use the app without an account.
3. **Provider set.** Email, Apple, Google and Microsoft are the briefed set.

**I3. Sign in with Apple becomes mandatory** — *High, M.* Offering Google or Microsoft as a primary login triggers Guideline 4.8: an equivalent privacy-protecting option, which Sign in with Apple satisfies, must be offered. It needs a paid Apple Developer Program membership and the capability on the App ID. Handle Apple's private relay address, and the name and email being supplied only on the first sign-in.

**I4. Account deletion must reach the server and Apple** — *High, M.* In-app deletion is already required (5.1.1(v)) and exists locally. With cloud accounts it must delete the Firebase user and its data and revoke the Sign in with Apple token, in that order, with a recent re-authentication. Deleting a user in the Firebase console does not by itself revoke the Apple authorisation; Apple's TN3194 describes the flow.

**I5. Linking and duplicates** — *High, M.* The briefing says never merge accounts because the emails match. Firebase can allow multiple accounts per email address or one per email, and linking a credential that already belongs to another user fails, so the app must implement the re-authenticate-then-link flow and handle the "already in use" and "different credential" errors explicitly. Decide the setting before launch because changing it later has consequences for existing users.

**I6. Email and password mechanics** — *Medium, M.* Verification and reset emails, sender domain authentication (SPF, DKIM, DMARC), rate limits, breached-password handling, and optional multi-factor. If a backend is added (support endpoint, telephony, sync), it must verify ID tokens server-side; the support platform must receive no credentials or profile data.

**I7. Protecting the Firebase project** — *Medium, S.* Enable App Check with App Attest so only the genuine app can call it. The Firebase configuration file is not a secret, but API restrictions and quotas should be set.

**I8. Cost and disclosures** — *Medium, S.* The Identity Platform pricing page lists social and email providers free up to 49,999 monthly active users and about $0.0055 per user above that; generic OIDC and SAML providers are priced separately, from the first 50 users. Check which tier Microsoft sign-in falls in before committing (this audit could not confirm it). The free Spark plan is capped at 3,000 daily active users. Firebase becomes a data processor to disclose in the privacy policy and label.

## 8. Security and privacy engineering

What exists is listed in [security.md](security.md). Gaps:

**S1. No threat model or independent test** — *High, M.* Write a short threat model (device theft, malicious email or call content, hostile model output, supply chain) and commission a penetration test once the permission engine and cloud accounts exist.

**S2. Keychain accessibility will block background features** — *Medium, S.* `WhenUnlockedThisDeviceOnly` is right for the session and password, but follow-ups, reminders and telephony handling need items readable after first unlock. Split by item.

**S3. Lockout can be shortened by changing the clock** — *Medium, S.* The attempt limiter and the 60-second re-lock use the device clock; someone with the unlocked phone could shorten a wait. Use a monotonic clock for the re-lock and note the residual risk for the limiter.

**S4. Concurrent password checks can race the limiter** — *Low, S.* `AuthStore.verify` reads the counter, hashes, then writes it, so two simultaneous attempts both pass the check. The UI serialises submissions; serialise in the store too.

**S5. Supply chain** — *Medium, S.* Packages use `upToNextMinor` and `upToNextMajor` ranges, `Package.resolved` is committed, and there is no update or vulnerability process. Add Dependabot or Renovate and an SBOM, and review transitive packages (about a dozen).

**S6. Privacy shield behaviour on a device** — *Medium, S.* Verified in the simulator's app switcher. It also appears whenever the scene is inactive, including behind system permission prompts and the Face ID sheet; confirm it looks right on a phone.

**S7. Telephony and email are an attack surface** — *High, L (future).* Text from calls, emails and documents will reach the model. The permission engine and untrusted-origin rules must exist first (P2), and tool arguments must be validated (done) and judged by origin (not built).

## 9. Reliability, performance and operations

**T1. No crash or performance telemetry** — *High, S.* No crash reporting, no MetricKit, no signposts. App Store builds feed Xcode Organizer for free, but without a SDK or MetricKit there is no field data on launch time, hangs, memory kills or download failures. Pick a privacy-respecting option and disclose it. Firebase Crashlytics is the natural fit if Firebase is adopted.

**T2. No battery, thermal or low-power handling** — *Medium, S.* Nothing checks `isLowPowerModeEnabled` or `thermalState`, and a language model is exactly the workload that heats a phone. Throttle or warn.

**T3. Memory pressure risk** — *Medium, M.* The model plus runtime is expected to need around a gigabyte or more; the app reacts to memory warnings by unloading, but the figure is an estimate and no `increased-memory-limit` entitlement exists. Measure on the oldest supported phone and set a real device floor. The app does not declare `UIRequiredDeviceCapabilities`, so the App Store may offer it to phones that cannot run the model; the in-app "unsupported" state handles this politely.

**O1. No support channel in the app** — *High, M.* The briefing's Help and Support (report a bug, request a feature, ask a question, view requests, optional diagnostics with consent) does not exist, and there is no endpoint behind it. Required for a public app and for the App Store support URL.

## 10. Accessibility, localisation and interface

**U1. Contrast failures in the palette** — *High, S.* Measured with the WCAG formula against the real colours (Appendix C): iOS secondary text on the warm background is about **3.3:1**, the "busy" amber about **3.3:1**, the "standby" grey about **4.1:1** and placeholder text about **1.7:1**, against a 4.5:1 minimum for small text. The accent (4.5:1) and primary button (5.0:1) pass narrowly. Darken the secondary and status colours and test dark mode, which passes.

**U2. VoiceOver is unaudited** — *High, M.* There are 11 explicit labels, 12 hidden decorative elements and 14 grouped elements, which is a thoughtful start, but nothing has been run with VoiceOver, Voice Control or Accessibility Inspector, and long operations (the download) do not announce progress. Add `XCUIAccessibilityAudit` tests and a manual pass.

**U3. English only** — *Medium, M.* All strings are literals (about 60 `Text` and `Label` literals in views, more elsewhere); there is no String Catalog. The assistant can be set to 12 languages, including Arabic, so users will expect a localised interface, and right-to-left layout is untested. A single-language launch is acceptable if the store listing and the language list say so.

**U4. Landscape and larger devices untested** — *Low, S.* The Info.plist allows landscape and the product is iPhone-only, but landscape layouts have not been checked, and the app may appear on Apple silicon Macs as "Designed for iPhone" unless that is turned off.

**U5. Temporary icon and blank launch screen** — *Low, S.* The icon is a stand-in and the launch screen is the default blank.

**U6. Small interaction detail** — *Low, S.* On the last onboarding step the Skip row disappears and the primary button moves down by its height (observed). It animates, but a fixed button position would feel steadier.

**U7. Dynamic Type not rechecked on new screens** — *Low, S.* It was checked in 0.1.0; the install card, Local Intelligence screen and chat banner are new.

## 11. Release engineering and business

**R1. No signing team, final identity or name clearance** — *Blocker, M.* The bundle identifier `com.ainanban.AiNanBan` is a placeholder, "AiNanBan" is a working name, and no Apple Developer Program team is configured. An organisation account needs a registered legal entity and a D-U-N-S number. Search the name for trademark conflicts and App Store availability before investing in branding.

**R2. No CI, release pipeline or crash-free metric** — *Blocker, M.* Tests run only by hand. Add GitHub Actions (build, test, lint), signing, TestFlight uploads and release tagging. The MLX build needs the Metal Toolchain on the runner.

**R3. No monetisation** — *High (business), L.* "Sold commercially" has no implementation: StoreKit 2 subscription or purchase, paywall, restore, receipt validation with the App Store Server API, trial rules and pricing. Digital subscriptions must use in-app purchase.

**R4. Repository hygiene** — *Medium, S.* No `LICENSE`, `SECURITY.md`, `CONTRIBUTING.md`, issue or pull request templates, `CODEOWNERS`, branch protection, linter or formatter. The README's licence line is a placeholder.

**R5. Test depth** — *Medium, M.* The suite is strong on the new logic (installer, downloader, retrieval, validation, limiter) and absent on the older layers: no tests for `OnboardingStore`, `ConnectorStore`, `DigestStore`, `MemoryStore`, `PersistedValue` or the views; no UI, snapshot, performance or accessibility tests; coverage figures in Appendix B. Some tests wait on timers and could flake on a slow runner.

**R6. Store listing and web presence** — *Medium, M.* Name, subtitle, keywords, 6.9-inch screenshots, preview video, support and marketing URLs, category, privacy label, age rating, and a public site hosting the policy, terms and support page. Marketing claims must match what is built (2.3).

**R7. Strategic: the platform overlaps** — *Medium.* The phone's own assistant is also moving on-device. The differentiator (private, personal, acts on your behalf with your approval) has to be real and demonstrable in the first release.

## 12. Firebase specifics

| Topic | Guidance |
| --- | --- |
| Providers | Email and password, Apple, Google, Microsoft. Apple is mandatory alongside the others (4.8) |
| Linking | Sign in with any provider, then link another after re-authentication. Handle `credentialAlreadyInUse` and `accountExistsWithDifferentCredential`. Set multiple-accounts-per-email deliberately (I5) |
| Deletion | Re-authenticate, revoke the Apple token with the authorisation code, then delete the user and any data you hold. Handle `requiresRecentLogin` |
| Local data | Key local stores by the Firebase UID so signing in as someone else on the same phone shows nothing of the previous person (the model files stay shared, as designed) |
| Offline | Firebase caches the signed-in user and refreshes tokens when online; Face ID relock stays local |
| Backend | A server is only needed for your own endpoints (support, sync, telephony). Verify ID tokens there; never trust the client |
| Abuse | Enable App Check with App Attest; set quotas and API key restrictions |
| Privacy | Add Firebase to the privacy policy and label; declare collected data (email, name, user ID); include the SDK's privacy manifest |
| Cost | Free at launch scale on the paid plan; verify the Microsoft provider's tier |
| Alternatives | Auth0, Supabase Auth, AWS Cognito and Entra External ID cover the same needs. Firebase is the smallest integration for an iOS-only app; its drawback is Google as processor and portability of the user store |

## 13. Recommended sequence

Order matters: verify the foundation, then build identity on it, then product value, then hardening.

| Phase | Work | Exit condition |
| --- | --- | --- |
| **0. Decide** (about a week) | I2 data scope, provider set, local-only mode; model shortlist (E2); launch scope; legal entity and Apple team (R1); name search | Written decisions |
| **1. Foundation** | Install the Metal Toolchain and run the device checklist (E1); fix D1 to D3; background-capable download (E7); privacy manifest, export key, remove placeholder tabs (L2, L4, P1); Gemma notices and terms (L3) | Real answers on a phone; no data-loss path |
| **2. Identity** | Firebase with Apple, Google, email and Microsoft; linking; deletion with token revocation; key local stores by UID; App Check; privacy policy and terms (I1 to I8, L1) | A new customer can sign up, link, sign out, delete |
| **3. Product value** | Permission engine and Activity Center; create reminders and events with approval; notifications; conversation history; model evaluation and safety (P2 to P4, E3, E4) | The assistant visibly gets things done, safely |
| **4. Hardening** | Support screen and endpoint; crash reporting; accessibility and contrast fixes; CI and TestFlight; licences screen; monetisation (U1 to U3, O1, T1, R2, R3, L5) | A closed beta of 20 to 50 people on mixed phones for several weeks |
| **5. Launch** | Store listing, age rating and privacy label; review submission; support readiness | Approved build |
| **Later** | Google and Microsoft connectors, voice, commitments, telephone screening, widgets and Siri | Each needs its own legal and verification track |

Telephone screening is deliberately last: it needs a telephony provider, recording and disclosure review, and carrier-forwarding testing, and **no number may be bought and no forwarding turned on without explicit approval.**

## 14. Questions only the owner can answer

1. Which identity service, and does anything beyond identity go to the cloud?
2. May people use the app without an account?
3. Which first-release scope (section 1) are you willing to launch with?
4. Is the product name final, and which legal entity will publish it?
5. What is the business model: subscription, one-time purchase, free tier?
6. Which iPhones must it support, and what answer quality is acceptable on them?
7. Who handles support, and who is the data-protection contact for the privacy policy?
8. Which markets and languages at launch (the EU AI rules and local call-recording laws differ)?

## 15. What version 0.3.0 closed

This audit describes `0.2.0` (`d8de1b0`). The settings work in `0.3.0` addressed some findings, in full or in part. The headline counts above were first written as 48 findings and corrected to 61 after counting them.

| ID | Status after 0.3.0 | What changed, and what remains |
| --- | --- | --- |
| New: main thread blocked by the speech-voice lookup | **Fixed** | Settings → Assistant froze the app: the main thread waited on the speech service (found with a stack sample). The lookup now runs in the background with a 3-second deadline and a visible failure state; covered by tests |
| D1 data loss after a format change | **Mitigated** | An unreadable file is set aside (`*.unreadable-<time>`) and never overwritten; tested. Not yet done: a stored schema version and migrations (D2) |
| D2 no schema versioning | Partly | Profile, secretary and settings files now tolerate missing fields. Memory, assistant, onboarding and connector files still use strict decoding |
| D3 a file write on every keystroke | Partly | Profile and the assistant's names save when editing finishes. Other fields (About you, memory entries) still write as you type |
| P8 no data export | **Done** | Privacy and data → Prepare my data: one JSON file without credentials; tested |
| O1 no support channel | Partly | Four request types prepare an email with a unique reference and optional diagnostics, and "My requests" keeps a list. There is no support server, no attachments and no automatic confirmation email |
| L3 Gemma licence obligations | Partly | The exact notice sentence, current `gemma.ai` links and the Prohibited Use Policy are in Legal and licences. Still needed: the use restrictions written into the app's own terms, and counsel's confirmation |
| L5 no open-source notices | Partly | Full MIT and Apache texts for the three directly used packages are bundled and shown; the other transitive packages are not yet verified |
| L1 no privacy policy or terms | Not done | The Legal screen says they are not published |
| P1 placeholder tabs | Not done | Calls and Schedule still show "isn't built yet" |
| P2 no actions, no permission engine | Not done | Authority modes and a master switch are stored and shown; nothing applies them |
| E1 real inference never run | Not done | Still blocked by the Metal Toolchain |
| U1 contrast | Not done | Palette unchanged |
| R5 test depth | Improved | 125 tests (was 79). Views and the older stores remain largely untested; coverage was not re-measured |

The remaining blockers are unchanged: E1, P1, P2, L1, L2, L4, I1, I2, R1 and R2.

## 16. What version 0.4.0 changed

| Finding | Change | Status now |
| --- | --- | --- |
| E1 real inference never run | The Metal Toolchain installed on the development Mac (build 27B47). The whole project, including the real `MLXInferenceEngine` and all MLX packages, builds for iOS with no errors and produces the 4.7 MB shader library. **The statement that MLX has never been compiled in this project no longer holds.** Inference has still not run on any device | Partially implemented |
| S1 threat model | A telephone threat model was written (`docs/security.md`) | Partially implemented |
| S7 telephony attack surface | Untrusted-origin rules and the call state machine, tested against simulated events only | Partially implemented |
| R2 release pipeline | `release/releases.json`, `scripts/release.py`, the pre-commit hook and tests; still no CI or signing | Partially implemented |
| R5 test depth | 152 Swift tests (was 125) and 72 Python tests | Partially implemented |
| U7 Dynamic Type | About and What's New checked at the largest size and in dark mode | Partially implemented |

Also new in 0.4.0, not audit findings: Settings → About AiNanBan with the collapsible version history and the one-time What's New sheet; the call state machine specification, reference implementation and simulated provider; the draft API contract; the decision records; and the milestone B requirements. A defect found while building the What's New sheet (a sheet built before its content existed rendered blank) was fixed before it shipped.

Corrections to the original text: the 0.2.0 audit counted its own findings wrongly at first (48, corrected to 61). Test coverage of 29.6% was measured at 0.2.0 and has not been re-measured.

---

## 17. What version 0.5.0 changed

| Finding | Change | Status now |
| --- | --- | --- |
| New N2: the report that started this version | "MLX is not linked in this scratch build" was a throwaway test harness's stub installed over the real app. Root cause and evidence: [local-intelligence.md](local-intelligence.md#the-mlx-is-not-linked-error). The engine is now chosen before any call; a device build cannot contain the stand-in; a build validator refuses stubs | Implemented |
| New N3 | MLX aborts the process in the Simulator, so "run the real build" would have crashed on launch. The Simulator never reaches MLX | Implemented |
| New N4 | The Simulator run of voice found a real crash that no test had: a speech-permission callback trapped on the main actor. Fixed; the other system callbacks were built the same safe way | Implemented |
| P2 no permission engine | Built: a pure engine, an action ledger with approval, recheck, persist-before-execute, verification and reconciliation ([permissions.md](permissions.md)) | Implemented (in-memory services only) |
| P1, P4, P7, E4 | Schedule tab built, Calls remains a placeholder; conversation history with retention; memory provenance; 57 model scenarios | Partially implemented |
| L2, L4 | A privacy manifest and the export-compliance key were added. Neither has been checked against the final build or by counsel | Partially implemented |
| D2, D3 | More stores read older files; new stores write off the main thread | Partially implemented |
| S7, R2, R5, U2, U7 | A gateway with signature verification and tests (simulated provider); a single check command with a secret scan and a rehearsed hand-over; 393 Swift and 262 Python tests; accessibility labels and a largest-text check | Partially implemented |

**Not done, and not claimed:** E1 (no run on a device: no signing team exists for this project), E7 (the download still pauses in the background; background downloading was not built), E2, I1 to I8 (no provider was connected; [ADR 0008](adr/0008-authentication-providers.md) records the preparation), L1, R1.

Also found and fixed while doing this work: the demonstration banner took half the screen at the largest text size, and the Return key was labelled "send" while inserting a new line.

---

## Appendix A. Evidence

| Item | Value |
| --- | --- |
| Swift files / lines | 54 / 6,839 (Intelligence 2,113; Auth 871; Home 601; Memory 512; Connectors 479; Theme 435; Onboarding 342; Secretary 337; Settings 277; Assistant 231; Model 150; Core 153; root 318; Profile 20) |
| Tests | 8 files, 1,351 lines, 79 tests |
| `Info.plist` keys | Face ID, Contacts, Calendars (full access), Reminders (full access) usage strings only |
| Absent | `PrivacyInfo.xcprivacy`, entitlements, localisation catalogs, `ITSAppUsesNonExemptEncryption`, background modes, notification code, StoreKit, widgets and App Intents, MetricKit or crash SDK, licence screen |
| Network use | One `URLSession` for the model download. No analytics, tracking or other connections |
| Deployment | iOS 18.0, iPhone only, portrait and landscape allowed |
| Hardcoded identities | None found |
| TODO or FIXME markers | None |

## Appendix B. Test coverage

Measured by running the 79 tests on the simulator with coverage enabled, against a build that swaps the MLX engine for a stub (so `MLXInferenceEngine.swift` is excluded). Line coverage of the app target: **29.6%** (2,594 of 8,760 lines).

| Area | Line coverage | Lines |
| --- | --- | --- |
| `Settings` | 0% | 0 / 724 |
| `Secretary` | 2% | 10 / 486 |
| `Memory` | 2% | 22 / 971 |
| `Assistant` | 4% | 17 / 382 |
| `Onboarding` | 10% | 45 / 444 |
| `Auth` | 14% | 192 / 1,365 |
| `Connectors` | 17% | 70 / 417 |
| `Theme` | 29% | 121 / 416 |
| `(root)` | 41% | 215 / 524 |
| `Intelligence` | 59% | 1,050 / 1,765 |
| `Home` | 63% | 652 / 1,038 |
| `Core` | 75% | 76 / 101 |
| `Profile` | 92% | 11 / 12 |
| `Model` | 98% | 113 / 115 |

Files at or below 25%, which carry most of the untested logic and all of the untested UI:

| File | Coverage |
| --- | --- |
| `Onboarding/OnboardingFlow.swift` | 0% (0/371) |
| `Secretary/SecretaryPanels.swift` | 0% (0/424) |
| `Memory/MemoryView.swift` | 0% (0/548) |
| `Connectors/Connector.swift` | 0% (0/11) |
| `Settings/SettingsView.swift` | 0% (0/724) |
| `Connectors/ConnectorsPanel.swift` | 0% (0/216) |
| `Auth/AuthViews.swift` | 0% (0/1039) |
| `Auth/FaceIDRow.swift` | 0% (0/91) |
| `Memory/AboutYouPanel.swift` | 0% (0/335) |
| `Auth/BiometricGate.swift` | 0% (0/21) |
| `Assistant/AssistantPanel.swift` | 0% (0/310) |
| `Model/HomeModels.swift` | 0% (0/1) |
| `ChatView.swift` | 0% (0/263) |
| `Intelligence/MLXInferenceEngine.swift` | 0% (0/7) |
| `Intelligence/IntelligenceViews.swift` | 3% (15/521) |
| `Theme/Components.swift` | 15% (46/312) |
| `Secretary/SecretaryPreferences.swift` | 16% (10/62) |
| `Connectors/DigestStore.swift` | 19% (17/90) |
| `Assistant/AssistantPreferences.swift` | 24% (17/72) |
| `Memory/MemoryStore.swift` | 25% (22/88) |

The views are almost entirely uncovered by automated tests; they were checked by hand in the simulator. The logic added in 0.2.0 (installer, downloader, retrieval, validation, limiter) is well covered; the older stores (`MemoryStore`, `ConnectorStore`, `DigestStore`, `PersistedValue`) are not.

## Appendix C. Colour contrast (WCAG 2.x)

Computed from `Theme.swift` and `Components.swift`. Small text needs 4.5:1, large text 3:1. iOS secondary label is `rgba(60,60,67,0.6)` in light mode.

| Pair | Ratio | 4.5:1 |
| --- | --- | --- |
| Light: accent text (Skip, links) on background | 4.52 | pass |
| Light: white on primary button | 4.99 | pass |
| Light: secondary label on background | 3.32 | **fail** |
| Light: secondary label on white card | 3.44 | **fail** |
| Light: placeholder on input field | 1.69 | **fail** |
| Light: standby grey on background | 4.11 | **fail** |
| Light: available green on background | 4.52 | pass |
| Light: busy amber on background | 3.30 | **fail** |
| Light: danger red on background | 5.92 | pass |
| Dark: accent on background | 9.03 | pass |
| Dark: secondary label on background | 6.24 | pass |
| Dark: accent on card | 8.29 | pass |

## Appendix D. Required-reason API use

| API | Where | Category | Likely reason |
| --- | --- | --- | --- |
| `URLResourceKey.volumeAvailableCapacityForImportantUsageKey` | `Intelligence/ModelCatalog.swift:85` | Disk space | E174.1 |

No use of `UserDefaults`, file timestamps, system boot time or active keyboard APIs was found in the app's own code. Third-party packages must be checked separately.

## Appendix E. Third-party components

| Component | Version | Licence | Obligation |
| --- | --- | --- | --- |
| mlx-swift | 0.33.0 | MIT | Include notice |
| mlx-swift-lm | 3.33.0 | MIT | Include notice |
| swift-transformers | 1.4.0 | Apache 2.0 | Include licence and notices |
| Gemma 3 1B (MLX conversion) | pinned `15fed4e` | Gemma Terms of Use | See L3 |
| Transitive packages (swift-collections, swift-numerics, swift-crypto, swift-asn1, swift-jinja, swift-huggingface, EventSource, yyjson, swift-syntax) | per `Package.resolved` | Not verified here | Verify and include |

## Appendix F. App Store submission checklist

| Item | Status |
| --- | --- |
| Apple Developer Program team and signing | ❌ |
| Final bundle identifier and name | ❌ |
| App icon (final) | 🟡 temporary |
| Privacy policy URL, terms, support URL | ❌ |
| App Privacy details | ❌ |
| Privacy manifest | ❌ |
| Export compliance | ❌ |
| Age-rating questionnaire | ❌ |
| Screenshots, preview, description, keywords | ❌ |
| In-app purchase products and review notes | ❌ |
| Sign in with Apple (if other providers are offered) | ❌ |
| In-app account deletion | ✅ local, ❌ cloud |
| Review notes and a demo account | ❌ |
| No placeholder content | ❌ |

## Appendix G. Sources

- Apple, App Review Guidelines 5.1.2(i), November 2025 revision (disclosure and permission before sharing personal data with third-party AI): [Apple developer news](https://developer.apple.com/news/?id=ey6d8onl), [TechCrunch](https://techcrunch.com/2025/11/13/apples-new-app-review-guidelines-clamp-down-on-apps-sharing-personal-data-with-third-party-ai). Re-read Apple's live text before relying on it.
- Apple, Guideline 4.8 login services: [Apple developer forums](https://developer.apple.com/forums/thread/765145); Firebase, [Authenticate using Apple](https://firebase.google.com/docs/auth/ios/apple).
- Apple, [TN3194: handling account deletions and revoking tokens for Sign in with Apple](https://developer.apple.com/documentation/technotes/tn3194-handling-account-deletions-and-revoking-tokens-for-sign-in-with-apple.md).
- Apple, [Describing use of required reason API](https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api.md); [forum discussion of disk-space APIs](https://developer.apple.com/forums/thread/746072).
- Firebase, [Link multiple auth providers on Apple platforms](https://firebase.google.com/docs/auth/ios/account-linking); [Identity Platform pricing](https://cloud.google.com/identity-platform/pricing).
- EU AI Act Article 50: [Goodwin](https://www.goodwinlaw.com/en/insights/publications/2026/08/alerts-technology-dpc-eu-ai-act-transparency-obligations-now-in-force), [Ropes & Gray](https://www.ropesgray.com/en/insights/viewpoints/2026/08/102nfqm/you-talkin-to-me-operationalising-the-eu-ai-acts-transparency-obligations).
- Google, [Gemma Terms of Use](https://gemma.ai/resources/terms/) and [Prohibited Use Policy](https://gemma.ai/resources/prohibited-use/); [Gemma core documentation](https://ai.google.dev/gemma/docs/core).
