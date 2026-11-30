import CryptoKit
import Foundation

// MARK: - What the assistant can ask for

/// Every action the secretary can take in this version. Raw values are the tool names the model uses.
/// Anything else a model asks for does not exist here, and so is denied before it is considered.
enum ActionKind: String, Codable, CaseIterable, Sendable {
    case searchContacts = "search_contacts"
    case readCalendar = "read_calendar"
    case checkAvailability = "check_availability"
    case createEvent = "create_event"
    case readReminders = "read_reminders"
    case createReminder = "create_reminder"
    case retrieveMemory = "retrieve_memory"
    case proposeMemory = "propose_memory"
    case createCommitment = "create_commitment"
    case requestCallback = "request_callback"

    /// Reads change nothing on this device or anywhere else.
    var isRead: Bool {
        switch self {
        case .searchContacts, .readCalendar, .checkAvailability, .readReminders, .retrieveMemory: true
        case .createEvent, .createReminder, .proposeMemory, .createCommitment, .requestCallback: false
        }
    }

    /// The iOS connector this action needs, if any.
    var connector: ConnectorID? {
        switch self {
        case .searchContacts: .contacts
        case .readCalendar, .checkAvailability, .createEvent: .calendar
        case .readReminders, .createReminder: .reminders
        case .retrieveMemory, .proposeMemory, .createCommitment, .requestCallback: nil
        }
    }

    var title: String {
        switch self {
        case .searchContacts: "Look up a contact"
        case .readCalendar: "Read your calendar"
        case .checkAvailability: "Find free times"
        case .createEvent: "Add an event"
        case .readReminders: "Read your reminders"
        case .createReminder: "Add a reminder"
        case .retrieveMemory: "Recall a note"
        case .proposeMemory: "Remember something"
        case .createCommitment: "Track a commitment"
        case .requestCallback: "Note a callback"
        }
    }

    var symbol: String {
        switch self {
        case .searchContacts: "person.crop.circle"
        case .readCalendar, .checkAvailability: "calendar"
        case .createEvent: "calendar.badge.plus"
        case .readReminders, .createReminder: "checklist"
        case .retrieveMemory, .proposeMemory: "brain"
        case .createCommitment: "checkmark.seal"
        case .requestCallback: "phone.arrow.down.left"
        }
    }
}

struct EventParameters: Codable, Equatable, Sendable {
    var title: String
    var start: Date
    var end: Date
    var isAllDay = false
    var calendarName: String?
    var location: String?
}

struct ReminderParameters: Codable, Equatable, Sendable {
    var title: String
    var due: Date?
    var listName: String?
    var notes: String?
}

struct CommitmentParameters: Codable, Equatable, Sendable {
    var description: String
    var contactName: String?
    /// Set when the name matched exactly one contact.
    var contactIdentifier: String?
    var due: Date?
}

struct CallbackParameters: Codable, Equatable, Sendable {
    var name: String
    var phone: String?
    var note: String?
    var when: Date?
}

/// A validated, normalised request. Arguments are typed, dates are instants, and ranges are checked.
/// It is still only a proposal: the permission engine decides whether anything happens.
enum ProposedAction: Codable, Equatable, Sendable {
    case searchContacts(query: String)
    case readCalendar(start: Date, end: Date)
    case checkAvailability(start: Date, end: Date, durationMinutes: Int)
    case createEvent(EventParameters)
    case readReminders(dueBefore: Date?, list: String?)
    case createReminder(ReminderParameters)
    case retrieveMemory(query: String)
    case proposeMemory(text: String, category: String?)
    case createCommitment(CommitmentParameters)
    case requestCallback(CallbackParameters)

    var kind: ActionKind {
        switch self {
        case .searchContacts: .searchContacts
        case .readCalendar: .readCalendar
        case .checkAvailability: .checkAvailability
        case .createEvent: .createEvent
        case .readReminders: .readReminders
        case .createReminder: .createReminder
        case .retrieveMemory: .retrieveMemory
        case .proposeMemory: .proposeMemory
        case .createCommitment: .createCommitment
        case .requestCallback: .requestCallback
        }
    }

