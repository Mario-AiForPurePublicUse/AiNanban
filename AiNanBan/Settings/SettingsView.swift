import SwiftUI

/// Scrolling screen of cards, pushed from the Settings list.
struct SettingsScreen<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                content
            }
            .padding(20)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.background)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Every preference collected during onboarding stays editable here, along with security,
/// data, notifications, support and legal information.
struct SettingsView: View {
    @Environment(ProfileStore.self) private var profile
    @Environment(AuthStore.self) private var auth
    @Environment(AvatarStore.self) private var avatar

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        MyProfileScreen()
                    } label: {
                        HStack(spacing: 14) {
                            AvatarView(image: avatar.image, initial: String(profile.value.fullName.first ?? "?").uppercased())
                            VStack(alignment: .leading, spacing: 2) {
                                Text(profile.value.fullName).font(.headline)
                                Text(auth.accountEmail ?? profile.value.email)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                .listRowBackground(Theme.card)

                Section("Your assistant") {
                    NavigationLink {
                        SettingsScreen(title: "Assistant") { AssistantPanel() }
                    } label: {
                        Label("Assistant", systemImage: "person.wave.2")
                    }
                    NavigationLink {
                        SettingsScreen(title: "About you") { AboutYouPanel() }
                    } label: {
                        Label("About you", systemImage: "person.text.rectangle")
                    }
                    NavigationLink {
                        SettingsScreen(title: "Secretary preferences") { SecretaryPanel() }
                    } label: {
                        Label("Secretary preferences", systemImage: "slider.horizontal.3")
                    }
                    NavigationLink {
                        SettingsScreen(title: "Connectors") { ConnectorsPanel() }
                    } label: {
                        Label("Connectors", systemImage: "link")
                    }
                    NavigationLink {
                        SettingsScreen(title: "Local Intelligence") { LocalIntelligencePanel() }
                    } label: {
                        Label("Local Intelligence", systemImage: "cpu")
                    }
                }
                .listRowBackground(Theme.card)

                Section("Privacy and security") {
                    NavigationLink {
                        SecurityScreen()
                    } label: {
                        Label("Security", systemImage: "lock.shield")
                    }
                    NavigationLink {
                        PrivacyDataScreen()
                    } label: {
                        Label("Privacy and data", systemImage: "hand.raised")
                    }
                    NavigationLink {
                        NotificationsScreen()
                    } label: {
                        Label("Notifications", systemImage: "bell")
                    }
                }
                .listRowBackground(Theme.card)

                Section("Help") {
                    NavigationLink {
                        HelpSupportScreen()
                    } label: {
                        Label("Help and support", systemImage: "questionmark.circle")
                    }
                }
                .listRowBackground(Theme.card)

                Section {
                    NavigationLink {
                        AboutScreen()
                    } label: {
                        Label("About AiNanBan", systemImage: "info.circle")
                    }
                    NavigationLink {
                        LegalScreen()
                    } label: {
                        Label("Legal and licences", systemImage: "doc.text")
                    }
                } header: {
                    Text("About")
                } footer: {
                    Text("AiNanBan \(AppInfo.versionText)")
                        .frame(maxWidth: .infinity)
                        .padding(.top, 8)
                }
                .listRowBackground(Theme.card)
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle("Settings")
        }
    }
}

// MARK: - Delete account

struct DeleteAccountSheet: View {
    @Environment(AuthStore.self) private var auth
    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss

    @State private var password = ""
    @State private var isWorking = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    SetupCard(
                        title: "Confirm with your password",
                        footer: "This cannot be undone. Nothing is stored anywhere else, so it can't be recovered."
                    ) {
                        FieldBox(title: "Password") {
                            SecureField("Password", text: $password)
                                .textContentType(.password)
                        }
                        if let error {
                            InlineMessage(text: error)
                        }
                    }
                    Button(isWorking ? "Deleting…" : "Delete everything") { delete() }
                        .buttonStyle(PrimaryButtonStyle(fill: Theme.dangerFill))
                        .disabled(password.isEmpty || isWorking)
                }
                .padding(20)
            }
            .background(Theme.background)
            .navigationTitle("Delete account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private func delete() {
        isWorking = true
        error = nil
        Task {
            do {
                try await auth.confirmPassword(password)
                try services.eraseEverything()
            } catch {
                self.error = error.localizedDescription
            }
            isWorking = false
        }
    }
}
