import Foundation

/// Fetches every file of an approved model into its staging directory, verifying each file
/// against the pinned SHA-256 before it is given its final name.
///
/// A file is only ever present under its final name when it is complete and verified, so an
/// interrupted run can be restarted: finished files are skipped and the one in progress is
/// continued from its `.part` file.
struct ModelDownloader: Sendable {
    let storage: ModelStorage
    var maxAttempts = 3
    var retryDelays: [Duration] = [.seconds(2), .seconds(5)]
    /// Builds the URLSession configuration. Tests replace it to inject a stub protocol.
    var makeConfiguration: @Sendable (_ allowsCellular: Bool) -> URLSessionConfiguration = ModelDownloader.defaultConfiguration

    struct Callbacks: Sendable {
        /// Bytes of the whole model on disk (finished and partial files).
        var progress: @Sendable (Int64) -> Void = { _ in }
        var verifying: @Sendable (String) -> Void = { _ in }
        /// The system is waiting for a usable network.
        var waiting: @Sendable () -> Void = {}
    }

    static func defaultConfiguration(allowsCellular: Bool) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.default
        // Wait for a connection instead of failing, and stay off cellular and Low Data Mode
        // networks unless the owner chose to allow them.
        configuration.waitsForConnectivity = true
        configuration.allowsCellularAccess = allowsCellular
        configuration.allowsExpensiveNetworkAccess = allowsCellular
        configuration.allowsConstrainedNetworkAccess = allowsCellular
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 60 * 60 * 24
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        // The download carries no identity: no cookies sent or kept, no stored credentials.
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        return configuration
    }

    /// Downloads and verifies every file. On return the staging directory is complete.
    func download(_ model: ApprovedModel, allowsCellular: Bool, callbacks: Callbacks) async throws {
        if let unsafe = model.files.first(where: { !$0.hasSafePath }) {
            throw TransferFailure(
                file: unsafe.path, code: "unsafe-path",
                detail: "The file name would write outside the model folder.", isTransient: false
            )
        }
        let staging = storage.stagingDirectory(for: model)
        try storage.prepare(staging)

        // Small files first, so the large weights file is last and progress reflects it.
        let files = model.files.sorted { $0.bytes < $1.bytes }
        var completedBytes: Int64 = 0
        callbacks.progress(storage.stagedBytes(for: model))

        for file in files {
            try Task.checkCancellation()
            let final = staging.appending(path: file.path)
            if storage.size(of: final) == file.bytes {
                completedBytes += file.bytes
                continue
            }
            let part = staging.appending(path: file.path + ".part")
            let finishedBefore = completedBytes
            try await transfer(file, of: model, to: part, allowsCellular: allowsCellular) { fileBytes in
                callbacks.progress(finishedBefore + fileBytes)
            } waiting: {
                callbacks.waiting()
            }

            callbacks.verifying(file.path)
            let actual = try await FileDigest.sha256Hex(of: part)
            guard actual == file.sha256 else {
                // Corrupt bytes are never kept: the next attempt starts this file from zero.
                try? FileManager.default.removeItem(at: part)
                throw IntegrityFailure(file: file.path, expected: file.sha256, actual: actual)
            }
            if FileManager.default.fileExists(atPath: final.path) { try FileManager.default.removeItem(at: final) }
            try FileManager.default.moveItem(at: part, to: final)
            completedBytes += file.bytes
            callbacks.progress(completedBytes)
        }
    }

    private func transfer(
        _ file: ModelFileSpec,
        of model: ApprovedModel,
        to part: URL,
        allowsCellular: Bool,
        progress: @escaping @Sendable (Int64) -> Void,
        waiting: @escaping @Sendable () -> Void
    ) async throws {
        var attempt = 0
        while true {
            attempt += 1
            let download = ResumableDownload(
                source: model.remoteURL(for: file),
                destination: part,
                expectedBytes: file.bytes,
                configuration: makeConfiguration(allowsCellular),
                onProgress: progress,
                onWaiting: waiting
            )
            do {
                try await download.run()
                return
            } catch let failure as TransferFailure where failure.isTransient && attempt < maxAttempts {
                let delay = retryDelays[min(attempt - 1, retryDelays.count - 1)]
                try await Task.sleep(for: delay)
            }
        }
    }
}