    /// Stable bytes for these exact parameters: sorted keys, ISO 8601 instants.
    var canonicalData: Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return (try? encoder.encode(self)) ?? Data()
    }

    /// An approval is bound to this digest, so changing any parameter invalidates it.
    var digest: String {
        SHA256.hash(data: canonicalData).map { String(format: "%02x", $0) }.joined()
    }

    /// One line a person can read, in their own time zone.
    func summary(in timeZone: TimeZone) -> String {
        func when(_ date: Date) -> String {
            date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: timeZone))
        }
        func day(_ date: Date) -> String {
            date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: timeZone))
        }
        switch self {
        case let .searchContacts(query): return "Look up “\(query)” in Contacts"
        case let .readCalendar(start, end): return "Read your calendar from \(when(start)) to \(when(end))"
        case let .checkAvailability(start, end, minutes): return "Find a free \(minutes)-minute slot between \(when(start)) and \(when(end))"
        case let .createEvent(p):
            if p.isAllDay { return "Add “\(p.title)” on \(day(p.start))" }
            return "Add “\(p.title)” on \(when(p.start)) until \(p.end.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: timeZone)))"
        case let .readReminders(due, list): return "Read reminders" + (list.map { " in “\($0)”" } ?? "") + (due.map { " due before \(when($0))" } ?? "")
        case let .createReminder(p): return "Add the reminder “\(p.title)”" + (p.due.map { " for \(when($0))" } ?? "")
        case let .retrieveMemory(query): return "Recall what I know about “\(query)”"
        case let .proposeMemory(text, _): return "Remember: “\(text)”"
        case let .createCommitment(p): return "Track “\(p.description)”" + (p.contactName.map { " with \($0)" } ?? "") + (p.due.map { " by \(when($0))" } ?? "")
        case let .requestCallback(p): return "Note a callback for \(p.name)" + (p.when.map { " around \(when($0))" } ?? "")
        }
    }
}

// MARK: - Where a request came from

/// Who or what is asking. Origin is an input to every permission decision, and an external origin
/// can never raise its own authority.
enum RequestOrigin: String, Codable, Sendable {
    /// The owner typed it.
    case ownerTyped
    /// The owner said it and recognition has finished.
    case ownerVoiceFinal
    /// A partial transcript, which can change under the speaker. Never acted on.
    case ownerVoicePartial
    /// The assistant is acting on its own, within standing permissions.
    case autonomous
    /// A caller, an email, a document, a web page or a tool result: untrusted data.
    case external

    var isDirectOwnerRequest: Bool { self == .ownerTyped || self == .ownerVoiceFinal }
}

// MARK: - Decisions

struct PermissionReason: Codable, Equatable, Sendable {
    /// A stable code for logs and tests.
    var code: String
    /// What to tell the owner.
    var text: String
}

enum PermissionDecision: Equatable, Sendable {
    case allowed(PermissionReason)
    case requiresApproval(PermissionReason)
    case denied(PermissionReason)

    var reason: PermissionReason {
        switch self {
        case let .allowed(reason), let .requiresApproval(reason), let .denied(reason): reason
        }
    }
}

struct DecisionRecord: Codable, Equatable, Sendable {
    enum Outcome: String, Codable, Sendable { case allowed, requiresApproval, denied }
    var outcome: Outcome
    var code: String
    var explanation: String

    init(_ decision: PermissionDecision) {
        switch decision {
        case let .allowed(reason): (outcome, code, explanation) = (.allowed, reason.code, reason.text)
        case let .requiresApproval(reason): (outcome, code, explanation) = (.requiresApproval, reason.code, reason.text)
        case let .denied(reason): (outcome, code, explanation) = (.denied, reason.code, reason.text)
        }
    }
}

// MARK: - Lifecycle

/// A durable stage in an action's life. The record is saved before each step runs, so a crash
/// leaves an honest state behind rather than a missing or duplicated action.
enum ActionState: String, Codable, CaseIterable, Sendable {
    case proposed
    case awaitingApproval
    case approved
    case executing
    case completed
    case failed
    case denied
    case cancelled
    /// The app stopped while the action was running. It may or may not have happened.
    case outcomeUncertain
    case awaitingReconciliation

    var isTerminal: Bool {
        switch self {
        case .completed, .failed, .denied, .cancelled: true
        default: false
        }
    }

    /// Still being worked on or waiting. Used to stop an identical action being proposed twice.
    var isInFlight: Bool { !isTerminal }

