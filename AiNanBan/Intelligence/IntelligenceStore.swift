import Foundation
import Observation
import OSLog

/// A failure in the install pipeline, with the stage it happened in and the underlying code.
struct IntelligenceFailure: Equatable, Sendable {
    let stage: String
    let code: String
    let message: String
    var category: FailureCategory = .other

    var summary: String { "\(stage) failed (\(code)): \(message)" }
}

struct DownloadProgress: Equatable, Sendable {
    var receivedBytes: Int64
    var totalBytes: Int64

    var fraction: Double { totalBytes > 0 ? min(1, Double(receivedBytes) / Double(totalBytes)) : 0 }
}

/// Result of the inference that proves the installed model works.
struct InferenceTestResult: Codable, Equatable, Sendable {
    var modelID: String
    var revision: String
    var ranAt: Date
    var reply: String
    var loadSeconds: Double
    var firstTextSeconds: Double
    var tokensPerSecond: Double
    var generatedTokens: Int
    /// Process memory after the model was loaded and the test had run.
    var memoryBytes: UInt64?
}

/// Device-level install state. Not customer data: it survives sign-out and account deletion.
struct IntelligenceRecord: Codable, Equatable {
    struct Installed: Codable, Equatable {
        var modelID: String
        var revision: String
        var installedAt: Date
    }

    /// The model the owner agreed to download. Its presence means "keep going after a restart".
    var approvedModelID: String?
    var allowsCellular = false
    var installed: Installed?
    var lastTest: InferenceTestResult?
}

enum IntelligencePhase: Equatable {
    case checking
    case unsupported(ModelCompatibility)
    /// Compatible, and waiting for the owner to agree to the download.
    case needsConfirmation
    case waitingForWiFi
    case downloading(DownloadProgress)
    case paused(DownloadProgress)
    case verifying(String)
    case loading
    case testing
    case ready(InferenceTestResult)
    case failed(IntelligenceFailure)
    /// The real runtime cannot run here (a device without Metal). Nothing is downloaded or loaded.
    case runtimeUnavailable(RuntimeUnavailability)
    /// The simulator's development demonstration engine is active. It is not a language model.
    case demonstration(RuntimeUnavailability)

    /// The owner has not started anything yet.
    var isUnstarted: Bool {
        switch self {
        case .checking, .unsupported, .needsConfirmation, .runtimeUnavailable, .demonstration: true
        default: false
        }
    }

    /// A conversation can be held: the real model is ready, or the labelled demonstration engine is active.
    var canConverse: Bool {
        switch self {
        case .ready, .demonstration: true
        default: false
        }
    }

    var isPausedOrFailed: Bool {
        switch self {
        case .paused, .failed: true
        default: false
        }
    }

    var isWorking: Bool {
        switch self {
        case .downloading, .verifying, .loading, .testing, .waitingForWiFi: true
        default: false
        }
    }
}

enum IntelligenceError: LocalizedError {
    case notReady(String)

    var errorDescription: String? {
        switch self {
        case let .notReady(detail): detail
        }
    }
}

/// Owns the on-device language model from first install to every later request:
/// choosing the model, downloading and verifying it, loading it once, proving it works,
/// and repairing, updating or removing it.
@MainActor @Observable
final class IntelligenceStore {
    private(set) var phase = IntelligencePhase.checking
    private(set) var selection: ModelSelection?
    private(set) var usedBytes: Int64 = 0
    private(set) var memoryBytes: UInt64?
    private(set) var isLoadedInMemory = false

    let engine: any InferenceEngine
    let network: NetworkMonitor
    /// What can run here, decided before anything is downloaded or loaded.
    let runtime: InferenceRuntime
    /// What the installed files have been shown to be. Separate from whether the model can be loaded.
    private(set) var integrity = IntegrityState.notChecked
    private(set) var isVerifyingFiles = false

    @ObservationIgnored private let record: PersistedValue<IntelligenceRecord>
    @ObservationIgnored private let storage: ModelStorage
    @ObservationIgnored private let downloader: ModelDownloader
    @ObservationIgnored private let capability: @Sendable () throws -> DeviceCapability
    @ObservationIgnored private let catalog: [ApprovedModel]
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var lastProgress = DownloadProgress(receivedBytes: 0, totalBytes: 0)
    @ObservationIgnored private static let logger = Logger(subsystem: "com.ainanban.AiNanBan", category: "intelligence")

