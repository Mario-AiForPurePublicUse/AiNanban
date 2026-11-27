import SwiftUI

/// Lists the optional setup groups the owner skipped, so they can finish them any time.
struct FinishSetupCard: View {
    let sections: [SetupSection]
    let onSelect: (SetupSection) -> Void

    var body: some View {
        SetupCard(title: "Finish setting up", footer: "You skipped these. I work better with them, but they're up to you.") {
            ForEach(sections) { section in
                Button {
                    onSelect(section)
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: section.symbol)
                            .foregroundStyle(Theme.accent)
                            .frame(width: 28)
                            .accessibilityHidden(true)
                        Text(section.title)
                            .font(.body)
                            .foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// One setup group in a sheet. Done marks the group as finished.
struct SetupSectionSheet: View {
    let section: SetupSection

    @Environment(OnboardingStore.self) private var onboarding
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                panel.padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.background)
            .navigationTitle(section.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        onboarding.complete(section)
                        dismiss()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var panel: some View {
        switch section {
        case .assistant: AssistantPanel()
        case .aboutYou: AboutYouPanel()
        case .connectors: ConnectorsPanel()
        case .preferences: SecretaryPanel()
        case .intelligence: IntelligencePanel()
        }
    }
}
