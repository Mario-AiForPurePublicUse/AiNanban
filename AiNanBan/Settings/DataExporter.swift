import Foundation

/// Everything the app keeps about its owner, as one readable file. Passwords, the session and
/// the Face ID flag are deliberately left out, and so is the profile picture and the downloaded
/// language model (neither is the owner's information).
struct DataExport: Encodable {
    let exportedAt: Date
    let appVersion: String
    let account: Account
    let profile: UserProfile
    let assistant: AssistantPreferences
    let secretary: SecretaryPreferences
    let memory: [MemoryEntry]
    let connectedServices: [String]
    let settings: SettingsPreferences
    let supportRequests: [SupportRequest]
    /// The saved conversations, as the owner can read them in the app. Audio is never kept, so none is exported.
    var conversations: [Conversation] = []

    struct Account: Encodable {
        let signInEmail: String?
    }
}

enum DataExporter {
    static func fileName(for date: Date) -> String {
        let day = date.formatted(.iso8601.year().month().day())
        return "AiNanBan-data-\(day).json"
    }

    /// Writes the export to a temporary file and returns it, ready to share. Earlier exports in the
    /// same folder are removed so personal data is not left lying around.
    static func write(_ export: DataExport, in directory: URL = FileManager.default.temporaryDirectory) throws -> URL {
        let fm = FileManager.default
        for old in (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        where old.lastPathComponent.hasPrefix("AiNanBan-data-") {
            try fm.removeItem(at: old)
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let url = directory.appending(path: fileName(for: export.exportedAt))
        try encoder.encode(export).write(to: url, options: [.atomic, .completeFileProtection])
        return url
    }
}
