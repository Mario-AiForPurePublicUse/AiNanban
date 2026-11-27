import SwiftUI

/// Chooses what to show from the session and onboarding state:
/// signed out → welcome / sign in, locked → Face ID, active → onboarding until it is finished, then the app.
struct AppRoot: View {
    @Environment(AppServices.self) private var services

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()

            switch services.auth.phase {
            case .signedOut:
                AuthFlow()
                    .transition(.opacity)
            case .locked:
                LockView()
                    .transition(.opacity)
            case .active:
                if services.onboarding.isComplete {
                    MainTabView(chat: services.chat)
                        .transition(.opacity)
                } else {
                    OnboardingFlow()
                        .transition(.opacity)
                }
            }
        }
        .animation(.smooth(duration: 0.4), value: services.auth.phase)
        .animation(.smooth(duration: 0.4), value: services.onboarding.isComplete)
    }
}
