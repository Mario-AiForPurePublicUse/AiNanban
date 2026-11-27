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
    @ObservationIgnored private static var logger: Logger { Logger(subsystem: "com.ainanban.AiNanBan", category: "storage") }

    init(fileName: String, defaultValue: Value, directory: URL = LocalStorage.directory) {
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
                failure = "Could not read \(fileName): \(error.localizedDescription)"
            }
        }
        value = loaded
        loadError = failure
        if let failure { Self.logger.error("\(failure, privacy: .public)") }
    }

    /// Deletes the file and returns the in-memory value to its default.
    func erase() throws {
        isErasing = true
        defer { isErasing = false }
        value = defaultValue
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    private func save() {
        guard !isErasing else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(value)
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            saveError = nil
        } catch {
            let message = "Could not save \(fileName): \(error.localizedDescription)"
            saveError = message
            Self.logger.error("\(message, privacy: .public)")
        }
    }
}
