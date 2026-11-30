# Changelog

All notable changes to AiNanBan, newest first. Versions follow [semantic versioning](https://semver.org): while the major version is 0, a minor bump adds or changes features (and may change behaviour, which is listed under Compatibility Changes) and a patch bump fixes defects. Every version has a build number that only ever increases.

This file is generated from `release/releases.json` by `scripts/release.py`. Edit that file, run `python3 scripts/release.py sync`, and see [docs/release-management.md](docs/release-management.md). A version is "unreleased" until its git tag exists; the same text is bundled in the app under Settings → About AiNanBan.

## Compatibility

| | Version |
| --- | --- |
| Minimum iOS | 18.0 |
| Telephone call state machine specification | 0.1.0 |
| Backend API contract | 0.2.0 |

## 0.5.0 (build 5), 2026-11-29

**Messaging, actions and voice.** A redesigned messaging screen with saved conversations, action cards you approve, an Activity Center and a Schedule tab, voice conversations, and plain explanations of what the on-device model is doing.

### New Features

- A new messaging screen: a floating message box and controls that use the system's glass look on iOS 26 and later, a plain readable look on earlier versions and whenever Reduce Transparency is on, and a scroll that only follows a reply while you are already reading the end of it.
- Conversations are kept on this iPhone, so you can continue one, start a new one, review them and delete them. Choose how long they are kept in Settings, under Privacy and data, or choose not to save them.
- Copy a message, have an answer read aloud, ask for a new answer, or stop an answer while it is being written. A new answer never repeats an action the first one already led to.
- Action cards in the conversation for looking up a contact, seeing your calendar or reminders, finding free time, adding an event or a reminder, tracking a commitment and noting a callback. Each card shows exactly what will happen, asks for your approval when it should, and afterwards shows what was checked.
- Your Restricted, Balanced and Proactive choice, the master switch and your approval choices now decide what the assistant may do. Nothing is added to your calendar or reminders without the permission that choice requires.
- An Activity Center that records everything the assistant was asked to do and what became of it, including anything that was interrupted and could not be confirmed.
- A Schedule tab with your upcoming events and reminders, the commitments you asked it to track, callbacks, and anything waiting for your approval.
- Voice conversations: talk to the assistant and hear its answer, sentence by sentence. Speech recognition runs on the iPhone only, the microphone is on only while a voice conversation is open, and you can mute it, interrupt it or end it at any time.
- Memory notes show whether you confirmed them or the assistant guessed them.

### Improvements

- Settings explains the real state of the on-device model: whether it is installed, checked, loaded and able to run on this iPhone, with a diagnostics list you can read.
- A model download that was already checked is kept, and the app re-checks its files without downloading them again.
- Your data export now includes your saved conversations.

### Bug Fixes

- Fixed a misleading model error that could appear when trying the app in the iOS Simulator. The Simulator now runs a clearly labelled demonstration with sample data, and a build for a real iPhone cannot contain it.
- Fixed the Return key in the message box showing Send while it added a new line.

### Compatibility Changes

- Conversations are now saved on the iPhone. Earlier versions never saved them, so there is nothing to carry over.
- Memory saved by earlier versions is shown as entered by you.

### Known Limitations

- The on-device model has still not been run on a physical iPhone, so how well it answers and how fast, and how much memory and battery it uses, are unmeasured.
- Voice conversations have not been tried on a physical iPhone, and speech recognition does not work in the iOS Simulator.
- Adding events, reminders and notes has only been tested with sample data, not against a real Calendar or Reminders on a device.
- Calls are not handled yet, and the Calls tab is still a placeholder.
- The model download still pauses when the app is in the background.
- Your account still exists only on this iPhone.

### Engineering notes

- `InferenceRuntime.assess` picks the engine before any model call: MLX only on a physical device with Metal, a labelled `DemonstrationEngine` only in simulator builds (compile-time `#if targetEnvironment(simulator)`), otherwise unavailable with the reason. MLX aborts the process on the Simulator, so no code path reaches it there. `scripts/validate_build.py` fails a device build that contains the demonstration marker or lacks the inference resources.
- `PermissionEngine` is a pure function over authority mode, master switch, approvals and verified facts; `ActionCenter` persists each `ActionRecord` before it executes, binds approvals to the exact parameters, account and expiry, rechecks before writing, verifies the result, never retries an uncertain outcome and reconciles after a restart using a marker written into the created item. Calendar writes use EventKit write-only or full access as granted; availability is DST-safe.
- `ConversationStore`, `CommitmentStore` and the action ledger are account-owned (`AccountKey`); data from another account is set aside, never deleted. `PersistedValue` writes off the main thread; `MemoryFile` is versioned and reads the earlier bare array.
- `VoiceConversation` runs behind four protocols (`SpeechRecognizing`, `SpeechSynthesizing`, `VoiceAuthorizing`, `AudioSessionControlling`) so the rules are tested with fakes; recognition sets `requiresOnDeviceRecognition`, partial transcripts never act, and each turn has a generation number. The real recognizer, voice and audio session are checked on a device only.
- `AiNanBanTests/Qualification` holds 57 model scenarios with expected outcomes written first and an evaluator that parses, validates and asks the permission engine without executing; `ModelQualificationDeviceTests` runs them against the pinned model on a physical iPhone only.
- `telephony/gateway/ainanban_gateway` is a FastAPI gateway with signature-verified webhooks, a ConversationRelay session, SQLite persistence, deadlines and recovery, idempotency and rate limits; 186 gateway tests use a simulated provider, and nothing has contacted a real provider. API contract 0.2.0.
- `scripts/check_repo.py` (release data, doc links, secret scan, script and gateway tests) is the pre-commit hook; `release.py commands` prints one `&&`-chained commit, tag and push command, rehearsed in temporary repositories.
- 393 Swift tests (one more runs only on a physical iPhone) and 262 Python tests at this version. Removed `HomeModels.swift`; Recent activity on Home now reads real action records.

## 0.4.0 (build 4), 2026-11-29

**About AiNanBan and release history.** Settings has a new About screen with your version, the state of the on-device model, support details and every earlier release, and the app tells you what changed after an update.

### New Features

- About AiNanBan in Settings shows the installed version and build, the release date where one is recorded, whether the on-device model is installed and which version, legal and licence information, and how to reach support.
- What's New & Version History lists every release, newest first, with the latest one open. Expand all and Collapse all are at the top, and it works offline.
- After an update, a What's New sheet shows what changed since the version you had before. It appears once and can be dismissed.

### Known Limitations

- Secretary preferences and the Restricted, Balanced and Proactive modes are saved but not applied yet, because the assistant cannot take actions for you yet.
- Voice conversation and phone call handling are not available.
- The on-device model has not been verified on a physical iPhone yet, so answer speed and quality are not measured.
- Accounts exist only on this iPhone: there is no cloud sign-in and no password recovery.
- The privacy policy and terms of use are not published yet.

### Engineering notes

- Release management: `release/releases.json` is the only hand-edited release record. `scripts/release.py` validates it and generates the bundled in-app history, `CHANGELOG.md`, the Xcode marketing version and build number, and the README version strings. `scripts/test_release.py` (39 tests, independent of the current version and release state) proves each check fails when it should, and `release.py check --tags` rejects a tag that points at a commit whose Xcode version is not the tagged version, `BundledReleaseHistoryTests` compares the installed app with the bundled history, and `scripts/hooks/pre-commit` runs the checks before every commit. Enable the hook once per clone with `git config core.hooksPath scripts/hooks`.
- Telephone foundation (milestone A, nothing live): the call state machine is specified once as data in `telephony/spec/call-state-machine.json` (13 states, 14 events, guards, effects, invariants). `telephony/gateway/call_machine.py` is a standard-library reference implementation; `simulator.py` is a simulated provider with 17 scripted scenarios and a perturbation function that duplicates, delays and drops events. 33 Python tests, including thousands of randomized event streams checked against the invariants; planting violations in a copy of the specification made them fail. No telephone provider is contacted, no account or number exists, and these results are simulated, not evidence of real-world behaviour. There are deliberately no Swift call-record types: the app consumes call records only from milestone F.
- Draft backend contract: `docs/api/openapi.json` (OpenAPI 3.1, version 0.1.0) with `x-phase` and `x-verification` markers; `test_contract.py` checks its references, authentication rules, idempotency keys and that its state lists equal the specification.
- On-device engine: with the Metal Toolchain installed (build 27B47) the whole project, including `MLXInferenceEngine` and every MLX package, builds for iOS with no errors and produces the 4.7 MB shader library. Inference has still not run on a device.
- Documentation: `docs/architecture.md`, `docs/adr/` (seven decision records), `docs/telephony.md`, `docs/api/README.md`, `docs/testing.md`, `docs/release-management.md`, `docs/phase-b-requirements.md`, and a documentation index; `docs/security.md` gained a telephone threat model, permission model, credential, retention, recording and disclosure sections; the audit is now a per-finding status register.
- `SettingsPreferences.lastAnnouncedVersion` records which version's changes the customer was shown. A What's New sheet that rendered blank (it was built before its content existed) was fixed by presenting it with `sheet(item:)`.

## 0.3.0 (build 3), not released on its own; included in 0.4.0

**Settings that work.** Every screen in Settings now does something real, and the freeze when opening Settings is fixed.

### New Features

- My profile: photo, names, phone, occupation and organization, language, time zone and working hours.
- Security: Face ID, a choice of when the app locks again, hiding content in the app switcher, changing your password and signing out.
- Privacy and data: export everything the app holds as one file, clear the conversation, delete all memory, or delete the account.
- Notifications: an optional daily briefing reminder at a time you choose, with no personal details on the lock screen.
- Help and support: report a bug, request a feature, ask a question or share feedback. The app prepares an email to support with a reference number, and nothing is sent until you press Send.
- Legal and licences: the model notice and the licence text of every open-source component.
- Secretary preferences: the Restricted, Balanced and Proactive modes and a master switch.
- Connectors are grouped by provider, and Calendar and Reminders show when they were last updated.

### Improvements

- Settings is reorganised, with My profile at the top.
- Text fields in Profile and Assistant save when you finish editing instead of on every keystroke.
- Saved settings stay readable after an update adds new options.

### Bug Fixes

- Opening Settings and then Assistant no longer freezes the app. If the iPhone's speech service is slow, the screen stays usable, says so and offers Try again.
- A saved file that cannot be read is now set aside instead of being overwritten, so an update cannot wipe your data.

### Security Updates

- Changing your password checks the current one first and counts towards the sign-in attempt limit.
- The exported data never includes your password, sign-in session or Face ID setting.

### Known Limitations

- Secretary preferences and authority modes are saved but not applied yet.
- Support requests go through your Mail app. There is no automatic confirmation or in-app status.
- The privacy policy and terms of use are not published yet.
- Gmail, Google Calendar, Outlook and Files are listed as unavailable until sign-in services exist.

### Engineering notes

- Settings → Assistant froze because the speech voice list was requested on the main thread; a stack sample showed the main thread parked on a semaphore inside the speech service. The voice lookups now run on a background queue with a 3-second deadline (`Unblocked`).
- `PersistedValue` moves an unreadable file to `<name>.json.unreadable-<time>` and refuses to write if it cannot; `UserProfile`, `SecretaryPreferences` and `SettingsPreferences` decode with tolerant `init(from:)`.
- 46 new tests (125 in total): the freeze, unreadable-file safety, every new setting's logic, bundled licence files.
- `README.md` rewritten to the app-repository layout with four screenshots; `docs/audit.md` added (production-readiness audit of 0.2.0).

## 0.2.0 (build 2), 2026-11-27

**On-device intelligence.** The assistant now runs a language model inside the app instead of relying on another app, and onboarding and security were extended around it.

### New Features

- On-device chat: a language model that runs on your iPhone answers your messages. You can stop an answer at any moment.
- Automatic model installation: the app checks that your iPhone has enough memory and storage, shows the download size once, and installs after you agree. The download waits for Wi-Fi unless you allow mobile data, resumes after interruptions and is verified before use.
- Local Intelligence in Settings: status, model version, storage used, a test, repair, reinstall, update and remove.
- Your memory notes that are relevant to a question are used to answer it, and only on the iPhone.
- A new onboarding step, Give me a brain, and download progress on Home.

### Improvements

- Steps in onboarding, account creation, sign-in and Home now move with a short animation. Reduce Motion turns the movement into a fade.
- Chat shows a Stop button while answering and explains why when the model is not ready.
- A temporary app icon in light, dark and tinted styles.

### Bug Fixes

- A failed answer no longer leaves the chat stuck on replying.

### Security Updates

- Wrong passwords are limited: five tries, then a wait that doubles up to 15 minutes. This also applies when confirming account deletion.
- With Face ID on, the app locks again after you have been away for a minute.
- A privacy shield hides the app's content in the app switcher.
- The model download uses encrypted connections only, sends no cookies or identity, and every file is checked against a fingerprint built into the app.

### Compatibility Changes

- Chat no longer uses the Locally AI app. The Shortcuts hand-off and the ainanban link are removed.
- Onboarding has seven steps instead of six, so a half-finished onboarding from 0.1.0 resumes at a different step.
- The model is stored outside your account data, so signing out or deleting the account does not download it again.

### Known Limitations

- The on-device model has not been verified on a physical iPhone yet.
- There is no cloud account, and the assistant cannot take actions for you yet.

### Engineering notes

- `MLXInferenceEngine` runs `mlx-community/gemma-3-1b-it-qat-4bit` through MLX Swift LM behind the `InferenceEngine` protocol; one loaded model is reused, the GPU buffer cache is bounded, and the model is unloaded on a memory warning.
- `ModelDownloader` fetches a pinned Hugging Face commit with HTTP Range resume, retries transient failures and verifies SHA-256 per file; `ModelStorage` keeps files in `Application Support/AiNanBanDevice`, excluded from backups.
- `ToolRegistry` validates `<tool_call>` JSON from model output; nothing executes.
- 79 unit tests at this version. Removed `LocallyAIDriver`, `ModelDriver` and the `ainanban://` URL scheme.

## 0.1.0 (build 1), 2026-11-27

**First version.** A personal account, guided setup and a personalised Home screen.

### New Features

- A local account with a password and Face ID unlock, sign-out and account deletion.
- Guided setup: assistant name, language, voice and style; about you; Contacts, Calendar and Reminders connections; when and how the assistant should handle requests; finish.
- A personalised Home screen with a greeting, the orb, a secretary status switch and a daily briefing from your real appointments and reminders.
- Settings for every setup choice, and personal memory you can add, edit and delete.
- Text chat through the Locally AI app.

### Known Limitations

- The assistant cannot take actions for you yet.

### Engineering notes

- Password stored as PBKDF2-HMAC-SHA256 with a per-account salt in the Keychain; resumable onboarding persisted as JSON under `Application Support/AiNanBan`.
- Chat used a Shortcuts x-callback hand-off to Locally AI (removed in 0.2.0).
