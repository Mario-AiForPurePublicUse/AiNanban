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

/// Every preference collected during onboarding stays editable here.
struct SettingsView: View {
    @Environment(ProfileStore.self) private var profile
    @Environment(AuthStore.self) private var auth

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        AccountScreen()
                    } label: {
                        HStack(spacing: 14) {
                            Text(String(profile.value.fullName.first ?? "?").uppercased())
                                .font(.system(.title3, design: .serif, weight: .semibold))
                                .foregroundStyle(Theme.accent)
                                .frame(width: 46, height: 46)
                                .background(Theme.accent.opacity(0.14), in: Circle())
                                .accessibilityHidden(true)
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

                Section("About") {
                    NavigationLink {
                        AboutScreen()
                    } label: {
                        Label("What works today", systemImage: "checklist")
                    }
                }
                .listRowBackground(Theme.card)
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle("Settings")
        }
    }
}

// MARK: - Account

private struct AccountScreen: View {
    @Environment(ProfileStore.self) private var profile
    @Environment(AuthStore.self) private var auth
    @Environment(AppServices.self) private var services

    @State private var showingDelete = false
    @State private var signOutError: String?

    var body: some View {
        @Bindable var profile = profile

        SettingsScreen(title: "Account") {
            SetupCard(
                title: "Your details",
                footer: "Your email is how you sign in, so it can't be changed here."
            ) {
                TextInput(title: "Full name", text: $profile.value.fullName)
                    .textContentType(.name)
                FieldBox(title: "Email address") {
                    Text(auth.accountEmail ?? profile.value.email)
                        .foregroundStyle(.secondary)
                }
                TextInput(title: "Phone number", text: $profile.value.phone)
                    .keyboardType(.phonePad)
            }

            SetupCard(title: "Security") {
                FaceIDRow()
            }

            SetupCard(
                title: "Session",
                footer: "Signing out keeps everything on this iPhone. You'll need your password to come back."
            ) {
                Button("Sign out") {
                    do { try services.signOut() } catch { signOutError = error.localizedDescription }
                }
                .buttonStyle(QuietButtonStyle())
                if let signOutError {
                    InlineMessage(text: signOutError)
                }
            }

            SetupCard(
                title: "Delete account",
                footer: "Erases your account, your password, your memory and every preference from this iPhone."
            ) {
                Button("Delete account and data", role: .destructive) { showingDelete = true }
                    .buttonStyle(QuietButtonStyle())
                    .tint(Theme.danger)
            }
        }
        .sheet(isPresented: $showingDelete) {
            DeleteAccountSheet()
        }
    }
}

private struct DeleteAccountSheet: View {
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

// MARK: - What works today

private struct AboutScreen: View {
    private struct Capability: Identifiable {
        let id = UUID()
        let title: String
        let detail: String
    }

    private let working = [
        Capability(title: "Local account", detail: "Email and password, stored as a salted hash in the Keychain, with optional Face ID."),
        Capability(title: "Personalization", detail: "Assistant name, language, voice (with a spoken preview) and style."),
        Capability(title: "Personal memory", detail: "What you share is kept on this iPhone and can be reviewed, edited and deleted."),
        Capability(title: "Calendar, Reminders, Contacts", detail: "Connect them to see today's briefing and pick priority contacts."),
        Capability(title: "On-device conversation", detail: "A text chat answered by a language model that runs inside this app, with no cloud. It installs from onboarding or Settings → Local Intelligence."),
    ]

    private let planned = [
        Capability(title: "Handling calls", detail: "iOS doesn't let apps answer or intercept calls, so this needs a different approach."),
        Capability(title: "Voice conversation", detail: "Speaking to the assistant isn't built. The chat is text."),
        Capability(title: "Cloud account", detail: "Accounts live only on this iPhone today. Sign in with Apple, Google or Microsoft needs an account server that isn't built."),
        Capability(title: "Acting on your preferences", detail: "Secretary preferences are saved, but nothing applies them yet."),
        Capability(title: "Scheduling for you", detail: "Booking appointments on your behalf isn't built."),
        Capability(title: "Email and other services", detail: "Not built yet."),
        Capability(title: "Recent activity", detail: "Nothing records activity yet, so Home shows none."),
    ]

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "Version \(short) (\(build))"
    }

    var body: some View {
        SettingsScreen(title: "What works today") {
            SetupCard(title: "Working") {
                ForEach(working) { item in
                    row(item, symbol: "checkmark.seal.fill", tint: Theme.available)
                }
            }
            SetupCard(title: "Not built yet", footer: version) {
                ForEach(planned) { item in
                    row(item, symbol: "clock", tint: Theme.standby)
                }
            }
        }
    }

    private func row(_ item: Capability, symbol: String, tint: Color) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(.body.weight(.semibold))
                Text(item.detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
