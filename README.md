<div align="center">

# AiNanBan

**A private AI secretary for your iPhone. It learns who you are, keeps what it knows on your phone, and thinks with a language model that runs on the device.**

![Platform](https://img.shields.io/badge/platform-iOS%2018%2B-blue)
![Swift](https://img.shields.io/badge/Swift-6-orange)
![Version](https://img.shields.io/badge/version-0.5.0-informational)
![Status](https://img.shields.io/badge/status-pre--release-yellow)

<img src="docs/images/welcome.png" alt="Welcome screen" width="190"> <img src="docs/images/onboarding.png" alt="Onboarding: Let's make me yours" width="190"> <img src="docs/images/local-model.png" alt="Installing the on-device model" width="190"> <img src="docs/images/home.png" alt="Home screen" width="190">

</div>

> [!NOTE]
> AiNanBan is **pre-release (0.5.0)**. The on-device model code is written, compiles for iOS and is unit-tested, but **real inference, voice and actions on a real Calendar have not yet been run on a phone**. The iOS Simulator runs a clearly labelled demonstration instead of the model. See [Project status](#project-status) for exactly what works.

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
- **Daily briefing.** Today's real appointments and reminders on Home, from Apple Calendar and Reminders (read only), with an optional daily reminder notification.
- **Settings that work.** My profile (photo, names, work, language, time zone, working hours), security (Face ID, when the app locks, content hidden in the app switcher, change password), privacy and data (export a copy, clear memory, delete the account), notifications, help and support (prepares an email with a reference number), legal and licences, and Secretary preferences with Restricted, Balanced and Proactive modes.
- **Apple connections.** Contacts, Calendar and Reminders, each with its own iOS permission prompt and a Disconnect control.
- **On-device model installer.** The app checks your phone, tells you the download size before it starts, waits for Wi-Fi, resumes if interrupted, and verifies every file before use. Repair, reinstall and remove tools live in Settings → Local Intelligence.
- **Chat with streaming and Stop.** Once the model is installed, answers appear as they are written, can be stopped at any moment, and keep their context.
- **Account protection.** Salted password hashing, Face ID, attempt limiting, a re-lock delay you choose, a privacy shield in the app switcher, and saved data that is never overwritten if it cannot be read.
- **About and version history.** Settings → About AiNanBan shows the installed version and build, the state of the on-device model, and every release, newest first and available offline. After an update a What's New sheet shows what changed, once.
- **Messaging.** A redesigned conversation screen with a floating glass message box (the system's Liquid Glass on iOS 26 and later, a plain material before that and under Reduce Transparency), saved conversations you can continue, review and delete, copy, read aloud, regenerate and stop. [docs/messaging.md](docs/messaging.md)
- **Actions you approve.** The assistant can propose looking up a contact, reading your calendar and reminders, finding free time, and adding an event, reminder, commitment or callback note. A central permission engine decides what runs, what needs your approval and what is refused; each action is shown as a card, rechecked, verified afterwards and recorded in the Activity Center. A Schedule tab shows what is coming up. [docs/permissions.md](docs/permissions.md)
- **Voice conversation.** Talk to the assistant and hear it answer sentence by sentence. Recognition runs on the iPhone only, the microphone is open only during a voice session, and nothing is acted on until you finish speaking. [docs/voice.md](docs/voice.md)
- **A calm interface.** A warm, minimal design with an animated companion orb, light and dark appearance, Dynamic Type, and Reduce Motion support.

**Planned** (see the [roadmap](#roadmap)): email, Google and Microsoft connectors, telephone screening (the gateway exists locally, nothing is connected), and cloud-backed accounts with Sign in with Apple, Google and Microsoft.

## Project status

| Area | State |
| --- | --- |
| Accounts, Face ID, onboarding, Home, Settings, memory | Working |
| Contacts, Calendar, Reminders (read only) and the daily briefing | Working |
| Settings: profile, security, privacy and data (including conversation retention), notifications, help and support, legal and licences | Working |
| Messaging screen, saved conversations, action cards, Schedule, Activity Center | Working in the Simulator with sample data and in unit tests; the Simulator's actions never touch a real calendar |
| Permission engine and the action pipeline | Unit-tested against in-memory services. **Not run against the real Calendar, Reminders or Contacts on a device** |
| Voice conversation | Rules unit-tested with fakes; permission and failure paths seen in the Simulator. **Not run on a device** (recognition cannot run in the Simulator) |
| Model install flow: device check, Wi-Fi gate, resumable verified download, repair | Working in unit tests and the simulator; real download not yet run |
| On-device inference with MLX | Written, compiles for iOS (Metal Toolchain installed), built and validated as a Release device build, and covered by tests with a fake engine. **Not yet run on a device.** The Simulator cannot run it and shows a labelled demonstration ([docs/development-environments.md](docs/development-environments.md)) |
| Model qualification: 57 scenarios, evaluator, device runner | Built and self-checked; **never run against the model** ([docs/model-qualification.md](docs/model-qualification.md)) |
| About AiNanBan, release history and What's New | Working in the simulator and unit tests |
| Telephone secretary: decision records, call state machine, API contract 0.2.0, and a FastAPI gateway | Built and tested locally against a **simulated** provider (186 tests, one run over a real loopback socket). No provider account, number, server or live call exists |
| Connectors beyond Apple (listed as unavailable), cloud accounts, a support server, the Calls tab | Not built |

Calls cannot be answered or screened by a third-party iOS app. Telephone screening, when built, will work through call forwarding to a provider-hosted number. Nothing is bought, subscribed, forwarded or called without explicit approval; the exact requirements for the first real call are in [docs/phase-b-requirements.md](docs/phase-b-requirements.md).

The in-app list is under Settings → About AiNanBan → What works today. A full breakdown is in [docs/roadmap.md](docs/roadmap.md).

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
- Passwords are stored only as salted PBKDF2 hashes in the Keychain. Five wrong attempts lock sign-in for 30 seconds, doubling up to 15 minutes. With Face ID on, the app locks again after a delay you choose (60 seconds by default), and a privacy shield hides your content in the app switcher.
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
| Apple | A development team for signing; MLX needs a GPU, so real inference runs on a physical iPhone, not the simulator (MLX aborts the process there, so the app never reaches it) |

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

To try the interface without a model, run on an iOS Simulator: it answers with a scripted, clearly labelled demonstration and uses sample calendar data, so layout, history and approvals can be tried safely. Real inference, voice recognition and real calendar actions need a physical iPhone. [docs/development-environments.md](docs/development-environments.md) says what the owner needs to do to run on one.

## Project structure

```
AiNanBan/
├── AiNanBan/
│   ├── AiNanBanApp.swift, AppRoot.swift, AppServices.swift   App entry, screen routing, composition root
│   ├── Core/            PersistedValue (one value ↔ one JSON file), KeychainStore
│   ├── Auth/            Account, session, Face ID, attempt limiting, privacy shield
│   ├── Profile/ Assistant/ Memory/ Secretary/ Onboarding/    One store and its screens per concern; Secretary/Actions holds the permission engine and action pipeline
│   ├── Connectors/      Contacts, Calendar, Reminders and the daily briefing
│   ├── Intelligence/    Model catalog, installer, runtime selection, MLX engine, Simulator demonstration engine, retrieval, prompts, tool validation
│   ├── Messaging/ Voice/   Conversation screen, glass surfaces, action cards, history; voice conversation
│   ├── Model/           ChatStore: streaming conversation with stop
│   ├── Support/         Help and support: request, reference number, mail hand-off
│   ├── Home/ Settings/ Theme/                                 Screens, settings screens, shared UI, motion
│   ├── Assets.xcassets  App icon (temporary)
│   ├── About/           About screen, release history, What's New, "What works today"
│   └── Resources/       Licence texts and the generated ReleaseHistory.json
├── AiNanBanTests/       Swift unit tests (393), and Qualification/ (model scenarios and runner)
├── release/             releases.json: the only hand-edited release record
├── scripts/             release.py, check_repo.py, validate_build.py, their tests, the pre-commit hook
├── telephony/           Call state machine spec, FastAPI gateway and its tests (Python), env template
├── docs/                Documentation, decision records (adr/), API contract (api/), screenshots
├── CHANGELOG.md         Generated from release/releases.json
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

They cover the model catalog and device selection, resumable downloads and retries, hash verification, HTTPS-only redirects, the install state machine and restart recovery, streaming chat and stopping mid-answer, memory retrieval, prompt shaping, tool-request validation, password attempt limiting, changing the password and the re-lock rules, a stuck speech service not freezing the screen, unreadable saved files being set aside, data export contents, the daily reminder scheduling, support requests, the profile picture, bundled licence texts and the connector catalogue.

The release tooling and the telephone reference logic are tested with Python's standard library (no installs):

```bash
python3 scripts/check_repo.py     # release data, doc links, secret scan, script tests, gateway tests
```

The gateway's tests need its own environment (`python3 -m venv telephony/gateway/.venv`, then `pip install -r telephony/gateway/requirements.txt`); the check fails and says so if it is missing.

Not covered by automated tests: real model inference, latency and battery on a device, the sign-in screens, and anything involving a real telephone provider. Manual simulator checks are listed in [docs/onboarding.md](docs/onboarding.md) and the full picture, including what is unverified, in [docs/testing.md](docs/testing.md).

## Documentation

| Document | Contents |
| --- | --- |
| [CHANGELOG.md](CHANGELOG.md) | Every release: added, changed, removed, fixed, known limits |
| [docs/onboarding.md](docs/onboarding.md) | Setup flow, accounts, where data lives, simulator testing |
| [docs/local-intelligence.md](docs/local-intelligence.md) | The model, installation, inference, licence notes, device test plan |
| [docs/security.md](docs/security.md) | Security controls by stage, tests, and what is not covered |
| [docs/roadmap.md](docs/roadmap.md) | Status by phase, the telephone milestones, and decisions still open |
| [docs/audit.md](docs/audit.md) | Production-readiness audit and the per-finding status register |
| [docs/architecture.md](docs/architecture.md) | System architecture, module responsibilities, data flows, permission boundaries, storage |
| [docs/adr/](docs/adr/README.md) | Architecture decision records |
| [docs/api/](docs/api/README.md) | Draft backend API contract (OpenAPI), WebSocket formats, errors, idempotency, compatibility |
| [docs/telephony.md](docs/telephony.md) | The telephone secretary design, call state machine, failure handling, cost model |
| [docs/phase-b-requirements.md](docs/phase-b-requirements.md) | What the first real telephone test needs, and the decisions it waits for |
| [docs/testing.md](docs/testing.md) | How to run every test, the device test matrix, and what is unverified |
| [docs/release-management.md](docs/release-management.md) | Versioning policy and how every version string is kept in step |

## Roadmap

Near term, in order: run and measure real inference on a physical iPhone; build the permission engine and Activity Center; create events and reminders for the owner; commitment tracking; Google and Microsoft connectors; customer support submissions; cloud-backed accounts with Sign in with Apple, Google and Microsoft; voice conversation; telephone screening. Details, blockers and the decisions each phase needs are in [docs/roadmap.md](docs/roadmap.md).

## Versioning

AiNanBan follows [Semantic Versioning](https://semver.org). While the major version is 0, a minor release adds or changes features and a patch release fixes defects. The version is `MARKETING_VERSION` in the Xcode project, and every release has an entry in [CHANGELOG.md](CHANGELOG.md) and a Git tag (`v0.2.0`). All of them are generated from one source, `release/releases.json`, and checked by `scripts/release.py`: see [docs/release-management.md](docs/release-management.md).

## Contributing

This is a commercial project under active development. Please open an issue to discuss a change before sending a pull request. Changes are expected to build with Swift 6 strict concurrency, include unit tests for new logic, keep personal data on the device by default, and add a line to the changelog.

## License

Proprietary. All rights reserved. No licence is granted to use, copy, modify or distribute this code without written permission from the owner.

## Support

Questions, bug reports and security reports: [support@aiforpurepublicuse.ai](mailto:support@aiforpurepublicuse.ai). Please include the app version (Settings → About AiNanBan) and what you were doing. Do not send personal information you would not want read.

## Acknowledgments

- [MLX Swift](https://github.com/ml-explore/mlx-swift) and [MLX Swift LM](https://github.com/ml-explore/mlx-swift-lm) by Apple's ML Explore team, MIT licensed.
- [swift-transformers](https://github.com/huggingface/swift-transformers) by Hugging Face, Apache 2.0 licensed.
- [Gemma 3](https://ai.google.dev/gemma) by Google, used under the [Gemma Terms of Use](https://gemma.ai/resources/terms/) and [Prohibited Use Policy](https://gemma.ai/resources/prohibited-use/), in the MLX conversion published by [mlx-community](https://huggingface.co/mlx-community/gemma-3-1b-it-qat-4bit).
