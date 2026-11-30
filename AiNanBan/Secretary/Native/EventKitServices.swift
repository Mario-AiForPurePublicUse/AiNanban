import Contacts
import EventKit
import Foundation

/// Calendar through EventKit. Write-only and full access are different permissions: with write-only
/// iOS lets the app add an event but hides every event, so reading and verifying are refused here
/// rather than returning an empty list that would be mistaken for "nothing scheduled".
@MainActor
struct EventKitCalendarService: CalendarService {
    let eventKit: EventKitAccess
    private var store: EKEventStore { eventKit.store }

    var authorization: CalendarAuthorization {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: .fullAccess
        case .writeOnly: .writeOnly
        case .notDetermined: .notDetermined
        default: .denied
        }
    }

    func requestAccess(full: Bool) async throws -> Bool {
        full ? try await store.requestFullAccessToEvents() : try await store.requestWriteOnlyAccessToEvents()
    }

    func calendars() throws -> [CalendarSummary] {
        let defaultID = store.defaultCalendarForNewEvents?.calendarIdentifier
        return store.calendars(for: .event).map {
            CalendarSummary(id: $0.calendarIdentifier, title: $0.title, allowsModifications: $0.allowsContentModifications, isDefault: $0.calendarIdentifier == defaultID)
        }
    }

    func events(from start: Date, to end: Date) throws -> [CalendarEventSummary] {
        guard authorization.canRead else { throw ServiceError.notAuthorized("reading your calendar") }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return store.events(matching: predicate).map(Self.summary)
    }

    func createEvent(_ draft: EventDraft) throws -> String {
        guard authorization.canWrite else { throw ServiceError.notAuthorized("adding to your calendar") }
        let event = EKEvent(eventStore: store)
        event.title = draft.title
        event.startDate = draft.start
        event.endDate = draft.end
        event.isAllDay = draft.isAllDay
        event.timeZone = draft.isAllDay ? nil : draft.timeZone
        event.location = draft.location
        event.notes = draft.marker
        if let name = draft.calendarName {
            guard let calendar = store.calendars(for: .event).first(where: { $0.title.caseInsensitiveCompare(name) == .orderedSame }) else {
                throw ServiceError.notFound("The calendar “\(name)”")
            }
            guard calendar.allowsContentModifications else { throw ServiceError.calendarNotWritable(name) }
            event.calendar = calendar
        } else {
            guard let calendar = store.defaultCalendarForNewEvents else { throw ServiceError.notFound("A calendar to add the event to") }
            event.calendar = calendar
        }
        do {
            try store.save(event, span: .thisEvent, commit: true)
        } catch {
            throw ServiceError.failed(stage: "Saving the event", underlying: error.localizedDescription)
        }
        return event.eventIdentifier ?? ""
    }

    func event(identifier: String) throws -> CalendarEventSummary? {
        guard authorization.canRead else { throw ServiceError.notAuthorized("reading your calendar") }
        return store.event(withIdentifier: identifier).map(Self.summary)
    }

    func events(containing marker: String, from start: Date, to end: Date) throws -> [CalendarEventSummary] {
        guard authorization.canRead else { throw ServiceError.notAuthorized("reading your calendar") }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return store.events(matching: predicate).filter { ($0.notes ?? "").contains(marker) }.map(Self.summary)
    }

    private static func summary(_ event: EKEvent) -> CalendarEventSummary {
        CalendarEventSummary(
            id: event.eventIdentifier ?? UUID().uuidString, title: event.title ?? "",
            start: event.startDate, end: event.endDate, isAllDay: event.isAllDay,
            isBusy: event.availability != .free, calendarTitle: event.calendar?.title ?? ""
        )
    }
}

@MainActor
struct EventKitReminderService: ReminderService {
    let eventKit: EventKitAccess
    private var store: EKEventStore { eventKit.store }

    var authorization: SystemAccess {
        switch EKEventStore.authorizationStatus(for: .reminder) {
        case .fullAccess: .granted
        case .notDetermined: .notDetermined
        default: .denied
        }
    }

    func requestAccess() async throws -> Bool { try await store.requestFullAccessToReminders() }

