<div align="center">

# AiNanBan

**A private AI secretary for your iPhone. It learns who you are, keeps what it knows on your phone, and thinks with a language model that runs on the device.**

![Platform](https://img.shields.io/badge/platform-iOS%2018%2B-blue)
![Swift](https://img.shields.io/badge/Swift-6-orange)
![Version](https://img.shields.io/badge/version-0.2.0-informational)
![Status](https://img.shields.io/badge/status-pre--release-yellow)

<img src="docs/images/welcome.png" alt="Welcome screen" width="190"> <img src="docs/images/onboarding.png" alt="Onboarding: Let's make me yours" width="190"> <img src="docs/images/local-model.png" alt="Installing the on-device model" width="190"> <img src="docs/images/home.png" alt="Home screen" width="190">

</div>

> [!NOTE]
> AiNanBan is **pre-release (0.2.0)**. The on-device model code is written and unit-tested, but real inference has not yet been run on a phone. See [Project status](#project-status) for exactly what works.

## Contents

- [Overview](#overview)
- [Features](#features)
- [Project status](#project-status)
- [How it works](#how-it-works)
- [Privacy and security](#privacy-and-security)
- [Requirements](#requirements)
- [Getting started](#getting-started)
- [Project structure](#project-structure)
- [Testing](#testing)
- [Documentation](#documentation)
- [Roadmap](#roadmap)
- [Versioning](#versioning)
- [Contributing](#contributing)
- [License](#license)
- [Support](#support)
- [Acknowledgments](#acknowledgments)

## Overview

AiNanBan is a native iPhone app that acts as a personal secretary. It gets to know its owner through a short conversational setup, remembers what they choose to tell it, briefs them on their day from their calendar and reminders, and talks with them using a language model stored inside the app, so conversations never need a cloud service to be understood.

It is built for people who want an assistant that handles their time and communications without handing their personal information to someone else's servers. Every connection to the outside world is optional, explicit, and reversible.

## Features

**Built** (what has actually run on a device is in [Project status](#project-status))

- **Personal setup.** A conversational, resumable onboarding: name your assistant, choose its language, voice and style, tell it about yourself, and decide when it may step in, interrupt you, and share what.
- **Local memory.** What the assistant knows about you is stored on the phone, organised by category, and can be reviewed, edited and deleted at any time. Only the notes relevant to a message are used when it answers.
- **Daily briefing.** Today's real appointments and reminders on Home, from Apple Calendar and Reminders (read only).
- **Apple connections.** Contacts, Calendar and Reminders, each with its own iOS permission prompt and a Disconnect control.
- **On-device model installer.** The app checks your phone, tells you the download size before it starts, waits for Wi-Fi, resumes if interrupted, and verifies every file before use. Repair, reinstall and remove tools live in Settings → Local Intelligence.
- **Chat with streaming and Stop.** Once the model is installed, answers appear as they are written, can be stopped at any moment, and keep their context.
- **Account protection.** Salted password hashing, Face ID, attempt limiting, automatic re-lock, and a privacy shield in the app switcher.
- **A calm interface.** A warm, minimal design with an animated companion orb, light and dark appearance, Dynamic Type, and Reduce Motion support.

**Planned** (see the [roadmap](#roadmap)): voice conversation, a permission engine and Activity Center, scheduling and email, Google and Microsoft connectors, commitment tracking, telephone screening, and cloud-backed accounts with Sign in with Apple, Google and Microsoft.

## Project status

| Area | State |
| --- | --- |
| Accounts, Face ID, onboarding, Home, Settings, memory | Working |
| Contacts, Calendar, Reminders (read only) and the daily briefing | Working |
| Model install flow: device check, Wi-Fi gate, resumable verified download, repair | Working in unit tests and the simulator; real download not yet run |
| On-device inference with MLX | Written and covered by tests with a fake engine. **Not yet run on a device** |
| Voice conversation, permission engine, Activity Center, connectors beyond Apple, cloud accounts, telephony, support | Not built |

Calls cannot be answered or screened by a third-party iOS app. Telephone screening, when built, will work through call forwarding to a provider-hosted number and needs explicit approval before any number is bought or forwarding is turned on.

The in-app list is under Settings → What works today. A full breakdown is in [docs/roadmap.md](docs/roadmap.md).

## How it works

```
                    ┌────────────────────────── iPhone ──────────────────────────┐
  You ── text ────▶ │  ChatStore ──▶ IntelligenceStore ──▶ MLXInferenceEngine    │
                    │      │              (install, verify,      (Gemma 3 1B,    │
                    │      │               load, test)            on-device)     │
                    │      ▼                                                      │
                    │  KnowledgeRetriever ◀── MemoryStore (your notes, local)     │
                    │  ToolRegistry: validates what the model proposes            │
                    │  Calendar · Reminders · Contacts (iOS permissions)          │
                    └─────────────────────────────────────────────────────────────┘
                         one-time model download only, from huggingface.co
```

- **Local-first.** Personal memory, conversations and the model live on the phone. The only outbound connection today is the one-time model download, shown to you before it starts.
- **One store per concern.** Each part of the app (auth, profile, memory, connectors, intelligence) owns its own data; views read them from the SwiftUI environment and a single composition root, `AppServices`, creates them.
- **The model proposes, native code decides.** The model understands and drafts. Anything it asks to do passes through validation, and, once built, a permission engine that can allow, require your approval, or deny.
- **Swappable engine.** Everything above `InferenceEngine` is independent of the model and framework, so a new model is a catalog entry.

## Privacy and security

- Personal data stays on the device. There is no AiNanBan server today.
- The model is downloaded from a pinned commit over HTTPS and every file is checked against a SHA-256 fingerprint built into the app before it is used.
- Passwords are stored only as salted PBKDF2 hashes in the Keychain. Five wrong attempts lock sign-in for 30 seconds, doubling up to 15 minutes. With Face ID on, the app locks again after 60 seconds away, and a privacy shield hides your content in the app switcher.
- Nothing you say to the assistant is sent to the cloud for thinking, and there is no silent cloud fallback.
- Prompts and replies are never written to logs. There are no API keys or secrets in the source.

The full list of controls, how each is tested, and what is not covered yet is in [docs/security.md](docs/security.md). To report a vulnerability, email the address under [Support](#support) rather than opening a public issue.

## Requirements

| | |
| --- | --- |
| Mac | Apple silicon, with an Xcode that provides Swift 6.2 or later (developed with Xcode 27.2) |
| Toolchain | The **Metal Toolchain** component (MLX compiles GPU shaders) |
| Phone | iPhone running **iOS 18** or later, about 1 GB of free storage, and about 3 GB of RAM for the model (an estimate, not yet measured) |
| Network | Wi-Fi for the 767 MB model download |
| Apple | A development team for signing; MLX needs a GPU, so real inference runs on a physical iPhone, not the simulator |

Swift packages (resolved automatically and pinned in `Package.resolved`):
[mlx-swift](https://github.com/ml-explore/mlx-swift) 0.33,
[mlx-swift-lm](https://github.com/ml-explore/mlx-swift-lm) 3.33 and
[swift-transformers](https://github.com/huggingface/swift-transformers) 1.4.

## Getting started

1. **Clone the repository.**

   ```bash
   git clone https://github.com/Mario-AiForPurePublicUse/AiNanban.git
   cd AiNanban
   ```

2. **Install the Metal Toolchain** (once per Mac). Run this on an ordinary Wi-Fi network: macOS will not fetch it over a metered or Low Data Mode connection.

   ```bash
   xcodebuild -downloadComponent metaltoolchain
   ```

3. **Open the project and let Xcode fetch the Swift packages.**

   ```bash
   open AiNanBan.xcodeproj
   ```

4. **Choose a development team** under *Signing & Capabilities*. The bundle identifier `com.ainanban.AiNanBan` is a placeholder: change it to one you own.

5. **Run on an iPhone.** Select your device and press Run. On first launch, create an account and follow the setup; the "Give me a brain" step downloads the model.

6. **Check that the model works.** Settings → Local Intelligence should reach *Ready* and show the time to first words and speed. [docs/local-intelligence.md](docs/local-intelligence.md) has a full first-run checklist for a physical iPhone, including offline, interruption and memory checks.

To try the interface without a model, run on an iOS Simulator. Everything except real inference works there.

## Project structure

```
AiNanBan/
├── AiNanBan/
│   ├── AiNanBanApp.swift, AppRoot.swift, AppServices.swift   App entry, screen routing, composition root
│   ├── Core/            PersistedValue (one value ↔ one JSON file), KeychainStore
│   ├── Auth/            Account, session, Face ID, attempt limiting, privacy shield
│   ├── Profile/ Assistant/ Memory/ Secretary/ Onboarding/    One store and its screens per concern
│   ├── Connectors/      Contacts, Calendar, Reminders and the daily briefing
│   ├── Intelligence/    Model catalog, installer, MLX engine, retrieval, prompts, tool validation
│   ├── Model/           ChatStore: streaming conversation with stop
│   ├── Home/ Settings/ Theme/                                 Screens, shared UI, motion
│   └── Assets.xcassets  App icon (temporary)
├── AiNanBanTests/       Unit tests
├── docs/                Detailed documentation and screenshots
├── CHANGELOG.md
└── README.md
```

## Testing

The unit tests run on the simulator with a fake engine and a stubbed network, so they need no GPU, model or internet:

```bash
xcodebuild test \
  -project AiNanBan.xcodeproj \
  -scheme AiNanBan \
  -destination 'platform=iOS Simulator,name=iPhone 17'
```

They cover the model catalog and device selection, resumable downloads and retries, hash verification, HTTPS-only redirects, the install state machine and restart recovery, streaming chat and stopping mid-answer, memory retrieval, prompt shaping, tool-request validation, password attempt limiting and re-lock rules.

Not covered by automated tests: real model inference, latency and battery on a device, and the sign-in screens. Manual simulator checks are listed in [docs/onboarding.md](docs/onboarding.md).

## Documentation

| Document | Contents |
| --- | --- |
| [CHANGELOG.md](CHANGELOG.md) | Every release: added, changed, removed, fixed, known limits |
| [docs/onboarding.md](docs/onboarding.md) | Setup flow, accounts, where data lives, simulator testing |
| [docs/local-intelligence.md](docs/local-intelligence.md) | The model, installation, inference, licence notes, device test plan |
| [docs/security.md](docs/security.md) | Security controls by stage, tests, and what is not covered |
| [docs/roadmap.md](docs/roadmap.md) | Status by phase, blockers, and decisions still open |

## Roadmap

Near term, in order: run and measure real inference on a physical iPhone; build the permission engine and Activity Center; create events and reminders for the owner; commitment tracking; Google and Microsoft connectors; customer support submissions; cloud-backed accounts with Sign in with Apple, Google and Microsoft; voice conversation; telephone screening. Details, blockers and the decisions each phase needs are in [docs/roadmap.md](docs/roadmap.md).

## Versioning

AiNanBan follows [Semantic Versioning](https://semver.org). While the major version is 0, a minor release adds or changes features and a patch release fixes defects. The version is `MARKETING_VERSION` in the Xcode project, and every release has an entry in [CHANGELOG.md](CHANGELOG.md) and a Git tag (`v0.2.0`).

## Contributing

This is a commercial project under active development. Please open an issue to discuss a change before sending a pull request. Changes are expected to build with Swift 6 strict concurrency, include unit tests for new logic, keep personal data on the device by default, and add a line to the changelog.

## License

Proprietary. All rights reserved. No licence is granted to use, copy, modify or distribute this code without written permission from the owner.

## Support

Questions, bug reports and security reports: [support@aiforpurepublicuse.ai](mailto:support@aiforpurepublicuse.ai). Please include the app version (Settings → What works today) and what you were doing. Do not send personal information you would not want read.

## Acknowledgments

- [MLX Swift](https://github.com/ml-explore/mlx-swift) and [MLX Swift LM](https://github.com/ml-explore/mlx-swift-lm) by Apple's ML Explore team, MIT licensed.
- [swift-transformers](https://github.com/huggingface/swift-transformers) by Hugging Face, Apache 2.0 licensed.
- [Gemma 3](https://ai.google.dev/gemma) by Google, used under the [Gemma Terms of Use](https://ai.google.dev/gemma/terms) and [Prohibited Use Policy](https://ai.google.dev/gemma/prohibited_use_policy), in the MLX conversion published by [mlx-community](https://huggingface.co/mlx-community/gemma-3-1b-it-qat-4bit).
