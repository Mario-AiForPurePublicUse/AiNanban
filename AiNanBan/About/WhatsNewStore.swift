import Observation

/// Shows what changed once after an update, and never again for the same version.
///
/// What is pending is decided once, at launch, from the version recorded in the customer's
/// settings. A new customer, or one who finished setting up in this very session, has nothing
/// pending and simply gets this version recorded.
@MainActor @Observable
final class WhatsNewStore {
    /// The releases to show, newest first. Empty when there is nothing new.
    private(set) var pending: [ReleaseHistory.Release]

    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let installedVersion: String

    init(settings: SettingsStore, history: ReleaseHistory?, installedVersion: String = AppInfo.version, setupFinished: Bool) {
        self.settings = settings
        self.installedVersion = installedVersion
        pending = history.map {
            WhatsNew.announcement(in: $0, installed: installedVersion, lastAnnounced: settings.value.lastAnnouncedVersion, setupFinished: setupFinished)
        } ?? []
    }

    /// The customer saw the announcement or dismissed it.
    func acknowledge() {
        pending = []
        record()
    }

    /// The signed-in app is on screen with nothing to announce: remember this version, so that a
    /// later update announces only what is new then.
    func recordIfNothingPending() {
        if pending.isEmpty { record() }
    }

    private func record() {
        if settings.value.lastAnnouncedVersion != installedVersion {
            settings.value.lastAnnouncedVersion = installedVersion
        }
    }
}
