# AiNanBan

An iPhone personal secretary. It learns about its owner, keeps their preferences and memory on the device, briefs them on their day, and talks to a local model through the Locally AI app. It is a native SwiftUI app with no third-party dependencies and no backend.

Detail on accounts, onboarding, data and testing: [docs/onboarding.md](docs/onboarding.md).

## Status

| Works | Not built yet |
| --- | --- |
| Local account, Face ID unlock, sign-out, delete | Handling calls (not possible with iOS call APIs) |
| Conversational onboarding, resumable | Voice conversation (the orb opens a text chat) |
| Assistant name, language, voice, style | Applying secretary preferences |
| Personal memory you can review, edit and delete | Scheduling, email, other services |
| Contacts / Calendar / Reminders connections | Recent activity |
| Home briefing from today's appointments and reminders | |
| Text chat through the Locally AI shortcut | |

Settings → "What works today" shows the same list inside the app.

## Stack

- SwiftUI, Swift 6, iOS 18+, iPhone only
- Xcode project with a file-system-synchronized group: new files under `AiNanBan/` join the target automatically

## Layout

| Path | Role |
| --- | --- |
| `AiNanBan/AiNanBanApp.swift`, `AppRoot.swift`, `AppServices.swift` | Entry point, screen routing, composition root |
| `AiNanBan/Core`, `Auth`, `Profile`, `Assistant`, `Memory`, `Connectors`, `Secretary`, `Onboarding` | One folder per concern, each with its own store |
| `AiNanBan/Home`, `Settings`, `MainTabView.swift`, `Theme` | Screens and shared UI |
| `AiNanBan/Model` | Chat path: `ChatStore` → `ModelDriver` → `LocallyAIDriver` |
| `Info.plist` | `ainanban://` callback scheme and the permission usage strings |

## Locally AI hand-off

Locally AI has no documented API, so the app drives it through a shortcut. Create a shortcut named `AiNanBan Ask` that takes Text input, passes it to Locally AI's Shortcuts action, and outputs the answer text. The app opens it with `shortcuts://x-callback-url/run-shortcut`, with the prompt as input, and receives the output as `result` on `ainanban://success`. Failures arrive on `ainanban://error` (`errorMessage`) and `ainanban://cancel`, and are shown in the chat as-is.

## Run

Open `AiNanBan.xcodeproj` in Xcode, pick a development team under Signing & Capabilities, and run on an iPhone or an iOS Simulator. Simulator Face ID and permission commands are in [docs/onboarding.md](docs/onboarding.md).

The bundle identifier is `com.ainanban.AiNanBan`; change it to one you own before shipping.
