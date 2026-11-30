import XCTest
@testable import AiNanBan

/// The reported failure: "Loading the model failed … MLX is not linked in this scratch build", and
/// the crash behind it. A real MLX call on the simulator aborts the process, so the runtime must be
/// assessed first and a model that is already installed must survive an environment that cannot run it.
final class RuntimeSelectionTests: XCTestCase {
    // MARK: Selection rule

    func testTheSimulatorNeverSelectsMLX() {
        let runtime = InferenceRuntime.assess(environment: .simulator, hasMetalDevice: true)
        XCTAssertEqual(runtime.engineKind, .demonstration)
        XCTAssertEqual(runtime.unavailability, .simulator)
        XCTAssertFalse(runtime.supportsRealInference)
        XCTAssertTrue(runtime.isDemonstration)
    }

    func testAPhysicalDeviceNeverSelectsTheDemonstrationEngine() {
        let runtime = InferenceRuntime.assess(environment: .physicalDevice, hasMetalDevice: true)
        XCTAssertEqual(runtime.engineKind, .mlx)
        XCTAssertNil(runtime.unavailability)
        XCTAssertTrue(runtime.supportsRealInference)
        XCTAssertFalse(runtime.isDemonstration)
    }

    func testADeviceWithoutMetalSelectsNothingAndSaysWhy() {
        let runtime = InferenceRuntime.assess(environment: .physicalDevice, hasMetalDevice: false)
        XCTAssertEqual(runtime.engineKind, .unavailable)
        XCTAssertEqual(runtime.unavailability, .noMetalDevice)
        XCTAssertFalse(runtime.supportsRealInference)
        XCTAssertFalse(runtime.isDemonstration)
    }

    func testTheRunningProcessIsIdentifiedByHowItWasBuilt() {
        #if targetEnvironment(simulator)
        XCTAssertEqual(ExecutionEnvironment.current, .simulator)
        XCTAssertEqual(InferenceRuntime.current.engineKind, .demonstration)
        #else
        XCTAssertEqual(ExecutionEnvironment.current, .physicalDevice)
        XCTAssertNotEqual(InferenceRuntime.current.engineKind, .demonstration)
        #endif
    }

    func testEveryEnvironmentSelectsExactlyTheEngineItsRuntimeCallsFor() {
        XCTAssertTrue(InferenceEngineFactory.make(for: .assess(environment: .physicalDevice, hasMetalDevice: true)) is MLXInferenceEngine)
        XCTAssertTrue(InferenceEngineFactory.make(for: .assess(environment: .physicalDevice, hasMetalDevice: false)) is UnavailableEngine)
        #if targetEnvironment(simulator)
        XCTAssertTrue(InferenceEngineFactory.make(for: .assess(environment: .simulator, hasMetalDevice: true)) is DemonstrationEngine)
        #else
        XCTAssertTrue(InferenceEngineFactory.make(for: .assess(environment: .simulator, hasMetalDevice: true)) is UnavailableEngine,
                      "a device build has no demonstration engine to select")
        #endif
    }

    // MARK: The engines

    func testTheRealEngineRefusesTheSimulatorInsteadOfCrashing() async {
        #if targetEnvironment(simulator)
        // Without the guard this call aborts the process. Reaching the assertion is the test.
        do {
            try await MLXInferenceEngine().load(from: FileManager.default.temporaryDirectory)
            XCTFail("loading must be refused on the simulator")
        } catch {
            guard case .runtimeUnavailable(.simulator)? = error as? EngineError else { return XCTFail("\(error)") }
        }
        // Unloading an engine that never loaded must not initialise Metal either.
        await MLXInferenceEngine().unload()
        #endif
    }

    func testAnUnavailableEngineFailsWithTheRealReasonAndNeverAnswers() async {
        let engine = UnavailableEngine(reason: .noMetalDevice)
        let loaded = await engine.isLoaded
        XCTAssertFalse(loaded)
        do { try await engine.load(from: FileManager.default.temporaryDirectory); XCTFail() } catch {
            XCTAssertEqual((error as? EngineError)?.errorDescription, RuntimeUnavailability.noMetalDevice.explanation)
        }
        do {
            for try await _ in engine.generate(messages: [], options: GenerationOptions()) { XCTFail("must not answer") }
            XCTFail("must fail")
        } catch {
            guard case .runtimeUnavailable? = error as? EngineError else { return XCTFail("\(error)") }
        }
    }

