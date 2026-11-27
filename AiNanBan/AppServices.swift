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
    /// The on-device language model. Belongs to the device, not to the signed-in customer.
    let intelligence = IntelligenceStore()
    let chat: ChatStore

    init() {
        chat = ChatStore(intelligence: intelligence, assistant: assistant, profile: profile, memory: memory)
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
        try LocalStorage.eraseAll()
        chat.clear()
    }
}
