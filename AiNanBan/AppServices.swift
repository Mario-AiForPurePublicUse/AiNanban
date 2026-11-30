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
    /// What the secretary has been asked to do, and what became of it.
    let actions: ActionCenter
    /// What is coming up, for the Schedule tab.
    let schedule: ScheduleStore
    let commitments = CommitmentStore()
    let conversations: ConversationStore
    let chat: ChatStore
    /// Talking with the assistant aloud. Listens only while a voice session is open.
    let voice: VoiceConversation
    /// What changed since the version the customer last saw. Decided once, at launch.
    let whatsNew: WhatsNewStore

    init() {
        let (auth, profile, secretary, settings, memory, commitments) = (self.auth, self.profile, self.secretary, self.settings, self.memory, self.commitments)
        conversations = ConversationStore(retention: { settings.value.conversationRetention })
        let services = Self.secretaryServices()
        schedule = ScheduleStore(services: services)
        actions = ActionCenter(
            services: services,
            commitments: commitments, memory: memory,
            preferences: { secretary.value },
            account: { (auth.isAuthenticated, auth.currentAccountKey) },
            timeZone: { profile.value.timeZone }
        )
        chat = ChatStore(intelligence: intelligence, assistant: assistant, profile: profile, memory: memory, actions: actions, conversations: conversations)
        let assistant = self.assistant
        voice = VoiceConversation(
            chat: chat, recognizer: SystemSpeechRecognizer(), synthesizer: SystemSpeechSynthesizer(),
            authorization: SystemVoiceAuthorization(), audioSession: SystemAudioSession(),
            languageCode: { assistant.value.languageCode }, voiceIdentifier: { assistant.value.voiceIdentifier }
        )
        whatsNew = WhatsNewStore(settings: settings, history: try? ReleaseHistory.bundled(), setupFinished: onboarding.isComplete)
    }

    /// The services secretary actions run against. The simulator gets in-memory stand-ins, which are not
    /// compiled into device builds; a device gets the real Calendar, Reminders and Contacts.
    private static func secretaryServices() -> SecretaryServices {
        #if targetEnvironment(simulator)
        return .demonstration()
        #else
        let eventKit = EventKitAccess()
        return SecretaryServices(
            calendar: EventKitCalendarService(eventKit: eventKit), reminders: EventKitReminderService(eventKit: eventKit),
            contacts: SystemContactService(), isDemonstration: false
        )
        #endif
    }

    /// When an owner signs in: stamps stored data with their account (and sets aside anything that
    /// belongs to another), applies the retention setting, brings back the last conversation, and
    /// settles any action that was running when the app last stopped.
    func adoptAccountData() async {
        guard let key = auth.currentAccountKey else { return }
        _ = try? memory.adopt(accountKey: key)
        _ = try? commitments.adopt(accountKey: key)
        _ = try? actions.adopt(accountKey: key)
        _ = try? conversations.adopt(accountKey: key)
        conversations.prune()
        chat.restoreLatest()
        await actions.recoverInterrupted()
    }

    /// Ends the session. Everything the owner entered stays on the device for the next sign-in.
    func signOut() throws {
        voice.end()
        voice.stopReadingAloud()
        try auth.signOut()
        chat.clear()
    }

    /// Deletes the account, its credentials and every piece of personal data on this device.
    /// The downloaded language model is device data, not personal data, and is kept so the next
    /// account does not download it again. Settings → Local Intelligence can remove it.
    func eraseEverything() throws {
        voice.end()
        voice.stopReadingAloud()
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
        try commitments.erase()
        try actions.erase()
        try conversations.erase()
        // The daily reminder belongs to the account that set it.
        notifier.cancelAll()
        try LocalStorage.eraseAll()
        chat.clear()
    }
}