    /// The only legal moves. Anything else is a defect and is refused.
    static let transitions: [ActionState: Set<ActionState>] = [
        .proposed: [.awaitingApproval, .approved, .denied, .cancelled, .failed],
        .awaitingApproval: [.approved, .denied, .cancelled],
        .approved: [.executing, .awaitingApproval, .denied, .cancelled],
        .executing: [.completed, .failed, .outcomeUncertain],
        .outcomeUncertain: [.awaitingReconciliation],
        .awaitingReconciliation: [.completed, .failed, .cancelled],
        .completed: [], .failed: [], .denied: [], .cancelled: [],
    ]

    func canMove(to next: ActionState) -> Bool { Self.transitions[self]?.contains(next) ?? false }

    var title: String {
        switch self {
        case .proposed: "Proposed"
        case .awaitingApproval: "Waiting for your approval"
        case .approved: "Approved"
        case .executing: "In progress"
        case .completed: "Done"
        case .failed: "Didn't work"
        case .denied: "Not allowed"
        case .cancelled: "Cancelled"
        case .outcomeUncertain: "Result uncertain"
        case .awaitingReconciliation: "Checking what happened"
        }
    }
}

struct VerificationEvidence: Codable, Equatable, Sendable {
    enum Status: String, Codable, Sendable { case verified, unverified }
    var status: Status
    /// The identifier the underlying service gave the new item, when it did.
    var identifier: String?
    /// What was checked, or why it could not be.
    var detail: String
    var at: Date
}

struct ActionFailure: Codable, Equatable, Sendable {
    var stage: String
    var code: String
    var message: String
}

struct ActionHistoryEntry: Codable, Equatable, Sendable {
    var state: ActionState
    var at: Date
    var note: String
}

/// One action, from the request that caused it to its verified outcome. This is what the Activity
/// Center shows. It holds no model reasoning and no credentials, and no private data read by a read
/// action: results of reads are shown once and not stored.
struct ActionRecord: Codable, Identifiable, Equatable, Sendable {
    var id: UUID
    var accountKey: String
    /// The message or utterance that led to it.
    var requestID: UUID
    var requestText: String
    var origin: RequestOrigin
    /// True when the action ran against the simulator's demonstration services, not real data.
    var isDemonstration: Bool
    var action: ProposedAction
    var digest: String
    var decision: DecisionRecord
    var state: ActionState
    var approvalID: UUID?
    var createdAt: Date
    var updatedAt: Date
    var attempt = 0
    var evidence: VerificationEvidence?
    var failure: ActionFailure?
    /// What remains for the owner to do, if anything.
    var followUp: String?
    var history: [ActionHistoryEntry] = []

    var kind: ActionKind { action.kind }
}

struct ApprovalRecord: Codable, Identifiable, Equatable, Sendable {
    enum Status: String, Codable, Sendable { case pending, approved, declined, expired, revoked, consumed, superseded }

    var id: UUID
    var actionID: UUID
    var accountKey: String
    var requestID: UUID
    var kind: ActionKind
    /// The exact parameters this approval covers.
    var parametersDigest: String
    var summary: String
    /// The connector and destination, for example "Calendar: Work".
    var target: String
    var createdAt: Date
    var expiresAt: Date
    /// The permissions in force when it was granted. Changed permissions invalidate it.
    var permissionVersion: String
    /// Conflicts the owner was told about. More conflicts at execution time is a material change.
    var conflictsAtCreation: Int
    var status: Status
    var decidedAt: Date?
}

/// Everything persisted for actions, one file per device and customer.
struct ActionLedger: Codable, Equatable, Sendable, AccountOwned {
    var schema = 1
    /// The account these records belong to. Records for any other account are set aside, not shown.
    var ownerKey: String?
    var actions: [ActionRecord] = []
    var approvals: [ApprovalRecord] = []

    init() {}

    // Tolerant, like every saved file: a missing key gets a default instead of failing to load.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schema = try values.decodeIfPresent(Int.self, forKey: .schema) ?? 1
        ownerKey = try values.decodeIfPresent(String.self, forKey: .ownerKey)
        actions = try values.decodeIfPresent([ActionRecord].self, forKey: .actions) ?? []
        approvals = try values.decodeIfPresent([ApprovalRecord].self, forKey: .approvals) ?? []
    }
}
