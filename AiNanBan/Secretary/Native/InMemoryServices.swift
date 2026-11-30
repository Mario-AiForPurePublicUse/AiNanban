#if targetEnvironment(simulator)
import Foundation

/// Stand-ins for Calendar, Reminders and Contacts that live in memory. They exist so the interface
/// and the action lifecycle can be run and tested in the simulator without touching any real
/// calendar, reminder list or address book. They are compiled only into simulator builds: a build
/// for a physical iPhone cannot contain them, so a device can never "complete" an action against
/// pretend data.
@MainActor
final class InMemoryCalendarService: CalendarService {
    struct Stored: Equatable { var summary: CalendarEventSummary; var notes: String }

    var authorization: CalendarAuthorization
    var calendarList = [
        CalendarSummary(id: "demo-main", title: "Demonstration calendar", allowsModifications: true, isDefault: true),
        CalendarSummary(id: "demo-holidays", title: "Demonstration holidays", allowsModifications: false, isDefault: false),
    ]
    private(set) var stored: [Stored] = []
    private(set) var createCount = 0
    /// Makes the next `createEvent` throw once.
    var failNextCreate: ServiceError?
    /// Called after an event is stored and before `createEvent` returns, to simulate a crash window.
    var afterStore: (() throws -> Void)?
    /// Called each time events are read, for tests that change the calendar between a decision and a write.
    var onRead: (() -> Void)?

    init(authorization: CalendarAuthorization = .fullAccess, events: [CalendarEventSummary] = []) {
        self.authorization = authorization
        stored = events.map { Stored(summary: $0, notes: "") }
    }

    /// Empties the calendar, as if the app had stopped before anything was saved.
    func removeAll() { stored.removeAll() }

    /// Puts an event on the calendar, as if another device had synced it.
    func add(_ event: CalendarEventSummary, notes: String = "") { stored.append(Stored(summary: event, notes: notes)) }

    func requestAccess(full: Bool) async throws -> Bool {
        authorization = full ? .fullAccess : (authorization == .fullAccess ? .fullAccess : .writeOnly)
        return true
    }

    func calendars() throws -> [CalendarSummary] { calendarList }

    func events(from start: Date, to end: Date) throws -> [CalendarEventSummary] {
        guard authorization.canRead else { throw ServiceError.notAuthorized("reading your calendar") }
        onRead?()
        return stored.map(\.summary).filter { $0.start < end && $0.end > start }.sorted { $0.start < $1.start }
    }

    func createEvent(_ draft: EventDraft) throws -> String {
        guard authorization.canWrite else { throw ServiceError.notAuthorized("adding to your calendar") }
        if let failure = failNextCreate { failNextCreate = nil; throw failure }
        let target: CalendarSummary
        if let name = draft.calendarName {
            guard let found = calendarList.first(where: { $0.title.caseInsensitiveCompare(name) == .orderedSame }) else { throw ServiceError.notFound("The calendar “\(name)”") }
            guard found.allowsModifications else { throw ServiceError.calendarNotWritable(name) }
            target = found
        } else {
            target = calendarList.first { $0.isDefault } ?? calendarList[0]
        }
        createCount += 1
        let identifier = "demo-event-\(createCount)-\(UUID().uuidString.prefix(6))"
        stored.append(Stored(
            summary: CalendarEventSummary(id: identifier, title: draft.title, start: draft.start, end: draft.end, isAllDay: draft.isAllDay, isBusy: true, calendarTitle: target.title),
            notes: draft.marker
        ))
        try afterStore?()
        return identifier
    }

    func event(identifier: String) throws -> CalendarEventSummary? {
        guard authorization.canRead else { throw ServiceError.notAuthorized("reading your calendar") }
        return stored.first { $0.summary.id == identifier }?.summary
    }

    func events(containing marker: String, from start: Date, to end: Date) throws -> [CalendarEventSummary] {
        guard authorization.canRead else { throw ServiceError.notAuthorized("reading your calendar") }
        return stored.filter { $0.notes.contains(marker) && $0.summary.start < end && $0.summary.end > start }.map(\.summary)
    }
}

@MainActor
final class InMemoryReminderService: ReminderService {
    struct Stored: Equatable { var summary: ReminderSummary; var notes: String }

