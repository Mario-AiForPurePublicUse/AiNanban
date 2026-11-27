import CryptoKit
import Foundation

enum FileDigest {
    /// SHA-256 of a file as lowercase hex, read in 1 MB pieces on a background task so a
    /// 700 MB model never sits in memory and the main thread is never blocked.
    static func sha256Hex(of url: URL) async throws -> String {
        let task = Task.detached(priority: .utility) { () throws -> String in
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var hasher = SHA256()
            var finished = false
            while !finished {
                try Task.checkCancellation()
                // The pool frees each chunk now; without it a long loop holds every chunk until it ends.
                try autoreleasepool {
                    let chunk = try handle.read(upToCount: 1 << 20) ?? Data()
                    if chunk.isEmpty { finished = true } else { hasher.update(data: chunk) }
                }
            }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }
}

/// A file whose bytes do not match the pinned hash.
struct IntegrityFailure: LocalizedError, Equatable, Sendable {
    let file: String
    let expected: String
    let actual: String

    var errorDescription: String? {
        "\(file) failed verification: expected SHA-256 \(expected), found \(actual)."
    }
}

/// Where model files live and how they are checked. Everything is under Application Support in
/// the app sandbox, excluded from iCloud and device backups (the files can be downloaded again).
///
/// Layout: `Models/<model id>/<revision>.partial/` while downloading, renamed to
/// `Models/<model id>/<revision>/` only when every file is present and verified.
struct ModelStorage: Sendable {
    let root: URL

    init(root: URL = LocalStorage.deviceDirectory.appending(path: "Models", directoryHint: .isDirectory)) {
        self.root = root
    }

    func installDirectory(for model: ApprovedModel) -> URL {
        root.appending(path: model.id, directoryHint: .isDirectory)
            .appending(path: model.revision, directoryHint: .isDirectory)
    }

    func stagingDirectory(for model: ApprovedModel) -> URL {
        root.appending(path: model.id, directoryHint: .isDirectory)
            .appending(path: "\(model.revision).partial", directoryHint: .isDirectory)
    }

    func prepare(_ directory: URL) throws {
        // Readable once the phone has been unlocked after boot, so a model can load while the
        // app works in the background, but encrypted at rest until then.
        let attributes: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: attributes)
        var base = root
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true, attributes: attributes)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try base.setResourceValues(values)
    }

    /// Cheap check used at launch: every file is present at its pinned size.
    func isInstalled(_ model: ApprovedModel) -> Bool {
        let directory = installDirectory(for: model)
        return model.files.allSatisfy { size(of: directory.appending(path: $0.path)) == $0.bytes }
    }

    /// Full check: re-reads every file and compares SHA-256. Returns the files that fail.
    func corruptFiles(in model: ApprovedModel, directory: URL) async throws -> [IntegrityFailure] {
        var failures: [IntegrityFailure] = []
        for file in model.files {
            let url = directory.appending(path: file.path)
            guard size(of: url) == file.bytes else {
                failures.append(IntegrityFailure(file: file.path, expected: file.sha256, actual: "missing or wrong size"))
                continue
            }
            let actual = try await FileDigest.sha256Hex(of: url)
            if actual != file.sha256 {
                failures.append(IntegrityFailure(file: file.path, expected: file.sha256, actual: actual))
            }
        }
        return failures
    }

    /// Moves a finished staging directory into place and deletes any older install of the model.
    func promote(_ model: ApprovedModel) throws {
        let staging = stagingDirectory(for: model)
        let destination = installDirectory(for: model)
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
        try fm.moveItem(at: staging, to: destination)
        // Older revisions of the same model are no longer needed.
        let family = destination.deletingLastPathComponent()
        for entry in try fm.contentsOfDirectory(at: family, includingPropertiesForKeys: nil)
        where entry.lastPathComponent != model.revision {
            try fm.removeItem(at: entry)
        }
    }

    func removeAll() throws {
        guard FileManager.default.fileExists(atPath: root.path) else { return }
        try FileManager.default.removeItem(at: root)
    }

    func removeStaging(for model: ApprovedModel) throws {
        let staging = stagingDirectory(for: model)
        guard FileManager.default.fileExists(atPath: staging.path) else { return }
        try FileManager.default.removeItem(at: staging)
    }

    /// Bytes this model's staging directory already holds (finished files and partial ones).
    func stagedBytes(for model: ApprovedModel) -> Int64 {
        directorySize(stagingDirectory(for: model))
    }

    /// All bytes the model store uses on disk.
    func usedBytes() -> Int64 {
        directorySize(root)
    }

    func size(of url: URL) -> Int64? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let number = attributes[.size] as? NSNumber else { return nil }
        return number.int64Value
    }

    private func directorySize(_ directory: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: [.fileSizeKey], options: []
        ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }
}
