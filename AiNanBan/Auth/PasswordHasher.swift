import CommonCrypto
import Foundation
import Security

struct PasswordHashingError: LocalizedError {
    let stage: String
    let status: Int32

    var errorDescription: String? { "Password hashing failed at \(stage) (status \(status))." }
}

/// PBKDF2-HMAC-SHA256 with a per-account random salt.
enum PasswordHasher {
    static let iterations = 600_000
    static let saltLength = 16
    static let outputLength = 32

    static func randomBytes(count: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        guard status == errSecSuccess else { throw PasswordHashingError(stage: "random bytes", status: status) }
        return Data(bytes)
    }

    /// CPU-heavy by design, so it runs off the main thread.
    static func hash(password: String, salt: Data, iterations: Int) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            try derive(password: password, salt: salt, iterations: iterations)
        }.value
    }

    private static func derive(password: String, salt: Data, iterations: Int) throws -> Data {
        var derived = [UInt8](repeating: 0, count: outputLength)
        let passwordBytes = Array(password.utf8)
        let status = salt.withUnsafeBytes { saltBuffer in
            CCKeyDerivationPBKDF(
                CCPBKDFAlgorithm(kCCPBKDF2),
                passwordBytes.map { Int8(bitPattern: $0) },
                passwordBytes.count,
                saltBuffer.bindMemory(to: UInt8.self).baseAddress,
                salt.count,
                CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                UInt32(iterations),
                &derived,
                derived.count
            )
        }
        guard status == kCCSuccess else { throw PasswordHashingError(stage: "key derivation", status: status) }
        return Data(derived)
    }

    /// Compares without exiting early on the first differing byte.
    static func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        return zip(lhs, rhs).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}
