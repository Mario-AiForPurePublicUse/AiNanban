import SwiftUI

/// Every connector with its status, purpose, required permission and Connect/Disconnect.
/// Connecting is always optional.
struct ConnectorsPanel: View {
    /// Onboarding shows only what can be connected today; Settings also lists what is coming.
    var showsUnavailable = true

    @Environment(ConnectorStore.self) private var connectors
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            ForEach(ConnectorProvider.allCases) { provider in
                let infos = connectors.catalog.filter {
                    $0.provider == provider && (showsUnavailable || $0.availability == .supported)
                }
                if !infos.isEmpty {
                    if showsUnavailable { Eyebrow(provider.title).padding(.horizontal, 4) }
                    ForEach(infos) { info in
                        ConnectorCard(info: info)
                    }
                }
            }
            Text("Nothing here is required. I only see what you allow, it stays on this iPhone, and you can disconnect at any time.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { connectors.refresh() }
        }
    }
}

private struct ConnectorCard: View {
    let info: ConnectorInfo

    @Environment(ConnectorStore.self) private var connectors
    @Environment(DigestStore.self) private var digest
    @Environment(\.openURL) private var openURL

    @State private var isWorking = false
    @State private var error: String?

    var body: some View {
        let status = connectors.status(info.id)

        SetupCard {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: info.symbol)
                    .font(.title3)
                    .foregroundStyle(Theme.accent)
                    .frame(width: 44, height: 44)
                    .background(Theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(info.title).font(.headline)
                        Spacer(minLength: 8)
                        badge(for: status)
                    }
                    Text(info.purpose)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Label("Permission: \(info.permission)", systemImage: "hand.raised")
                if let usedToday = info.usedToday {
                    Label("Used today: \(usedToday)", systemImage: "checkmark.seal")
                }
                if status == .connected, let updated = lastUpdate {
                    Label("Last updated \(updated.formatted(date: .omitted, time: .shortened))", systemImage: "arrow.triangle.2.circlepath")
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)

            if case let .unavailable(reason) = info.availability {
                InlineMessage(text: reason, kind: .info)
            }
            if let error {
                InlineMessage(text: error)
            }
            actions(for: status)
        }
        .accessibilityElement(children: .contain)
    }

    /// Calendar and Reminders feed the briefing; Contacts are read only when picking someone.
    private var lastUpdate: Date? {
        info.id == .calendar || info.id == .reminders ? digest.lastRefresh : nil
    }

    @ViewBuilder
    private func actions(for status: ConnectorStatus) -> some View {
        switch status {
        case .connected:
            Button("Disconnect") { connectors.disconnect(info.id) }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .tint(.secondary)
        case .notConnected:
            Button(isWorking ? "Connecting…" : "Connect") { connect() }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .tint(Theme.accentFill)
                .disabled(isWorking)
        case .denied:
            VStack(alignment: .leading, spacing: 8) {
                InlineMessage(text: "Access is turned off in iOS Settings.", kind: .info)
                Button("Open iOS Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .tint(Theme.accent)
            }
        case .unavailable:
            EmptyView()
        }
    }

    private func badge(for status: ConnectorStatus) -> some View {
        switch status {
        case .connected: StatusBadge(text: "Connected", color: Theme.available)
        case .notConnected: StatusBadge(text: "Not connected", color: Theme.standby)
        case .denied: StatusBadge(text: "Access denied", color: Theme.danger)
        case .unavailable: StatusBadge(text: "Unavailable", color: Theme.standby)
        }
    }

    private func connect() {
        isWorking = true
        error = nil
        Task {
            do {
                try await connectors.connect(info.id)
            } catch {
                self.error = error.localizedDescription
            }
            isWorking = false
        }
    }
}
