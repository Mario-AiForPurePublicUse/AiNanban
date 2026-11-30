import SwiftUI

/// Report a bug, request a feature, ask a question, share feedback, and see what was sent.
///
/// Each request opens a message in the owner's own Mail app, filled in and ready. Nothing is
/// sent until they press Send there, and nothing private is added to it.
struct HelpSupportScreen: View {
    @Environment(SupportStore.self) private var support

    var body: some View {
        SettingsScreen(title: "Help and support") {
            SetupCard(
                title: "Contact us",
                footer: "Each one prepares an email in your Mail app. Nothing is sent until you press Send there."
            ) {
                ForEach(SupportCategory.allCases) { category in
                    NavigationLink {
                        SupportFormScreen(category: category)
                    } label: {
                        row(symbol: category.symbol, title: category.title)
                    }
                    .buttonStyle(.plain)
                }
            }

            SetupCard(title: "Your requests") {
                NavigationLink {
                    MyRequestsScreen()
                } label: {
                    row(symbol: "tray.full", title: "View my requests", detail: support.value.isEmpty ? nil : "\(support.value.count)")
                }
                .buttonStyle(.plain)
            }

            SetupCard(title: "Or write to us directly", footer: "Please don't send passwords or anything you wouldn't want read.") {
                Link(SupportConfig.address, destination: URL(string: "mailto:\(SupportConfig.address)")!)
                    .font(.body)
            }
        }
    }

    private func row(symbol: String, title: String, detail: String? = nil) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).foregroundStyle(Theme.accent).frame(width: 28).accessibilityHidden(true)
            Text(title).foregroundStyle(.primary)
            Spacer()
            if let detail { Text(detail).foregroundStyle(.secondary) }
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary).accessibilityHidden(true)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

struct SupportFormScreen: View {
    let category: SupportCategory

    @Environment(ProfileStore.self) private var profile
    @Environment(AuthStore.self) private var auth
    @Environment(SupportStore.self) private var support
    @Environment(IntelligenceStore.self) private var intelligence

    @State private var message = ""
    @State private var name = ""
    @State private var email = ""
    @State private var includeDiagnostics = false
    @State private var created: SupportRequest.ID?

    private var diagnostics: String { SupportComposer.diagnostics(modelStatus: modelStatus) }

    private var modelStatus: String {
        switch intelligence.phase {
        case .ready: "installed and working"
        case .downloading, .verifying, .loading, .testing, .waitingForWiFi, .paused: "installing"
        case .failed: "install failed"
        case .unsupported: "not supported on this iPhone"
        case .needsConfirmation, .checking: "not installed"
        case .runtimeUnavailable: "not available on this device"
        case .demonstration: "simulator demonstration mode (no language model)"
        }
    }

    private var problem: String? {
        if message.trimmed.count < 10 { return "Tell us a little more (at least 10 characters)." }
        if name.trimmed.isEmpty { return "Add your name so we know who to reply to." }
        if !AuthStore.isValid(email: AuthStore.normalized(email)) { return "Add an email address we can reply to." }
        return nil
    }

    var body: some View {
        SettingsScreen(title: category.title) {
            SetupCard(title: "What's happening?") {
                TextInput(title: "Describe it", text: $message, prompt: category.prompt, multiline: true)
            }

            SetupCard(title: "Your details", footer: "So the team can reply. These go in the email only.") {
                TextInput(title: "Name", text: $name)
                TextInput(title: "Email address", text: $email)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
            }

            SetupCard(
                title: "Diagnostics",
                footer: "Off unless you choose. Your memory, calendar, contacts, calls and conversations are never included."
            ) {
                ToggleRow(title: "Include diagnostic information", subtitle: "Helps us find problems faster.", isOn: $includeDiagnostics)
                if includeDiagnostics {
                    Text(diagnostics)
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Text("This is exactly what will be added.").font(.footnote).foregroundStyle(.secondary)
                }
            }

            if let problem, !message.isEmpty || !name.isEmpty {
                InlineMessage(text: problem, kind: .info)
            }
            Button("Prepare email") { create() }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(problem != nil)
        }
        .onAppear {
            if name.isEmpty { name = profile.value.fullName }
            if email.isEmpty { email = auth.accountEmail ?? profile.value.email }
        }
        .navigationDestination(item: $created) { id in
            SupportDetailScreen(requestID: id)
        }
    }

