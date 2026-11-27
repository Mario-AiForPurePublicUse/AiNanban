import LocalAuthentication
import SwiftUI

/// The Face ID toggle, used at the end of onboarding and in Settings.
/// Turning it on asks for one authentication so the owner knows it works.
struct FaceIDRow: View {
    @Environment(AuthStore.self) private var auth

    @State private var isWorking = false
    @State private var error: String?

    var body: some View {
        let unavailable = auth.gate.unavailableReason()
        let name = auth.gate.biometryName

        VStack(alignment: .leading, spacing: 10) {
            Toggle(
                isOn: Binding(get: { auth.isFaceIDEnabled }, set: { change(to: $0) })
            ) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Unlock with \(name)").font(.body)
                    Text("Ask for \(name) each time the app opens.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .tint(Theme.accent)
            .disabled(isWorking || (unavailable != nil && !auth.isFaceIDEnabled))

            if let unavailable, !auth.isFaceIDEnabled {
                InlineMessage(text: unavailable, kind: .info)
            }
            if let error {
                InlineMessage(text: error)
            }
        }
    }

    private func change(to enabled: Bool) {
        isWorking = true
        error = nil
        Task {
            do {
                try await auth.setFaceID(enabled: enabled)
            } catch let laError as LAError where laError.code == .userCancel || laError.code == .appCancel || laError.code == .systemCancel {
                // The owner dismissed the prompt; nothing changed.
            } catch {
                self.error = "Couldn't change \(auth.gate.biometryName): \(error.localizedDescription)"
            }
            isWorking = false
        }
    }
}
