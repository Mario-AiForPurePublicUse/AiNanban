import Foundation
import Observation

/// Tracks which connectors the owner has switched on, combined with what iOS currently allows.
///
/// A connector is "connected" only when both are true. iOS cannot revoke a permission from inside
/// an app, so Disconnect stops the app using the data and the owner can remove the iOS permission
/// itself in Settings.
@MainActor @Observable
final class ConnectorStore {
    struct Enabled: Codable, Equatable {
        var ids: Set<ConnectorID> = []
    }

    let catalog = ConnectorCatalog.all
    let eventKit = EventKitAccess()

    private let persisted = PersistedValue<Enabled>(fileName: "connectors.json", defaultValue: Enabled())
    @ObservationIgnored private let services: [ConnectorID: any SystemConnector]
    private(set) var access: [ConnectorID: SystemAccess] = [:]

    init() {
        services = [
            .contacts: ContactsConnector(),
            .calendar: CalendarConnector(eventKit: eventKit),
            .reminders: RemindersConnector(eventKit: eventKit),
        ]
        refresh()
    }

    func info(_ id: ConnectorID) -> ConnectorInfo {
        catalog.first { $0.id == id }!
    }

    func status(_ id: ConnectorID) -> ConnectorStatus {
        guard services[id] != nil else { return .unavailable }
        let system = access[id] ?? .notDetermined
        if system == .denied { return .denied }
        return persisted.value.ids.contains(id) && system == .granted ? .connected : .notConnected
    }

    func isConnected(_ id: ConnectorID) -> Bool {
        status(id) == .connected
    }

    var connectedCount: Int {
        catalog.filter { isConnected($0.id) }.count
    }

    func connect(_ id: ConnectorID) async throws {
        let title = info(id).title
        guard let service = services[id] else { throw ConnectorError.notSupported(title: title) }

        switch service.access() {
        case .granted:
            break
        case .denied:
            refresh()
            throw ConnectorError.denied(title: title)
        case .notDetermined:
            let granted: Bool
            do {
                granted = try await service.requestAccess()
            } catch {
                refresh()
                throw ConnectorError.requestFailed(title: title, underlying: error.localizedDescription)
            }
            refresh()
            guard granted else { throw ConnectorError.denied(title: title) }
        }
        persisted.value.ids.insert(id)
        refresh()
    }

    func disconnect(_ id: ConnectorID) {
        persisted.value.ids.remove(id)
        refresh()
    }

    /// Re-reads the iOS permission state (the owner may have changed it in Settings).
    func refresh() {
        for (id, service) in services {
            access[id] = service.access()
        }
    }

    func erase() throws {
        try persisted.erase()
        refresh()
    }
}