    var authorization: SystemAccess
    var listNames = ["Demonstration reminders"]
    private(set) var stored: [Stored] = []
    private(set) var createCount = 0
    var failNextCreate: ServiceError?

    init(authorization: SystemAccess = .granted) { self.authorization = authorization }

    func requestAccess() async throws -> Bool { authorization = .granted; return true }

    func lists() throws -> [String] { listNames }

    func reminders(dueBefore: Date?, list: String?) async throws -> [ReminderSummary] {
        guard authorization == .granted else { throw ServiceError.notAuthorized("Reminders") }
        return stored.map(\.summary).filter { !$0.isCompleted && (dueBefore == nil || ($0.due ?? .distantFuture) <= dueBefore!) && (list == nil || $0.listTitle.caseInsensitiveCompare(list!) == .orderedSame) }
    }

    func createReminder(_ draft: ReminderDraft) throws -> String {
        guard authorization == .granted else { throw ServiceError.notAuthorized("Reminders") }
        if let failure = failNextCreate { failNextCreate = nil; throw failure }
        if let name = draft.listName, !listNames.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) { throw ServiceError.notFound("The list “\(name)”") }
        createCount += 1
        let identifier = "demo-reminder-\(createCount)-\(UUID().uuidString.prefix(6))"
        stored.append(Stored(
            summary: ReminderSummary(id: identifier, title: draft.title, due: draft.due, listTitle: draft.listName ?? listNames[0], isCompleted: false),
            notes: [draft.notes, draft.marker].compactMap { $0 }.joined(separator: "\n")
        ))
        return identifier
    }

    func reminder(identifier: String) async throws -> ReminderSummary? {
        guard authorization == .granted else { throw ServiceError.notAuthorized("Reminders") }
        return stored.first { $0.summary.id == identifier }?.summary
    }

    func reminders(containing marker: String) async throws -> [ReminderSummary] {
        guard authorization == .granted else { throw ServiceError.notAuthorized("Reminders") }
        return stored.filter { $0.notes.contains(marker) }.map(\.summary)
    }
}

@MainActor
final class InMemoryContactService: ContactService {
    var authorization: SystemAccess
    var contacts: [ContactMatch]

    init(authorization: SystemAccess = .granted, contacts: [ContactMatch] = InMemoryContactService.samples) {
        self.authorization = authorization
        self.contacts = contacts
    }

    static let samples = [
        ContactMatch(id: "demo-priya-shah", name: "Priya Shah", organization: "Demonstration Ltd", phone: "+1 555 0100"),
        ContactMatch(id: "demo-priya-nair", name: "Priya Nair", organization: nil, phone: "+1 555 0101"),
        ContactMatch(id: "demo-alex", name: "Alex Demonstration", organization: "Example Corp", phone: "+1 555 0102"),
    ]

    func requestAccess() async throws -> Bool { authorization = .granted; return true }

    func search(_ query: String) throws -> [ContactMatch] {
        guard authorization == .granted else { throw ServiceError.notAuthorized("Contacts") }
        let needle = query.lowercased()
        return contacts.filter { contact in contact.name.lowercased().split(separator: " ").contains { $0.hasPrefix(needle) } || contact.name.lowercased().contains(needle) }
    }
}

extension SecretaryServices {
    /// Synthetic data for the simulator, with events placed relative to now so availability checks have something to find.
    static func demonstration(now: Date = .now, timeZone: TimeZone = .current) -> SecretaryServices {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
        func at(_ hour: Int, _ minute: Int = 0) -> Date { calendar.date(bySettingHour: hour, minute: minute, second: 0, of: tomorrow) ?? tomorrow }
        let events = [
            CalendarEventSummary(id: "demo-seed-1", title: "Demonstration standup", start: at(11), end: at(12), isAllDay: false, isBusy: true, calendarTitle: "Demonstration calendar"),
            CalendarEventSummary(id: "demo-seed-2", title: "Demonstration review", start: at(14), end: at(15, 30), isAllDay: false, isBusy: true, calendarTitle: "Demonstration calendar"),
        ]
        return SecretaryServices(
            calendar: InMemoryCalendarService(authorization: .fullAccess, events: events),
            reminders: InMemoryReminderService(),
            contacts: InMemoryContactService(),
            isDemonstration: true
        )
    }
}
#endif
