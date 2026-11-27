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

`AppRoot` picks the screen from `AuthStore.phase` (`signedOut`, `locked`, `active`) and `OnboardingStore.isComplete`.

Onboarding steps after the account exists, each skippable except the last:

| Step | Content | Saved to |
| --- | --- | --- |
| 1. Assistant | name, what to call you, language, voice, communication style | `assistant.json` |
| 2. About you | occupation, organization, background, working hours, availability, important people, preferences | `memory.json` (+ working hours in `secretary.json`) |
| 3. Connectors | Contacts, Calendar, Reminders (others labelled unavailable) | `connectors.json` |
| 4. Timing | when to handle requests, when to interrupt, when to offer an appointment instead, priority contacts | `secretary.json` |
| 5. Boundaries | what may be shared, which actions need approval | `secretary.json` |
| 6. Finish | summary and Face ID | Keychain |

Skipped steps are listed on Home under "Finish setting up". Each opens the same panel in a sheet; Done clears it. Every panel is also reachable from Settings.

## Modules

| Folder | Responsibility |
| --- | --- |
| `Core/` | `PersistedValue` (one Codable value ↔ one JSON file), `KeychainStore` |
| `Auth/` | `AuthStore` (account, session, Face ID), `PasswordHasher`, `BiometricGate`, welcome / create / sign-in / lock views |
| `Profile/` | `UserProfile`: name, email, phone |
| `Assistant/` | `AssistantPreferences`, languages, system voices, voice preview, `AssistantPanel` |
| `Memory/` | `MemoryStore` (entries by category), `AboutYouPanel`, Memory tab |
| `Connectors/` | `ConnectorInfo` catalog, `SystemConnector` protocol, `ConnectorStore`, EventKit / Contacts connectors, `DigestStore`, `ConnectorsPanel` |
| `Secretary/` | `SecretaryPreferences`, timing and boundaries panels, priority contacts |
| `Onboarding/` | `OnboardingStore` (progress), `OnboardingFlow` |
| `Settings/` | Settings list, account screen, delete account, "What works today" |
| `Home/`, `Theme/` | Home screen cards, orb, shared UI kit (`SetupCard`, `OptionRow`, buttons) |
| `Model/` | Unchanged chat path: `ChatStore` → `ModelDriver` → `LocallyAIDriver` |
| `AppServices.swift` | Composition root; creates every store once, owns sign-out and erase |

Views read stores from the SwiftUI environment. Each store owns one concern; none reaches into another's storage.

## Data and security

- **Local only.** There is no backend and no account on a server. Nothing leaves the device except the existing Locally AI Shortcuts hand-off.
- **Files.** JSON under `Application Support/AiNanBan/`, written with complete file protection. If a file cannot be decoded or written the store records `loadError` / `saveError` and logs it.
- **Keychain** (service `com.ainanban.AiNanBan`, accessible only while unlocked, never migrated to another device):
  - `account`: normalized email, 16-byte salt, PBKDF2-HMAC-SHA256 hash (600,000 iterations)
  - `session`: random 32-byte token, 30-day expiry
  - `faceID`: present when the owner turned Face ID on
- **Passwords** are never stored. Verification hashes off the main thread and compares in constant time. Minimum length is 8.
- **Face ID** gates cold launches only. Turning it on asks for one authentication. The lock screen has Sign out so no one is stuck behind it.
- **Sign out** removes the session and clears the in-memory chat. Profile, preferences and memory stay for the next sign-in.
- **Delete account** requires the password, then erases the Keychain items, every JSON file and the in-memory state. "Forgot your password?" on the sign-in screen offers the same erase, because there is no recovery.
- **One account per device.** Creating a second one means erasing the first (the Welcome screen asks).

No personal data is hardcoded. Names on Home come from the profile and the "What should I call you?" preference.

## Works today vs not built

| Works | Not built |
| --- | --- |
| Local account, sign-in, sign-out, delete | Call answering or handling (iOS does not allow third-party apps to intercept calls) |
| Face ID unlock on launch | Voice conversation; tapping the orb opens the text chat |
| Assistant name, language, system voice with spoken preview, style | Applying secretary preferences: they are saved, nothing enforces them yet |
| Personal memory: add, edit, delete, delete all | Scheduling appointments for the owner |
| Contacts, Calendar, Reminders connections with real iOS permission prompts | Email and other external services (shown as Unavailable with the reason) |
| Home briefing from today's real appointments and reminders | Recent activity (nothing records activity, so Home shows an empty state) |
| Persistent, resumable onboarding | Changing the sign-in email |

Disconnect stops the app from using a connector. iOS cannot revoke a permission from inside an app, so a denied or previously granted permission is changed in iOS Settings (the card shows an "Open iOS Settings" button when access is denied).

## Adding a connector

1. Add a case to `ConnectorID` and an entry to `ConnectorCatalog.all`.
2. For an iOS-permission connector, implement `SystemConnector` (`access()`, `requestAccess()`) and register it in `ConnectorStore.init`.
3. Anything without a registered service is shown as Unavailable with the reason from its catalog entry.

## Testing in the simulator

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

### Checked in the iPhone 17 simulator (iOS 27.2)

First launch and validation messages; account creation; all six onboarding steps including skip and back; real Contacts permission prompts (including the limited/full sheet); Face ID on, cold-launch lock and unlock; force-quit mid-onboarding resumes at the saved step; relaunch restores profile, assistant, memory, connections and skipped steps; renaming the assistant in Settings updates Home; memory swipe-to-delete; sign-out, wrong password, sign-in; "Finish setting up" sheet; access-denied connector state; delete account (wrong password, then correct) leaving no files; dark mode; accessibility text size.

### Not exercised

- The briefing with real events and reminders: the simulator's calendar was empty, so only the zero state was seen.
- The priority-contacts picker (`CNContactPickerViewController`).
- Spoken voice preview (audio output).
- A physical device, and the `AiNanBan Ask` shortcut hand-off to Locally AI.

## Open items

- The app has no icon yet (the simulator shows the placeholder grid).
- Bundle identifier `com.ainanban.AiNanBan` is a placeholder.
- Display names for the language list are in English; the assistant's spoken greeting is localised.