    init(
        engine: (any InferenceEngine)? = nil,
        runtime: InferenceRuntime = .current,
        storage: ModelStorage = ModelStorage(),
        downloader: ModelDownloader? = nil,
        network: NetworkMonitor = NetworkMonitor(),
        recordDirectory: URL = LocalStorage.deviceDirectory,
        catalog: [ApprovedModel] = ModelCatalog.approved,
        capability: @escaping @Sendable () throws -> DeviceCapability = DeviceCapability.current
    ) {
        self.catalog = catalog
        self.runtime = runtime
        self.engine = engine ?? InferenceEngineFactory.make(for: runtime)
        self.storage = storage
        self.downloader = downloader ?? ModelDownloader(storage: storage)
        self.network = network
        self.capability = capability
        record = PersistedValue(
            fileName: "intelligence.json", defaultValue: IntelligenceRecord(), directory: recordDirectory
        )
        evaluate()
    }

    // MARK: Reading state

    var installed: IntelligenceRecord.Installed? { record.value.installed }
    var isReady: Bool { if case .ready = phase { true } else { false } }
    var lastTest: InferenceTestResult? { record.value.lastTest }
    var allowsCellular: Bool { record.value.allowsCellular }
    var loadError: String? { record.loadError }
    var saveError: String? { record.saveError }

    var installedModel: ApprovedModel? {
        guard let installed = record.value.installed else { return nil }
        return catalog.first { $0.id == installed.modelID && $0.revision == installed.revision }
    }

    /// A newer approved revision of the installed model exists in this version of the app.
    var updateAvailable: Bool {
        guard let installed = record.value.installed, let selected = selection?.model else { return false }
        return installed.modelID == selected.id && installed.revision != selected.revision
    }

    // MARK: Lifecycle

    /// Works out where things stand from the files on disk and the saved record.
    func evaluate() {
        usedBytes = storage.usedBytes()
        // Can the real model run here at all? Decide before downloading or loading anything. Model
        // files that are already installed and verified are left exactly as they are: an unsupported
        // runtime is not a reason to delete or fetch them again.
        if let unavailable = runtime.unavailability {
            selection = (try? capability()).map { ModelSelector.select(from: catalog, device: $0) }
            if record.value.installed != nil { integrity = .verifiedAtInstall }
            phase = runtime.isDemonstration ? .demonstration(unavailable) : .runtimeUnavailable(unavailable)
            return
        }
        let device: DeviceCapability
        do {
            device = try capability()
        } catch {
            phase = .failed(IntelligenceFailure(stage: "checking this device", code: Self.code(error), message: error.localizedDescription, category: .storage))
            return
        }
        let selected = ModelSelector.select(from: catalog, device: device)
        selection = selected

        if let installed = record.value.installed,
           let model = catalog.first(where: { $0.id == installed.modelID && $0.revision == installed.revision }),
           storage.isInstalled(model) {
            integrity = .verifiedAtInstall
            if let test = record.value.lastTest, test.modelID == model.id, test.revision == model.revision {
                phase = .ready(test)
            } else {
                start(.proveInstalled)
            }
            return
        }
        // The record says installed but the files are gone or incomplete: forget it and start over.
        if record.value.installed != nil { record.value.installed = nil; record.value.lastTest = nil }

        guard selected.compatibility == .compatible else {
            phase = .unsupported(selected.compatibility)
            return
        }
        phase = record.value.approvedModelID == selected.model.id ? .paused(stagedProgress(selected.model)) : .needsConfirmation
    }

    /// Called when the app becomes active with a signed-in owner: picks an agreed download back up.
    func resumeIfApproved() {
        guard runtime.supportsRealInference, job == nil else { return }
        guard let selected = selection, selected.compatibility == .compatible,
              record.value.approvedModelID == selected.model.id, record.value.installed == nil else { return }
        switch phase {
        case .paused, .waitingForWiFi: start(.install)
        default: break
        }
    }

