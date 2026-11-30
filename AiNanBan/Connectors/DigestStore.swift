import EventKit
import Foundation
import Observation

struct TodayDigest: Equatable {
    struct Appointment: Equatable {
        let title: String
        let start: Date
    }

    var appointmentCount = 0
    var nextAppointment: Appointment?
    var remindersDueCount = 0
    var overdueReminderTitles: [String] = []
}

/// Reads today's real appointments and reminders for the briefing, only from connectors
/// the owner has connected. Nothing is stored; it is recomputed on demand.
@MainActor @Observable
final class DigestStore {
    private(set) var digest = TodayDigest()
    /// When the briefing was last rebuilt from Calendar and Reminders.
    private(set) var lastRefresh: Date?

    func refresh(connectors: ConnectorStore) async {
        var next = TodayDigest()
        let store = connectors.eventKit.store
        let calendar = Calendar.current
        let startOfDay = calendar.startOfDay(for: .now)
        let endOfDay = calendar.date(byAdding: .day, value: 1, to: startOfDay) ?? startOfDay.addingTimeInterval(86_400)

        if connectors.isConnected(.calendar) {
            let predicate = store.predicateForEvents(withStart: startOfDay, end: endOfDay, calendars: nil)
            let events = store.events(matching: predicate)
                .filter { !$0.isAllDay && $0.status != .canceled }
                .sorted { $0.startDate < $1.startDate }
            next.appointmentCount = events.count
            if let upcoming = events.first(where: { $0.endDate > .now }) {
                next.nextAppointment = TodayDigest.Appointment(
                    title: upcoming.title ?? "Untitled event",
                    start: upcoming.startDate
                )
            }
        }

        if connectors.isConnected(.reminders) {
            let predicate = store.predicateForIncompleteReminders(
                withDueDateStarting: nil, ending: endOfDay, calendars: nil
            )
            let due = await Self.fetchDueReminders(store: store, predicate: predicate)
            next.remindersDueCount = due.count
            next.overdueReminderTitles = due
                .filter { ($0.due ?? startOfDay) < startOfDay }
                .prefix(2)
                .map(\.title)
        }

        digest = next
        lastRefresh = .now
    }

    private struct DueReminder: Sendable {
        let title: String
        let due: Date?
    }

    private static func fetchDueReminders(store: EKEventStore, predicate: NSPredicate) async -> [DueReminder] {
        await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { reminders in
                let due = (reminders ?? []).map { reminder in
                    DueReminder(
                        title: reminder.title ?? "Untitled reminder",
                        due: reminder.dueDateComponents.flatMap { Calendar.current.date(from: $0) }
                    )
                }
                continuation.resume(returning: due)
            }
        }
    }
}
