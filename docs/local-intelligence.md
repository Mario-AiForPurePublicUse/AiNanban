# Local intelligence

How the assistant thinks on the phone: the model, how it gets there, how it runs, and what has and has not been verified.

## The model

| | |
| --- | --- |
| Model | `mlx-community/gemma-3-1b-it-qat-4bit`: Google's Gemma 3 1B instruction-tuned model, quantization-aware trained to 4 bits, converted to MLX format |
| Pinned commit | `15fed4eafb456c6fcb2a1165f19ac609670ed14b` (`ModelCatalog.swift`) |
| Download | 767,171,175 bytes: `model.safetensors` (732,577,304) plus the tokenizer and configuration files |
| Free space required | download plus 25% (about 960 MB) |
| Memory required | 3 GB of device RAM. This is an estimate, not a measurement |
| Licence | Gemma Terms of Use and Prohibited Use Policy |

Larger models are not needed to start. `ModelSelector` already prefers the first catalog entry that fits the device, so adding a bigger model later is a catalog entry, not a code change.

### Licence before commercial release

The model card lists the licence as `gemma` and gates access behind acknowledging Google's terms. The app links both documents on the install screen. Before selling the app, have counsel confirm what the Gemma Terms of Use require when an app downloads and runs the model for customers, in particular passing the use restrictions on to users and providing the terms with the model. This repository does not assert compliance. The mlx-community conversion, the MLX packages (MIT) and swift-transformers (Apache 2.0) each have their own licences to list in the app's acknowledgements.

## The "MLX is not linked" error

**Report.** In the iOS Simulator, opening the chat showed: "Loading the model failed (AiNanBan.EngineError 0): Loading the language model failed while stub: MLX is not linked in this scratch build."

**Root cause.** The words "scratch build" and "stub" are not in the product. They came from a throwaway test harness used during 0.4.0 development to check the install pipeline without compiling MLX: it replaced `MLXInferenceEngine` with a stub whose `load` always threw that message. That stub build was installed into the owner's simulator and was left there; the app the owner then opened *was* the stub. The installed model files were fine.

**Evidence.**
- The error string exists in no source file of the project, and the product's engine throws `EngineError` cases that never contain it.
- The installed app's code library was byte-identical (same SHA-256) to the stub harness build and different from a real build of the project.
- Installing a real build over it removed the error. The owner's verified 732 MB model was untouched and its files hashed correctly again afterwards.

**A second, independent problem found while fixing it.** With a real build installed, loading MLX in the Simulator does not throw an error: it aborts the whole process (`mlx::core::metal::Device::Device()` receives no Metal device name and crashes with SIGABRT). So "just run the real build" would have replaced a wrong message with a crash on launch.