    func testTheSimulatorMessageIsTheOneTheOwnerShouldSee() {
        XCTAssertEqual(
            RuntimeUnavailability.simulator.explanation,
            "Local intelligence requires a compatible physical iPhone. This simulator is using development demonstration mode."
        )
    }

    // MARK: The store

    @MainActor
    final class Harness {
        let directory: URL
        let storage: ModelStorage
        let model = Fixture.model()
        let network = NetworkMonitor(startsMonitoring: false)

        init() throws {
            directory = try Fixture.temporaryDirectory()
            storage = ModelStorage(root: directory.appending(path: "Models", directoryHint: .isDirectory))
            StubProtocol.reset(StubProtocol.honestServer)
        }

        func store(_ runtime: InferenceRuntime, engine: FakeEngine = FakeEngine()) -> IntelligenceStore {
            var downloader = ModelDownloader(storage: storage)
            downloader.retryDelays = [.milliseconds(1)]
            downloader.makeConfiguration = { _ in StubProtocol.configuration() }
            return IntelligenceStore(
                engine: engine, runtime: runtime, storage: storage, downloader: downloader, network: network,
                recordDirectory: directory.appending(path: "Device", directoryHint: .isDirectory), catalog: [model],
                capability: { DeviceCapability(memoryBytes: 8_000_000_000, freeStorageBytes: 50_000_000_000) }
            )
        }

        deinit { try? FileManager.default.removeItem(at: directory) }
    }

    private let simulator = InferenceRuntime.assess(environment: .simulator, hasMetalDevice: true)

    @MainActor
    func testTheSimulatorDownloadsNothingAndLoadsNothing() async throws {
        let h = try Harness()
        let engine = FakeEngine()
        let store = h.store(simulator, engine: engine)
        guard case .demonstration(.simulator) = store.phase else { return XCTFail("\(store.phase)") }
        XCTAssertTrue(store.phase.canConverse)
        XCTAssertFalse(store.isReady, "demonstration mode is not real inference")

        store.confirmInstall()
        store.resume()
        store.retry()
        store.runTest()
        store.resumeIfApproved()
        try await Task.sleep(for: .milliseconds(150))

        XCTAssertTrue(StubProtocol.requests.isEmpty, "no model is downloaded where it cannot run")
        let loaded = await engine.loaded
        XCTAssertFalse(loaded)
        XCTAssertFalse(h.storage.isInstalled(h.model))
    }

