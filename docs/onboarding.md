# Onboarding, accounts and personalization

How a person gets from a fresh install to a personalised Home screen, where their data lives, and what is and is not built.

## Flow

```
launch
 ├─ no session ........ Welcome → Create account (2 pages)  or  Sign in
 ├─ session + Face ID .. Lock screen (Face ID, device passcode fallback)
 └─ session active
      ├─ setup unfinished → Onboarding (resumes at the saved step)
      └─ setup finished ... Tabs: Home · Calls · Schedule · Memory · Settings
```

`AppRoot` picks the screen from `AuthStore.phase` (`signedOut`, `locked`, `active`) and `OnboardingStore.isComplete`. With Face ID on, the app locks again after 60 seconds in the background, and a privacy shield covers it whenever it is not the active scene.

Onboarding steps after the account exists, each skippable except the last:

| Step | Content | Saved to |
| --- | --- | --- |
| 1. Assistant | name, what to call you, language, voice, communication style | `assistant.json` |
| 2. About you | occupation, organization, background, working hours, availability, important people, preferences | `memory.json` (+ working hours in `secretary.json`) |
| 3. Connectors | Contacts, Calendar, Reminders (others labelled unavailable) | `connectors.json` |
| 4. Timing | when to handle requests, when to interrupt, when to offer an appointment instead, priority contacts | `secretary.json` |
| 5. Boundaries | what may be shared, which actions need approval | `secretary.json` |
| 6. Give me a brain | agree to the model download (size, source, integrity shown first), then it installs in the background | `AiNanBanDevice/intelligence.json` and `Models/` (device-level, not customer data) |
| 7. Finish | summary and Face ID | Keychain |

Skipped steps are listed on Home under "Finish setting up". Each opens the same panel in a sheet; Done clears it. Every panel is also reachable from Settings. The install continues after the step: Home shows its progress, and Settings → Local Intelligence has the controls.

Between steps only the content moves: the old step slides out and fades, then the orb, title, subtitle and content rise in one after another, while the progress bar and buttons stay put. All timings are in `Theme/Motion.swift`; Reduce Motion turns the movement into a cross-fade.

## Modules

| Folder | Responsibility |
| --- | --- |
| `Core/` | `PersistedValue` (one Codable value ↔ one JSON file; an unreadable file is set aside, never overwritten), `KeychainStore`, `Unblocked` (runs a blocking system call off the main thread with a deadline), customer and device storage locations |
| `Auth/` | `AuthStore` (account, session, Face ID, re-lock), `AttemptLimiter`, `PasswordHasher`, `BiometricGate`, `PrivacyShield`, welcome / create / sign-in / lock views |
| `Profile/` | `UserProfile`: name, email, phone |
| `Assistant/` | `AssistantPreferences`, languages, system voices, voice preview, `AssistantPanel` |
| `Memory/` | `MemoryStore` (entries by category), `AboutYouPanel`, Memory tab |
| `Connectors/` | `ConnectorInfo` catalog, `SystemConnector` protocol, `ConnectorStore`, EventKit / Contacts connectors, `DigestStore`, `ConnectorsPanel` |
| `Secretary/` | `SecretaryPreferences`, timing and boundaries panels, priority contacts |
| `Intelligence/` | Model catalog and selector, resumable downloader and storage, `IntelligenceStore` (install state machine), `MLXInferenceEngine`, memory retrieval, prompts, tool-request validation, install and Local Intelligence views |
| `Model/` | `ChatStore`: streaming conversation with stop, on `IntelligenceStore` |
| `Onboarding/` | `OnboardingStore` (progress), `OnboardingFlow` |
| `Settings/` | Settings list, My profile, Security, Privacy and data, Notifications, Legal and licences, delete account, preferences and data export |
| `About/` | Settings → About AiNanBan: installed version, the on-device model's state, the bundled release history (`ReleaseHistory`), the one-time What's New sheet (`WhatsNewStore`), and "What works today" |
| `Support/` | Help and support: categories, references, the mail hand-off, request history |
| `Home/`, `Theme/` | Home screen cards, orb, shared UI kit (`SetupCard`, `OptionRow`, buttons), motion |
| `AppServices.swift` | Composition root; creates every store once, owns sign-out and erase |

