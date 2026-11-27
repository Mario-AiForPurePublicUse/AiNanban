import SwiftUI

/// Whether the secretary is active. The switch is saved in the owner's secretary preferences.
struct SecretaryStatusCard: View {
    let assistantName: String

    @Environment(SecretaryStore.self) private var secretary

    var body: some View {
        @Bindable var secretary = secretary
        let isActive = secretary.value.isActive

        HStack(spacing: 14) {
            Image(systemName: isActive ? "checkmark.circle.fill" : "moon.zzz.fill")
                .font(.title3.weight(.semibold))
                .foregroundStyle(isActive ? Theme.available : Theme.standby)
                .frame(width: 44, height: 44)
                .background(
                    (isActive ? Theme.available : Theme.standby).opacity(0.14),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(isActive ? "\(assistantName) is available" : "\(assistantName) is on standby")
                    .font(.headline)
                Text(isActive ? "Ready to help." : "Paused for now.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .contentTransition(.opacity)

            Spacer(minLength: 12)

            Toggle("Let \(assistantName) help", isOn: $secretary.value.isActive.animation(.smooth))
                .labelsHidden()
                .tint(Theme.accent)
        }
        .padding(16)
        .cardSurface()
    }
}
