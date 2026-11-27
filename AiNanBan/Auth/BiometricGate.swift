import LocalAuthentication

/// Face ID (or Touch ID) with the device passcode as the system's own fallback.
/// Errors are the system's `LAError`, so callers can tell a cancel from a real failure.
struct BiometricGate {
    /// Nil when biometrics can be used; otherwise the system's reason.
    func unavailableReason() -> String? {
        var error: NSError?
        let context = LAContext()
        guard !context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else { return nil }
        return error?.localizedDescription ?? "Biometric authentication is not available on this device."
    }

    var biometryName: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch context.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return "Face ID"
        }
    }

    func authenticate(reason: String) async throws {
        let context = LAContext()
        _ = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
    }
}
