import SwiftUI

private extension Int64 {
    var fileSize: String { formatted(.byteCount(style: .file)) }
}

private extension UInt64 {
    var fileSize: String { Int64(clamping: self).fileSize }
}

extension IntelligencePhase {
    /// Changes when the kind of state changes, not on every progress tick, so animations
    /// run when a card is swapped and not on each downloaded chunk.
    var kind: String {
        switch self {
        case .checking: "checking"
        case .unsupported: "unsupported"
        case .needsConfirmation: "needsConfirmation"
        case .waitingForWiFi: "waitingForWiFi"
        case .downloading: "downloading"
        case .paused: "paused"
        case .verifying: "verifying"
        case .loading: "loading"
        case .testing: "testing"
        case .ready: "ready"
        case .failed: "failed"
        case .runtimeUnavailable: "runtimeUnavailable"
        case .demonstration: "demonstration"
        }
    }
}

/// Walks the owner through installing the on-device model. Used in onboarding, in the Home
/// "finish setting up" sheet and at the top of Settings → Local Intelligence.
struct IntelligencePanel: View {
    @Environment(IntelligenceStore.self) private var intelligence
    @Environment(AssistantStore.self) private var assistant

    private var name: String {
        let value = assistant.value.name.trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? "I" : value
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            switch intelligence.phase {
            case .checking:
                SetupCard { ProgressView("Checking this iPhone…") }
            case let .unsupported(compatibility):
                unsupported(compatibility)
            case .needsConfirmation:
                confirmation
            case .waitingForWiFi:
                waitingForWiFi
            case let .downloading(progress):
                downloading(progress)
            case let .paused(progress):
                paused(progress)
            case let .verifying(file):
                working("Checking what was downloaded", detail: file)
            case .loading:
                working("Loading the model", detail: "The first time takes a few seconds.")
            case .testing:
                working("Making sure I can think", detail: "Running a short test on this iPhone.")
            case let .ready(result):
                ready(result)
            case let .failed(failure):
                failed(failure)
            case let .runtimeUnavailable(reason):
                runtimeUnavailable(reason, demonstration: false)
            case let .demonstration(reason):
                runtimeUnavailable(reason, demonstration: true)
            }
        }
        .animation(Motion.step, value: intelligence.phase.kind)
    }

    // MARK: States

    @ViewBuilder
    private var confirmation: some View {
        if let model = intelligence.selection?.model {
            SetupCard(
                title: "On-device intelligence",
                footer: "Wi-Fi is recommended. Nothing you say to me is sent to the cloud for thinking."
            ) {
                Label("\(name == "I" ? "I run" : "\(name) runs") on this iPhone", systemImage: "lock.iphone")
                    .font(.headline)
                Text("To talk with you privately I need a language model stored on this iPhone. It downloads once, stays inside the app and needs no account.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                DetailRow(label: "Model", value: model.displayName)
                DetailRow(label: "Download", value: model.downloadBytes.fileSize)
                DetailRow(label: "Free space needed", value: model.requiredFreeBytes.fileSize)
                Label("Downloaded from huggingface.co over an encrypted connection. Every file is checked against a fingerprint built into this app before it is used.", systemImage: "checkmark.shield")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("Download \(model.downloadBytes.fileSize)") { intelligence.confirmInstall() }
                    .buttonStyle(PrimaryButtonStyle())
                Text("You can keep setting things up while it downloads.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            licenseCard(model)
        }
    }

    private func unsupported(_ compatibility: ModelCompatibility) -> some View {
        SetupCard(title: "On-device intelligence") {
            switch compatibility {
            case let .notEnoughMemory(available, required):
                InlineMessage(
                    text: "This iPhone has \(available.fileSize) of memory and the model needs at least \(required.fileSize), so conversation isn't available here. Everything else in the app still works.",
                    kind: .info
                )
            case let .notEnoughStorage(available, required):
                InlineMessage(
                    text: "There is \(available.fileSize) of free storage and the model needs \(required.fileSize). Free up some space, then check again.",
                    kind: .info
                )
                Button("Check again") { intelligence.evaluate() }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .tint(Theme.accentFill)
            case .compatible:
                EmptyView()
            }
        }
    }

    private var waitingForWiFi: some View {
        SetupCard(title: "Waiting for Wi-Fi", footer: "The download starts by itself when Wi-Fi is available.") {
            InlineMessage(text: "You're on a mobile or low-data connection, and the download is large.", kind: .info)
            Button("Download over mobile data instead") { intelligence.allowCellular() }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .tint(Theme.accent)
        }
    }

    private func downloading(_ progress: DownloadProgress) -> some View {
        SetupCard(title: "Downloading", footer: "You can keep setting things up while this finishes.") {
            ProgressBlock(progress: progress)
            Button("Pause") { intelligence.pause() }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .tint(.secondary)
        }
    }

    private func paused(_ progress: DownloadProgress) -> some View {
        SetupCard(title: "Download paused") {
            ProgressBlock(progress: progress)
            Button("Resume") { intelligence.resume() }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .tint(Theme.accentFill)
        }
    }

    private func working(_ title: String, detail: String) -> some View {
        SetupCard(title: title) {
            HStack(spacing: 12) {
                ProgressView()
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private func ready(_ result: InferenceTestResult) -> some View {
        SetupCard(title: "On-device intelligence") {
            Label("Ready", systemImage: "checkmark.seal.fill")
                .font(.headline)
                .foregroundStyle(Theme.available)
            Text("I can think and talk with you on this iPhone, even offline.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private func failed(_ failure: IntelligenceFailure) -> some View {
        SetupCard(title: "Something went wrong") {
            InlineMessage(text: failure.summary)
            Button("Try again") { intelligence.retry() }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .tint(Theme.accentFill)
        }
    }

    /// Real inference cannot run here. Nothing is downloaded, and files that are already installed are kept.
    private func runtimeUnavailable(_ reason: RuntimeUnavailability, demonstration: Bool) -> some View {
        SetupCard(
            title: demonstration ? "Development demonstration mode" : "On-device intelligence",
            footer: intelligence.installed == nil ? "No model is downloaded, because it could not be used here." : "The model files already on this device are kept and are verified. They are not deleted."
        ) {
            InlineMessage(text: reason.explanation, kind: .info)
            if demonstration {
                Label("Replies are scripted stand-ins, not a language model, and actions are not carried out on real data.", systemImage: "theatermasks")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func licenseCard(_ model: ApprovedModel) -> some View {
        Text("\(model.displayName) is provided by Google under the [\(model.license.name)](\(model.license.termsURL.absoluteString)) and the [Prohibited Use Policy](\(model.license.usePolicyURL.absoluteString)).")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
    }
}

private struct ProgressBlock: View {
    let progress: DownloadProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ProgressView(value: progress.fraction)
                .tint(Theme.accent)
            HStack {
                Text("\(progress.receivedBytes.fileSize) of \(progress.totalBytes.fileSize)")
                Spacer()
                Text(progress.fraction, format: .percent.precision(.fractionLength(0)))
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Downloaded \(progress.receivedBytes.fileSize) of \(progress.totalBytes.fileSize)")
        .accessibilityValue(Text(progress.fraction, format: .percent.precision(.fractionLength(0))))
    }
}

struct DetailRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value).multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }
}

/// One line above the message box when the model is not ready, with progress while it downloads.
struct IntelligenceStatusBanner: View {
    @Environment(IntelligenceStore.self) private var intelligence

    var body: some View {
        HStack(spacing: 10) {
            switch intelligence.phase {
            case let .downloading(progress), let .paused(progress):
                ProgressView(value: progress.fraction).frame(width: 60).tint(Theme.accent)
                Text("Downloading the on-device model: \(Int(progress.fraction * 100))%")
            case .verifying, .loading, .testing:
                ProgressView()
                Text("Getting ready…")
            case .waitingForWiFi:
                Image(systemName: "wifi")
                Text("Waiting for Wi-Fi to download the model.")
            case .needsConfirmation:
                Image(systemName: "arrow.down.circle")
                Text("Install on-device intelligence in Settings to chat.")
            case .unsupported:
                Image(systemName: "exclamationmark.circle")
                Text("This iPhone can't run the on-device model.")
            case .runtimeUnavailable:
                Image(systemName: "exclamationmark.circle")
                Text("On-device intelligence isn't available on this device.")
            case .demonstration:
                Image(systemName: "theatermasks")
                Text("Demonstration mode: scripted replies, not a language model.")
            case let .failed(failure):
                Image(systemName: "exclamationmark.triangle")
                Text(failure.summary)
            case .checking, .ready:
                EmptyView()
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Settings

/// Settings → Local Intelligence: status, version, storage, and the repair tools.
struct LocalIntelligencePanel: View {
    @Environment(IntelligenceStore.self) private var intelligence
    @State private var confirmRemove = false

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            IntelligencePanel()

            if let model = intelligence.installedModel {
                SetupCard(title: "Installed model") {
                    DetailRow(label: "Model", value: model.displayName)
                    DetailRow(label: "Version", value: model.version)
                    DetailRow(label: "Source", value: model.repository)
                    DetailRow(label: "Storage used", value: intelligence.usedBytes.fileSize)
                    if let memory = intelligence.memoryBytes, intelligence.isLoadedInMemory {
                        DetailRow(label: "App memory in use", value: memory.fileSize)
                    }
                    if let test = intelligence.lastTest {
                        DetailRow(label: "First words", value: String(format: "%.1f s", test.firstTextSeconds))
                        DetailRow(label: "Speed", value: String(format: "%.0f words per second (tokens)", test.tokensPerSecond))
                        DetailRow(label: "Last check", value: test.ranAt.formatted(date: .abbreviated, time: .shortened))
                    }
                }

                SetupCard(title: "Maintenance", footer: intelligence.runtime.supportsRealInference ? "Repair re-checks every file against its fingerprint and downloads only what is damaged. Reinstall deletes the model and downloads it again." : "Files are checked in place. Nothing is deleted or downloaded because the model cannot run in this environment.") {
                    if !intelligence.runtime.supportsRealInference {
                        Button(intelligence.isVerifyingFiles ? "Checking files…" : "Verify files") { intelligence.verifyInstalledFiles() }
                            .disabled(intelligence.isVerifyingFiles)
                    } else if intelligence.updateAvailable {
                        Button("Update the model") { intelligence.reinstall() }
                            .buttonStyle(.borderedProminent)
                            .buttonBorderShape(.capsule)
                            .tint(Theme.accentFill)
                    } else {
                        Label("Up to date", systemImage: "checkmark.circle")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if intelligence.runtime.supportsRealInference {
                        Button("Run a test") { intelligence.runTest() }
                        Button("Repair") { intelligence.repair() }
                        Button("Reinstall") { intelligence.reinstall() }
                    }
                    Button("Remove the model", role: .destructive) { confirmRemove = true }
                        .tint(Theme.danger)
                }
                .buttonStyle(QuietButtonStyle())
                .disabled(intelligence.phase.isWorking)
            }

            DiagnosticsCard()

            Text("The model is stored in this app only and kept when you sign out, so it never has to be downloaded again. It is not included in backups.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
        }
        .confirmationDialog("Remove the on-device model?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove the model", role: .destructive) { intelligence.remove() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("I won't be able to chat until it is downloaded again.")
        }
    }
}

/// Settings → Local Intelligence → Diagnostics: the facts behind the status, without personal data or file paths.
struct DiagnosticsCard: View {
    @Environment(IntelligenceStore.self) private var intelligence
    @State private var copied = false

    var body: some View {
        let diagnostics = intelligence.diagnostics
        SetupCard(title: "Diagnostics", footer: "Contains no personal information or file locations. You decide whether to include it in a support request.") {
            DetailRow(label: "App", value: "\(diagnostics.appVersion) (\(diagnostics.build))")
            DetailRow(label: "Environment", value: diagnostics.environment)
            DetailRow(label: "Engine", value: diagnostics.engine)
            DetailRow(label: "Runtime", value: diagnostics.runtime)
            DetailRow(label: "Model", value: diagnostics.modelIdentifier)
            DetailRow(label: "Revision", value: diagnostics.modelRevision)
            DetailRow(label: "Download", value: diagnostics.download)
            DetailRow(label: "Integrity", value: diagnostics.integrity)
            DetailRow(label: "Load", value: diagnostics.load)
            DetailRow(label: "Readiness", value: diagnostics.readiness)
            if let category = diagnostics.errorCategory { DetailRow(label: "Problem type", value: category) }
            if let code = diagnostics.errorCode { DetailRow(label: "Error code", value: code) }
            Button(copied ? "Copied" : "Copy diagnostics") {
                UIPasteboard.general.string = diagnostics.text
                copied = true
            }
            .buttonStyle(QuietButtonStyle())
        }
    }
}