    @MainActor
    func testAVerifiedModelSurvivesAnEnvironmentThatCannotRunIt() async throws {
        let h = try Harness()
        // A real install on a capable runtime, as happened when the model was downloaded on the owner's Mac.
        let capable = h.store(.testingMLX)
        capable.confirmInstall()
        await eventually { capable.isReady }
        let before = try FileManager.default.contentsOfDirectory(atPath: h.storage.installDirectory(for: h.model).path).sorted()
        StubProtocol.reset(StubProtocol.honestServer)

        // The same files and record opened where MLX cannot run: the situation that crashed at launch.
        let engine = FakeEngine()
        let store = h.store(simulator, engine: engine)
        guard case .demonstration(.simulator) = store.phase else { return XCTFail("\(store.phase)") }
        store.repair()
        store.reinstall()
        store.runTest()
        store.retry()
        try await Task.sleep(for: .milliseconds(150))

        XCTAssertTrue(h.storage.isInstalled(h.model), "the verified model is not deleted")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: h.storage.installDirectory(for: h.model).path).sorted(), before)
        XCTAssertNotNil(store.installed, "the install record is kept")
        XCTAssertTrue(StubProtocol.requests.isEmpty, "a valid model is not downloaded again")
        let loaded = await engine.loaded
        let generations = await engine.generations
        XCTAssertFalse(loaded)
        XCTAssertEqual(generations, 0, "nothing was loaded or generated")
        XCTAssertEqual(store.integrity, .verifiedAtInstall)
    }

    @MainActor
    func testAnUnavailableRuntimeIsReportedAsThatAndNotAsAFailedDownload() async throws {
        let h = try Harness()
        let runtime = InferenceRuntime.assess(environment: .physicalDevice, hasMetalDevice: false)
        let store = h.store(runtime)
        guard case .runtimeUnavailable(.noMetalDevice) = store.phase else { return XCTFail("\(store.phase)") }
        XCTAssertFalse(store.phase.canConverse)
        XCTAssertEqual(store.diagnostics.errorCategory, FailureCategory.runtime.title)
        do { _ = try await store.readyEngine(); XCTFail() } catch {
            XCTAssertEqual(error.localizedDescription, RuntimeUnavailability.noMetalDevice.explanation)
        }
    }

    @MainActor
    func testDemonstrationModeServesTheDemonstrationEngineOnly() async throws {
        let h = try Harness()
        let store = h.store(simulator)
        let engine = try await store.readyEngine()
        XCTAssertTrue(engine is FakeEngine, "the injected engine is used; real MLX is never reached")
    }

    @MainActor
    func testFilesCanBeVerifiedInPlaceWithoutLoadingAnything() async throws {
        let h = try Harness()
        let capable = h.store(.testingMLX)
        capable.confirmInstall()
        await eventually { capable.isReady }

        let store = h.store(simulator)
        store.verifyInstalledFiles()
        await eventually { if case .verified = store.integrity { true } else { false } }

        var damaged = Fixture.large
        damaged[10] ^= 0x7f
        let file = h.storage.installDirectory(for: h.model).appending(path: "model.safetensors")
        try damaged.write(to: file)
        store.verifyInstalledFiles()
        await eventually { if case .failed = store.integrity { true } else { false } }
        XCTAssertEqual(try Data(contentsOf: file), damaged, "verification only reads: it never repairs or deletes")
        XCTAssertEqual(store.integrity, .failed(files: ["model.safetensors"]))
    }

    // MARK: Separate states

    @MainActor
    func testDownloadedInstalledLoadedAndReadyAreDistinctStates() async throws {
        let h = try Harness()
        let engine = FakeEngine()
        await engine.configure(loadError: .some(NSError(domain: "test", code: 7, userInfo: [NSLocalizedDescriptionKey: "cannot load"])))
        let store = h.store(.testingMLX, engine: engine)
        store.confirmInstall()
        await eventually { if case .failed = store.phase { true } else { false } }

        // Downloaded and installed, yet not loadable and not ready.
        XCTAssertTrue(h.storage.isInstalled(h.model))
        XCTAssertNotNil(store.installed)
        XCTAssertFalse(store.isReady)
        XCTAssertFalse(store.isLoadedInMemory)
        let diagnostics = store.diagnostics
        XCTAssertTrue(diagnostics.download.hasPrefix("Complete"))
        XCTAssertEqual(diagnostics.integrity, "Verified when installed")
        XCTAssertEqual(diagnostics.load, "Not loaded")
        XCTAssertEqual(diagnostics.readiness, "Needs attention")
        XCTAssertEqual(diagnostics.errorCategory, FailureCategory.modelLoading.title)
    }

    @MainActor
    func testFailuresAreCategorisedByWhatWentWrong() async throws {
        // Network.
        let h = try Harness()
        StubProtocol.reset { _ in .init(status: 503) }
        let network = h.store(.testingMLX)
        network.confirmInstall()
        await eventually(timeout: 15) { if case .failed = network.phase { true } else { false } }
        guard case let .failed(networkFailure) = network.phase else { return XCTFail() }
        XCTAssertEqual(networkFailure.category, .network)

        // Integrity.
        let g = try Harness()
        StubProtocol.reset { request in
            var reply = StubProtocol.honestServer(request)
            if request.url?.lastPathComponent == "model.safetensors" { reply.body = Data(repeating: 9, count: Fixture.large.count) }
            return reply
        }
        let integrity = g.store(.testingMLX)
        integrity.confirmInstall()
        await eventually(timeout: 15) { if case .failed = integrity.phase { true } else { false } }
        guard case let .failed(integrityFailure) = integrity.phase else { return XCTFail() }
        XCTAssertEqual(integrityFailure.category, .integrity)
        XCTAssertEqual(integrityFailure.code, "sha256-mismatch")

        // Inference.
        let i = try Harness()
        let engine = FakeEngine(chunks: [])
        let inference = i.store(.testingMLX, engine: engine)
        StubProtocol.reset(StubProtocol.honestServer)
        inference.confirmInstall()
        await eventually { if case .failed = inference.phase { true } else { false } }
        guard case let .failed(inferenceFailure) = inference.phase else { return XCTFail() }
        XCTAssertEqual(inferenceFailure.category, .inference)
    }

    @MainActor
    func testStorageAndMemoryShortfallsAreCategorised() throws {
        let h = try Harness()
        var downloader = ModelDownloader(storage: h.storage)
        downloader.makeConfiguration = { _ in StubProtocol.configuration() }
        let lowMemory = IntelligenceStore(
            engine: FakeEngine(), runtime: .testingMLX, storage: h.storage, downloader: downloader, network: h.network,
            recordDirectory: h.directory.appending(path: "A", directoryHint: .isDirectory), catalog: [Fixture.model(memory: 9_000_000_000)],
            capability: { DeviceCapability(memoryBytes: 1_000_000_000, freeStorageBytes: 50_000_000_000) }
        )
        XCTAssertEqual(lowMemory.diagnostics.errorCategory, FailureCategory.memory.title)
        XCTAssertEqual(lowMemory.diagnostics.readiness, "Model incompatible with this device")

        let lowStorage = IntelligenceStore(
            engine: FakeEngine(), runtime: .testingMLX, storage: h.storage, downloader: downloader, network: h.network,
            recordDirectory: h.directory.appending(path: "B", directoryHint: .isDirectory), catalog: [Fixture.model()],
            capability: { DeviceCapability(memoryBytes: 8_000_000_000, freeStorageBytes: 10) }
        )
        XCTAssertEqual(lowStorage.diagnostics.errorCategory, FailureCategory.storage.title)
    }

    // MARK: Diagnostics

    @MainActor
    func testSimulatorDiagnosticsNameTheEnvironmentAndTheEngineHonestly() throws {
        let h = try Harness()
        let diagnostics = h.store(simulator).diagnostics
        XCTAssertEqual(diagnostics.environment, "iOS Simulator")
        XCTAssertEqual(diagnostics.engine, "Development demonstration engine (not a language model)")
        XCTAssertTrue(diagnostics.runtime.hasPrefix("Unavailable"))
        XCTAssertEqual(diagnostics.load, "Not applicable in this environment")
        XCTAssertEqual(diagnostics.readiness, "Demonstration mode (no language model)")
        XCTAssertEqual(diagnostics.errorCategory, FailureCategory.runtime.title)
        XCTAssertEqual(diagnostics.appVersion, AppInfo.version)
        XCTAssertEqual(diagnostics.build, AppInfo.build)
    }

    @MainActor
    func testDiagnosticsContainNoFilePathsOrPersonalData() throws {
        let h = try Harness()
        let text = h.store(simulator).diagnostics.text
        for forbidden in ["/Users", "/var/", "Application Support", h.directory.lastPathComponent, "@"] {
            XCTAssertFalse(text.contains(forbidden), "diagnostics must not contain \(forbidden): \(text)")
        }
        XCTAssertTrue(text.contains("Environment: iOS Simulator"))
    }

    // MARK: Demonstration engine

    #if targetEnvironment(simulator)
    func testTheDemonstrationEngineIsLabelledAndDeterministic() async throws {
        let engine = DemonstrationEngine(chunkDelay: .zero)
        try await engine.load(from: FileManager.default.temporaryDirectory)
        var first = "", second = ""
        for try await event in engine.generate(messages: [EngineMessage(role: .user, content: "Hello")], options: GenerationOptions()) {
            if case let .text(text) = event { first += text }
        }
        for try await event in engine.generate(messages: [EngineMessage(role: .user, content: "Hello")], options: GenerationOptions()) {
            if case let .text(text) = event { second += text }
        }
        XCTAssertEqual(first, second)
        XCTAssertTrue(first.hasPrefix(DemonstrationEngine.label), first)
    }

    func testTheDemonstrationEngineStreamsInPiecesAndStopsWhenTheConsumerStops() async throws {
        let engine = DemonstrationEngine(chunkDelay: .milliseconds(5))
        var pieces = 0
        for try await event in engine.generate(messages: [EngineMessage(role: .user, content: "demo:long")], options: GenerationOptions()) {
            if case .text = event { pieces += 1 }
            if pieces == 4 { break }
        }
        XCTAssertEqual(pieces, 4, "the reply is streamed in pieces and breaking out of the loop stops it")
    }

    func testTheDemonstrationEngineCanBeAskedToFail() async {
        let engine = DemonstrationEngine(chunkDelay: .zero)
        do {
            for try await _ in engine.generate(messages: [EngineMessage(role: .user, content: "please demo:error")], options: GenerationOptions()) {}
            XCTFail("the scripted failure must be thrown")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("demo:error"), error.localizedDescription)
        }
    }

    func testTheEnginesMarkerIsPresentOnlyBecauseThisIsASimulatorBuild() {
        XCTAssertEqual(DemonstrationEngine.marker, "AINANBAN_DEMONSTRATION_ENGINE_V1")
    }
    #endif
}
