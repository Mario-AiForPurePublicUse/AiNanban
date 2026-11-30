import Foundation
import LocalAuthentication
import Observation

enum AuthError: LocalizedError {
    case invalidEmail
    case weakPassword(minimumLength: Int)
    case accountAlreadyExists
    case noAccountOnDevice
    case wrongCredentials
    case wrongPassword
    case samePassword
    case notLocked
    /// Too many wrong passwords in a row; password entry is paused.
    case tooManyAttempts(retryAfter: TimeInterval)

    var errorDescription: String? {
        switch self {
        case .invalidEmail: "Enter a valid email address."
        case let .weakPassword(minimum): "Use at least \(minimum) characters for your password."
        case .accountAlreadyExists: "An account already exists on this device. Sign in, or delete it from Settings first."
        case .noAccountOnDevice: "There is no account on this device yet. Create one to get started."
        case .wrongCredentials: "That email or password isn't right."
        case .wrongPassword: "That password isn't right."
        case .samePassword: "Choose a different password from the current one."
        case .notLocked: "The app is not locked."
        case let .tooManyAttempts(retryAfter):
            "Too many wrong passwords. Try again in \(Duration.seconds(retryAfter.rounded(.up)).formatted(.units(allowed: [.minutes, .seconds], width: .wide, maximumUnitCount: 1)))."
        }
    }
}

/// Local account and session management.
///
/// The account lives only on this device: the password is stored as a salted PBKDF2 hash and the
/// session token in the Keychain. There is no server, so there is no password recovery and no
/// cross-device sign-in; replacing this type is how a backend would be introduced.
@MainActor @Observable
final class AuthStore {
    enum Phase: Equatable {
        case signedOut
        case locked
        case active
    }

    static let minimumPasswordLength = 8
    /// With Face ID on, the app locks again after being away from the screen this long.
    nonisolated static let relockAfterAway: TimeInterval = 60
    private static let sessionLifetime: TimeInterval = 30 * 24 * 60 * 60

    private(set) var phase: Phase = .signedOut
    private(set) var accountEmail: String?
    private(set) var isFaceIDEnabled = false
    /// Set when the Keychain could not be read at launch.
    private(set) var startupError: String?

    let gate = BiometricGate()
    @ObservationIgnored private let keychain: KeychainStore

    private struct AccountRecord: Codable {
        var email: String
        var salt: Data
        var hash: Data
        var iterations: Int
    }

    private struct SessionRecord: Codable {
        var token: Data
        var expiresAt: Date
    }

    private enum Key {
        static let account = "account"
        static let session = "session"
        static let faceID = "faceID"
        static let attempts = "attempts"
    }

    init(keychain: KeychainStore = KeychainStore()) {
        self.keychain = keychain
        restore()
    }

    var hasAccount: Bool { accountEmail != nil }

    // MARK: Account

    func createAccount(email: String, password: String) async throws {
        let email = Self.normalized(email)
        guard Self.isValid(email: email) else { throw AuthError.invalidEmail }
        guard password.count >= Self.minimumPasswordLength else {
            throw AuthError.weakPassword(minimumLength: Self.minimumPasswordLength)
        }
        guard accountEmail == nil else { throw AuthError.accountAlreadyExists }

        let salt = try PasswordHasher.randomBytes(count: PasswordHasher.saltLength)
        let iterations = PasswordHasher.iterations
        let hash = try await PasswordHasher.hash(password: password, salt: salt, iterations: iterations)

        try save(AccountRecord(email: email, salt: salt, hash: hash, iterations: iterations), for: Key.account)
        accountEmail = email
        try startSession()
    }

    func signIn(email: String, password: String) async throws {
        try await verify(email: email, password: password)
        try startSession()
    }

    /// Re-checks the password of the signed-in account before a destructive action.
    func confirmPassword(_ password: String) async throws {
        guard let accountEmail else { throw AuthError.noAccountOnDevice }
        do {
            try await verify(email: accountEmail, password: password)
        } catch AuthError.wrongCredentials {
            throw AuthError.wrongPassword
        }
    }

