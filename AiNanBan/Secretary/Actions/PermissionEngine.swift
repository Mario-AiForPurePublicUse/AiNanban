import CryptoKit
import Foundation

/// What is true right now, gathered by deterministic code from the real services before a decision.
/// The model supplies none of it.
struct ActionFacts: Equatable, Sendable {
    enum Availability: Equatable, Sendable {
        case notApplicable
        case free
        case conflicts(Int)
        /// Calendar read access is missing, so availability cannot be known.
        case unknown
    }

    var calendar: CalendarAuthorization = .notDetermined
    var reminders: SystemAccess = .notDetermined
    var contacts: SystemAccess = .notDetermined
    var availability: Availability = .notApplicable
    var withinWorkingHours = true
    var targetCalendarWritable = true

    var conflictCount: Int {
        if case let .conflicts(count) = availability { count } else { 0 }
    }
}

struct PermissionContext: Sendable {
    var isAuthenticated: Bool
    var authority: AuthorityMode
    /// The master switch: "Let me help". Off disables independent action only.
    var masterSwitchOn: Bool
    var requireApproval: Set<ApprovalAction>
    var facts: ActionFacts
}

/// The single place that decides whether a proposed action may happen. A pure function of its
/// inputs: no model, no clock, no I/O, so every row of the matrix in docs/permissions.md is a test.
///
/// Order matters, and the first rule that applies wins:
/// 1. no authenticated owner, deny
/// 2. an external origin or a partial transcript, deny
/// 3. the connector the action needs, deny when not granted
/// 4. independent action, only in Proactive mode with the master switch on
/// 5. the authority mode
enum PermissionEngine {
    static func decide(_ action: ProposedAction, origin: RequestOrigin, context: PermissionContext) -> PermissionDecision {
        guard context.isAuthenticated else {
            return .denied(reason("not-authenticated", "Sign in first."))
        }
        switch origin {
        case .external:
            return .denied(reason("external-origin", "Text from a caller, email, document or web page can't ask me to do anything."))
        case .ownerVoicePartial:
            return .denied(reason("partial-transcript", "I wait until you've finished speaking before acting."))
        case .ownerTyped, .ownerVoiceFinal, .autonomous:
            break
        }
        if let denial = connectorDenial(for: action.kind, facts: context.facts) { return .denied(denial) }

        if origin == .autonomous {
            return autonomous(action, context)
        }
        return direct(action, context)
    }

    // MARK: Direct requests from the owner

    private static func direct(_ action: ProposedAction, _ context: PermissionContext) -> PermissionDecision {
        let kind = action.kind
        if kind.isRead { return .allowed(reason("direct-read", "You asked me to look.")) }
        if kind == .proposeMemory { return memoryNeedsApproval }

        switch context.authority {
        case .restricted:
            return .requiresApproval(reason("restricted-write", "In Restricted mode I check with you before I add anything."))
        case .balanced, .proactive:
            return routineWrite(action, context, who: "You asked me to")
        }
    }

    // MARK: Independent action

    private static func autonomous(_ action: ProposedAction, _ context: PermissionContext) -> PermissionDecision {
        guard context.masterSwitchOn else {
            return .denied(reason("autonomy-off", "\"Let me help\" is off, so I don't act on my own."))
        }
        guard context.authority == .proactive else {
            return .denied(reason("autonomy-needs-proactive", "I only act on my own in Proactive mode."))
        }
        let kind = action.kind
        if kind.isRead { return .allowed(reason("routine-read", "A routine look within your standing permissions.")) }
        if kind == .proposeMemory { return memoryNeedsApproval }
        return routineWrite(action, context, who: "Within your standing permissions I")
    }

    // MARK: Writes

    /// Reminders, commitments and callback notes are low risk and reversible, so they are routine.
    /// An event is routine only when every condition that makes it low risk is verified.
    private static func routineWrite(_ action: ProposedAction, _ context: PermissionContext, who: String) -> PermissionDecision {
        guard action.kind == .createEvent else {
            return .allowed(reason("routine-write", "\(who) add this."))
        }
        let facts = context.facts
        guard facts.targetCalendarWritable else {
            return .denied(reason("calendar-not-writable", "That calendar can't be changed."))
        }
        if context.requireApproval.contains(.acceptAppointments) {
            return .requiresApproval(reason("owner-requires-approval", "You asked me to check with you before accepting an appointment."))
        }
        switch facts.availability {
        case .unknown, .notApplicable:
            return .requiresApproval(reason("availability-unknown", "I can't see your calendar, so I can't tell whether you're free."))
        case let .conflicts(count):
            return .requiresApproval(reason("conflict", count == 1 ? "This overlaps something already on your calendar." : "This overlaps \(count) things already on your calendar."))
        case .free:
            break
        }
        guard facts.withinWorkingHours else {
            return .requiresApproval(reason("outside-working-hours", "This is outside your working hours."))
        }
        return .allowed(reason("routine-event", "The time is free and within your working hours."))
    }

    private static let memoryNeedsApproval = PermissionDecision.requiresApproval(
        PermissionReason(code: "memory-needs-confirmation", text: "I only remember something once you've confirmed it.")
    )

    // MARK: Connectors

    private static func connectorDenial(for kind: ActionKind, facts: ActionFacts) -> PermissionReason? {
        switch kind {
        case .readCalendar, .checkAvailability:
            switch facts.calendar {
            case .fullAccess: return nil
            case .writeOnly:
                return reason("calendar-read-not-granted", "I can add events but not see your calendar, so I can't check what's free. Allow full calendar access in iOS Settings if you'd like that.")
            case .denied:
                return reason("calendar-access-denied", "Calendar access was refused. You can allow it in iOS Settings.")
            case .notDetermined:
                return reason("calendar-access-not-requested", "I need your permission to read your calendar first.")
            }
        case .createEvent:
            switch facts.calendar {
            case .fullAccess, .writeOnly: return nil
            case .denied: return reason("calendar-access-denied", "Calendar access was refused. You can allow it in iOS Settings.")
            case .notDetermined: return reason("calendar-access-not-requested", "I need your permission to add to your calendar first.")
            }
        case .readReminders, .createReminder:
            switch facts.reminders {
            case .granted: return nil
            case .denied: return reason("reminders-access-denied", "Reminders access was refused. You can allow it in iOS Settings.")
            case .notDetermined: return reason("reminders-access-not-requested", "I need your permission to use Reminders first.")
            }
        case .searchContacts:
            switch facts.contacts {
            case .granted: return nil
            case .denied: return reason("contacts-access-denied", "Contacts access was refused. You can allow it in iOS Settings.")
            case .notDetermined: return reason("contacts-access-not-requested", "I need your permission to look in Contacts first.")
            }
        case .retrieveMemory, .proposeMemory, .createCommitment, .requestCallback:
            return nil
        }
    }

    private static func reason(_ code: String, _ text: String) -> PermissionReason {
        PermissionReason(code: code, text: text)
    }

    /// A digest of everything that, if it changed, should void an earlier approval.
    static func permissionVersion(authority: AuthorityMode, masterSwitchOn: Bool, requireApproval: Set<ApprovalAction>, facts: ActionFacts) -> String {
        let parts = [
            authority.rawValue, masterSwitchOn ? "on" : "off",
            requireApproval.map(\.rawValue).sorted().joined(separator: ","),
            "\(facts.calendar)", "\(facts.reminders)", "\(facts.contacts)",
        ]
        return SHA256.hash(data: Data(parts.joined(separator: "|").utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}
