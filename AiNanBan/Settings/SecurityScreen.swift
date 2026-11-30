import SwiftUI

/// Face ID, when the app locks, what it shows in the app switcher, the password and signing out.
struct SecurityScreen: View {
    @Environment(AuthStore.self) private var auth
    @Environment(SettingsStore.self) private var settings
    @Environment(AppServices.self) private var services

    @State private var showingPassword = false
    @State private var passwordChanged = false
    @State private var signOutError: String?

    var body: some View {
        @Bindable var settings = settings

        SettingsScreen(title: "Security") {
            SetupCard(
                title: "Unlock",
                footer: auth.isFaceIDEnabled
                    ? "The device passcode works as a fallback if \(auth.gate.biometryName) doesn't recognise you."
                    : "Turn on \(auth.gate.biometryName) to lock the app when you leave it."
            ) {
                FaceIDRow()
                if auth.isFaceIDEnabled {
                    ForEach(AutoLockOption.allCases) { option in
                        OptionRow(title: option.title, isSelected: settings.value.autoLock == option) {
                            settings.value.autoLock = option
                        }
                    }
                }
            }

            SetupCard(
                title: "Privacy",
                footer: "Shows only the orb in the app switcher and when you pull down Notification Center, instead of your messages, calendar or memory."
            ) {
                ToggleRow(title: "Hide my content when I leave the app", isOn: $settings.value.hidesContentInAppSwitcher)
            }

            SetupCard(
                title: "Password",
                footer: "After five wrong passwords in a row, entry pauses for 30 seconds, then for longer."
            ) {
                Button("Change password") { showingPassword = true }
                    .buttonStyle(QuietButtonStyle())
                if passwordChanged {
                    InlineMessage(text: "Your password was changed.", kind: .info)
                }
            }

            SetupCard(title: "Session", footer: "Signing out keeps everything on this iPhone. You'll need your password to come back.") {
                Button("Sign out") {
                    do { try services.signOut() } catch { signOutError = error.localizedDescription }
                }
                .buttonStyle(QuietButtonStyle())
                if let signOutError { InlineMessage(text: signOutError) }
            }
        }
        .sheet(isPresented: $showingPassword) {
            ChangePasswordSheet { passwordChanged = true }
        }
    }
}

private struct ChangePasswordSheet: View {
    let onChanged: () -> Void

    @Environment(AuthStore.self) private var auth
    @Environment(\.dismiss) private var dismiss

    @State private var current = ""
    @State private var new = ""
    @State private var confirm = ""
    @State private var isWorking = false
    @State private var error: String?

    private var mismatch: Bool { !confirm.isEmpty && new != confirm }
    private var canSave: Bool {
        !current.isEmpty && new.count >= AuthStore.minimumPasswordLength && new == confirm && !isWorking
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    SetupCard(title: "Current password") {
                        FieldBox(title: "Password") {
                            SecureField("Current password", text: $current).textContentType(.password)
                        }
                    }
                    SetupCard(title: "New password", footer: "At least \(AuthStore.minimumPasswordLength) characters. There is no password recovery.") {
                        FieldBox(title: "New password") {
                            SecureField("New password", text: $new).textContentType(.newPassword)
                        }
                        FieldBox(title: "Repeat it") {
                            SecureField("Repeat the new password", text: $confirm).textContentType(.newPassword)
                        }
                        if mismatch { InlineMessage(text: "The two passwords don't match.") }
                        if let error { InlineMessage(text: error) }
                    }
                    Button(isWorking ? "Saving…" : "Change password") { save() }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(!canSave)
                }
                .padding(20)
            }
            .background(Theme.background)
            .navigationTitle("Change password")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }

    private func save() {
        isWorking = true
        error = nil
        Task {
            do {
                try await auth.changePassword(current: current, to: new)
                onChanged()
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
            isWorking = false
        }
    }
}
