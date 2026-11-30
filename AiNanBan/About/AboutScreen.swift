import SwiftUI

extension IntelligencePhase {
    /// A short, customer-readable status for the About screen.
    var aboutSummary: String {
        switch self {
        case .checking: "Checking this iPhone"
        case .unsupported: "Not supported on this iPhone"
        case .needsConfirmation: "Not installed yet"
        case .waitingForWiFi: "Waiting for Wi-Fi"
        case .downloading: "Downloading"
        case .paused: "Download paused"
        case .verifying: "Checking downloaded files"
        case .loading: "Loading"
        case .testing: "Testing"
        case .ready: "Ready"
        case .failed: "Needs attention"
        case .runtimeUnavailable: "Not available on this device"
        case .demonstration: "Demonstration mode (simulator)"
        }
    }
}

/// Settings → About AiNanBan: what is installed, the state of the on-device assistant, the
/// bundled release history, and where to find legal and support information.
struct AboutScreen: View {
    @Environment(IntelligenceStore.self) private var intelligence
    @State private var loaded: Result<ReleaseHistory, ReleaseHistoryError>

    init() {
        _loaded = State(initialValue: Result { try ReleaseHistory.bundled() }.mapError { $0 as? ReleaseHistoryError ?? .unreadable($0.localizedDescription) })
    }

    private var installedEntry: ReleaseHistory.Release? {
        guard case let .success(history) = loaded else { return nil }
        return history.releases.first { $0.version == AppInfo.version }
    }

    var body: some View {
        SettingsScreen(title: "About AiNanBan") {
            SetupCard(title: "This app") {
                DetailRow(label: "Application", value: "AiNanBan")
                DetailRow(label: "Version", value: AppInfo.version)
                DetailRow(label: "Build", value: AppInfo.build)
                if let dateText = installedEntry?.dateText {
                    DetailRow(label: "Released", value: dateText)
                }
            }

            SetupCard(title: "On-device assistant") {
                DetailRow(label: "Status", value: intelligence.phase.aboutSummary)
                DetailRow(label: "Model", value: intelligence.installedModel?.displayName ?? intelligence.selection?.model.displayName ?? "None selected")
                DetailRow(label: "Model version", value: intelligence.installed.map { String($0.revision.prefix(7)) } ?? "Not installed")
            }

            switch loaded {
            case let .success(history):
                ReleaseHistorySection(history: history)
            case let .failure(error):
                SetupCard(title: "What's New & Version History") {
                    InlineMessage(text: error.localizedDescription)
                }
            }

            SetupCard(title: "Legal and support") {
                NavigationLink {
                    LegalScreen()
                } label: {
                    NavRowLabel(title: "Legal and licences", symbol: "doc.text")
                }
                .buttonStyle(.plain)
                DetailRow(label: "Privacy policy", value: "Not published yet")
                NavigationLink {
                    HelpSupportScreen()
                } label: {
                    NavRowLabel(title: "Help and support", symbol: "questionmark.circle")
                }
                .buttonStyle(.plain)
                if let mail = URL(string: "mailto:\(SupportConfig.address)") {
                    Link(SupportConfig.address, destination: mail)
                        .font(.subheadline)
                        .frame(minHeight: 44, alignment: .leading)
                }
                NavigationLink {
                    WorksTodayScreen()
                } label: {
                    NavRowLabel(title: "What works today", symbol: "checklist")
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - What's New & Version History

/// Every release, newest first. The installed version starts open and the rest closed.
struct ReleaseHistorySection: View {
    let history: ReleaseHistory
    let installedVersion: String

    @State private var expanded: Set<String>
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(history: ReleaseHistory, installedVersion: String = AppInfo.version) {
        self.history = history
        self.installedVersion = installedVersion
        _expanded = State(initialValue: history.release(installed: installedVersion).map { [$0.id] } ?? [])
    }

    private var allExpanded: Bool { expanded.count == history.releases.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Eyebrow("What's New & Version History").padding(.horizontal, 4)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 20) {
                Button("Expand all") { set(Set(history.releases.map(\.id))) }
                    .disabled(allExpanded)
                Button("Collapse all") { set([]) }
                    .disabled(expanded.isEmpty)
                Spacer(minLength: 0)
            }
            .font(.footnote.weight(.semibold))
            .buttonStyle(.borderless)
            .padding(.horizontal, 4)
            .frame(minHeight: 44)

            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(history.releases.enumerated()), id: \.element.id) { index, release in
                    if index > 0 { Divider().padding(.vertical, 4) }
                    row(for: release)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            .cardSurface()
        }
    }

    /// A release header that opens and closes its notes. A plain button rather than a
    /// DisclosureGroup, so the colours and alignment are exactly the card's and the open or
    /// closed state is spoken by VoiceOver.
    private func row(for release: ReleaseHistory.Release) -> some View {
        let isOpen = expanded.contains(release.id)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                set(isOpen ? expanded.subtracting([release.id]) : expanded.union([release.id]))
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    ReleaseHeader(release: release, isInstalled: release.version == installedVersion)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                        .padding(.top, 6)
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
            .accessibilityHint(isOpen ? "Collapses the release notes" : "Expands the release notes")

            if isOpen {
                ReleaseNotesList(release: release)
                    .padding(.top, 12)
                    .padding(.bottom, 4)
                    .transition(.opacity)
            }
        }
        .padding(.vertical, 6)
    }

    private func set(_ ids: Set<String>) {
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.25)) { expanded = ids }
    }
}

/// The always-visible part of a release: version, title, date and a one-line summary.
private struct ReleaseHeader: View {
    let release: ReleaseHistory.Release
    let isInstalled: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Version \(release.version)").font(.headline)
                if isInstalled {
                    Text("Installed")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Theme.accent.opacity(0.15), in: Capsule())
                        .foregroundStyle(Theme.accent)
                }
            }
            Text(release.title).font(.subheadline.weight(.medium))
            Text(release.statusText).font(.footnote).foregroundStyle(.secondary)
            Text(release.summary).font(.footnote).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

/// The categories of one release. Only categories with entries are shown.
struct ReleaseNotesList: View {
    let release: ReleaseHistory.Release
    var showsLimitations = true

    private var sections: [ReleaseHistory.Section] {
        release.sections.filter { showsLimitations || $0.category != .limitations }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(sections) { section in
                VStack(alignment: .leading, spacing: 6) {
                    Label {
                        Text(section.category.title).font(.subheadline.weight(.semibold))
                    } icon: {
                        Image(systemName: section.category.symbol)
                            .foregroundStyle(section.category == .limitations ? Theme.standby : Theme.accent)
                    }
                    .accessibilityAddTraits(.isHeader)
                    ForEach(Array(section.items.enumerated()), id: \.offset) { _, item in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("•").accessibilityHidden(true)
                            Text(item).fixedSize(horizontal: false, vertical: true)
                        }
                        .font(.subheadline)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - After an update

/// Shown once after an update, listing what changed since the version the customer had.
struct WhatsNewSheet: View {
    let releases: [ReleaseHistory.Release]
    let onDone: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    ForEach(Array(releases.enumerated()), id: \.element.id) { index, release in
                        SetupCard(title: "Version \(release.version)") {
                            Text(release.title).font(.headline)
                            Text(release.summary).font(.subheadline).foregroundStyle(.secondary)
                            // Limitations are repeated from version to version; the newest list is the current one.
                            ReleaseNotesList(release: release, showsLimitations: index == 0)
                        }
                    }
                }
                .padding(20)
            }
            .background(Theme.background)
            .navigationTitle("What's New")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: onDone)
                }
            }
        }
    }
}