    private func create() {
        let request = SupportRequest(
            reference: SupportReference.make(),
            category: category,
            message: message.trimmed,
            contactName: name.trimmed,
            contactEmail: AuthStore.normalized(email),
            appVersion: AppInfo.versionText,
            diagnostics: includeDiagnostics ? diagnostics : nil
        )
        support.add(request)
        created = request.id
    }
}

struct SupportDetailScreen: View {
    let requestID: SupportRequest.ID

    @Environment(SupportStore.self) private var support
    @Environment(\.openURL) private var openURL

    @State private var mailProblem: String?
    @State private var opened = false
    @State private var copied = false
    @State private var confirmDelete = false

    private var request: SupportRequest? { support.value.first { $0.id == requestID } }

    var body: some View {
        if let request {
            SettingsScreen(title: request.category.title) {
                SetupCard(title: "Reference", footer: "Quote this in any follow-up so we can find your request.") {
                    Text(request.reference).font(.system(.title3, design: .monospaced, weight: .semibold)).textSelection(.enabled)
                    StatusBadge(
                        text: request.status == .sent ? "Sent from Mail" : "Email not sent yet",
                        color: request.status == .sent ? Theme.available : Theme.standby
                    )
                }

                SetupCard(title: "Your message") {
                    Text(request.message).font(.body)
                    if request.diagnostics != nil {
                        Label("Includes the diagnostic information you chose", systemImage: "stethoscope")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }

                if request.status == .prepared {
                    SetupCard(
                        title: "Send it",
                        footer: "This opens your Mail app with the message ready. Nothing is sent until you press Send there. Our team replies by email; an automatic confirmation needs a support server, which isn't set up yet."
                    ) {
                        Button("Open in Mail") { openMail(request) }
                            .buttonStyle(PrimaryButtonStyle())
                        Button(copied ? "Copied" : "Copy the message instead") {
                            UIPasteboard.general.string = "To: \(SupportConfig.address)\nSubject: \(SupportComposer.subject(for: request))\n\n\(SupportComposer.body(for: request))"
                            copied = true
                        }
                        .buttonStyle(QuietButtonStyle())
                        if let mailProblem { InlineMessage(text: mailProblem) }
                    }
                    if opened {
                        SetupCard(title: "Did you send it?") {
                            Button("Yes, I sent it") { support.markSent(request.id) }
                                .buttonStyle(.borderedProminent)
                                .buttonBorderShape(.capsule)
                                .tint(Theme.accentFill)
                        }
                    }
                }

                SetupCard {
                    Button("Delete this request", role: .destructive) { confirmDelete = true }
                        .buttonStyle(QuietButtonStyle())
                        .tint(Theme.danger)
                }
            }
            .confirmationDialog("Delete this request?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { support.delete(request.id) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This only removes it from this list. An email you already sent can't be recalled.")
            }
        } else {
            ContentUnavailableView("This request was deleted", systemImage: "trash")
        }
    }

    private func openMail(_ request: SupportRequest) {
        mailProblem = nil
        guard let url = SupportComposer.mailURL(for: request) else {
            mailProblem = "The email couldn't be prepared."
            return
        }
        openURL(url) { accepted in
            if accepted {
                opened = true
            } else {
                mailProblem = "Mail couldn't be opened. Is an email account set up on this iPhone? You can copy the message and send it from any email app to \(SupportConfig.address)."
            }
        }
    }
}

struct MyRequestsScreen: View {
    @Environment(SupportStore.self) private var support

    var body: some View {
        Group {
            if support.value.isEmpty {
                ContentUnavailableView(
                    "No requests yet",
                    systemImage: "tray",
                    description: Text("Anything you report or ask will be listed here with its reference.")
                )
            } else {
                List {
                    ForEach(support.value) { request in
                        NavigationLink {
                            SupportDetailScreen(requestID: request.id)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(request.category.title).font(.headline)
                                    Spacer()
                                    Text(request.createdAt, format: .dateTime.day().month(.abbreviated))
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                                Text(request.reference).font(.system(.footnote, design: .monospaced)).foregroundStyle(.secondary)
                                Text(request.status == .sent ? "Sent from Mail" : "Email not sent yet")
                                    .font(.footnote)
                                    .foregroundStyle(request.status == .sent ? Theme.available : Theme.standby)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
        }
        .background(Theme.background)
        .navigationTitle("My requests")
        .navigationBarTitleDisplayMode(.inline)
    }
}
