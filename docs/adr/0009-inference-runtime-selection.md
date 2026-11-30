# 0009. Choose the inference engine before any model call, and compile the stand-in out of device builds

**Status:** Accepted, implemented in 0.5.0.

## Context

Opening the chat in the iOS Simulator showed "Loading the model failed … MLX is not linked in this scratch build" ([root cause](../local-intelligence.md#the-mlx-is-not-linked-error)). Fixing the message exposed a worse fact: MLX cannot run in the Simulator at all. It aborts the process (SIGABRT in `mlx::core::metal::Device::Device()`), so any path that reaches MLX there crashes the app instead of failing.

## Decision

1. **`InferenceRuntime.assess()` decides once, before any model call**, from where the app runs: a Simulator build uses the demonstration engine; a physical device with Metal uses `MLXInferenceEngine`; a device without Metal reports the model as unavailable with the reason. Every later step (install, load, send) asks the assessment first.
2. **The demonstration engine exists only in simulator builds** (`#if targetEnvironment(simulator)`), as do the in-memory calendar, reminder and contact services. A build for a device cannot contain them, so no condition, setting or bug can make a stand-in answer on a real iPhone.
3. **It never pretends.** Its replies begin "Demonstration response (no language model is running):", the chat banner, each reply and each action card say so, and the model's own status says it cannot run in the Simulator.
4. **`MLXInferenceEngine.load` refuses to run anywhere but a physical device**, as a second, independent guard, so a mistake in the first cannot reach the crash.
5. **A build validator** (`scripts/validate_build.py`) reads a built app and fails a device build that contains the demonstration marker, the stub phrases behind the original error, or lacks the real engine and the shader library.
6. **A verified model is never deleted because a build could not run it.** Install state and runtime state are separate.

## Alternatives rejected

- *Run MLX in the Simulator on the CPU.* MLX's Metal backend aborts there; there is no supported CPU path for this model in the pinned version.
- *A runtime flag that selects the stand-in.* A flag can be wrong on a device. A compile-time exclusion cannot.
- *Keep the stub that threw "not linked".* It misreported the cause and hid the crash.

## Consequences

- The Simulator shows layout and behaviour, never model quality ([development environments](../development-environments.md)).
- Two engines need two kinds of test: the pipeline and interface are tested against the demonstration engine and fakes; the real model is tested only by the device qualification run ([model qualification](../model-qualification.md)).
- Adding another engine means adding a case to the assessment and a row to the validator.

## Not verified

That `MLXInferenceEngine` loads and generates on a physical iPhone. It compiles for a device and the validator confirms its presence; it has not been run.
