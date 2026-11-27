import SwiftUI

/// The conversational setup that follows account creation. Each step after the account is optional.
struct OnboardingFlow: View {
    @Environment(OnboardingStore.self) private var onboarding
    @Environment(ProfileStore.self) private var profile
    @Environment(AssistantStore.self) private var assistant

    private var firstName: String {
        let preferred = assistant.value.addressUserAs.trimmingCharacters(in: .whitespaces)
        return preferred.isEmpty ? profile.value.firstName : preferred
    }

    private var assistantName: String {
        let name = assistant.value.name.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "your assistant" : name
    }

    var body: some View {
        PinnedActionScreen {
            VStack(alignment: .leading, spacing: 24) {
                ConversationalHeader(title: title, subtitle: subtitle)
                stepContent
            }
        } actions: {
            if onboarding.isLastStep {
                Button("Meet \(assistantName)") { onboarding.finish() }
                    .buttonStyle(PrimaryButtonStyle())
            } else {
                Button("Continue") { onboarding.advance(skipping: false) }
                    .buttonStyle(PrimaryButtonStyle())
                Button("Skip for now") { onboarding.advance(skipping: true) }
                    .buttonStyle(QuietButtonStyle())
            }
        }
        .id(onboarding.step)
        .transition(.opacity)
        .safeAreaInset(edge: .top) { progressBar }
        .animation(.smooth(duration: 0.35), value: onboarding.step)
    }

    // MARK: Header

    private var progressBar: some View {
        HStack(spacing: 12) {
            Button {
                onboarding.back()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
            }
            .opacity(onboarding.canGoBack ? 1 : 0)
            .disabled(!onboarding.canGoBack)
            .accessibilityLabel("Back")

            HStack(spacing: 6) {
                ForEach(OnboardingStep.allCases, id: \.rawValue) { step in
                    Capsule()
                        .fill(step.rawValue <= onboarding.step.rawValue ? Theme.accent : Color.secondary.opacity(0.25))
                        .frame(height: 4)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Step \(onboarding.step.rawValue + 1) of \(OnboardingStep.allCases.count)")

            Color.clear.frame(width: 44, height: 44)
        }
        .padding(.horizontal, 12)
        .background(Theme.background)
    }

    private var title: String {
        switch onboarding.step {
        case .assistant: "Let's make me yours."
        case .aboutYou: "Tell me about you."
        case .connectors: "Connect what helps."
        case .timing: "When should I step in?"
        case .boundaries: "What may I share, and do?"
        case .finish: firstName.isEmpty ? "You're all set." : "You're all set, \(firstName)."
        }
    }

    private var subtitle: String {
        switch onboarding.step {
        case .assistant: "Pick my name, my voice and how I talk. You can change all of it later."
        case .aboutYou: "Share only what you like. It becomes my memory of you, and you can edit or delete it at any time."
        case .connectors: "Everything here is optional. I only see what you allow."
        case .timing: "Tell me when to handle things, when to interrupt you, and who comes first."
        case .boundaries: "Decide what stays private and what I must check with you first."
        case .finish: "Here's where we are. Anything you skipped is waiting on Home whenever you're ready."
        }
    }

    @ViewBuilder
    private var stepContent: some View {
        switch onboarding.step {
        case .assistant: AssistantPanel()
        case .aboutYou: AboutYouPanel()
        case .connectors: ConnectorsPanel()
        case .timing: SecretaryTimingPanel()
        case .boundaries: SecretaryBoundariesPanel()
        case .finish: FinishSummary()
        }
    }
}

private struct FinishSummary: View {
    @Environment(OnboardingStore.self) private var onboarding
    @Environment(AssistantStore.self) private var assistant
    @Environment(MemoryStore.self) private var memory
    @Environment(ConnectorStore.self) private var connectors

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            SetupCard(title: "So far") {
                SummaryRow(
                    label: "Assistant",
                    value: "\(assistant.value.name) · \(assistant.value.language.name) · \(assistant.value.style.title)"
                )
                SummaryRow(
                    label: "Memory",
                    value: memory.entries.isEmpty ? "Nothing yet" : "\(memory.entries.count) \(memory.entries.count == 1 ? "thing" : "things") about you"
                )
                SummaryRow(
                    label: "Connections",
                    value: connectors.connectedCount == 0 ? "None yet" : "\(connectors.connectedCount) connected"
                )
                if !onboarding.incompleteSections.isEmpty {
                    SummaryRow(
                        label: "For later",
                        value: onboarding.incompleteSections.map(\.title).joined(separator: ", ")
                    )
                }
            }
            SetupCard(title: "Security") {
                FaceIDRow()
            }
        }
    }
}

private struct SummaryRow: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.footnote.weight(.medium)).foregroundStyle(.secondary)
            Text(value).font(.body)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
