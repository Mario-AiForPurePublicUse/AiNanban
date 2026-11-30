import Foundation

enum ConnectorID: String, Codable, CaseIterable, Identifiable {
    case contacts, calendar, reminders, files
    case gmail, googleCalendar, googleContacts, googleTasks, googleDrive
    case outlookMail, outlookCalendar, outlookContacts, microsoftToDo, oneDrive
    case phone

    var id: String { rawValue }
}

/// Who provides a connector, for grouping on the setup screen.
enum ConnectorProvider: String, CaseIterable, Identifiable {
    case apple, google, microsoft, telephone

    var id: String { rawValue }

    var title: String {
        switch self {
        case .apple: "Apple"
        case .google: "Google"
        case .microsoft: "Microsoft"
        case .telephone: "Telephone"
        }
    }
}

enum ConnectorAvailability: Equatable {
    case supported
    /// Cannot be connected today. The text says why.
    case unavailable(reason: String)
}

/// Static description of a connector, shown on the setup screen.
struct ConnectorInfo: Identifiable, Equatable {
    let id: ConnectorID
    let provider: ConnectorProvider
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
    private static let googleReason = "Needs Google sign-in, which isn't set up yet. Each capability will ask for its own permission."
    private static let microsoftReason = "Needs Microsoft sign-in, which isn't set up yet. Each capability will ask for its own permission."

    private static func google(_ id: ConnectorID, _ title: String, _ symbol: String, _ purpose: String, permission: String, reason: String? = nil) -> ConnectorInfo {
        ConnectorInfo(id: id, provider: .google, title: title, symbol: symbol, purpose: purpose, permission: permission, usedToday: nil,
                      availability: .unavailable(reason: reason ?? googleReason))
    }

    private static func microsoft(_ id: ConnectorID, _ title: String, _ symbol: String, _ purpose: String, permission: String) -> ConnectorInfo {
        ConnectorInfo(id: id, provider: .microsoft, title: title, symbol: symbol, purpose: purpose, permission: permission, usedToday: nil,
                      availability: .unavailable(reason: microsoftReason))
    }

    static let all: [ConnectorInfo] = [
        ConnectorInfo(
            id: .contacts, provider: .apple, title: "Contacts", symbol: "person.crop.circle",
            purpose: "Lets you pick priority contacts from your address book.",
            permission: "Read your contacts",
            usedToday: "Choose priority contacts in Secretary preferences.",
            availability: .supported
        ),
        ConnectorInfo(
            id: .calendar, provider: .apple, title: "Calendar", symbol: "calendar",
            purpose: "Shows today's appointments in your daily briefing.",
            permission: "Full access to your calendar events",
            usedToday: "Appointments count and next appointment on Home.",
            availability: .supported
        ),
        ConnectorInfo(
            id: .reminders, provider: .apple, title: "Reminders", symbol: "checklist",
            purpose: "Shows what is due today in your daily briefing.",
            permission: "Full access to your reminders",
            usedToday: "Reminders due and overdue on Home.",
            availability: .supported
        ),
        ConnectorInfo(
            id: .files, provider: .apple, title: "Files", symbol: "folder",
            purpose: "Documents you choose, so I can find what's in them.",
            permission: "Only the files you pick",
            usedToday: nil,
            availability: .unavailable(reason: "Choosing documents from Files isn't built yet.")
        ),
        google(.gmail, "Gmail", "envelope", "Reading, drafting and sending routine email for you.",
               permission: "Read, draft and send are separate permissions",
               reason: "Needs Google sign-in, which isn't set up yet, and Google's review of apps that read email."),
        google(.googleCalendar, "Google Calendar", "calendar", "Checking your availability and adding appointments.",
               permission: "See availability, add events"),
        google(.googleContacts, "Google Contacts", "person.2", "Knowing who the people in your messages are.",
               permission: "Read your contacts"),
        google(.googleTasks, "Google Tasks", "checkmark.circle", "Keeping your task list in step.",
               permission: "Read and add tasks"),
        google(.googleDrive, "Google Drive", "externaldrive", "Finding documents you choose to share.",
               permission: "Only the files you pick"),
        microsoft(.outlookMail, "Outlook Email", "envelope", "Reading, drafting and sending routine email for you.",
                  permission: "Read, draft and send are separate permissions"),
        microsoft(.outlookCalendar, "Outlook Calendar", "calendar", "Checking your availability and adding appointments.",
                  permission: "See availability, add events"),
        microsoft(.outlookContacts, "Outlook Contacts", "person.2", "Knowing who the people in your messages are.",
                  permission: "Read your contacts"),
        microsoft(.microsoftToDo, "Microsoft To Do", "checkmark.circle", "Keeping your task list in step.",
                  permission: "Read and add tasks"),
        microsoft(.oneDrive, "OneDrive", "cloud", "Finding documents you choose to share.",
                  permission: "Only the files you pick"),
        ConnectorInfo(
            id: .phone, provider: .telephone, title: "Phone and call management", symbol: "phone.arrow.down.left",
            purpose: "Answering, screening or taking calls on your behalf.",
            permission: "Not possible on iOS",
            usedToday: nil,
            availability: .unavailable(
                reason: "iOS does not let apps answer, screen or intercept calls. Call handling needs forwarding to a telephone service that isn't set up, and your approval before any number is bought."
            )
        ),
    ]
}
