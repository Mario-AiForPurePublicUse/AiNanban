import Foundation

/// Calendar access as iOS reports it. Write-only access can add events but cannot read any, so it
/// cannot support availability checks or verifying what was created.
enum CalendarAuthorization: Equatable, Sendable {
    case notDetermined
    case denied
    case writeOnly
    case fullAccess

    var canRead: Bool { self == .fullAccess }
    var canWrite: Bool { self == .writeOnly || self == .fullAccess }
}

struct CalendarSummary: Equatable, Sendable, Identifiable {
    var id: String
    var title: String
    var allowsModifications: Bool
    var isDefault: Bool
}

struct CalendarEventSummary: Equatable, Sendable, Identifiable {
    var id: String
    var title: String
    var start: Date
    var end: Date
    var isAllDay: Bool
    /// False for events marked as free time, which do not block a new event.
    var isBusy: Bool
    var calendarTitle: String
}

struct EventDraft: Equatable, Sendable {
    var title: String
    var start: Date
    var end: Date
    var isAllDay: Bool
    var calendarName: String?
    var location: String?
    var timeZone: TimeZone
    /// Written into the event's notes so the event can be found again after a crash.
    var marker: String
}

struct ReminderSummary: Equatable, Sendable, Identifiable {
    var id: String
    var title: String
    var due: Date?
    var listTitle: String
    var isCompleted: Bool
}

struct ReminderDraft: Equatable, Sendable {
    var title: String
    var due: Date?
    var listName: String?
    var notes: String?
    var timeZone: TimeZone
    var marker: String
}

struct ContactMatch: Equatable, Sendable, Identifiable {
    var id: String
    var name: String
    var organization: String?
    var phone: String?
}

enum ServiceError: LocalizedError, Equatable {
    case notAuthorized(String)
    case notFound(String)
    case calendarNotWritable(String)
    case failed(stage: String, underlying: String)

    var errorDescription: String? {
        switch self {
        case let .notAuthorized(what): "Access to \(what) was not granted."
        case let .notFound(what): "\(what) was not found."
        case let .calendarNotWritable(name): "The calendar “\(name)” can't be changed."
        case let .failed(stage, underlying): "\(stage) failed: \(underlying)"
        }
    }
}

enum ActionMarker {
    /// A short, searchable reference for an action, written into what it creates.
    static func text(for id: UUID) -> String { "[AiNanBan ref \(id.uuidString.prefix(8))]" }
}

@MainActor
protocol CalendarService {
    var authorization: CalendarAuthorization { get }
    func requestAccess(full: Bool) async throws -> Bool
    func calendars() throws -> [CalendarSummary]
    /// Needs full access.
    func events(from start: Date, to end: Date) throws -> [CalendarEventSummary]
    /// Works with write-only access. Returns the new event's identifier.
    func createEvent(_ draft: EventDraft) throws -> String
    /// Needs full access.
    func event(identifier: String) throws -> CalendarEventSummary?
    /// Needs full access.
    func events(containing marker: String, from start: Date, to end: Date) throws -> [CalendarEventSummary]
}

@MainActor
protocol ReminderService {
    var authorization: SystemAccess { get }
    func requestAccess() async throws -> Bool
    func lists() throws -> [String]
    func reminders(dueBefore: Date?, list: String?) async throws -> [ReminderSummary]
    func createReminder(_ draft: ReminderDraft) throws -> String
    func reminder(identifier: String) async throws -> ReminderSummary?
    func reminders(containing marker: String) async throws -> [ReminderSummary]
}

@MainActor
protocol ContactService {
    var authorization: SystemAccess { get }
    func requestAccess() async throws -> Bool
    func search(_ query: String) throws -> [ContactMatch]
}

/// The services a secretary action runs against.
@MainActor
struct SecretaryServices {
    var calendar: any CalendarService
    var reminders: any ReminderService
    var contacts: any ContactService
    /// True when these are the simulator's in-memory stand-ins, not the owner's real data.
    var isDemonstration: Bool
}