    /// Replaces the password after checking the current one. The check counts towards the same
    /// attempt limit as signing in. The session is kept: changing a password does not sign anyone out.
    func changePassword(current: String, to new: String) async throws {
        guard let accountEmail else { throw AuthError.noAccountOnDevice }
        do {
            try await verify(email: accountEmail, password: current)
        } catch AuthError.wrongCredentials {
            throw AuthError.wrongPassword
        }
        guard new.count >= Self.minimumPasswordLength else {
            throw AuthError.weakPassword(minimumLength: Self.minimumPasswordLength)
        }
        guard new != current else { throw AuthError.samePassword }

        let salt = try PasswordHasher.randomBytes(count: PasswordHasher.saltLength)
        let iterations = PasswordHasher.iterations
        let hash = try await PasswordHasher.hash(password: new, salt: salt, iterations: iterations)
        try save(AccountRecord(email: accountEmail, salt: salt, hash: hash, iterations: iterations), for: Key.account)
    }

    func signOut() throws {
        try keychain.delete(Key.session)
        phase = .signedOut
    }

    /// Removes the credentials, the session and the Face ID preference from this device.
    func deleteAccount() throws {
        try keychain.delete(Key.session)
        try keychain.delete(Key.account)
        try keychain.delete(Key.faceID)
        try keychain.delete(Key.attempts)
        accountEmail = nil
        isFaceIDEnabled = false
        phase = .signedOut
    }

    // MARK: Face ID

    func unlock() async throws {
        guard phase == .locked else { throw AuthError.notLocked }
        try await gate.authenticate(reason: "Unlock AiNanBan")
        phase = .active
    }

    /// Whether the app should lock again after being away for `seconds`. Time spent in the
    /// "inactive" state (a Face ID prompt, Notification Center) is not time away.
    /// `after` is the owner's chosen delay; nil means "only when the app is opened from scratch".
    nonisolated static func shouldRelock(
        faceIDEnabled: Bool,
        isActive: Bool,
        awayFor seconds: TimeInterval,
        after limit: TimeInterval? = relockAfterAway
    ) -> Bool {
        guard faceIDEnabled, isActive, let limit else { return false }
        return seconds >= limit
    }

    /// Locks the app if Face ID is on and the owner was away for at least `limit` seconds.
    func lockIfAway(for seconds: TimeInterval, after limit: TimeInterval? = relockAfterAway) {
        if Self.shouldRelock(faceIDEnabled: isFaceIDEnabled, isActive: phase == .active, awayFor: seconds, after: limit) {
            phase = .locked
        }
    }

    func setFaceID(enabled: Bool) async throws {
        if enabled {
            try await gate.authenticate(reason: "Turn on \(gate.biometryName) for AiNanBan")
            try keychain.write(Data([1]), for: Key.faceID)
        } else {
            try keychain.delete(Key.faceID)
        }
        isFaceIDEnabled = enabled
    }

    // MARK: Internals

    private func restore() {
        do {
            guard let record: AccountRecord = try load(Key.account) else { return }
            accountEmail = record.email
            isFaceIDEnabled = try keychain.read(Key.faceID) != nil

            guard let session: SessionRecord = try load(Key.session), session.expiresAt > .now else { return }
            phase = isFaceIDEnabled ? .locked : .active
        } catch {
            startupError = error.localizedDescription
        }
    }

    private func verify(email: String, password: String) async throws {
        guard let record: AccountRecord = try load(Key.account) else { throw AuthError.noAccountOnDevice }

        var limiter: AttemptLimiter = try load(Key.attempts) ?? AttemptLimiter()
        if let wait = limiter.retryAfter() { throw AuthError.tooManyAttempts(retryAfter: wait) }

        let hash = try await PasswordHasher.hash(password: password, salt: record.salt, iterations: record.iterations)
        let emailMatches = record.email == Self.normalized(email)
        guard PasswordHasher.constantTimeEqual(hash, record.hash), emailMatches else {
            limiter.recordFailure()
            try save(limiter, for: Key.attempts)
            throw AuthError.wrongCredentials
        }
        if limiter.failures > 0 { try keychain.delete(Key.attempts) }
    }

    private func startSession() throws {
        let session = SessionRecord(
            token: try PasswordHasher.randomBytes(count: 32),
            expiresAt: .now.addingTimeInterval(Self.sessionLifetime)
        )
        try save(session, for: Key.session)
        phase = .active
    }

    private func load<T: Decodable>(_ key: String) throws -> T? {
        guard let data = try keychain.read(key) else { return nil }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func save<T: Encodable>(_ value: T, for key: String) throws {
        try keychain.write(JSONEncoder().encode(value), for: key)
    }

    static func normalized(_ email: String) -> String {
        email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func isValid(email: String) -> Bool {
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[1].contains("."), !parts[1].hasPrefix("."), !parts[1].hasSuffix(".") else {
            return false
        }
        return !email.contains(" ")
    }
}
