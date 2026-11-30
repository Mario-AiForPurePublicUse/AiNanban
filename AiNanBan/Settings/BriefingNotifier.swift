import Foundation
import Observation
import UserNotifications

/// The part of the system notification centre this app uses, so the scheduling logic can be
/// tested without a real centre.
protocol NotificationCentre: Sendable {
    func authorizationStatus() async -> UNAuthorizationStatus
    func requestAuthorization() async throws -> Bool
    /// Schedules a notification that repeats every day at `hour:minute`, replacing any with the same identifier.
    func scheduleDaily(identifier: String, title: String, body: String, hour: Int, minute: Int) async throws
    func removePending(identifiers: [String])
}

struct SystemNotificationCentre: NotificationCentre {
    func authorizationStatus() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    func requestAuthorization() async throws -> Bool {
        try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    func scheduleDaily(identifier: String, title: String, body: String, hour: Int, minute: Int) async throws {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        var time = DateComponents()
        time.hour = hour
        time.minute = minute
        let request = UNNotificationRequest(
            identifier: identifier,
            content: content,
            trigger: UNCalendarNotificationTrigger(dateMatching: time, repeats: true)
        )
        try await UNUserNotificationCenter.current().add(request)
    }

    func removePending(identifiers: [String]) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: identifiers)
    }
}

/// Schedules one repeating local notification that reminds the owner to open their daily
/// briefing. The text carries no personal information, so nothing private shows on a locked screen.
@MainActor @Observable
final class BriefingNotifier {
    static let identifier = "daily-briefing"

    /// What iOS currently allows.
    private(set) var isDenied = false
    /// The last thing that went wrong, in the system's own words.
    private(set) var problem: String?

    @ObservationIgnored private let centre: any NotificationCentre

    init(centre: any NotificationCentre = SystemNotificationCentre()) {
        self.centre = centre
    }

    /// Removes the scheduled reminder, for example when the account is deleted.
    func cancelAll() {
        centre.removePending(identifiers: [Self.identifier])
    }

    func refresh() async {
        isDenied = await centre.authorizationStatus() == .denied
    }

    /// Applies the owner's choice and returns what actually took effect: if iOS refuses permission
    /// the reminder comes back switched off, so the toggle never claims something that is not scheduled.
    func apply(_ reminder: BriefingReminder) async -> BriefingReminder {
        problem = nil
        var result = reminder
        guard reminder.isEnabled else {
            centre.removePending(identifiers: [Self.identifier])
            await refresh()
            return result
        }
        do {
            var status = await centre.authorizationStatus()
            if status == .notDetermined {
                _ = try await centre.requestAuthorization()
                status = await centre.authorizationStatus()
            }
            guard status == .authorized || status == .provisional || status == .ephemeral else {
                isDenied = true
                problem = "Notifications are turned off for AiNanBan in iOS Settings, so no reminder can be sent."
                result.isEnabled = false
                return result
            }
            isDenied = false
            try await centre.scheduleDaily(
                identifier: Self.identifier, title: Self.title, body: Self.body,
                hour: reminder.hour, minute: reminder.minute
            )
        } catch {
            problem = "The reminder couldn't be scheduled: \(error.localizedDescription)"
            result.isEnabled = false
        }
        return result
    }

    /// Fixed text: nothing personal ever appears on the lock screen.
    static let title = "Your daily briefing"
    static let body = "Open AiNanBan to see what's ahead today."
}
