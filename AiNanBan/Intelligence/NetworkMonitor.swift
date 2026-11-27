import Network
import Observation

/// What kind of network the device is on right now. Large downloads wait for Wi-Fi unless the
/// owner chooses otherwise, so the installer needs to know when a connection is metered.
@MainActor @Observable
final class NetworkMonitor {
    // Written by the system path monitor; tests set them directly.
    var isOnline = true
    /// Cellular or a personal hotspot.
    var isExpensive = false
    /// Low Data Mode is on for the current network.
    var isConstrained = false

    @ObservationIgnored private let monitor = NWPathMonitor()

    init(startsMonitoring: Bool = true) {
        guard startsMonitoring else { return }
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            let expensive = path.isExpensive
            let constrained = path.isConstrained
            Task { @MainActor in
                self?.isOnline = online
                self?.isExpensive = expensive
                self?.isConstrained = constrained
            }
        }
        monitor.start(queue: DispatchQueue(label: "com.ainanban.network", qos: .utility))
    }

    deinit {
        monitor.cancel()
    }

    /// Whether a large download may start without the owner's say-so.
    var isUnmetered: Bool { isOnline && !isExpensive && !isConstrained }
}
