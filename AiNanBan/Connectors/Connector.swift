import Foundation

enum ConnectorID: String, Codable, CaseIterable, Identifiable {
    case contacts, calendar, reminders, phone, email, external

    var id: String { rawValue }
}

enum ConnectorAvailability: Equatable {
    case supported
    /// Cannot be connected today. The text says why.
    case unavailable(reason: String)
}

/// Static description of a connector, shown on the setup screen.
struct ConnectorInfo: Identifiable, Equatable {
    let id: ConnectorID
    let title: String
    let symbol: String
    let purpose: String
    /// What iOS asks the owner to allow.
    let permission: String
    /// What the app actually does with the connection today.
    let usedToday: String?
    let availability: ConnectorAvailability
}

enum ConnectorStatus: Equatable {
    case connected
    case notConnected
    /// iOS permission was refused; only the owner can change it in iOS Settings.
    case denied
    case unavailable
}

enum SystemAccess: Equatable {
    case notDetermined
    case granted
    case denied
}

/// A connector backed by an iOS permission. Supporting a new integration means adding one of these
/// and one `ConnectorInfo`; the setup screen and stores need no changes.
@MainActor
protocol SystemConnector {
    func access() -> SystemAccess
    func requestAccess() async throws -> Bool
}

enum ConnectorError: LocalizedError {
    case denied(title: String)
    case requestFailed(title: String, underlying: String)
    case notSupported(title: String)

    var errorDescription: String? {
        switch self {
        case let .denied(title):
            "\(title) access was not granted. You can allow it in iOS Settings, then connect again."
        case let .requestFailed(title, underlying):
            "Asking iOS for \(title) access failed: \(underlying)"
        case let .notSupported(title):
            "\(title) can't be connected yet."
        }
    }
}

enum ConnectorCatalog {
    static let all: [ConnectorInfo] = [
        ConnectorInfo(
            id: .contacts,
            title: "Contacts",
            symbol: "person.crop.circle",
            purpose: "Lets you pick priority contacts from your address book.",
            permission: "Read your contacts",
            usedToday: "Choose priority contacts in Secretary preferences.",
            availability: .supported
        ),
        ConnectorInfo(
            id: .calendar,
            title: "Calendar",
            symbol: "calendar",
            purpose: "Shows today's appointments in your daily briefing.",
            permission: "Full access to your calendar events",
            usedToday: "Appointments count and next appointment on Home.",
            availability: .supported
        ),
        ConnectorInfo(
            id: .reminders,
            title: "Reminders",
            symbol: "checklist",
            purpose: "Shows what is due today in your daily briefing.",
            permission: "Full access to your reminders",
            usedToday: "Reminders due and overdue on Home.",
            availability: .supported
        ),
        ConnectorInfo(
            id: .phone,
            title: "Phone and call management",
            symbol: "phone.arrow.down.left",
            purpose: "Answering, screening or taking calls on your behalf.",
            permission: "Not possible on iOS",
            usedToday: nil,
            availability: .unavailable(
                reason: "iOS does not let apps answer, screen or intercept calls. Call handling is not built."
            )
        ),
        ConnectorInfo(
            id: .email,
            title: "Email",
            symbol: "envelope",
            purpose: "Reading and replying to email for you.",
            permission: "Sign in to your mailbox",
            usedToday: nil,
            availability: .unavailable(reason: "Not built yet.")
        ),
        ConnectorInfo(
            id: .external,
            title: "Other services",
            symbol: "puzzlepiece.extension",
            purpose: "Messaging apps, task managers and other tools.",
            permission: "Varies by service",
            usedToday: nil,
            availability: .unavailable(reason: "Planned. No external services are supported yet.")
        ),
    ]
}
