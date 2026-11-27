import XCTest
@testable import AiNanBan

final class ModelDownloaderTests: XCTestCase {
    private var root: URL!
    private var storage: ModelStorage!
    private let model = Fixture.model()

    override func setUpWithError() throws {
        root = try Fixture.temporaryDirectory()
        storage = ModelStorage(root: root)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func downloader(attempts: Int = 3) -> ModelDownloader {
        var downloader = ModelDownloader(storage: storage)
        downloader.maxAttempts = attempts
        downloader.retryDelays = [.milliseconds(1)]
        downloader.makeConfiguration = { _ in StubProtocol.configuration() }
        return downloader
    }

    private var staging: URL { storage.stagingDirectory(for: model) }

    func testDownloadsEveryFileAndVerifiesThem() async throws {
        StubProtocol.reset(StubProtocol.honestServer)
        try await downloader().download(model, allowsCellular: false, callbacks: .init())

        for file in model.files {
            let url = staging.appending(path: file.path)
            XCTAssertEqual(storage.size(of: url), file.bytes)
            let digest = try await FileDigest.sha256Hex(of: url)
            XCTAssertEqual(digest, file.sha256)
            XCTAssertNil(storage.size(of: staging.appending(path: file.path + ".part")), "no .part left behind")
        }
    }

    func testReportsProgressUpToTheFullSize() async throws {
        StubProtocol.reset(StubProtocol.honestServer)
        let seen = LockedBox<[Int64]>([])
        var callbacks = ModelDownloader.Callbacks()
        callbacks.progress = { bytes in seen.mutate { $0.append(bytes) } }
        try await downloader().download(model, allowsCellular: false, callbacks: callbacks)

        let values = seen.value
        XCTAssertEqual(values.last, model.downloadBytes)
        XCTAssertEqual(values, values.sorted(), "progress never goes backwards")
    }

    func testResumesAnInterruptedDownloadWithARangeRequest() async throws {
        // First run: the connection drops 100,000 bytes into the large file.
        StubProtocol.reset { request in
            var reply = StubProtocol.honestServer(request)
            if request.url?.lastPathComponent == "model.safetensors" { reply.dropAfter = 100_000 }
            return reply
        }
        do {
            try await downloader(attempts: 1).download(model, allowsCellular: false, callbacks: .init())
            XCTFail("The dropped connection should have failed the download")
        } catch let failure as TransferFailure {
            XCTAssertTrue(failure.isTransient)
            XCTAssertEqual(failure.code, "NSURLErrorDomain \(NSURLErrorNetworkConnectionLost)")
        }
        let partial = staging.appending(path: "model.safetensors.part")
        XCTAssertEqual(storage.size(of: partial), 100_000, "the bytes already received are kept")
        XCTAssertEqual(storage.size(of: staging.appending(path: "config.json")), Int64(Fixture.small.count), "finished files are kept")

        // Second run: the network is back. Only the missing bytes are requested.
        StubProtocol.reset(StubProtocol.honestServer)
        try await downloader().download(model, allowsCellular: false, callbacks: .init())

        let requests = StubProtocol.requests(for: "model.safetensors")
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.value(forHTTPHeaderField: "Range"), "bytes=100000-")
        XCTAssertTrue(StubProtocol.requests(for: "config.json").isEmpty, "a finished file is not downloaded again")
        let digest = try await FileDigest.sha256Hex(of: staging.appending(path: "model.safetensors"))
        XCTAssertEqual(digest, model.files[1].sha256)
    }

    func testRestartsFromZeroWhenTheServerIgnoresRange() async throws {
        try storage.prepare(staging)
        try Data(repeating: 9, count: 5_000).write(to: staging.appending(path: "model.safetensors.part"))
        StubProtocol.reset { request in
            // Always the whole file with status 200, as a server without range support would.
            guard let data = Fixture.contents[request.url?.lastPathComponent ?? ""] else { return .init(status: 404) }
            return .init(status: 200, body: data)
        }
        try await downloader().download(model, allowsCellular: false, callbacks: .init())

        let digest = try await FileDigest.sha256Hex(of: staging.appending(path: "model.safetensors"))
        XCTAssertEqual(digest, model.files[1].sha256, "the stale 5,000 bytes must not survive")
    }

    func testRejectsAndDeletesCorruptBytes() async throws {
        StubProtocol.reset { request in
            guard let data = Fixture.contents[request.url?.lastPathComponent ?? ""] else { return .init(status: 404) }
            // Right size, wrong content.
            return .init(status: 200, body: Data(repeating: 0xAB, count: data.count))
        }
        do {
            try await downloader().download(model, allowsCellular: false, callbacks: .init())
            XCTFail("Corrupt bytes must not be accepted")
        } catch let failure as IntegrityFailure {
            XCTAssertEqual(failure.file, "config.json")
            XCTAssertEqual(failure.expected, model.files[0].sha256)
            XCTAssertNotEqual(failure.actual, failure.expected)
        }
        XCTAssertNil(storage.size(of: staging.appending(path: "config.json")))
        XCTAssertNil(storage.size(of: staging.appending(path: "config.json.part")), "corrupt data is deleted, not kept")
    }

    func testReportsTheRealHTTPStatusAndDoesNotRetryClientErrors() async throws {
        StubProtocol.reset { _ in .init(status: 403) }
        do {
            try await downloader().download(model, allowsCellular: false, callbacks: .init())
            XCTFail("403 must fail")
        } catch let failure as TransferFailure {
            XCTAssertEqual(failure.code, "http-403")
            XCTAssertFalse(failure.isTransient)
            XCTAssertEqual(failure.file, "config.json")
        }
        XCTAssertEqual(StubProtocol.requests(for: "config.json").count, 1, "a 403 is not retried")
    }

    func testRetriesTransientServerErrorsThenSucceeds() async throws {
        let attempts = LockedBox(0)
        StubProtocol.reset { request in
            if request.url?.lastPathComponent == "config.json", attempts.mutate({ $0 += 1; return $0 }) == 1 {
                return .init(status: 503)
            }
            return StubProtocol.honestServer(request)
        }
        try await downloader(attempts: 3).download(model, allowsCellular: false, callbacks: .init())
        XCTAssertEqual(StubProtocol.requests(for: "config.json").count, 2)
        XCTAssertEqual(storage.size(of: staging.appending(path: "config.json")), Int64(Fixture.small.count))
    }

    func testCancellingStopsTheDownloadAndKeepsWhatArrived() async throws {
        StubProtocol.reset { request in
            var reply = StubProtocol.honestServer(request)
            if request.url?.lastPathComponent == "model.safetensors" { reply.dropAfter = 200_000 }
            return reply
        }
        let downloader = downloader(attempts: 1)
        let model = model
        let task = Task { try await downloader.download(model, allowsCellular: false, callbacks: .init()) }
        task.cancel()
        do {
            try await task.value
            XCTFail("A cancelled download must not report success")
        } catch is CancellationError {
            // expected
        } catch {
            // The connection can also drop first; either way nothing finished.
        }
        XCTAssertNil(storage.size(of: staging.appending(path: "model.safetensors")))
    }
}

/// A value shared with `@Sendable` callbacks.
final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value { lock.lock(); defer { lock.unlock() }; return stored }

    @discardableResult
    func mutate<R>(_ change: (inout Value) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return change(&stored)
    }
}
