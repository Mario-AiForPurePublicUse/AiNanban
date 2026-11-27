import Foundation

/// One thing the secretary did for its owner. Nothing records activity yet, so Home shows an
/// empty state; this is the shape the list will use when handling exists.
struct ActivityItem: Identifiable, Equatable {
    enum Kind: Equatable {
        case callHandled
        case requestResolved
        case appointmentScheduled
    }

    let id = UUID()
    let kind: Kind
    let title: String
    let detail: String
    let date: Date
}
