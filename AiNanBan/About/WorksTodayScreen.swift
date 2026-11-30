import SwiftUI

/// An honest list of what the app does today and what is not built yet.
struct WorksTodayScreen: View {
    private struct Capability: Identifiable {
        let id = UUID()
        let title: String
        let detail: String
    }

    private let working = [
        Capability(title: "Local account", detail: "Email and password, stored as a salted hash in the Keychain, with Face ID, attempt limiting, automatic re-lock and a privacy shield."),
        Capability(title: "My profile", detail: "Photo, names, phone, occupation and organization (saved into my memory of you), language, time zone and working hours."),
        Capability(title: "Personalization", detail: "Assistant name, language, voice (with a spoken preview) and style."),
        Capability(title: "Personal memory", detail: "What you share is kept on this iPhone and can be reviewed, edited, exported and deleted."),
        Capability(title: "Calendar, Reminders, Contacts", detail: "Connect them to see today's briefing and pick priority contacts."),
        Capability(title: "Daily briefing reminder", detail: "A notification at the time you choose, with no personal details on the lock screen."),
        Capability(title: "Help and support", detail: "Prepares a message in your Mail app with a reference number and optional diagnostics. You press Send."),
        Capability(title: "Your data", detail: "Export a copy, clear the conversation or memory, or delete the account."),
        Capability(title: "On-device conversation", detail: "A text chat answered by a language model that runs inside this app, with no cloud. It installs from onboarding or Settings → Local Intelligence."),
        Capability(title: "About and version history", detail: "The installed version, the state of the on-device assistant, and every release, available offline."),
        Capability(title: "Reminders, events and notes for you", detail: "The assistant can look at your calendar and reminders, find free time, and add events, reminders, commitments and callback notes. In Restricted mode it asks first; Balanced and Proactive let routine things through. Every result is checked, and what happened is in the Activity Center."),
        Capability(title: "Conversation history", detail: "Conversations are kept on this iPhone for as long as you choose, and you can review, continue, copy, read aloud and delete them."),
        Capability(title: "Voice conversation", detail: "Talk to the assistant and hear it answer. Recognition runs on the iPhone only and the microphone is on only while a voice conversation is open. It has not been checked on a physical iPhone yet, and it needs a language the iPhone can recognise on its own."),
    ]

    private let planned = [
        Capability(title: "Handling calls", detail: "iOS doesn't let apps answer or intercept calls, so this needs a different approach."),
        Capability(title: "Email for you", detail: "Drafting and sending email on your behalf isn't built."),
        Capability(title: "Handling requests when you are busy", detail: "The timing preferences (when to step in, who may interrupt) are saved but only apply to calls, which aren't handled yet."),
        Capability(title: "Google, Microsoft and Files", detail: "Shown in Connectors as unavailable. They need sign-in services that aren't set up."),
        Capability(title: "Cloud account", detail: "Accounts live only on this iPhone today. Sign in with Apple, Google or Microsoft needs an account server that isn't built."),
    ]

    var body: some View {
        SettingsScreen(title: "What works today") {
            SetupCard(title: "Working") {
                ForEach(working) { item in
                    row(item, symbol: "checkmark.seal.fill", tint: Theme.available)
                }
            }
            SetupCard(title: "Not built yet", footer: "Version \(AppInfo.versionText)") {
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
