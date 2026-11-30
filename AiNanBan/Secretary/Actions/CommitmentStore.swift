import Foundation
import Observation

/// Something the owner has committed to, someone to call back, or a follow-up. These are the
/// secretary's own records on this device. Creating one touches no other service.
struct CommitmentRecord: Codable, Identifiable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case commitment, callback, followUp }
    enum Status: String, Codable, Sendable { case open, done, dismissed }

    var id = UUID()
    /// The action that created it. Creating from the same action twice yields one record.
    var actionID: UUID?
    var kind: Kind
    var summary: String
    var contactName: String?
    var contactIdentifier: String?
    var phone: String?
    var note: String?
    var due: Date?
    var status: Status = .open
    var createdAt: Date
    var updatedAt: Date
    /// What to do next, in words.
    var nextAction: String?
}

struct CommitmentLedger: Codable, Equatable, AccountOwned {
    var schema = 1
    var ownerKey: String?
    var items: [CommitmentRecord] = []

    init() {}

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schema = try values.decodeIfPresent(Int.self, forKey: .schema) ?? 1
        ownerKey = try values.decodeIfPresent(String.self, forKey: .ownerKey)
        items = try values.decodeIfPresent([CommitmentRecord].self, forKey: .items) ?? []
    }
}

@MainActor @Observable
final class CommitmentStore {
    private let persisted: PersistedValue<CommitmentLedger>

    init(directory: URL = LocalStorage.directory) {
        persisted = PersistedValue(fileName: "commitments.json", defaultValue: CommitmentLedger(), directory: directory)
    }

    var items: [CommitmentRecord] { persisted.value.items }
    var open: [CommitmentRecord] { items.filter { $0.status == .open }.sorted { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) } }
    var loadError: String? { persisted.loadError }

    @discardableResult
    func adopt(accountKey: String) throws -> AccountAdoption { try persisted.adopt(accountKey: accountKey) }

    func contains(actionID: UUID) -> Bool { items.contains { $0.actionID == actionID } }

    /// Idempotent by action: a second call for the same action returns the record already made.
    @discardableResult
    func add(from action: ProposedAction, actionID: UUID, now: Date = .now) -> CommitmentRecord? {
        if let existing = items.first(where: { $0.actionID == actionID }) { return existing }
        let record: CommitmentRecord
        switch action {
        case let .createCommitment(p):
            record = CommitmentRecord(
                actionID: actionID, kind: .commitment, summary: p.description,
                contactName: p.contactName, contactIdentifier: p.contactIdentifier, due: p.due, createdAt: now, updatedAt: now,
                nextAction: p.due == nil ? "Decide when this is due." : nil
            )
        case let .requestCallback(p):
            record = CommitmentRecord(
                actionID: actionID, kind: .callback, summary: "Call \(p.name) back",
                contactName: p.name, phone: p.phone, note: p.note, due: p.when, createdAt: now, updatedAt: now,
                nextAction: p.phone == nil ? "Find a number for \(p.name)." : "Call \(p.name)."
            )
        default:
            return nil
        }
        persisted.value.items.append(record)
        return record
    }

    func setStatus(_ status: CommitmentRecord.Status, for id: CommitmentRecord.ID, now: Date = .now) {
        guard let index = persisted.value.items.firstIndex(where: { $0.id == id }) else { return }
        persisted.value.items[index].status = status
        persisted.value.items[index].updatedAt = now
    }

    func erase() throws { try persisted.erase() }
}
