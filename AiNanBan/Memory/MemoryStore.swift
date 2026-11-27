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

struct MemoryEntry: Identifiable, Codable, Equatable {
    var id = UUID()
    var category: MemoryCategory
    /// A person's name for relationships; empty for every other category.
    var title = ""
    var detail: String
    var updatedAt = Date.now
}

/// The assistant's personal memory about its owner. Everything here is entered by the owner,
/// stored only on this device, and can be reviewed, edited and deleted.
@MainActor @Observable
final class MemoryStore {
    private let persisted = PersistedValue<[MemoryEntry]>(fileName: "memory.json", defaultValue: [])

    var entries: [MemoryEntry] { persisted.value }
    var loadError: String? { persisted.loadError }
    var saveError: String? { persisted.saveError }

    func entries(in category: MemoryCategory) -> [MemoryEntry] {
        entries.filter { $0.category == category }.sorted { $0.updatedAt < $1.updatedAt }
    }

    func add(_ entry: MemoryEntry) {
        persisted.value.append(entry)
    }

    func update(_ entry: MemoryEntry) {
        guard let index = persisted.value.firstIndex(where: { $0.id == entry.id }) else { return }
        var updated = entry
        updated.updatedAt = .now
        persisted.value[index] = updated
    }

    func delete(_ id: MemoryEntry.ID) {
        persisted.value.removeAll { $0.id == id }
    }

    func deleteAll(in category: MemoryCategory) {
        persisted.value.removeAll { $0.category == category }
    }

    func deleteEverything() {
        persisted.value.removeAll()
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
