import Foundation

/// Slows down password guessing on this device.
///
/// Five wrong passwords are allowed. After the fifth, password entry is locked for 30 seconds, and
/// each further wrong password doubles the wait, up to 15 minutes. A correct password clears the
/// count. The state lives in the Keychain, so quitting or reinstalling the app does not reset it.
struct AttemptLimiter: Codable, Equatable {
    static let freeAttempts = 5
    static let firstDelay: TimeInterval = 30
    static let maximumDelay: TimeInterval = 15 * 60

    private(set) var failures = 0
    private(set) var lockedUntil: Date?

    /// Seconds until another attempt is allowed, or nil when one is allowed now.
    func retryAfter(now: Date = .now) -> TimeInterval? {
        guard let lockedUntil, lockedUntil > now else { return nil }
        return lockedUntil.timeIntervalSince(now)
    }

    mutating func recordFailure(now: Date = .now) {
        failures += 1
        guard failures >= Self.freeAttempts else { return }
        let delay = min(Self.maximumDelay, Self.firstDelay * pow(2, Double(failures - Self.freeAttempts)))
        lockedUntil = now.addingTimeInterval(delay)
    }
}
