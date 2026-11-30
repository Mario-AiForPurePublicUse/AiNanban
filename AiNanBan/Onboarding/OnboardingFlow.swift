import SwiftUI

/// The conversational setup that follows account creation. Each step after the account is optional.
///
/// Only the step's content moves between steps. The progress bar and the buttons stay where
/// they are, so the screen feels like one continuous conversation instead of a series of pages.
struct OnboardingFlow: View {
    @Environment(OnboardingStore.self) private var onboarding
    @Environment(ProfileStore.self) private var profile
    @Environment(AssistantStore.self) private var assistant
    @Environment(IntelligenceStore.self) private var intelligence
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var direction = StepDirection.forward
    /// True while a step change settles, so a double tap cannot skip a step.
    @State private var isMoving = false

    private var firstName: String {
        let preferred = assistant.value.addressUserAs.trimmingCharacters(in: .whitespaces)
        return preferred.isEmpty ? profile.value.firstName : preferred
    }

    private var assistantName: String {
        let name = assistant.value.name.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "your assistant" : name
    }

    var body: some View {
        ZStack {
            stepScreen
                .id(onboarding.step)
                .transition(.step(direction, reduceMotion: reduceMotion, entersByStagger: true))
        }
        .safeAreaInset(edge: .top) { progressBar }
        .safeAreaInset(edge: .bottom) { actions }
        .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.6), trigger: onboarding.step)
    }

    // MARK: Step

    private var stepScreen: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                ConversationalHeader(title: title, subtitle: subtitle, animatesIn: true, animationDelay: Motion.arrivalDelay)
                stepContent
                    .staggeredAppear(3, after: Motion.arrivalDelay)
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollIndicators(.hidden)
    }

    // MARK: Navigation

    private func next(skipping: Bool) {
        guard !isMoving else { return }
        isMoving = true
        animatedStepChange(prepare: { direction = .forward }) {
            onboarding.advance(skipping: skipping)
        }
        settle()
    }

    private func back() {
        guard !isMoving, onboarding.canGoBack else { return }
        isMoving = true
        animatedStepChange(prepare: { direction = .backward }) {
            onboarding.back()
        }
        settle()
    }

    private func settle() {
        Task {
            try? await Task.sleep(for: Motion.settle)
            isMoving = false
        }
    }

    private var actions: some View {
        VStack(spacing: 4) {
            if onboarding.isLastStep {
                Button { onboarding.finish() } label: {
                    Text("Meet \(assistantName)").contentTransition(.opacity)
                }
                .buttonStyle(PrimaryButtonStyle())
            } else {
                Button { next(skipping: onboarding.step == .intelligence && intelligence.phase.isUnstarted) } label: {
                    Text("Continue").contentTransition(.opacity)
                }
                .buttonStyle(PrimaryButtonStyle())
                Button("Skip for now") { next(skipping: true) }
                    .buttonStyle(QuietButtonStyle())
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(.regularMaterial)
        .animation(Motion.step, value: onboarding.isLastStep)
    }

    // MARK: Header

    private var progressBar: some View {
        HStack(spacing: 12) {
            Button(action: back) {
                Image(systemName: "chevron.left")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
            }
            .opacity(onboarding.canGoBack ? 1 : 0)
            .disabled(!onboarding.canGoBack)
            .accessibilityLabel("Back")

            HStack(spacing: 6) {
                ForEach(OnboardingStep.allCases, id: \.rawValue) { step in
                    let reached = step.rawValue <= onboarding.step.rawValue
                    Capsule()
                        .fill(Color.secondary.opacity(0.25))
                        .frame(height: 4)
                        .overlay(alignment: .leading) {
                            // Each segment fills from the left, so progress visibly travels forward.
                            Capsule()
                                .fill(Theme.accent)
                                .scaleEffect(x: reached ? 1 : 0, anchor: .leading)
                        }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Step \(onboarding.step.rawValue + 1) of \(OnboardingStep.allCases.count)")

            Color.clear.frame(width: 44, height: 44)
        }
        .padding(.horizontal, 12)
        .background(Theme.background)
        .animation(Motion.step, value: onboarding.step)
    }

    private var title: String {
        switch onboarding.step {
        case .assistant: "Let's make me yours."
        case .aboutYou: "Tell me about you."
        case .connectors: "Connect what helps."
        case .timing: "When should I step in?"
        case .boundaries: "What may I share, and do?"
        case .intelligence: "Give me a brain."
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
        case .intelligence: "I think on this iPhone, so what you tell me stays private. Let's install what I need. You can carry on while it downloads."
        case .finish: "Here's where we are. Anything you skipped is waiting on Home whenever you're ready."
        }
    }

    @ViewBuilder
    private var stepContent: some View {
        switch onboarding.step {
        case .assistant: AssistantPanel()
        case .aboutYou: AboutYouPanel()
        case .connectors: ConnectorsPanel(showsUnavailable: false)
        case .timing: SecretaryTimingPanel()
        case .boundaries: SecretaryBoundariesPanel()
        case .intelligence: IntelligencePanel()
        case .finish: FinishSummary()
        }
    }
}

private struct FinishSummary: View {
    @Environment(OnboardingStore.self) private var onboarding
    @Environment(AssistantStore.self) private var assistant
    @Environment(MemoryStore.self) private var memory
    @Environment(ConnectorStore.self) private var connectors
    @Environment(IntelligenceStore.self) private var intelligence

    private var intelligenceSummary: String {
        switch intelligence.phase {
        case .ready: "Ready on this iPhone"
        case .downloading, .verifying, .loading, .testing, .waitingForWiFi, .paused: "Installing. It finishes in the background."
        case .failed: "Needs attention. Open Settings → Local Intelligence."
        case .unsupported: "Not available on this iPhone"
        case .needsConfirmation, .checking: "Not installed yet"
        case .runtimeUnavailable: "Not available on this device"
        case .demonstration: "Simulator demonstration mode"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            SetupCard(title: "So far") {
                SummaryRow(label: "On-device intelligence", value: intelligenceSummary)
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
