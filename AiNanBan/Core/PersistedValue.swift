import Foundation
import Observation
import OSLog

enum LocalStorage {
    /// Everything about the signed-in customer. Erased on account deletion.
    static var directory: URL {
        URL.applicationSupportDirectory.appending(path: "AiNanBan", directoryHint: .isDirectory)
    }

    /// Things that belong to the device, not to a customer: the downloaded language model and
    /// its install state. Kept when an account is deleted or another customer signs in, so the
    /// 770 MB model is never downloaded twice.
    static var deviceDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "AiNanBanDevice", directoryHint: .isDirectory)
    }

    /// Removes every file this app keeps on the device (used when the account is deleted).
    static func eraseAll() throws {
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        try FileManager.default.removeItem(at: directory)
    }
}

/// One Codable value kept in one JSON file under Application Support, encrypted at rest
/// by iOS file protection. Assigning to `value` writes the file.
@MainActor @Observable
final class PersistedValue<Value: Codable & Equatable> {
    var value: Value {
        didSet { if value != oldValue { save() } }
    }

    /// Set when the file existed but could not be decoded; the default value is used instead.
    private(set) var loadError: String?
    /// Set when the last write to disk failed.
    private(set) var saveError: String?

    @ObservationIgnored private let url: URL
    @ObservationIgnored private let directory: URL
    @ObservationIgnored private let fileName: String
    @ObservationIgnored private let defaultValue: Value
    @ObservationIgnored private var isErasing = false
    /// When true the file is written on a background queue, so a large value never blocks the interface.
    @ObservationIgnored private let background: Bool
    @ObservationIgnored private let writeQueue = DispatchQueue(label: "com.ainanban.persisted-value", qos: .utility)
    /// Set when an unreadable file could not be moved aside; saving would destroy it.
    @ObservationIgnored private var writesBlocked = false
    @ObservationIgnored private static var logger: Logger { Logger(subsystem: "com.ainanban.AiNanBan", category: "storage") }

    init(fileName: String, defaultValue: Value, directory: URL = LocalStorage.directory, background: Bool = false) {
        self.background = background
        self.fileName = fileName
        self.defaultValue = defaultValue
        self.directory = directory
        url = directory.appending(path: fileName)

        var loaded = defaultValue
        var failure: String?
        if FileManager.default.fileExists(atPath: url.path) {
            do {
                loaded = try JSONDecoder().decode(Value.self, from: Data(contentsOf: url))
            } catch {
                // Never let the default value overwrite a file that merely failed to decode: it may be
                // the owner's data in a format this version cannot read. Set it aside instead.
                let reason = error.localizedDescription
                do {
                    let kept = try Self.setAside(url)
                    failure = "Could not read \(fileName): \(reason). The unreadable file was kept as \(kept)."
                } catch {
                    writesBlocked = true
                    failure = "Could not read \(fileName): \(reason). It could not be set aside (\(error.localizedDescription)), so nothing will be saved over it."
                }
            }
        }
        value = loaded
        loadError = failure
        if let failure { Self.logger.error("\(failure, privacy: .public)") }
    }

    /// Waits for any background write to finish. Writes that are not in the background are already done.
    func flush() {
        writeQueue.sync {}
    }

    /// Keeps the saved file under a new name (it is not deleted) and returns the value to its default.
    /// For data found to belong to a different account, which must not appear to this one.
    @discardableResult
    func setAsideAndReset(label: String) throws -> String? {
        flush()
        isErasing = true
        defer { isErasing = false }
        value = defaultValue
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let stamp = ISO8601DateFormatter().string(from: .now).replacingOccurrences(of: ":", with: "-")
        let target = url.deletingLastPathComponent().appending(path: "\(url.lastPathComponent).\(label)-\(stamp)")
        try FileManager.default.moveItem(at: url, to: target)
        return target.lastPathComponent
    }

    /// Deletes the file and returns the in-memory value to its default.
    func erase() throws {
        flush()
        isErasing = true
        defer { isErasing = false }
        value = defaultValue
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    /// Moves an unreadable file next to itself under a new name and returns that name.
    nonisolated private static func setAside(_ url: URL) throws -> String {
        let stamp = ISO8601DateFormatter().string(from: .now).replacingOccurrences(of: ":", with: "-")
        let target = url.deletingLastPathComponent().appending(path: "\(url.lastPathComponent).unreadable-\(stamp)")
        try FileManager.default.moveItem(at: url, to: target)
        return target.lastPathComponent
    }

    private func save() {
        guard !isErasing, !writesBlocked else { return }
        do {
            let data = try JSONEncoder().encode(value)
            if background {
                let (directory, url, name) = (directory, url, fileName)
                writeQueue.async { [weak self] in
                    do {
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        try data.write(to: url, options: [.atomic, .completeFileProtection])
                        Task { @MainActor in self?.saveError = nil }
                    } catch {
                        let message = "Could not save \(name): \(error.localizedDescription)"
                        Task { @MainActor in self?.saveError = message }
                    }
                }
                return
            }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            saveError = nil
        } catch {
            let message = "Could not save \(fileName): \(error.localizedDescription)"
            saveError = message
            Self.logger.error("\(message, privacy: .public)")
        }
    }
}
