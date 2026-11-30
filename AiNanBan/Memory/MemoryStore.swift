import Foundation
import Observation

enum MemoryCategory: String, Codable, CaseIterable, Identifiable {
    case background, occupation, organization, availability, relationship, preference, communication

    var id: String { rawValue }

    var title: String {
        switch self {
        case .background: "Background"
        case .occupation: "Occupation"
        case .organization: "Organization"
        case .availability: "Availability"
        case .relationship: "Relationships"
        case .preference: "Personal preferences"
        case .communication: "Communication and scheduling"
        }
    }

    var prompt: String {
        switch self {
        case .background: "Tell me a little about your background, personal or professional."
        case .occupation: "What do you do for work?"
        case .organization: "Where do you work, or what do you run?"
        case .availability: "Anything else about when you're reachable?"
        case .relationship: "Who matters most to you? Family, colleagues, clients."
        case .preference: "What do you like, and how do you like things done?"
        case .communication: "How should people talk to you and book your time?"
        }
    }

    var symbol: String {
        switch self {
        case .background: "person.text.rectangle"
        case .occupation: "briefcase"
        case .organization: "building.2"
        case .availability: "clock"
        case .relationship: "person.2"
        case .preference: "heart"
        case .communication: "text.bubble"
        }
    }

    /// Relationship entries have a person's name as well as a note.
    var hasTitle: Bool { self == .relationship }
}

/// How the assistant came to know something. Only what the owner entered or confirmed is a fact;
/// an inference is a guess and is never promoted to a fact without the owner saying so.
enum MemoryProvenance: String, Codable, Sendable {
    case ownerEntered
    /// Suggested in conversation and approved by the owner.
    case confirmedFromConversation
    case inferred

    var title: String {
        switch self {
        case .ownerEntered: "You told me"
        case .confirmedFromConversation: "You confirmed"
        case .inferred: "My guess, not confirmed"
        }
    }

    var isConfirmed: Bool { self != .inferred }
}

struct MemoryEntry: Identifiable, Codable, Equatable {
    var id = UUID()
    var category: MemoryCategory
    /// A person's name for relationships; empty for every other category.
    var title = ""
    var detail: String
    var updatedAt = Date.now
    var provenance: MemoryProvenance = .ownerEntered
    /// Where it came from in words, for example "Chat on 29 Nov".
    var source: String?

    init(
        id: UUID = UUID(), category: MemoryCategory, title: String = "", detail: String, updatedAt: Date = .now,
        provenance: MemoryProvenance = .ownerEntered, source: String? = nil
    ) {
        self.id = id
        self.category = category
        self.title = title
        self.detail = detail
        self.updatedAt = updatedAt
        self.provenance = provenance
        self.source = source
    }

    // Entries saved before provenance existed were all entered by the owner.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        category = try values.decode(MemoryCategory.self, forKey: .category)
        title = try values.decodeIfPresent(String.self, forKey: .title) ?? ""
        detail = try values.decode(String.self, forKey: .detail)
        updatedAt = try values.decodeIfPresent(Date.self, forKey: .updatedAt) ?? .now
        provenance = try values.decodeIfPresent(MemoryProvenance.self, forKey: .provenance) ?? .ownerEntered
        source = try values.decodeIfPresent(String.self, forKey: .source)
    }
}

/// The saved memory file. Version 1 was a bare array of entries; version 2 adds a schema number and
/// the account the memory belongs to. Reading accepts both, so an update never loses what was saved.
struct MemoryFile: Codable, Equatable, AccountOwned {
    static let currentSchema = 2
    var schema = MemoryFile.currentSchema
    var ownerKey: String?
    var entries: [MemoryEntry] = []

    init() {}
    init(entries: [MemoryEntry]) { self.entries = entries }

    init(from decoder: Decoder) throws {
        if let legacy = try? decoder.singleValueContainer().decode([MemoryEntry].self) {
            entries = legacy
            return
        }
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schema = try values.decodeIfPresent(Int.self, forKey: .schema) ?? Self.currentSchema
        ownerKey = try values.decodeIfPresent(String.self, forKey: .ownerKey)
        entries = try values.decodeIfPresent([MemoryEntry].self, forKey: .entries) ?? []
    }
}

/// The assistant's personal memory about its owner. Everything here is entered by the owner,
/// stored only on this device, and can be reviewed, edited and deleted.
@MainActor @Observable
final class MemoryStore {
    private let persisted: PersistedValue<MemoryFile>

    init(directory: URL = LocalStorage.directory) {
        persisted = PersistedValue(fileName: "memory.json", defaultValue: MemoryFile(), directory: directory)
    }

    var entries: [MemoryEntry] { persisted.value.entries }

    /// Claims unowned memory for the account, or sets another account's memory aside.
    @discardableResult
    func adopt(accountKey: String) throws -> AccountAdoption { try persisted.adopt(accountKey: accountKey) }
    var loadError: String? { persisted.loadError }
    var saveError: String? { persisted.saveError }

    func entries(in category: MemoryCategory) -> [MemoryEntry] {
        entries.filter { $0.category == category }.sorted { $0.updatedAt < $1.updatedAt }
    }

    func add(_ entry: MemoryEntry) {
        persisted.value.entries.append(entry)
    }

    func update(_ entry: MemoryEntry) {
        guard let index = persisted.value.entries.firstIndex(where: { $0.id == entry.id }) else { return }
        var updated = entry
        updated.updatedAt = .now
        persisted.value.entries[index] = updated
    }

    func delete(_ id: MemoryEntry.ID) {
        persisted.value.entries.removeAll { $0.id == id }
    }

    func deleteAll(in category: MemoryCategory) {
        persisted.value.entries.removeAll { $0.category == category }
    }

    func deleteEverything() {
        persisted.value.entries.removeAll()
    }

    /// The single free-text answer for a category (used by the guided questions).
    func answer(for category: MemoryCategory) -> String {
        entries(in: category).first?.detail ?? ""
    }

    func setAnswer(_ text: String, for category: MemoryCategory) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if var existing = entries(in: category).first {
            if trimmed.isEmpty {
                delete(existing.id)
            } else if existing.detail != trimmed {
                existing.detail = trimmed
                update(existing)
            }
        } else if !trimmed.isEmpty {
            add(MemoryEntry(category: category, detail: trimmed))
        }
    }

    func erase() throws {
        try persisted.erase()
    }
}