**What changed in 0.5.0.**
- The engine is chosen before any model call from where the app is running ([development environments](development-environments.md#how-the-app-chooses), [ADR 0009](adr/0009-inference-runtime-selection.md)): MLX only on a physical device with Metal, a labelled demonstration engine only in Simulator builds, otherwise "unavailable" with the reason. MLX is never reached in the Simulator, so the crash cannot happen.
- A device build cannot contain the demonstration engine, and `scripts/validate_build.py` fails any build that contains the stub's phrases, lacks the real MLX engine or its shader library, or disagrees with the release data.
- Install state, runtime state, loaded state and diagnostics are shown separately, so "installed" is never confused with "able to run here".
- Tests: `RuntimeSelectionTests` (22), `test_validate_build.py` (13).

**Not shown by any of this:** that the real model runs. That still needs a physical iPhone (below).

## Installation

```
needs confirmation ─ confirm ─▶ waiting for Wi-Fi ─▶ downloading ─▶ verifying ─▶ loading ─▶ testing ─▶ ready
        │                              │                  │                                   │
   unsupported (memory/storage)   mobile data only    pause / resume                  failed (stage, code, reason)
                                  if the owner allows
```

- **Device check.** `DeviceCapability` reads physical memory and free storage ("important usage" capacity). The owner never chooses a model.
- **Confirmation.** The size, the source host and the integrity check are shown once. Nothing downloads before the owner agrees. The agreement is saved, so a restart resumes the download.
- **Wi-Fi.** `NetworkMonitor` watches for a metered (cellular, hotspot) or Low Data Mode connection. The download waits for Wi-Fi unless the owner taps "Download over mobile data instead". The URL session also refuses expensive networks until then.
- **Transfer.** One file at a time, small files first. Each file goes to `<name>.part` and continues from its length with an HTTP `Range` request, so it survives the connection dropping, the app being killed and a restart. If a server ignores the range the file restarts from zero. Transient failures (lost connection, timeouts, 5xx, 429) retry up to three times; anything else stops with the real status code.
- **Integrity.** The SHA-256 of every file is in the catalog. A completed `.part` file is hashed in 1 MB chunks off the main thread; a mismatch deletes it and fails with both hashes. A file only gets its final name after it verifies, so a half-finished directory can be resumed safely. Repair re-hashes every installed file and re-downloads only the damaged ones.
- **Test inference.** After loading, the model must answer a short prompt with non-empty text. Only then is the assistant "ready". The result (time to first words, tokens per second, memory) is shown in Settings.
- **Storage.** `Application Support/AiNanBanDevice/Models/<model>/<commit>/`, excluded from iCloud and device backups, readable after first unlock. Older commits of the same model are deleted when a new one is installed.

Every failure carries the stage it happened in, the underlying code (URL error domain and code, HTTP status, "sha256-mismatch") and the reason. Nothing is rewritten as "timeout" or "unknown error".

## Running

`MLXInferenceEngine` is an actor holding one loaded model.

- **Load once.** The first request after install (or after a memory warning) loads the weights; later requests reuse them.
- **Stream and stop.** `generate` returns an `AsyncThrowingStream`. Cancelling the consuming task, or breaking out of the loop, stops decoding. `ChatStore.stop()` keeps the text written so far and marks it stopped.
- **Context.** Each request builds a fresh `ChatSession` from the system prompt and the recent turns (about 4,000 characters, strictly alternating roles because Gemma's template rejects two turns from one role). The KV cache is not reused across turns: the prompt is short and this keeps stopped or edited answers consistent. Reuse it only if measured latency calls for it.
- **Personal knowledge.** `KnowledgeRetriever` scores memory entries by shared words (a person's name counts triple) and sends at most four notes within 900 characters. A question with no overlap gets none.
- **Memory.** The GPU buffer cache is capped at 24 MB, and the model is unloaded on `UIApplication.didReceiveMemoryWarningNotification`.
- **No network.** Inference reads local files only. The tokenizer loads from the model folder. The only outbound connection in this feature is the one-time download from `huggingface.co` and its CDN, disclosed on the install screen.
- **No silent cloud fallback.** If the model is not ready the chat says why; it never sends a message elsewhere.

### Tool requests

The model proposes; native code decides. `ToolRegistry` renders available tools into the prompt and parses `<tool_call>{"tool": ..., "arguments": {...}}</tool_call>` out of the reply. A request is rejected, with the reason, if the JSON is malformed, the tool or an argument is unknown, a required argument is missing, a value has the wrong type, range, length or date format, or there are more than three calls. The chat does not advertise any tools yet because none can be executed: execution needs the permission engine, which is not built. Whether a 1B model can produce valid calls reliably has not been measured; grammar-constrained generation (`MLXGuidedGeneration`) is the fallback to evaluate.

## Recorded versions

| | |
| --- | --- |
| Model | `mlx-community/gemma-3-1b-it-qat-4bit`, 4-bit quantization-aware-trained, commit `15fed4eafb456c6fcb2a1165f19ac609670ed14b` |
| Approved file hashes | SHA-256 of every file in `ModelCatalog.swift` (`model.safetensors` is `b6010f6b…e39c837`); a file is used only after its hash matches |
| MLX Swift | 0.33.0 |
| MLX Swift LM | 3.33.0 |
| swift-transformers | 1.4.0 |
| Other resolved packages | swift-huggingface 1.0.1, swift-jinja 3.2.1, swift-numerics 1.1.1, swift-collections 1.7.6, swift-crypto 4.5.2, swift-asn1 1.7.5, swift-syntax 603.0.2, yyjson 0.13.0, EventSource 1.6.1 |
| Metal Toolchain (development Mac) | 27B47, status installed |

A change to any row is a new approved configuration: update the catalog, the hashes and this table together.

## Device requirements

At least 3 GB of device memory (an estimate, not a measurement) and about 960 MB of free storage. `ModelSelector` chooses the model and reports "unsupported" with the reason when neither is met. A real floor can only be set by measuring on the oldest supported iPhone.

## Verified and not verified

| | Status |
| --- | --- |
| Catalog invariants, device selection, storage, resumable download, retries, redirects, hash mismatch, install pipeline, restart recovery, repair, chat streaming and stop, retrieval, prompts, tool validation | Verified by unit tests with a fake engine (iPhone 17 simulator) |
| The real MLX engine **compiles** for iOS | **Verified 2026-11-29.** With the Metal Toolchain installed, the whole project, including `MLXInferenceEngine` and every MLX package, builds for a generic iOS device with no errors, and the MLX shader library (`default.metallib`, 4.7 MB) is produced and bundled. This is a build result, not a run |
| Real download from `huggingface.co`, with the real CDN and redirects | Not run. The development Mac's network is flagged metered, which the app (correctly) waits on |
| Loading `gemma-3-1b-it-qat-4bit` and generating text with MLX | **Not run on any device.** API use was checked against the 3.33.0 sources, and the loader is called through `LLMModelFactory` directly because the generic loader finds the factory by class name at runtime |
| Latency, memory, battery, thermals, cancellation latency, offline operation, restart recovery of a real install | Not measured. Needs a physical iPhone and the owner's signing team ([how](development-environments.md#running-on-a-physical-iphone)). No signing team or provisioning profile is available to this project, so the build could not be installed on a device in 0.5.0 |

Until a device run exists, no answer quality, speed or memory figure should be quoted for this model.

### First run on a physical iPhone

1. The Metal Toolchain is installed on the development Mac (`xcodebuild -showComponent metalToolchain` shows `Status: installed`).
2. Open the project in Xcode, select the iPhone and your development team under Signing & Capabilities, and run. Do a clean build once so the MLX shaders compile.
3. Finish onboarding to the model step and agree to the download; watch Settings → Local Intelligence reach "Ready" and note the figures it shows (first words, tokens per second, memory).
4. Ask a few questions, tap Stop mid-answer and ask again, then switch on Airplane Mode and repeat.
5. Kill the app during the download and relaunch: it should resume from the saved bytes.
6. Record latency, peak memory (Xcode memory gauge), and battery and thermal state over a ten-minute conversation. If memory is tight, consider the `com.apple.developer.kernel.increased-memory-limit` entitlement or a smaller model.

Record the results in [testing.md](testing.md).

## Evaluation suite

Built in 0.5.0, **never run against the model**: 57 scenarios with expected outcomes written first, an evaluator that executes nothing, and a runner that only runs on a physical iPhone. Method, thresholds and how to run it are in [model-qualification.md](model-qualification.md). Telephone Intelligence still needs its own set, run with synthetic data.

## Performance benchmarks

None. The app measures time to first words, tokens per second and memory after each test inference, but no run has happened on a device.

## Distribution for production

Downloading from Hugging Face is fine for development and early testing. For release, two options are worth evaluating, neither has been tried:

- **Apple Background Assets (Apple-hosted asset packs).** The model ships as an asset pack through App Store Connect, can start downloading when the app is installed and continues in the background, and updates independently of the app binary. It requires App Store or TestFlight distribution and a review of the model's licence for Apple hosting.
- **A company-managed download service.** A storage bucket and CDN you control, serving the same pinned files. It removes the dependency on a third party's availability and rate limits, and the hashes in the catalog already make the transport untrusted. It needs hosting, cost and an update process.

Either way the installer's integrity check stays: only the source URL changes.
