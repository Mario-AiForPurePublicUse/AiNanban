# AiNanBan

An iPhone personal secretary. It learns about its owner, keeps their preferences and memory on the device, briefs them on their day, and thinks and talks with a language model that runs inside the app. Native SwiftUI, no backend yet.

Version history: [CHANGELOG.md](CHANGELOG.md). Current status and what is blocked: [docs/roadmap.md](docs/roadmap.md).

## Status

| Works | Prototype or unverified | Not built |
| --- | --- | --- |
| Local account, Face ID, sign-out, delete | On-device model (MLX): code and tests written; real inference not yet run (needs the Metal Toolchain, see below) | Permission engine and Activity Center |
| Conversational onboarding with animated steps, resumable | Voice: the orb opens a text chat only | Applying secretary preferences |
| Model install: size and device check, Wi-Fi gate, resumable download, SHA-256 verification | | Google, Microsoft and Files connectors |
| Settings → Local Intelligence: status, version, storage, repair, reinstall, remove | | Email, scheduling, commitments, briefing beyond Calendar and Reminders |
| Personal memory you can review, edit, delete; relevant notes go into each prompt | | Cloud account, Sign in with Apple / Google / Microsoft |
| Contacts, Calendar, Reminders connections; Home briefing | | Telephone screening, support submissions |
| Password attempt limiting, re-lock after 60 s away, privacy shield in the app switcher | | |

Settings → "What works today" shows the same split inside the app.

## Stack

- SwiftUI, Swift 6, iOS 18+, iPhone only
- [MLX Swift](https://github.com/ml-explore/mlx-swift) 0.33 and [MLX Swift LM](https://github.com/ml-explore/mlx-swift-lm) 3.33 for on-device inference, [swift-transformers](https://github.com/huggingface/swift-transformers) 1.4 for the tokenizer. Versions are pinned in `AiNanBan.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`.
- Model: `mlx-community/gemma-3-1b-it-qat-4bit` at a pinned commit, about 767 MB. Details and licence: [docs/local-intelligence.md](docs/local-intelligence.md).
- Xcode project with file-system-synchronized groups: new files under `AiNanBan/` and `AiNanBanTests/` join their targets automatically.

## Layout

| Path | Role |
| --- | --- |
| `AiNanBan/AiNanBanApp.swift`, `AppRoot.swift`, `AppServices.swift` | Entry point, screen routing and privacy shield, composition root |
| `AiNanBan/Core`, `Auth`, `Profile`, `Assistant`, `Memory`, `Connectors`, `Secretary`, `Onboarding` | One folder per concern, each with its own store |
| `AiNanBan/Intelligence` | Model catalog, installer, inference engine, prompt building, memory retrieval, tool-request validation |
| `AiNanBan/Model` | `ChatStore`: streaming conversation, stop, context |
| `AiNanBan/Home`, `Settings`, `MainTabView.swift`, `Theme` | Screens, shared UI, motion (`Theme/Motion.swift`) |
| `AiNanBanTests` | 79 unit tests |
| `docs` | Onboarding, local intelligence, security, roadmap |

## Run

1. Install the Metal Toolchain once. MLX compiles GPU shaders and Xcode will not build it without this:

   ```bash
   xcodebuild -downloadComponent metaltoolchain
   ```

   macOS will not fetch it over a network flagged as metered or Low Data Mode; use an ordinary Wi-Fi network.
2. Open `AiNanBan.xcodeproj`, pick a development team under Signing & Capabilities, and run on an iPhone. MLX needs a GPU: test inference on a physical iPhone, not the simulator.
3. Unit tests (they use a fake engine, so no GPU or model is needed):

   ```bash
   xcodebuild test -project AiNanBan.xcodeproj -scheme AiNanBan -destination 'platform=iOS Simulator,name=iPhone 17'
   ```

Simulator Face ID and permission commands are in [docs/onboarding.md](docs/onboarding.md). The bundle identifier is `com.ainanban.AiNanBan`; change it to one you own before shipping.