    func lists() throws -> [String] { store.calendars(for: .reminder).map(\.title) }

    func reminders(dueBefore: Date?, list: String?) async throws -> [ReminderSummary] {
        guard authorization == .granted else { throw ServiceError.notAuthorized("Reminders") }
        let calendars = list.map { name in store.calendars(for: .reminder).filter { $0.title.caseInsensitiveCompare(name) == .orderedSame } }
        if let calendars, calendars.isEmpty { throw ServiceError.notFound("The list “\(list ?? "")”") }
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: dueBefore, calendars: calendars)
        return await fetch(predicate)
    }

    func createReminder(_ draft: ReminderDraft) throws -> String {
        guard authorization == .granted else { throw ServiceError.notAuthorized("Reminders") }
        let reminder = EKReminder(eventStore: store)
        reminder.title = draft.title
        reminder.notes = [draft.notes, draft.marker].compactMap { $0 }.joined(separator: "\n")
        if let name = draft.listName {
            guard let list = store.calendars(for: .reminder).first(where: { $0.title.caseInsensitiveCompare(name) == .orderedSame }) else {
                throw ServiceError.notFound("The list “\(name)”")
            }
            reminder.calendar = list
        } else {
            guard let list = store.defaultCalendarForNewReminders() else { throw ServiceError.notFound("A list to add the reminder to") }
            reminder.calendar = list
        }
        if let due = draft.due {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = draft.timeZone
            reminder.dueDateComponents = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second, .timeZone], from: due)
        }
        do {
            try store.save(reminder, commit: true)
        } catch {
            throw ServiceError.failed(stage: "Saving the reminder", underlying: error.localizedDescription)
        }
        return reminder.calendarItemIdentifier
    }

    func reminder(identifier: String) async throws -> ReminderSummary? {
        guard authorization == .granted else { throw ServiceError.notAuthorized("Reminders") }
        return (store.calendarItem(withIdentifier: identifier) as? EKReminder).map(Self.summary)
    }

    func reminders(containing marker: String) async throws -> [ReminderSummary] {
        guard authorization == .granted else { throw ServiceError.notAuthorized("Reminders") }
        let predicate = store.predicateForReminders(in: nil)
        return await fetch(predicate, notesContain: marker)
    }

    private func fetch(_ predicate: NSPredicate, notesContain marker: String? = nil) async -> [ReminderSummary] {
        await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { found in
                let matching = (found ?? []).filter { marker == nil || ($0.notes ?? "").contains(marker ?? "") }
                continuation.resume(returning: matching.map(Self.summary))
            }
        }
    }

    private nonisolated static func summary(_ reminder: EKReminder) -> ReminderSummary {
        ReminderSummary(
            id: reminder.calendarItemIdentifier, title: reminder.title ?? "",
            due: reminder.dueDateComponents?.date, listTitle: reminder.calendar?.title ?? "", isCompleted: reminder.isCompleted
        )
    }
}

@MainActor
struct SystemContactService: ContactService {
    var authorization: SystemAccess {
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .authorized, .limited: .granted
        case .notDetermined: .notDetermined
        default: .denied
        }
    }

    func requestAccess() async throws -> Bool { try await CNContactStore().requestAccess(for: .contacts) }

    func search(_ query: String) throws -> [ContactMatch] {
        guard authorization == .granted else { throw ServiceError.notAuthorized("Contacts") }
        let keys: [CNKeyDescriptor] = [
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
            CNContactOrganizationNameKey as CNKeyDescriptor, CNContactPhoneNumbersKey as CNKeyDescriptor,
        ]
        do {
            let found = try CNContactStore().unifiedContacts(matching: CNContact.predicateForContacts(matchingName: query), keysToFetch: keys)
            return found.map { contact in
                ContactMatch(
                    id: contact.identifier,
                    name: CNContactFormatter.string(from: contact, style: .fullName) ?? contact.organizationName,
                    organization: contact.organizationName.isEmpty ? nil : contact.organizationName,
                    phone: contact.phoneNumbers.first?.value.stringValue
                )
            }
        } catch {
            throw ServiceError.failed(stage: "Searching Contacts", underlying: error.localizedDescription)
        }
    }
}
