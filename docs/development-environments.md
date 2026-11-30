# Development environments: simulator and physical iPhone

How the app behaves in each place it can run, what each one can and cannot prove, and what the owner does to run it on a real iPhone. Related: [local intelligence](local-intelligence.md) · [testing](testing.md) · [model qualification](model-qualification.md) · [voice](voice.md).

## What runs where

| | iOS Simulator | Physical iPhone |
| --- | --- | --- |
| Language model | **Not run.** MLX aborts the process on the Simulator (see [the error that started this](local-intelligence.md#the-mlx-is-not-linked-error)). A scripted **demonstration engine** answers instead, labelled on every reply | The pinned model, through MLX, only after it was downloaded and verified |
| Calendar, Reminders, Contacts | In-memory sample services. Nothing real is read or changed | The real ones, through EventKit and Contacts |
| Speech recognition | Fails honestly with the system's own reason (`kLSRErrorDomain 300: Failed to initialize recognizer`) | On-device recognition for the assistant's language, if the iPhone supports it |
| Speech output | The system voice | The system voice |
| Telephone | Not used by the app | Not used by the app |
| What it can prove | Layout, navigation, state handling, persistence, accessibility settings, the action pipeline's rules | Inference quality and speed, memory, battery, thermal state, real EventKit behaviour, voice |

**A Simulator run never shows that the model works.** The demonstration engine is a script keyed on phrases; it understands nothing, and the chat says so in its banner, in each reply, on each action card and in the Activity Center.

## How the app chooses

`InferenceRuntime.assess()` runs before any model call and decides once:

| Where | Metal available | Engine |
| --- | --- | --- |
| Simulator build | n/a | `DemonstrationEngine` (and the model is reported as unavailable: "can't run in the Simulator") |
| Physical device | yes | `MLXInferenceEngine` |
| Physical device | no | unavailable, with the reason |

The choice is compile-time as well as run-time: `DemonstrationEngine` and the in-memory services are inside `#if targetEnvironment(simulator)`. **A build for a device cannot contain them**, so there is no code path where a stand-in answers on a real iPhone. `MLXInferenceEngine.load` also refuses to run anywhere but a physical device, as a second guard. Decision record: [ADR 0009](adr/0009-inference-runtime-selection.md).

Triggers for the demonstration engine, so the interface can be exercised repeatably: a message containing *schedule*, *book*, *meeting* or *appointment* proposes an event; *free time*, *find a time*, *available* or *free ...* proposes an availability check; *calendar* or *what's on* reads the calendar; *remind* proposes a reminder; *call back* a callback note; *contact* or *phone number* a contact lookup; *commit* or *promise* a commitment. `demo:error` fails the reply with an error and `demo:long` writes a long reply that can be stopped halfway. Every other message gets a labelled "scripted stand-in" reply.

## Install state, runtime state and diagnostics

Settings → Local Intelligence keeps these apart instead of one "not working":

- **Install**: not installed, downloading, waiting for Wi-Fi, paused, verifying, installed and checked, or damaged (with which file failed its SHA-256).
- **Runtime**: whether this build and device can run the model at all (Simulator, no Metal, too little memory, fine).
- **Loaded**: whether the model is in memory now (it is unloaded on a memory warning and reloaded on the next message).
- **Diagnostics**: a copyable list of the app version and build, the environment, the engine, the runtime, the model and its revision, the download, integrity and load states, readiness, and the last error's category and code.

A model that was downloaded and verified is never deleted because a build could not run it. `verifyInstalledFiles` re-hashes what is on disk without downloading anything.

## Build configurations and how they are checked

| Build | Contains | Checked by |
| --- | --- | --- |
| Debug, Simulator | Demonstration engine and in-memory services; MLX linked | `scripts/validate_build.py <app>` (the platform is read from the app's own Info.plist) |
| Debug or Release, device | MLX and its shader library (`default.metallib`, about 4.7 MB); no demonstration code | the same command |
| A build with MLX stubbed out | Not a valid build for any purpose | The validator fails it: it looks for the stub phrases behind the 0.4.0 error, for the marker `AINANBAN_DEMONSTRATION_ENGINE_V1` where it must be absent, and for the real MLX engine, its packages and the shader library where they must be present |

```bash
xcodebuild -project AiNanBan.xcodeproj -scheme AiNanBan -configuration Release -destination 'generic/platform=iOS' -derivedDataPath /tmp/ainanban-device build
python3 scripts/validate_build.py /tmp/ainanban-device/Build/Products/Release-iphoneos/AiNanBan.app
```

Building MLX needs the Metal Toolchain (`xcodebuild -downloadComponent MetalToolchain`).

## Running on a physical iPhone

**What the owner needs to do.** This project does not hold the owner's Apple Developer account, a signing team or a registered bundle identifier, and none has been created.

1. In Xcode → Settings → Accounts, sign in with an Apple ID. A free account is enough for a personal device and expires profiles after seven days; a paid Apple Developer Program account is needed for TestFlight.
2. Select the AiNanBan target → Signing & Capabilities → choose the team. The bundle identifier `com.ainanban.AiNanBan` is a working placeholder; if Xcode says it is unavailable, choose an identifier the account can register (and tell the project, because the identifier also appears in `scripts/validate_build.py`'s expectations).
3. On the iPhone: Settings → Privacy & Security → **Developer Mode** → on, then restart. Connect the iPhone with a cable, unlock it and tap Trust.
4. Run the app from Xcode on that device. The first launch asks for nothing until the owner opens a feature that needs it.
5. Install the model: Settings → Local Intelligence → Install. It downloads about 732 MB, so use Wi-Fi. This is the only large download.
6. Run [the first-run checklist](local-intelligence.md#first-run-on-a-physical-iphone), then the qualification run below.

```bash
xcodebuild test -project AiNanBan.xcodeproj -scheme AiNanBan -destination 'platform=iOS,name=<your iPhone>' \
  -only-testing:AiNanBanTests/ModelQualificationDeviceTests
```

Record, for every device run: device model, iOS version, app build, the model revision and quantization, runtime versions (MLX Swift 0.33.0, MLX Swift LM 3.33.0, swift-transformers 1.4.0), then download time, load time, time to first token, tokens per second, memory, battery drop and thermal state. Until such a run exists, every one of those is **unmeasured**.

## Verification record, 0.5.0 (2026-11-29)

| Check | Result |
| --- | --- |
| Debug build for the iPhone 17 Simulator (iOS 27.2) | Built; `scripts/validate_build.py` passed: simulator build, 0.5.0 (5). A copy built before the version bump was refused for the version mismatch |
| Release build for a generic iOS device, unsigned (`CODE_SIGNING_ALLOWED=NO`) | Built; validator passed: device build, 0.5.0 (5). The shader library is 4.7 MB; the demonstration marker and the stub phrases are absent |
| The app launched in the Simulator with the owner's previously verified 732 MB model installed | It did not abort; it ran in demonstration mode |
| Run on a physical iPhone | **Not run.** No signing team or provisioning profile exists for this project, and registering the placeholder bundle identifier in an Apple account was not done without the owner |

## Troubleshooting

| You see | Cause | What to do |
| --- | --- | --- |
| "Demonstration mode" in the chat | You are in the Simulator | Run on a device for the real model |
| The model shows "not installed" on a device | It was never downloaded here | Settings → Local Intelligence → Install |
| "Loading the language model failed (… MLX is not linked …)" | A build with MLX stubbed out was installed. This was the cause of the report that started 0.5.0 | Rebuild normally and install; run `scripts/validate_build.py` |
| Speech says it failed with `kLSRErrorDomain 300` in the Simulator | The Simulator has no on-device recognition | Check voice on a device |
| Developer Mode option is missing on the iPhone | It appears only after the iPhone has been connected to Xcode once | Connect it, then look again |
