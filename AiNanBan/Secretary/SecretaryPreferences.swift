import Foundation

enum HandlingMode: String, Codable, CaseIterable, Identifiable {
    case always, outsideWorkingHours, whenBusy, onlyWhenAsked

    var id: String { rawValue }

    var title: String {
        switch self {
        case .always: "Whenever someone reaches out"
        case .outsideWorkingHours: "Outside my working hours"
        case .whenBusy: "When my calendar says I'm busy"
        case .onlyWhenAsked: "Only when I ask you to"
        }
    }
}

enum InterruptPolicy: String, Codable, CaseIterable, Identifiable {
    case never, urgentOnly, urgentAndPriority, everything

    var id: String { rawValue }

    var title: String {
        switch self {
        case .never: "Never. Summarize for me later."
        case .urgentOnly: "Only if it's urgent"
        case .urgentAndPriority: "Urgent matters and priority contacts"
        case .everything: "Anything that needs me"
        }
    }
}

enum ScheduleTrigger: String, Codable, CaseIterable, Identifiable {
    case outsideWorkingHours, whenBusy, notUrgent, unknownCallers

    var id: String { rawValue }

    var title: String {
        switch self {
        case .outsideWorkingHours: "Outside my working hours"
        case .whenBusy: "When I'm busy"
        case .notUrgent: "When it isn't urgent"
        case .unknownCallers: "When I don't know the person"
        }
    }
}

enum SharedInfo: String, Codable, CaseIterable, Identifiable {
    case name, availability, phone, email, work, eventDetails

    var id: String { rawValue }

    var title: String {
        switch self {
        case .name: "My name"
        case .availability: "When I'm free or busy"
        case .phone: "My phone number"
        case .email: "My email address"
        case .work: "My occupation and organization"
        case .eventDetails: "Details of my appointments"
        }
    }
}

enum ApprovalAction: String, Codable, CaseIterable, Identifiable {
    case acceptAppointments, rescheduleOrCancel, shareContactDetails, declineRequests, sendMessages

    var id: String { rawValue }

    var title: String {
        switch self {
        case .acceptAppointments: "Accepting an appointment"
        case .rescheduleOrCancel: "Rescheduling or cancelling"
        case .shareContactDetails: "Sharing my contact details"
        case .declineRequests: "Declining a request"
        case .sendMessages: "Sending a message for me"
        }
    }
}

struct WorkingHours: Codable, Equatable {
    /// `Calendar` weekday numbers: 1 is Sunday, 7 is Saturday.
    var weekdays: Set<Int> = [2, 3, 4, 5, 6]
    var startMinutes = 9 * 60
    var endMinutes = 17 * 60
}

struct PriorityContact: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    /// Set when picked from Contacts, so the entry can be matched to the address book later.
    var contactIdentifier: String?
}

/// How the owner wants the secretary to behave. These are saved on this device now and will be
/// applied once call and request handling exists; nothing enforces them yet.
struct SecretaryPreferences: Codable, Equatable {
    var isActive = true
    var handling: HandlingMode = .always
    var workingHours: WorkingHours?
    var priorityContacts: [PriorityContact] = []
    var interrupt: InterruptPolicy = .urgentAndPriority
    var scheduleInstead: Set<ScheduleTrigger> = [.outsideWorkingHours]
    var shareable: Set<SharedInfo> = [.name, .availability]
    var requireApproval: Set<ApprovalAction> = Set(ApprovalAction.allCases)
}

typealias SecretaryStore = PersistedValue<SecretaryPreferences>

extension SecretaryStore {
    convenience init() {
        self.init(fileName: "secretary.json", defaultValue: SecretaryPreferences())
    }
}
