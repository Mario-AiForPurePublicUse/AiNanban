import SwiftUI

@main
struct AiNanBanApp: App {
    @State private var services = AppServices()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            AppRoot()
                .environment(services)
                .environment(services.auth)
                .environment(services.profile)
                .environment(services.assistant)
                .environment(services.secretary)
                .environment(services.memory)
                .environment(services.connectors)
                .environment(services.onboarding)
                .environment(services.digest)
                .environment(services.settings)
                .environment(services.avatar)
                .environment(services.support)
                .environment(services.notifier)
                .environment(services.intelligence)
                .environment(services.whatsNew)
                .environment(services.actions)
                .environment(services.commitments)
                .environment(services.schedule)
                .environment(services.conversations)
                .environment(services.voice)
                .tint(Theme.accent)
                // Frees the model's memory when iOS asks for it; it reloads on the next message.
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                    services.intelligence.unloadFromMemory()
                }
                // Picks an agreed download back up after a restart or when the app returns.
                .onChange(of: scenePhase, initial: true) { _, phase in
                    if phase == .active, services.auth.phase == .active { services.intelligence.resumeIfApproved() }
                }
                .onChange(of: services.auth.phase, initial: true) { _, phase in
                    if phase == .active {
                        services.intelligence.resumeIfApproved()
                        Task { await services.adoptAccountData() }
                    }
                }
        }
    }
}
