import Observation

/// Composition root: creates every store once and wires them together.
/// Views read the stores they need from the SwiftUI environment.
@MainActor @Observable
final class AppServices {
    let auth = AuthStore()
    let profile = ProfileStore()
    let assistant = AssistantStore()
    let secretary = SecretaryStore()
    let memory = MemoryStore()
    let connectors = ConnectorStore()
    let onboarding = OnboardingStore()
    let digest = DigestStore()
    let settings = SettingsStore()
    let avatar = AvatarStore()
    let support = SupportStore()
    let notifier = BriefingNotifier()
    /// The on-device language model. Belongs to the device, not to the signed-in customer.
    let intelligence = IntelligenceStore()
    let chat: ChatStore
    /// What changed since the version the customer last saw. Decided once, at launch.
    let whatsNew: WhatsNewStore

    init() {
        chat = ChatStore(intelligence: intelligence, assistant: assistant, profile: profile, memory: memory)
        whatsNew = WhatsNewStore(settings: settings, history: try? ReleaseHistory.bundled(), setupFinished: onboarding.isComplete)
    }

    /// Ends the session. Everything the owner entered stays on the device for the next sign-in.
    func signOut() throws {
        try auth.signOut()
        chat.clear()
    }

    /// Deletes the account, its credentials and every piece of personal data on this device.
    /// The downloaded language model is device data, not personal data, and is kept so the next
    /// account does not download it again. Settings → Local Intelligence can remove it.
    func eraseEverything() throws {
        try auth.deleteAccount()
        try profile.erase()
        try assistant.erase()
        try secretary.erase()
        try memory.erase()
        try connectors.erase()
        try onboarding.erase()
        try settings.erase()
        try support.erase()
        try avatar.erase()
        // The daily reminder belongs to the account that set it.
        notifier.cancelAll()
        try LocalStorage.eraseAll()
        chat.clear()
    }
}
