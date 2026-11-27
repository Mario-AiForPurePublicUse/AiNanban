import Foundation

/// A transfer that failed, with the stage and the underlying code so the cause is never hidden.
struct TransferFailure: LocalizedError, Equatable, Sendable {
    let file: String
    let code: String
    let detail: String
    /// Worth retrying automatically (lost connection, server error). Not for 4xx or disk errors.
    let isTransient: Bool

    var errorDescription: String? {
        "Downloading \(file) failed (\(code)): \(detail)"
    }

    static func from(_ error: Error, file: String) -> TransferFailure {
        if let failure = error as? TransferFailure { return failure }
        let ns = error as NSError
        let transientCodes: Set<Int> = [
            NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut, NSURLErrorNotConnectedToInternet,
            NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed,
            NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff, NSURLErrorCallIsActive,
        ]
        return TransferFailure(
            file: file,
            code: "\(ns.domain) \(ns.code)",
            detail: ns.localizedDescription,
            isTransient: ns.domain == NSURLErrorDomain && transientCodes.contains(ns.code)
        )
    }
}

/// Downloads one file into `destination`, continuing from whatever bytes are already there.
///
/// Resuming uses an HTTP `Range` request, so a partial file survives the app being killed, the
/// network dropping or the phone restarting. If the server ignores the range it sends the whole
/// file, and the partial is discarded and rewritten from the start. Bytes are written as they
/// arrive, so memory use stays flat regardless of file size.
final class ResumableDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let source: URL
    private let destination: URL
    private let expectedBytes: Int64
    private let configuration: URLSessionConfiguration
    private let onProgress: @Sendable (Int64) -> Void
    private let onWaiting: @Sendable () -> Void
    private let queue: OperationQueue

    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var handle: FileHandle?
    private var written: Int64 = 0
    private var reported: Int64 = 0
    private var failure: TransferFailure?
    private var isCancelled = false

    /// - Parameters:
    ///   - expectedBytes: the pinned size of the finished file.
    ///   - onProgress: total bytes of this file on disk, throttled to roughly every 256 KB.
    ///   - onWaiting: the system is waiting for a usable connection (for example, for Wi-Fi).
    init(
        source: URL,
        destination: URL,
        expectedBytes: Int64,
        configuration: URLSessionConfiguration,
        onProgress: @escaping @Sendable (Int64) -> Void,
        onWaiting: @escaping @Sendable () -> Void
    ) {
        self.source = source
        self.destination = destination
        self.expectedBytes = expectedBytes
        self.configuration = configuration
        self.onProgress = onProgress
        self.onWaiting = onWaiting
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        super.init()
    }

    private var name: String { destination.deletingPathExtension().lastPathComponent }

    func run() async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                begin(continuation)
            }
        } onCancel: {
            cancel()
        }
    }

    private func cancel() {
        lock.lock()
        isCancelled = true
        let task = task
        lock.unlock()
        task?.cancel()
    }

    private func begin(_ continuation: CheckedContinuation<Void, Error>) {
        lock.lock()
        defer { lock.unlock() }
        if isCancelled {
            continuation.resume(throwing: CancellationError())
            return
        }
        do {
            let fm = FileManager.default
            if !fm.fileExists(atPath: destination.path) {
                guard fm.createFile(atPath: destination.path, contents: nil) else {
                    throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: destination.path])
                }
            }
            let existing = (try fm.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)?.int64Value ?? 0
            let file = try FileHandle(forWritingTo: destination)
            var start = existing
            if existing > expectedBytes {
                try file.truncate(atOffset: 0)
                start = 0
            }
            try file.seekToEnd()
            if start == expectedBytes {
                try file.close()
                continuation.resume()
                return
            }
            handle = file
            written = start
            reported = start
        } catch {
            continuation.resume(throwing: TransferFailure(
                file: name, code: "file-open", detail: error.localizedDescription, isTransient: false
            ))
            return
        }

        self.continuation = continuation
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        self.session = session
        var request = URLRequest(url: source)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if written > 0 { request.setValue("bytes=\(written)-", forHTTPHeaderField: "Range") }
        let task = session.dataTask(with: request)
        self.task = task
        task.resume()
    }

    // MARK: URLSessionDataDelegate (runs on `queue`, one callback at a time)

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        lock.lock()
        defer { lock.unlock() }
        guard let http = response as? HTTPURLResponse else {
            record(code: "not-http", detail: "The server's reply was not an HTTP response.", transient: false)
            completionHandler(.cancel)
            return
        }
        switch http.statusCode {
        case 200:
            if written > 0 {
                // The server ignored the Range header and is sending the whole file again.
                do {
                    try handle?.truncate(atOffset: 0)
                    try handle?.seek(toOffset: 0)
                    written = 0
                    reported = 0
                } catch {
                    record(code: "file-reset", detail: error.localizedDescription, transient: false)
                    completionHandler(.cancel)
                    return
                }
            }
            completionHandler(.allow)
        case 206:
            let range = http.value(forHTTPHeaderField: "Content-Range") ?? "none"
            guard range.hasPrefix("bytes \(written)-") else {
                record(code: "content-range", detail: "Asked to resume at byte \(written) but the server answered Content-Range: \(range).", transient: false)
                completionHandler(.cancel)
                return
            }
            completionHandler(.allow)
        default:
            record(
                code: "http-\(http.statusCode)",
                detail: HTTPURLResponse.localizedString(forStatusCode: http.statusCode),
                transient: http.statusCode >= 500 || http.statusCode == 429
            )
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        defer { lock.unlock() }
        guard failure == nil, let handle else { return }
        do {
            try handle.write(contentsOf: data)
        } catch {
            record(code: "file-write", detail: error.localizedDescription, transient: false)
            dataTask.cancel()
            return
        }
        written += Int64(data.count)
        if written - reported >= 262_144 || written == expectedBytes {
            reported = written
            onProgress(written)
        }
    }

    func urlSession(_ session: URLSession, taskIsWaitingForConnectivity task: URLSessionTask) {
        onWaiting()
    }

    /// The download may be redirected to a CDN, but never to an unencrypted address. Only the host
    /// is reported: the full address carries a signed token.
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard request.url?.scheme?.lowercased() == "https" else {
            lock.lock()
            record(
                code: "insecure-redirect",
                detail: "The server redirected to \(request.url?.host ?? "an unknown host") without encryption.",
                transient: false
            )
            lock.unlock()
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let continuation = continuation
        self.continuation = nil
        do {
            try handle?.close()
        } catch {
            record(code: "file-close", detail: error.localizedDescription, transient: false)
        }
        handle = nil

        var result: Error?
        if let failure {
            result = failure
        } else if isCancelled {
            result = CancellationError()
        } else if let error {
            result = TransferFailure.from(error, file: name)
        } else if written != expectedBytes {
            result = TransferFailure(
                file: name, code: "size-mismatch",
                detail: "Received \(written) of \(expectedBytes) bytes.", isTransient: true
            )
        }
        let session = self.session
        self.session = nil
        lock.unlock()

        session?.finishTasksAndInvalidate()
        if let result { continuation?.resume(throwing: result) } else { continuation?.resume() }
    }

    /// Caller holds `lock`. Keeps the first failure, which is the root cause.
    private func record(code: String, detail: String, transient: Bool) {
        guard failure == nil else { return }
        failure = TransferFailure(file: name, code: code, detail: detail, isTransient: transient)
    }
}
