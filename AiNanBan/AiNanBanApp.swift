import SwiftUI

@main
struct AiNanBanApp: App {
    @State private var services = AppServices()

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
                .tint(Theme.accent)
                .onOpenURL { services.driver.handleCallback($0) }
        }
    }
}
