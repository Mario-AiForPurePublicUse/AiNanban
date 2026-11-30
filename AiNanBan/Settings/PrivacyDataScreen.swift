import SwiftUI

/// Everything about the owner's data: take a copy, clear parts, or delete it all.
struct PrivacyDataScreen: View {
    @Environment(AppServices.self) private var services
    @Environment(ProfileStore.self) private var profile
    @Environment(AssistantStore.self) private var assistant
    @Environment(SecretaryStore.self) private var secretary
    @Environment(MemoryStore.self) private var memory
    @Environment(ConnectorStore.self) private var connectors
    @Environment(SettingsStore.self) private var settings
    @Environment(SupportStore.self) private var support
    @Environment(AuthStore.self) private var auth
    @Environment(ConversationStore.self) private var conversations

    @State private var exportURL: URL?
    @State private var exportError: String?
    @State private var confirmClearChat = false
    @State private var showingConversations = false
    @State private var confirmClearMemory = false
    @State private var showingDelete = false

    var body: some View {
        SettingsScreen(title: "Privacy and data") {
            SetupCard(
                title: "Your data",
                footer: "Everything is stored on this iPhone. The only things that leave it are the one-time model download and emails you choose to send to support."
            ) {
                Label("Nothing is uploaded or shared for you.", systemImage: "lock.iphone")
                    .font(.subheadline)
            }

            SetupCard(
                title: "Take a copy",
                footer: "A single file with your profile, preferences, memory, saved conversations, connections and support requests. It leaves out your password, your picture and the language model. It contains personal details, so share it only with someone you trust."
            ) {
                Button("Prepare my data") { prepareExport() }
                    .buttonStyle(QuietButtonStyle())
                if let exportURL {
                    ShareLink(item: exportURL) {
                        Label("Share \(exportURL.lastPathComponent)", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(QuietButtonStyle())
                }
                if let exportError { InlineMessage(text: exportError) }
            }

            SetupCard(
                title: "Conversations",
                footer: "Your conversations with the assistant, typed or spoken, are kept only on this iPhone. Spoken conversations are saved as text: the sound is never recorded or kept."
            ) {
                ForEach(ConversationRetention.allCases) { option in
                    OptionRow(title: option.title, isSelected: settings.value.conversationRetention == option) {
                        settings.value.conversationRetention = option
                        conversations.prune()
                    }
                }
                Button("Review saved conversations (\(conversations.conversations.count))") { showingConversations = true }
                    .buttonStyle(QuietButtonStyle())
                Button("Delete all saved conversations", role: .destructive) { confirmClearChat = true }
                    .buttonStyle(QuietButtonStyle())
                    .tint(Theme.danger)
                    .disabled(conversations.conversations.isEmpty)
            }

            SetupCard(title: "Clear parts of it") {
                Button("Delete everything I remember about you (\(memory.entries.count))", role: .destructive) { confirmClearMemory = true }
                    .buttonStyle(QuietButtonStyle())
                    .tint(Theme.danger)
                    .disabled(memory.entries.isEmpty)
                NavigationLink {
                    SettingsScreen(title: "Local Intelligence") { LocalIntelligencePanel() }
                } label: {
                    NavRowLabel(title: "The language model on this iPhone", symbol: "cpu")
                }
                .buttonStyle(.plain)
            }

            SetupCard(
                title: "Delete account",
                footer: "Erases your account, your password, your memory and every preference from this iPhone. The downloaded language model stays, so the next account doesn't have to download it again."
            ) {
                Button("Delete account and data", role: .destructive) { showingDelete = true }
                    .buttonStyle(QuietButtonStyle())
                    .tint(Theme.danger)
            }
        }
        .confirmationDialog("Delete every saved conversation?", isPresented: $confirmClearChat, titleVisibility: .visible) {
            Button("Delete conversations", role: .destructive) {
                services.chat.clear()
                conversations.deleteAll()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This can't be undone. Your memory and the Activity Center are not affected.")
        }
        .sheet(isPresented: $showingConversations) { ConversationListView(chat: services.chat) }
        .confirmationDialog("Delete everything I remember about you?", isPresented: $confirmClearMemory, titleVisibility: .visible) {
            Button("Delete my memory", role: .destructive) { memory.deleteEverything() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This can't be undone. Your profile and preferences stay.")
        }
        .sheet(isPresented: $showingDelete) { DeleteAccountSheet() }
    }

    private func prepareExport() {
        exportError = nil
        let export = DataExport(
            exportedAt: .now,
            appVersion: AppInfo.versionText,
            account: .init(signInEmail: auth.accountEmail),
            profile: profile.value,
            assistant: assistant.value,
            secretary: secretary.value,
            memory: memory.entries,
            connectedServices: connectors.catalog.filter { connectors.isConnected($0.id) }.map(\.title),
            settings: settings.value,
            supportRequests: support.value,
            conversations: conversations.conversations
        )
        do {
            exportURL = try DataExporter.write(export)
        } catch {
            exportURL = nil
            exportError = "The file couldn't be prepared: \(error.localizedDescription)"
        }
    }
}

enum AppInfo {
    static var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?" }
    static var build: String { Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?" }
    static var versionText: String { "\(version) (\(build))" }
}