    /// The owner agreed to the download.
    func confirmInstall(allowingCellular: Bool = false) {
        guard runtime.supportsRealInference, let selected = selection, selected.compatibility == .compatible else { return }
        record.value.approvedModelID = selected.model.id
        record.value.allowsCellular = allowingCellular
        start(.install)
    }

    func allowCellular() {
        record.value.allowsCellular = true
        if case .waitingForWiFi = phase { start(.install) }
    }

    func pause() {
        guard let selected = selection else { return }
        job?.cancel()
        job = nil
        phase = .paused(stagedProgress(selected.model))
    }

    func resume() {
        guard runtime.supportsRealInference, job == nil else { return }
        start(.install)
    }

    func retry() {
        guard runtime.supportsRealInference, job == nil else { return }
        start(record.value.installed == nil ? .install : .proveInstalled)
    }

    /// Re-reads every installed file and compares it with its pinned hash. Replaces any that fail.
    func repair() {
        guard runtime.supportsRealInference, job == nil else { return }
        start(.repair)
    }

    /// Deletes the model and downloads it again.
    func reinstall() {
        guard runtime.supportsRealInference, job == nil, let selected = selection else { return }
        Task {
            await engine.unload()
            isLoadedInMemory = false
            do {
                try storage.removeAll()
            } catch {
                phase = .failed(IntelligenceFailure(stage: "removing the old model", code: Self.code(error), message: error.localizedDescription))
                return
            }
            record.value.installed = nil
            record.value.lastTest = nil
            record.value.approvedModelID = selected.model.id
            start(.install)
        }
    }

    /// Deletes the model and returns to the "needs confirmation" state.
    func remove() {
        job?.cancel()
        job = nil
        Task {
            await engine.unload()
            isLoadedInMemory = false
            do {
                try storage.removeAll()
            } catch {
                phase = .failed(IntelligenceFailure(stage: "removing the model", code: Self.code(error), message: error.localizedDescription))
                return
            }
            record.value = IntelligenceRecord()
            evaluate()
        }
    }

    /// Runs the test inference again.
    func runTest() {
        guard runtime.supportsRealInference, job == nil else { return }
        start(.proveInstalled)
    }

    /// The engine, loaded, for a conversation. Throws a plain explanation when the model is not ready.
    func readyEngine() async throws -> any InferenceEngine {
        if case .demonstration = phase {
            // The demonstration engine needs no files.
            try await engine.load(from: FileManager.default.temporaryDirectory)
            return engine
        }
        guard case .ready = phase, let model = installedModel else {
            throw IntelligenceError.notReady(Self.notReadyExplanation(phase))
        }
        if await !engine.isLoaded {
            do {
                try await engine.load(from: storage.installDirectory(for: model))
            } catch {
                throw IntelligenceError.notReady("The language model could not be loaded: \(error.localizedDescription)")
            }
            isLoadedInMemory = true
        }
        return engine
    }

    /// Frees the model's memory, for example on a system memory warning. It reloads on next use.
    func unloadFromMemory() {
        Task {
            await engine.unload()
            isLoadedInMemory = false
            memoryBytes = ProcessMemory.footprintBytes()
        }
    }

    // MARK: Pipeline

    private enum Goal { case install, proveInstalled, repair }

    private func start(_ goal: Goal) {
        job?.cancel()
        job = Task { [weak self] in
            guard let self else { return }
            await self.run(goal)
            self.job = nil
        }
    }

    private func run(_ goal: Goal) async {
        guard let selected = selection else { return }
        let model = installedModel ?? selected.model
        do {
            switch goal {
            case .install:
                try await install(selected.model)
            case .repair:
                try await repairInstalled(model)
            case .proveInstalled:
                break
            }
            guard let target = installedModel else { throw IntelligenceError.notReady("No model is installed.") }
            try await prove(target)
        } catch is CancellationError {
            // Paused or replaced by a newer request: the caller already set the phase.
        } catch {
            Self.logger.error("Pipeline failed: \(String(describing: error), privacy: .public)")
            phase = .failed(Self.failure(for: error))
        }
        usedBytes = storage.usedBytes()
    }