Views read stores from the SwiftUI environment. Each store owns one concern; none reaches into another's storage.

## Data and security

Controls and their tests are listed in [security.md](security.md). In short:

- **Customer data stays on the device.** There is no backend and no account on a server. The only outbound connection is the one-time model download from `huggingface.co`, disclosed before it starts. Conversations are not stored; they live in memory and are cleared on sign-out.
- **Files.** Customer JSON under `Application Support/AiNanBan/`, written with complete file protection. If a file cannot be decoded or written the store records `loadError` / `saveError` and logs it.
- **Device files.** The model and its install state are under `Application Support/AiNanBanDevice/`, outside customer data, excluded from backups. Deleting an account or signing in as someone else does not remove or re-download them; Settings → Local Intelligence → Remove does.
- **Keychain** (service `com.ainanban.AiNanBan`, accessible only while unlocked, never migrated to another device):
  - `account`: normalized email, 16-byte salt, PBKDF2-HMAC-SHA256 hash (600,000 iterations)
  - `session`: random 32-byte token, 30-day expiry
  - `faceID`: present when the owner turned Face ID on
  - `attempts`: count of wrong passwords and the end of any lock
- **Passwords** are never stored. Verification hashes off the main thread and compares in constant time. Minimum length is 8. Five wrong passwords lock entry for 30 seconds, doubling to 15 minutes.
- **Face ID** gates cold launches and returns after the delay chosen in Settings → Security (default 60 seconds). Turning it on asks for one authentication. The lock screen has Sign out so no one is stuck behind it.
- **Sign out** removes the session and clears the in-memory chat. Profile, preferences and memory stay for the next sign-in.
- **Change password** checks the current one first and counts towards the same attempt limit.
- **Delete account** requires the password, then erases the Keychain items, every customer JSON file and the in-memory state. "Forgot your password?" on the sign-in screen offers the same erase, because there is no recovery.
- **One account per device.** Creating a second one means erasing the first (the Welcome screen asks).

No personal data is hardcoded. Names on Home come from the profile and the "What should I call you?" preference.

## Works today vs not built

