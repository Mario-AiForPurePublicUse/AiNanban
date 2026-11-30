import XCTest
@testable import AiNanBan

@MainActor
final class IntelligenceStoreTests: XCTestCase {
    private var directory: URL!
    private var storage: ModelStorage!
    private var network: NetworkMonitor!
    private var engine: FakeEngine!
    private let model = Fixture.model()

    override func setUpWithError() throws {
        directory = try Fixture.temporaryDirectory()
        storage = ModelStorage(root: directory.appending(path: "Models", directoryHint: .isDirectory))
        network = NetworkMonitor(startsMonitoring: false)
        engine = FakeEngine()
        StubProtocol.reset(StubProtocol.honestServer)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeStore(memory: UInt64 = 8_000_000_000, freeStorage: Int64 = 50_000_000_000) -> IntelligenceStore {
        var downloader = ModelDownloader(storage: storage)
        downloader.retryDelays = [.milliseconds(1)]
        downloader.makeConfiguration = { _ in StubProtocol.configuration() }
        return IntelligenceStore(
            engine: engine,
            runtime: .testingMLX,
            storage: storage,
            downloader: downloader,
            network: network,
            recordDirectory: directory.appending(path: "Device", directoryHint: .isDirectory),
            catalog: [model],
            capability: { DeviceCapability(memoryBytes: memory, freeStorageBytes: freeStorage) }
        )
    }

    func testAFreshDeviceWaitsForTheOwnersAgreement() {
        let store = makeStore()
        XCTAssertEqual(store.phase, .needsConfirmation)
        XCTAssertFalse(store.isReady)
        XCTAssertEqual(store.selection?.model, model)
    }

    func testDownloadsVerifiesLoadsAndProvesTheModelBeforeReady() async throws {
        let store = makeStore()
        store.confirmInstall()
        await eventually { store.isReady }

        guard case let .ready(result) = store.phase else { return XCTFail("Expected ready, got \(store.phase)") }
        XCTAssertEqual(result.reply, "I'm ready.")
        XCTAssertGreaterThan(result.generatedTokens, 0)
        XCTAssertEqual(result.revision, model.revision)
        XCTAssertTrue(storage.isInstalled(model))
        XCTAssertEqual(store.installed?.revision, model.revision)
        let loaded = await engine.loaded
        let generations = await engine.generations
        XCTAssertTrue(loaded, "the model stays loaded for later requests")
        XCTAssertEqual(generations, 1, "exactly one test inference")
    }

    func testNotReadyWhenTheTestInferenceProducesNothing() async throws {
        await engine.configure(chunks: [""])
        let store = makeStore()
        store.confirmInstall()
        await eventually {
            if case .failed = store.phase { true } else { false }
        }
        guard case let .failed(failure) = store.phase else { return XCTFail("Expected a failure") }
        XCTAssertEqual(failure.stage, "running the test inference")
        XCTAssertEqual(failure.code, "empty-reply")
        XCTAssertFalse(store.isReady, "an unproven model never makes the assistant ready")
    }

    func testReportsTheRealLoadFailure() async throws {
        struct LoadProblem: LocalizedError { var errorDescription: String? { "weights are unreadable" } }
        await engine.configure(loadError: .some(LoadProblem()))
        let store = makeStore()
        store.confirmInstall()
        await eventually {
            if case .failed = store.phase { true } else { false }
        }
        guard case let .failed(failure) = store.phase else { return XCTFail("Expected a failure") }
        XCTAssertEqual(failure.stage, "loading the model")
        XCTAssertTrue(failure.message.contains("weights are unreadable"), failure.message)
    }

    func testWaitsForWiFiOnAMeteredNetworkUntilTheOwnerAllowsCellular() async throws {
        network.isExpensive = true
        let store = makeStore()
        store.confirmInstall()
        await eventually { store.phase == .waitingForWiFi }
        XCTAssertTrue(StubProtocol.requests.isEmpty, "nothing is downloaded while waiting for Wi-Fi")

        store.allowCellular()
        await eventually { store.isReady }
        XCTAssertFalse(StubProtocol.requests.isEmpty)
    }

    func testStartsByItselfWhenWiFiArrives() async throws {
        network.isExpensive = true
        let store = makeStore()
        store.confirmInstall()
        await eventually { store.phase == .waitingForWiFi }

        network.isExpensive = false
        await eventually(timeout: 15) { store.isReady }
    }

    func testRefusesADeviceThatCannotRunTheModel() {
        let store = makeStore(memory: 0)
        XCTAssertEqual(store.phase, .unsupported(.notEnoughMemory(available: 0, required: 1)))
        store.confirmInstall()
        XCTAssertEqual(store.phase, .unsupported(.notEnoughMemory(available: 0, required: 1)), "confirming cannot override incompatibility")
        XCTAssertTrue(StubProtocol.requests.isEmpty)
    }

    func testReportsMissingStorageBeforeDownloading() {
        let store = makeStore(freeStorage: 10)
        guard case let .unsupported(.notEnoughStorage(available, required)) = store.phase else {
            return XCTFail("Expected a storage shortfall, got \(store.phase)")
        }
        XCTAssertEqual(available, 10)
        XCTAssertEqual(required, model.requiredFreeBytes)
    }

    func testRecoversAfterARestartWithoutDownloadingAgain() async throws {
        let first = makeStore()
        first.confirmInstall()
        await eventually { first.isReady }
        StubProtocol.reset(StubProtocol.honestServer)

        // A new store reads the same files and record, as after the app is relaunched.
        let second = makeStore()
        await eventually { second.isReady }
        XCTAssertTrue(StubProtocol.requests.isEmpty, "an installed, proven model is not downloaded again")
    }

    func testResumesAnAgreedDownloadAfterARestart() async throws {
        // Run 1: the connection drops 100,000 bytes in, and the server then stays down.
        let served = LockedBox(0)
        StubProtocol.reset { request in
            guard request.url?.lastPathComponent == "model.safetensors" else { return StubProtocol.honestServer(request) }
            if served.mutate({ $0 += 1; return $0 }) == 1 {
                var reply = StubProtocol.honestServer(request)
                reply.dropAfter = 100_000
                return reply
            }
            return .init(status: 503)
        }
        let first = makeStore()
        first.confirmInstall()
        await eventually(timeout: 15) { if case .failed = first.phase { true } else { false } }
        first.pause()

        // Run 2: the app restarts and the network works.
        StubProtocol.reset(StubProtocol.honestServer)
        let second = makeStore()
        guard case let .paused(progress) = second.phase else { return XCTFail("Expected a paused download, got \(second.phase)") }
        XCTAssertGreaterThan(progress.receivedBytes, 100_000, "the saved bytes count towards progress")

        second.resumeIfApproved()
        await eventually { second.isReady }
        let ranges = StubProtocol.requests(for: "model.safetensors").compactMap { $0.value(forHTTPHeaderField: "Range") }
        XCTAssertEqual(ranges, ["bytes=100000-"])
    }

    func testForgetsAnInstallWhoseFilesWereDeleted() async throws {
        let first = makeStore()
        first.confirmInstall()
        await eventually { first.isReady }
        try FileManager.default.removeItem(at: storage.installDirectory(for: model).appending(path: "model.safetensors"))

        let second = makeStore()
        XCTAssertFalse(second.isReady)
        XCTAssertNil(second.installed)
    }

    func testRepairReplacesOnlyTheDamagedFile() async throws {
        let store = makeStore()
        store.confirmInstall()
        await eventually { store.isReady }

        var damaged = Fixture.large
        damaged[500] ^= 0x55
        try damaged.write(to: storage.installDirectory(for: model).appending(path: "model.safetensors"))
        StubProtocol.reset(StubProtocol.honestServer)

        store.repair()
        await eventually(timeout: 15) { StubProtocol.requests.count >= 1 && store.isReady }
        XCTAssertEqual(StubProtocol.requests(for: "model.safetensors").count, 1)
        XCTAssertTrue(StubProtocol.requests(for: "config.json").isEmpty, "the healthy file is kept")
        let digest = try await FileDigest.sha256Hex(of: storage.installDirectory(for: model).appending(path: "model.safetensors"))
        XCTAssertEqual(digest, model.files[1].sha256)
    }

    func testRemoveDeletesTheFilesAndAsksAgain() async throws {
        let store = makeStore()
        store.confirmInstall()
        await eventually { store.isReady }

        store.remove()
        await eventually { store.phase == .needsConfirmation }
        XCTAssertEqual(storage.usedBytes(), 0)
        XCTAssertNil(store.installed)
    }

    func testReadyEngineRefusesWhenNothingIsInstalled() async {
        let store = makeStore()
        do {
            _ = try await store.readyEngine()
            XCTFail("Nothing is installed")
        } catch let error as IntelligenceError {
            XCTAssertTrue(error.localizedDescription.contains("isn't installed"), error.localizedDescription)
        } catch {
            XCTFail("Unexpected error \(error)")
        }
    }
}
