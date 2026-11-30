import Foundation

/// How long the app may be away before Face ID is asked for again.
enum AutoLockOption: String, Codable, CaseIterable, Identifiable {
    case immediately, oneMinute, fiveMinutes, fifteenMinutes, onlyOnLaunch

    var id: String { rawValue }

    /// Seconds away before locking, or nil to lock only when the app is opened from scratch.
    var seconds: TimeInterval? {
        switch self {
        case .immediately: 0
        case .oneMinute: 60
        case .fiveMinutes: 300
        case .fifteenMinutes: 900
        case .onlyOnLaunch: nil
        }
    }

    var title: String {
        switch self {
        case .immediately: "Immediately"
        case .oneMinute: "After 1 minute"
        case .fiveMinutes: "After 5 minutes"
        case .fifteenMinutes: "After 15 minutes"
        case .onlyOnLaunch: "Only when the app is opened"
        }
    }
}

/// A repeating reminder to open the daily briefing.
struct BriefingReminder: Codable, Equatable {
    var isEnabled = false
    var hour = 8
    var minute = 0
}

/// Settings that are not about the assistant or the owner: how the app protects itself and
/// when it reminds them. Customer data, so it is erased with the account.
struct SettingsPreferences: Codable, Equatable {
    var autoLock: AutoLockOption = .oneMinute
    /// Cover the app with the orb whenever it is not the active screen.
    var hidesContentInAppSwitcher = true
    var briefing = BriefingReminder()
    /// The app version whose changes the customer has been shown. Nil until one is recorded.
    var lastAnnouncedVersion: String?
    /// How long conversations are kept on this device.
    var conversationRetention: ConversationRetention = .keep

    init() {}

    // Every key is optional so a newer or older file never fails to decode.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        autoLock = try values.decodeIfPresent(AutoLockOption.self, forKey: .autoLock) ?? .oneMinute
        hidesContentInAppSwitcher = try values.decodeIfPresent(Bool.self, forKey: .hidesContentInAppSwitcher) ?? true
        briefing = try values.decodeIfPresent(BriefingReminder.self, forKey: .briefing) ?? BriefingReminder()
        lastAnnouncedVersion = try values.decodeIfPresent(String.self, forKey: .lastAnnouncedVersion)
        conversationRetention = try values.decodeIfPresent(ConversationRetention.self, forKey: .conversationRetention) ?? .keep
    }
}

typealias SettingsStore = PersistedValue<SettingsPreferences>

extension SettingsStore {
    convenience init() {
        self.init(fileName: "settings.json", defaultValue: SettingsPreferences())
    }
}
