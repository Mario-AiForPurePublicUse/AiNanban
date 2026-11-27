# Changelog

All notable changes to AiNanBan, newest first. Versions follow [semantic versioning](https://semver.org): while the major version is 0, a minor bump adds or changes features and a patch bump fixes defects. The version is `MARKETING_VERSION` in the Xcode project; `CURRENT_PROJECT_VERSION` is the build number.

## Unreleased

### Changed
- README rewritten to the usual app-repository layout: overview, features, honest project status, how it works, privacy and security, requirements, setup, structure, testing, documentation index, roadmap, versioning, support and acknowledgments, with four screenshots in `docs/images`.

## 0.2.0 (build 2), 2026-11-27

On-device intelligence replaces the Locally AI hand-off, and the onboarding and security layers were extended around it.

### Added
- **On-device language model.** `MLXInferenceEngine` runs `mlx-community/gemma-3-1b-it-qat-4bit` inside the app with MLX Swift LM. Streaming answers, stop at any moment, conversation context, one loaded model reused between requests, a bounded GPU buffer cache, unload on a system memory warning. Behind an `InferenceEngine` protocol so the model or framework can change in one file.
- **Automatic model installation.** `ModelSelector` checks memory and free storage and picks the approved model; the owner confirms the download size once. `ModelDownloader` fetches a pinned commit over HTTPS with HTTP Range resume, automatic retries for transient failures, and a wait for Wi-Fi (mobile data only on request). Every file is verified against a SHA-256 built into the app before it is used, and a test inference must succeed before the assistant is marked ready.
- **Onboarding step "Give me a brain"** (step 6 of 7) and **Settings → Local Intelligence**: status, model version, storage used, run a test, repair (re-hashes files, replaces only damaged ones), reinstall, update, remove. Home shows download progress while it runs.
- **Memory retrieval and prompts.** Only the notes that share words with the current message are sent to the model; the system prompt states what the assistant cannot do yet.
- **Structured tool requests.** `ToolRegistry` finds `<tool_call>` JSON in model output and validates tool name, arguments, types, ranges and call count. Nothing executes: validated requests are proposals for a permission engine that does not exist yet.
- **Animated steps.** The old step slides out and fades (0.18 s), then the orb, title, subtitle and content rise in one after another. The progress segments fill, the back chevron fades in, and the buttons stay still. Applied to onboarding, the create-account pages, welcome and sign-in, and Home. Reduce Motion becomes a cross-fade. Soft haptic per step, success haptic on finishing.
- **Security.** Password attempts are limited (5 wrong, then 30 s, doubling to 15 min, kept in the Keychain), including the password check before deleting an account. With Face ID on, the app locks again after 60 s away. A privacy shield covers the app switcher. Downloads refuse non-HTTPS redirects, keep no cookies or credentials, and reject file names that escape the model folder. See [docs/security.md](docs/security.md).
- **Unit tests** (79): catalog and selector, resumable download, hash mismatch, redirects, storage, install pipeline against a fake engine, chat streaming and stop, retrieval, prompts, tool validation, attempt limiting, re-lock rules.
- Temporary app icon (orb, light, dark and tinted).
- `CHANGELOG.md`, [docs/local-intelligence.md](docs/local-intelligence.md), [docs/security.md](docs/security.md), [docs/roadmap.md](docs/roadmap.md).

### Changed
- The model and its install state live in `Application Support/AiNanBanDevice`, outside customer data, so signing out, deleting an account or switching accounts never re-downloads the model. They are excluded from backups.
- Chat shows a Stop button while answering, keeps a stopped answer in context, and shows the real reason when the model is not ready.
- Onboarding has seven steps (was six); the saved step number of a half-finished onboarding from 0.1.0 maps to a different step.

### Removed
- The Locally AI Shortcuts hand-off (`LocallyAIDriver`, `ModelDriver`) and the `ainanban://` callback URL scheme.

### Fixed
- A failed answer left the chat permanently "replying", so nothing more could be sent.

### Known limits
- Real inference has not been run: the Metal Toolchain could not be installed on the development Mac, so the MLX target has not been compiled or run. The unit tests cover everything else with a fake engine. First run on a physical iPhone is the next step.
- No cloud account, permission engine, Activity Center or connector beyond Apple Contacts, Calendar and Reminders exists yet. See [docs/roadmap.md](docs/roadmap.md).

## 0.1.0, 2026-11-27

- Local account (PBKDF2-HMAC-SHA256 hash and session in the Keychain), Face ID unlock on launch, sign-out, delete account.
- Conversational, resumable onboarding: assistant name, language, voice and style; about you; Contacts, Calendar and Reminders connections; secretary timing and boundaries; finish.
- Personalised Home: greeting, orb, secretary status switch, daily briefing from real appointments and reminders, empty recent-activity state.
- Settings for every onboarding choice; personal memory you can add, edit and delete.
- Text chat through the Locally AI app using a Shortcuts x-callback hand-off.
- Initial repository.
