import Foundation
import Observation

/// What is coming up, read from the services the secretary already uses. It reads only what iOS
/// allows: with write-only calendar access there is nothing it may show, and it says so instead of
/// showing an empty list that looks like a free week.
@MainActor @Observable
final class ScheduleStore {
    private let services: SecretaryServices
    private(set) var events: [CalendarEventSummary] = []
    private(set) var reminders: [ReminderSummary] = []
    private(set) var calendarAccess: CalendarAuthorization = .notDetermined
    private(set) var remindersAccess: SystemAccess = .notDetermined
    private(set) var problem: String?
    private(set) var hasLoaded = false

    init(services: SecretaryServices) {
        self.services = services
        calendarAccess = services.calendar.authorization
        remindersAccess = services.reminders.authorization
    }

    var isDemonstration: Bool { services.isDemonstration }

    func refresh(now: Date = .now, days: Int = 7, calendar: Calendar = .current) async {
        calendarAccess = services.calendar.authorization
        remindersAccess = services.reminders.authorization
        problem = nil
        let start = calendar.startOfDay(for: now)
        let end = calendar.date(byAdding: .day, value: days, to: start) ?? start.addingTimeInterval(TimeInterval(days) * 86_400)
        if calendarAccess.canRead {
            do { events = try services.calendar.events(from: start, to: end) } catch { problem = error.localizedDescription; events = [] }
        } else {
            events = []
        }
        if remindersAccess == .granted {
            do { reminders = try await services.reminders.reminders(dueBefore: end, list: nil) } catch { problem = error.localizedDescription; reminders = [] }
        } else {
            reminders = []
        }
        hasLoaded = true
    }

    /// Asks iOS for full calendar access, then reloads.
    func requestCalendar() async {
        _ = try? await services.calendar.requestAccess(full: true)
        await refresh()
    }

    func requestReminders() async {
        _ = try? await services.reminders.requestAccess()
        await refresh()
    }
}