| Works | Not built |
| --- | --- |
| Local account, sign-in, sign-out, delete, change password, attempt limiting | Cloud account; Sign in with Apple, Google, Microsoft |
| Face ID unlock on launch and after a delay you choose; privacy shield you can switch off | Call answering or handling (iOS does not allow third-party apps to intercept calls) |
| Assistant name, language, system voice with spoken preview, style | Voice conversation; tapping the orb opens the text chat |
| My profile: photo, names, work (saved to memory), language, time zone, working hours | Applying secretary preferences and authority modes: saved, nothing enforces them yet |
| Personal memory: add, edit, delete, delete all, export; relevant notes used in answers | Scheduling appointments for the owner; email and other services |
| Contacts, Calendar, Reminders connections with real iOS permission prompts | Google, Microsoft and Files connectors (listed as unavailable with the reason) |
| Home briefing from today's real appointments and reminders | Recent activity (nothing records activity, so Home shows an empty state) |
| Daily briefing reminder notification; help and support by email; legal and licences | Real inference: written and compiled, not yet run on a device (see [local-intelligence.md](local-intelligence.md)) |
| Model install flow, repair, reinstall, remove; chat with stop (verified with a fake engine) | A support server (requests go by the owner's Mail app) |
| About AiNanBan: version and build from the app bundle, model status, offline version history, What's New after an update | Privacy policy and terms of use (the screens say "Not published yet") |
| Persistent, resumable onboarding | Changing the sign-in email |

Disconnect stops the app from using a connector. iOS cannot revoke a permission from inside an app, so a denied or previously granted permission is changed in iOS Settings (the card shows an "Open iOS Settings" button when access is denied).

## Adding a connector

1. Add a case to `ConnectorID` and an entry to `ConnectorCatalog.all`.
2. For an iOS-permission connector, implement `SystemConnector` (`access()`, `requestAccess()`) and register it in `ConnectorStore.init`.
3. Anything without a registered service is shown as Unavailable with the reason from its catalog entry.

## Testing

Unit tests (152 Swift tests) run on the simulator with a fake engine and a stub URL protocol, so no GPU, model or network is needed. The release scripts and the telephone reference logic have Python tests (72). Everything is listed in [testing.md](testing.md).


```bash
xcodebuild test -project AiNanBan.xcodeproj -scheme AiNanBan -destination 'platform=iOS Simulator,name=iPhone 17'
```

### In the simulator

Reset to a true first launch:

```bash
U=<simulator UDID>
xcrun simctl uninstall $U com.ainanban.AiNanBan
xcrun simctl keychain $U reset
```

Face ID (the simulator must be enrolled once):

```bash
xcrun simctl spawn $U notifyutil -s com.apple.BiometricKit.enrollmentChanged 1
xcrun simctl spawn $U notifyutil -p com.apple.BiometricKit.enrollmentChanged
xcrun simctl spawn $U notifyutil -p com.apple.BiometricKit_Sim.pearl.match      # matching face
xcrun simctl spawn $U notifyutil -p com.apple.BiometricKit_Sim.pearl.nomatch    # non-matching face
```

Permissions, appearance and text size:

```bash
xcrun simctl privacy $U revoke contacts com.ainanban.AiNanBan    # also: grant / reset; calendar, reminders
xcrun simctl ui $U appearance dark
xcrun simctl ui $U content_size accessibility-extra-large
```

`simctl privacy` terminates the app, so a Face ID unlock follows the relaunch.

Motion can be inspected by recording the simulator (`xcrun simctl io $U recordVideo clip.mov`, stop with Ctrl-C) and stepping through frames.

### Checked

- iPhone 17 simulator (iOS 27.2), 0.1.0: first launch and validation messages; account creation; all onboarding steps including skip and back; real Contacts permission prompts; Face ID on, cold-launch lock and unlock; force-quit mid-onboarding resumes at the saved step; relaunch restores profile, assistant, memory, connections and skipped steps; renaming the assistant updates Home; memory swipe-to-delete; sign-out, wrong password, sign-in; "Finish setting up" sheet; access-denied connector state; delete account leaving no files; dark mode; accessibility text size.
- iPhone 17 simulator, 0.2.0: step transitions recorded and inspected frame by frame (old step clears before the new one arrives, progress fills, buttons stay still); onboarding resumes at the saved step after a relaunch; the privacy shield shows only the orb in the app switcher; seven-segment progress bar.

- iPhone 17 simulator (iOS 27.2), 0.4.0: Settings → About AiNanBan (version and build from the bundle, model status, history with the installed release open and the rest closed, expanding a release, Collapse all with its disabled state); the What's New sheet appearing once for an existing customer with no recorded version and not returning after Done and a cold relaunch; dark mode; the largest accessibility text size. A What's New sheet that rendered blank (it was built before its content existed) was found and fixed in this pass.

### Not exercised

- The install step's real download and the real model (see [local-intelligence.md](local-intelligence.md)).
- The re-lock after 60 s with Face ID on (the rule is unit-tested; the live flow was not run).
- The attempt lockout in the UI (unit-tested through `AuthStore`).
- The briefing with real events and reminders: the simulator's calendar was empty.
- The priority-contacts picker (`CNContactPickerViewController`) and spoken voice preview.
- Any physical device.
- Animation smoothness: the development Mac was heavily loaded during recording, so judge frame rate on a phone.

## Open items

- The app icon is temporary: an orb that matches the Home screen, in light, dark and tinted variants (`AiNanBan/Assets.xcassets/AppIcon.appiconset`, three 1024×1024 PNGs without an alpha channel). It contains no text, so renaming the app does not affect it.
- Bundle identifier `com.ainanban.AiNanBan` is a placeholder.
- Display names for the language list are in English; the assistant's spoken greeting is localised.
- Account creation took about 20 seconds in the simulator on a heavily loaded Mac; hashing itself takes 0.1 s natively. Re-check on a phone.
