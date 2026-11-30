# Documentation

| Document | Answers |
| --- | --- |
| [../README.md](../README.md) | What the product is, how to build and test it, what works today |
| [architecture.md](architecture.md) | How the system is structured, what each module owns, where data flows and is stored, where permissions are enforced |
| [adr/](adr/README.md) | Why the hard-to-reverse decisions were made, and what is still proposed |
| [api/](api/README.md) | The backend contract: endpoints, message formats, errors, retries, compatibility. [openapi.json](api/openapi.json) is the machine-readable part |
| [permissions.md](permissions.md) | What the assistant may do: the permission matrix, the tool definitions, and the action lifecycle with approval, verification and recovery |
| [messaging.md](messaging.md) | The conversation screen: glass and its fallbacks, history, action cards, accessibility, what was and was not verified |
| [voice.md](voice.md) | Voice conversation: the rules, states, what runs in the Simulator and what needs a device |
| [persistence.md](persistence.md) | What is stored, versions and migrations, account isolation, retention |
| [development-environments.md](development-environments.md) | Simulator versus physical iPhone, how the engine is chosen, build validation, what the owner must do to run on a device |
| [model-qualification.md](model-qualification.md) | The scenarios and thresholds for judging the pinned model, and the (empty) results |
| [telephony.md](telephony.md) | The telephone secretary: operating modes, call handling, the call state machine, transfer, failure handling, costs, device tests |
| [phase-b-requirements.md](phase-b-requirements.md) | What the first real telephone test needs and the decisions it waits for |
| [security.md](security.md) | Controls by stage, the telephone threat model, permission model, credentials, retention, recording, disclosures |
| [local-intelligence.md](local-intelligence.md) | The on-device model: versions, hashes, installation, inference, device checks, licence notes |
| [onboarding.md](onboarding.md) | Setup flow, accounts, modules, where customer data lives, simulator checks |
| [testing.md](testing.md) | How to run every test, the physical-device matrix, results, and what is unverified |
| [release-management.md](release-management.md) | Versioning policy and how every version string is kept in step |
| [roadmap.md](roadmap.md) | Status by phase, the telephone milestones, decisions the owner still owes |
| [audit.md](audit.md) | The production-readiness audit and its per-finding status register |
| [../CHANGELOG.md](../CHANGELOG.md) | Every release (generated from `release/releases.json`; do not edit by hand) |

## Standards

- **Documentation is part of the change.** A change is not finished until the documents it touches describe what the code now does. Update the existing document instead of adding a second one.
- **Say what was verified, and how.** Components are marked *Built*, *Designed* or *Not started*. Behaviour of an outside system is marked *documented*, *summarised* or *unverified*. Tests that use simulated inputs are called simulated, and are never evidence of real-world behaviour.
- **No claim without evidence.** Nothing is listed as shipped, resolved or verified unless the code, a test or a recorded observation shows it. A finding is not resolved because related code exists.
- **The audit is a register.** Every finding keeps its identifier, current severity, status, version addressed, implementation evidence, test evidence and remaining limitation. History is preserved, not rewritten.
- **One source for versions.** Versions and release notes come from `release/releases.json`. Never type a version number into a second place by hand.
- **No secrets, no private data.** Examples use placeholders and the reserved `.invalid` domain. Synthetic data only.
