import SwiftUI

/// The home screen. Every line is derived from the signed-in owner's account, preferences
/// and connections; nothing here is hardcoded to a person.
struct HomeView: View {
    let chat: ChatStore
    let onSeeAllActivity: () -> Void

    @Environment(ProfileStore.self) private var profile
    @Environment(AssistantStore.self) private var assistant
    @Environment(SecretaryStore.self) private var secretary
    @Environment(ConnectorStore.self) private var connectors
    @Environment(OnboardingStore.self) private var onboarding
    @Environment(DigestStore.self) private var digest
    @Environment(IntelligenceStore.self) private var intelligence
    @Environment(\.scenePhase) private var scenePhase

    @State private var showConversation = false
    @State private var setupSection: SetupSection?

    /// Nothing records activity yet, so this is always empty.
    private let recentActivity: [ActivityItem] = []

    private var ownerName: String {
        let preferred = assistant.value.addressUserAs.trimmingCharacters(in: .whitespacesAndNewlines)
        return preferred.isEmpty ? profile.value.firstName : preferred
    }

    private var assistantName: String {
        let name = assistant.value.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "AiNanBan" : name
    }

    private var orbMood: CompanionOrb.Mood {
        guard secretary.value.isActive else { return .resting }
        return chat.isReplying ? .active : .calm
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                // Each block rises into place a beat after the one above it when Home first opens.
                GreetingHeader(ownerName: ownerName, assistantName: assistantName)
                    .staggeredAppear(0)
                CompanionSection(mood: orbMood, assistantName: assistantName) { showConversation = true }
                    .staggeredAppear(1, from: 0.92)
                SecretaryStatusCard(assistantName: assistantName)
                    .staggeredAppear(2)
                if intelligence.phase.isWorking || intelligence.phase.isPausedOrFailed {
                    SetupCard(title: "On-device intelligence") { IntelligenceStatusBanner() }
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }
                if !onboarding.incompleteSections.isEmpty {
                    FinishSetupCard(sections: onboarding.incompleteSections) { setupSection = $0 }
                        .staggeredAppear(3)
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }
                DailyBriefingCard(
                    digest: digest.digest,
                    calendarConnected: connectors.isConnected(.calendar),
                    remindersConnected: connectors.isConnected(.reminders),
                    onChooseConnections: { setupSection = .connectors }
                )
                .staggeredAppear(4)
                RecentActivityCard(items: recentActivity, onSeeAll: onSeeAllActivity)
                    .staggeredAppear(5)
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .animation(Motion.step, value: onboarding.incompleteSections)
        .animation(Motion.step, value: intelligence.phase.kind)
        .background(Theme.background.ignoresSafeArea())
        .task(id: connectors.connectedCount) { await digest.refresh(connectors: connectors) }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            connectors.refresh()
            Task { await digest.refresh(connectors: connectors) }
        }
        .sheet(isPresented: $showConversation) {
            ChatView(chat: chat)
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $setupSection) { section in
            SetupSectionSheet(section: section)
        }
        .sensoryFeedback(.impact(flexibility: .soft), trigger: showConversation) { _, isShown in isShown }
        .sensoryFeedback(.selection, trigger: secretary.value.isActive)
    }
}
