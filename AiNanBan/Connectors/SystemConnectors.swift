import Contacts
import EventKit
import Foundation

/// One event store shared by the Calendar and Reminders connectors and the daily digest.
@MainActor
final class EventKitAccess {
    let store = EKEventStore()
}

@MainActor
struct ContactsConnector: SystemConnector {
    func access() -> SystemAccess {
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .authorized, .limited: .granted
        case .notDetermined: .notDetermined
        default: .denied
        }
    }

    func requestAccess() async throws -> Bool {
        try await CNContactStore().requestAccess(for: .contacts)
    }
}

@MainActor
struct CalendarConnector: SystemConnector {
    let eventKit: EventKitAccess

    func access() -> SystemAccess {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: .granted
        case .notDetermined: .notDetermined
        default: .denied
        }
    }

    func requestAccess() async throws -> Bool {
        try await eventKit.store.requestFullAccessToEvents()
    }
}

@MainActor
struct RemindersConnector: SystemConnector {
    let eventKit: EventKitAccess

    func access() -> SystemAccess {
        switch EKEventStore.authorizationStatus(for: .reminder) {
        case .fullAccess: .granted
        case .notDetermined: .notDetermined
        default: .denied
        }
    }

    func requestAccess() async throws -> Bool {
        try await eventKit.store.requestFullAccessToReminders()
    }
}
