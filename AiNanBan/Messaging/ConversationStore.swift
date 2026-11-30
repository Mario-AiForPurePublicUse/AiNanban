import Foundation
import Observation

/// How long conversations are kept on this device. "Don't save" keeps nothing after the app closes.
enum ConversationRetention: String, Codable, CaseIterable, Identifiable, Sendable {
    case keep, thirtyDays, sevenDays, doNotSave

    var id: String { rawValue }

    var title: String {
        switch self {
        case .keep: "Keep until I delete them"
        case .thirtyDays: "30 days"
        case .sevenDays: "7 days"
        case .doNotSave: "Don't save conversations"
        }
    }

    var maxAge: TimeInterval? {
        switch self {
        case .keep, .doNotSave: nil
        case .thirtyDays: 30 * 86_400
        case .sevenDays: 7 * 86_400
        }
    }
}

/// A message as saved. Only what is needed to show it again: no model reasoning, no tool results.
struct StoredMessage: Codable, Identifiable, Equatable, Sendable {
    var id: UUID
    var role: String
    var text: String
    var createdAt: Date
    var wasStopped = false
    /// "model", "demonstration" or "owner".
    var source: String
    var actionIDs: [UUID] = []
}

struct Conversation: Codable, Identifiable, Equatable, Sendable {
    var id: UUID
    var createdAt: Date
    var updatedAt: Date
    var messages: [StoredMessage]

    /// The first thing the owner said, shortened.
    var title: String {
        let first = messages.first { $0.role == "user" }?.text ?? ""
        let trimmed = first.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "New conversation" : String(trimmed.prefix(48))
    }
}

struct ConversationFile: Codable, Equatable, AccountOwned {
    var schema = 1
    var ownerKey: String?
    var conversations: [Conversation] = []

    init() {}

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schema = try values.decodeIfPresent(Int.self, forKey: .schema) ?? 1
        ownerKey = try values.decodeIfPresent(String.self, forKey: .ownerKey)
        conversations = try values.decodeIfPresent([Conversation].self, forKey: .conversations) ?? []
    }
}

/// The owner's conversations with the assistant, kept on this device for this account. Writes go to
/// a background queue because a long history is large, and the interface must not wait for it.
@MainActor @Observable
final class ConversationStore {
    /// A conversation never holds more than this many messages; the oldest are dropped.
    static let maxMessagesPerConversation = 1_000

    private let persisted: PersistedValue<ConversationFile>
    private let retention: @MainActor () -> ConversationRetention

    init(directory: URL = LocalStorage.directory, retention: @escaping @MainActor () -> ConversationRetention = { .keep }) {
        persisted = PersistedValue(fileName: "conversations.json", defaultValue: ConversationFile(), directory: directory, background: true)
        self.retention = retention
    }

    var conversations: [Conversation] { persisted.value.conversations.sorted { $0.updatedAt > $1.updatedAt } }
    var loadError: String? { persisted.loadError }

    func conversation(_ id: UUID) -> Conversation? { persisted.value.conversations.first { $0.id == id } }

    /// The most recent conversation, to continue where the owner left off.
    func latest() -> Conversation? { retention() == .doNotSave ? nil : conversations.first }

    /// Saves the current state of a conversation. A no-op when the owner chose not to save.
    func upsert(id: UUID, messages: [StoredMessage], now: Date = .now) {
        guard retention() != .doNotSave, !messages.isEmpty else { return }
        let kept = Array(messages.suffix(Self.maxMessagesPerConversation))
        if let index = persisted.value.conversations.firstIndex(where: { $0.id == id }) {
            persisted.value.conversations[index].messages = kept
            persisted.value.conversations[index].updatedAt = now
        } else {
            persisted.value.conversations.append(Conversation(id: id, createdAt: kept.first?.createdAt ?? now, updatedAt: now, messages: kept))
        }
    }

    func delete(_ id: UUID) { persisted.value.conversations.removeAll { $0.id == id } }
    func deleteAll() { persisted.value.conversations.removeAll() }

    /// Removes conversations older than the retention period, and everything when nothing is to be saved.
    func prune(now: Date = .now) {
        switch retention() {
        case .doNotSave: persisted.value.conversations.removeAll()
        case .keep: break
        case .thirtyDays, .sevenDays:
            if let age = retention().maxAge { persisted.value.conversations.removeAll { now.timeIntervalSince($0.updatedAt) > age } }
        }
    }

    @discardableResult
    func adopt(accountKey: String) throws -> AccountAdoption { try persisted.adopt(accountKey: accountKey) }

    func flush() { persisted.flush() }
    func erase() throws { try persisted.erase() }
}