    private func install(_ model: ApprovedModel) async throws {
        if storage.isInstalled(model) {
            markInstalled(model)
            return
        }
        let device = try capability()
        guard model.requiredFreeBytes - storage.stagedBytes(for: model) <= device.freeStorageBytes else {
            phase = .unsupported(.notEnoughStorage(available: device.freeStorageBytes, required: model.requiredFreeBytes))
            throw CancellationError()
        }

        // Large downloads wait for Wi-Fi unless the owner allowed cellular.
        while !network.isOnline || (!network.isUnmetered && !record.value.allowsCellular) {
            phase = network.isOnline ? .waitingForWiFi : .failed(IntelligenceFailure(
                stage: "waiting for a connection", code: "offline", message: "This iPhone is offline. The download continues when it reconnects.", category: .network
            ))
            try await Task.sleep(for: .seconds(2))
        }

        let total = model.downloadBytes
        lastProgress = DownloadProgress(receivedBytes: storage.stagedBytes(for: model), totalBytes: total)
        phase = .downloading(lastProgress)

        let callbacks = ModelDownloader.Callbacks(
            progress: { [weak self] received in
                Task { @MainActor in self?.downloadProgressed(received, total: total) }
            },
            verifying: { [weak self] file in
                Task { @MainActor in self?.fileVerifying(file) }
            },
            waiting: { [weak self] in
                Task { @MainActor in self?.downloadWaiting() }
            }
        )
        try await downloader.download(model, allowsCellular: record.value.allowsCellular, callbacks: callbacks)

        phase = .verifying("all files")
        try storage.promote(model)
        integrity = .verifiedAtInstall
        markInstalled(model)
    }

    private func repairInstalled(_ model: ApprovedModel) async throws {
        phase = .verifying("installed files")
        let directory = storage.installDirectory(for: model)
        let corrupt = try await storage.corruptFiles(in: model, directory: directory)
        guard !corrupt.isEmpty else { return }
        Self.logger.error("Repair found \(corrupt.count) damaged file(s)")
        // Delete the damaged files and let the download fill in only those.
        let staging = storage.stagingDirectory(for: model)
        try storage.prepare(staging)
        let fm = FileManager.default
        for file in model.files where !corrupt.contains(where: { $0.file == file.path }) {
            try fm.moveItem(at: directory.appending(path: file.path), to: staging.appending(path: file.path))
        }
        await engine.unload()
        isLoadedInMemory = false
        try fm.removeItem(at: directory)
        record.value.installed = nil
        record.value.lastTest = nil
        try await install(model)
    }

    private func markInstalled(_ model: ApprovedModel) {
        record.value.installed = IntelligenceRecord.Installed(modelID: model.id, revision: model.revision, installedAt: .now)
    }

    /// Loads the model and runs a short prompt. The assistant is only "ready" after this succeeds.
    private func prove(_ model: ApprovedModel) async throws {
        phase = .loading
        let loadStart = ContinuousClock.now
        do {
            try await engine.load(from: storage.installDirectory(for: model))
        } catch {
            throw IntelligenceFailure(
                stage: "loading the model", code: Self.code(error), message: Self.describe(error),
                category: (error as? EngineError).flatMap { if case .runtimeUnavailable = $0 { FailureCategory.runtime } else { nil } } ?? .modelLoading
            )
        }
        isLoadedInMemory = true
        let loadSeconds = loadStart.duration(to: .now).totalSeconds

        phase = .testing
        var reply = ""
        var metrics = GenerationMetrics()
        let stream = engine.generate(
            messages: [
                EngineMessage(role: .user, content: "Reply with one short friendly sentence that says you are ready."),
            ],
            options: GenerationOptions(maxTokens: 40, temperature: 0.3)
        )
        do {
            for try await event in stream {
                switch event {
                case let .text(text): reply += text
                case let .finished(final): metrics = final
                }
            }
        } catch {
            throw IntelligenceFailure(stage: "running the test inference", code: Self.code(error), message: Self.describe(error), category: .inference)
        }
        try Task.checkCancellation()
        guard !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, metrics.generatedTokens > 0 else {
            throw IntelligenceFailure(
                stage: "running the test inference", code: "empty-reply",
                message: "The model loaded but produced no text (\(metrics.generatedTokens) tokens, stop reason \(metrics.stopReason.rawValue)).",
                category: .inference
            )
        }

        memoryBytes = ProcessMemory.footprintBytes()
        let result = InferenceTestResult(
            modelID: model.id, revision: model.revision, ranAt: .now,
            reply: reply.trimmingCharacters(in: .whitespacesAndNewlines),
            loadSeconds: loadSeconds,
            firstTextSeconds: metrics.firstTextSeconds ?? 0,
            tokensPerSecond: metrics.tokensPerSecond,
            generatedTokens: metrics.generatedTokens,
            memoryBytes: memoryBytes
        )
        record.value.lastTest = result
        phase = .ready(result)
    }

