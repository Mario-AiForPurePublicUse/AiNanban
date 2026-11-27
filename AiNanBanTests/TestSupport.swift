import CryptoKit
import Foundation
import XCTest
@testable import AiNanBan

/// A tiny two-file model with real hashes, so the whole install pipeline can run in a test.
enum Fixture {
    static func bytes(_ count: Int, seed: Int) -> Data {
        Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ seed) })
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static let small = bytes(10, seed: 1)
    static let large = bytes(300_000, seed: 3)

    static func model(revision: String = "rev1", memory: UInt64 = 1) -> ApprovedModel {
        ApprovedModel(
            id: "test-model",
            displayName: "Test model",
            repository: "example/test-model",
            revision: revision,
            files: [
                ModelFileSpec(path: "config.json", bytes: Int64(small.count), sha256: sha256(small)),
                ModelFileSpec(path: "model.safetensors", bytes: Int64(large.count), sha256: sha256(large)),
            ],
            minimumMemoryBytes: memory,
            license: ModelLicense(
                name: "Test",
                termsURL: URL(string: "https://example.com/terms")!,
                usePolicyURL: URL(string: "https://example.com/policy")!
            )
        )
    }

    /// What the stub server holds for each file name.
    static let contents: [String: Data] = ["config.json": small, "model.safetensors": large]

    static func temporaryDirectory(_ name: String = UUID().uuidString) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "AiNanBanTests-\(name)", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

/// A URL protocol that serves files from memory, honouring `Range`, so downloads can be tested
/// without a network.
final class StubProtocol: URLProtocol, @unchecked Sendable {
    struct Reply {
        var status = 200
        var headers: [String: String] = [:]
        var body = Data()
        /// Deliver only this many bytes, then drop the connection.
        var dropAfter: Int?
        /// Answer with a redirect to this address instead of a body.
        var redirectTo: URL?
    }

    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> Reply)?
    nonisolated(unsafe) static var requests: [URLRequest] = []
    private static let lock = NSLock()

    static func reset(_ handler: @escaping @Sendable (URLRequest) -> Reply) {
        lock.lock()
        self.handler = handler
        requests = []
        lock.unlock()
    }

    static func requests(for file: String) -> [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return requests.filter { $0.url?.lastPathComponent == file }
    }

    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return configuration
    }

    /// A server that has every fixture file and supports resuming.
    static let honestServer: @Sendable (URLRequest) -> Reply = { request in
        guard let name = request.url?.lastPathComponent, let data = Fixture.contents[name] else { return Reply(status: 404) }
        if let range = request.value(forHTTPHeaderField: "Range"), range.hasPrefix("bytes="),
           let start = Int(range.dropFirst(6).split(separator: "-").first ?? "") {
            return Reply(
                status: 206,
                headers: ["Content-Range": "bytes \(start)-\(data.count - 1)/\(data.count)"],
                body: data.dropFirst(start)
            )
        }
        return Reply(status: 200, body: data)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.requests.append(request)
        let handler = Self.handler
        Self.lock.unlock()

        guard let handler, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let reply = handler(request)
        if let target = reply.redirectTo {
            let redirect = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: redirect)
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        // A real server's bytes arrive after its headers. Without a pause the session can see
        // the end of the connection before it has handed over the data that came first.
        Thread.sleep(forTimeInterval: 0.02)

        let body = reply.dropAfter.map { reply.body.prefix($0) } ?? reply.body
        var offset = body.startIndex
        while offset < body.endIndex {
            let end = min(offset + 65_536, body.endIndex)
            client?.urlProtocol(self, didLoad: Data(body[offset..<end]))
            offset = end
        }
        Thread.sleep(forTimeInterval: 0.05)
        if reply.dropAfter != nil {
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
        } else {
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}

/// An engine that answers from a script. No model, no GPU.
actor FakeEngine: InferenceEngine {
    var loaded = false
    var loadError: Error?
    var chunks: [String]
    var delayPerChunk: Duration = .zero
    private(set) var generations = 0
    private(set) var cancellations = 0
    private(set) var lastMessages: [EngineMessage] = []

    init(chunks: [String] = ["I'm ", "ready."]) {
        self.chunks = chunks
    }

    var isLoaded: Bool { loaded }

    func configure(chunks: [String]? = nil, delay: Duration? = nil, loadError: Error?? = nil) {
        if let chunks { self.chunks = chunks }
        if let delay { delayPerChunk = delay }
        if let loadError { self.loadError = loadError }
    }

    func load(from directory: URL) async throws {
        if let loadError { throw loadError }
        loaded = true
    }

    func unload() { loaded = false }

    private func began(_ messages: [EngineMessage]) -> ([String], Duration) {
        generations += 1
        lastMessages = messages
        return (chunks, delayPerChunk)
    }

    private func wasCancelled() { cancellations += 1 }

    nonisolated func generate(messages: [EngineMessage], options: GenerationOptions) -> AsyncThrowingStream<GenerationEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                let (chunks, delay) = await self.began(messages)
                var count = 0
                for chunk in chunks {
                    if Task.isCancelled { await self.wasCancelled(); continuation.finish(); return }
                    continuation.yield(.text(chunk))
                    count += 1
                    if delay > .zero { try? await Task.sleep(for: delay) }
                }
                continuation.yield(.finished(GenerationMetrics(
                    promptTokens: 5, generatedTokens: chunks.joined().isEmpty ? 0 : count,
                    firstTextSeconds: 0.1, totalSeconds: 0.3, tokensPerSecond: 20, stopReason: .endOfText
                )))
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

extension XCTestCase {
    /// Polls until `condition` holds, failing the test after `timeout` seconds.
    @MainActor
    func eventually(
        timeout: Double = 10,
        _ message: String = "Condition was not met in time",
        file: StaticString = #filePath, line: UInt = #line,
        _ condition: @MainActor () -> Bool
    ) async {
        let deadline = Date.now.addingTimeInterval(timeout)
        while Date.now < deadline {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTFail(message, file: file, line: line)
    }
}