    // MARK: Progress callbacks

    private func downloadProgressed(_ received: Int64, total: Int64) {
        guard case .downloading = phase else { return }
        lastProgress = DownloadProgress(receivedBytes: received, totalBytes: total)
        phase = .downloading(lastProgress)
    }

    private func fileVerifying(_ file: String) {
        guard case .downloading = phase else { return }
        phase = .verifying(file)
    }

    private func downloadWaiting() {
        guard case .downloading = phase else { return }
        phase = .waitingForWiFi
    }

    private func stagedProgress(_ model: ApprovedModel) -> DownloadProgress {
        DownloadProgress(receivedBytes: storage.stagedBytes(for: model), totalBytes: model.downloadBytes)
    }

    // MARK: Errors

    /// The error's own explanation when it has one; otherwise its full description, which for most
    /// framework errors says far more than `localizedDescription`.
    private static func describe(_ error: Error) -> String {
        if let localized = error as? LocalizedError, let text = localized.errorDescription { return text }
        return String(describing: error)
    }

    private static func code(_ error: Error) -> String {
        if let failure = error as? IntelligenceFailure { return failure.code }
        let ns = error as NSError
        return "\(ns.domain) \(ns.code)"
    }

    private static func failure(for error: Error) -> IntelligenceFailure {
        switch error {
        case let failure as IntelligenceFailure:
            return failure
        case let transfer as TransferFailure:
            return IntelligenceFailure(stage: "downloading \(transfer.file)", code: transfer.code, message: transfer.detail, category: .network)
        case let integrity as IntegrityFailure:
            return IntelligenceFailure(stage: "verifying \(integrity.file)", code: "sha256-mismatch", message: integrity.localizedDescription, category: .integrity)
        default:
            return IntelligenceFailure(stage: "installing the model", code: code(error), message: describe(error))
        }
    }

    private static func notReadyExplanation(_ phase: IntelligencePhase) -> String {
        switch phase {
        case .checking: "Still checking this iPhone."
        case .unsupported: "This iPhone can't run the on-device model, so conversation isn't available."
        case .needsConfirmation: "The on-device model isn't installed yet. Set it up in Settings → Local Intelligence."
        case .waitingForWiFi: "The on-device model is waiting for Wi-Fi to download."
        case .downloading: "The on-device model is still downloading."
        case .paused: "The model download is paused. Resume it in Settings → Local Intelligence."
        case .verifying, .loading, .testing: "The on-device model is getting ready."
        case .ready: "The on-device model is ready."
        case let .failed(failure): "Setting up the on-device model failed: \(failure.summary)"
        case let .runtimeUnavailable(reason), let .demonstration(reason): reason.explanation
        }
    }
}

extension IntelligenceFailure: Error {}

private extension Duration {
    var totalSeconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}

// MARK: - Integrity and diagnostics

/// What the installed files have been shown to be. Independent of whether the model can be loaded.
enum IntegrityState: Equatable, Sendable {
    case notChecked
    /// Every file matched its pinned SHA-256 before it was given its final name.
    case verifiedAtInstall
    case verified(Date)
    case failed(files: [String])

    var title: String {
        switch self {
        case .notChecked: "Not checked"
        case .verifiedAtInstall: "Verified when installed"
        case let .verified(date): "Verified \(date.formatted(date: .abbreviated, time: .shortened))"
        case let .failed(files): "Failed: \(files.joined(separator: ", "))"
        }
    }
}

/// Everything needed to understand the on-device intelligence state, without personal data and
/// without file paths. Safe to show and to copy into a support request when the owner chooses.
struct IntelligenceDiagnostics: Equatable, Sendable {
    var appVersion: String
    var build: String
    var environment: String
    var engine: String
    var runtime: String
    var modelIdentifier: String
    var modelRevision: String
    var download: String
    var integrity: String
    var load: String
    var readiness: String
    var errorCategory: String?
    var errorCode: String?

    var text: String {
        var lines = [
            "AiNanBan \(appVersion) (build \(build))",
            "Environment: \(environment)",
            "Engine: \(engine)",
            "Runtime: \(runtime)",
            "Model: \(modelIdentifier)",
            "Revision: \(modelRevision)",
            "Download: \(download)",
            "Integrity: \(integrity)",
            "Load: \(load)",
            "Readiness: \(readiness)",
        ]
        if let errorCategory { lines.append("Error category: \(errorCategory)") }
        if let errorCode { lines.append("Error code: \(errorCode)") }
        return lines.joined(separator: "\n")
    }
}

extension IntelligenceStore {
    var canConverse: Bool { phase.canConverse }

    /// Re-hashes the installed files. Works wherever the files exist, including where the model cannot
    /// be loaded, and changes nothing on disk.
    func verifyInstalledFiles() {
        guard job == nil, let model = installedModel else { return }
        isVerifyingFiles = true
        Task {
            defer { isVerifyingFiles = false }
            do {
                let corrupt = try await storage.corruptFiles(in: model, directory: storage.installDirectory(for: model))
                integrity = corrupt.isEmpty ? .verified(.now) : .failed(files: corrupt.map(\.file))
            } catch {
                integrity = .failed(files: ["could not read files: \(error.localizedDescription)"])
            }
        }
    }

    var diagnostics: IntelligenceDiagnostics {
        let model = installedModel ?? selection?.model
        let failure: IntelligenceFailure? = if case let .failed(value) = phase { value } else { nil }
        let compatibilityCategory: FailureCategory? = switch selection?.compatibility {
        case .notEnoughMemory?: .memory
        case .notEnoughStorage?: .storage
        default: nil
        }
        let category: FailureCategory? = failure?.category
            ?? runtime.unavailability?.category
            ?? compatibilityCategory

        let download: String
        if let model, storage.isInstalled(model) {
            download = "Complete (\(model.downloadBytes.formatted(.byteCount(style: .file))))"
        } else if let model, storage.stagedBytes(for: model) > 0 {
            download = "Partial (\(storage.stagedBytes(for: model).formatted(.byteCount(style: .file))) of \(model.downloadBytes.formatted(.byteCount(style: .file))))"
        } else {
            download = "Not started"
        }

        let runtimeText: String = switch runtime.unavailability {
        case .simulator?: "Unavailable: the simulator cannot run the on-device model"
        case .noMetalDevice?: "Unavailable: no Metal device"
        case nil: "Available"
        }
        let loadText: String = runtime.supportsRealInference ? (isLoadedInMemory ? "Loaded" : "Not loaded") : "Not applicable in this environment"
        let readiness: String = switch phase {
        case .ready: "Inference ready"
        case .demonstration: "Demonstration mode (no language model)"
        case .runtimeUnavailable: "Runtime unavailable"
        case .unsupported: "Model incompatible with this device"
        case .failed: "Needs attention"
        case .checking: "Checking"
        case .needsConfirmation: "Waiting for the download to be approved"
        case .waitingForWiFi: "Waiting for Wi-Fi"
        case .downloading: "Downloading"
        case .paused: "Download paused"
        case .verifying: "Verifying files"
        case .loading: "Loading the model"
        case .testing: "Testing the model"
        }

        return IntelligenceDiagnostics(
            appVersion: AppInfo.version,
            build: AppInfo.build,
            environment: runtime.environment.title,
            engine: runtime.engineKind.title,
            runtime: runtimeText,
            modelIdentifier: model?.id ?? "none",
            modelRevision: model?.version ?? "none",
            download: download,
            integrity: integrity.title,
            load: loadText,
            readiness: readiness,
            errorCategory: category?.title,
            errorCode: failure?.code
        )
    }
}
