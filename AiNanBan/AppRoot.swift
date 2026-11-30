import SwiftUI

/// Chooses what to show from the session and onboarding state:
/// signed out → welcome / sign in, locked → Face ID, active → onboarding until it is finished, then the app.
struct AppRoot: View {
    @Environment(AppServices.self) private var services
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    /// When the app last went to the background, to decide whether to lock it again.
    @State private var leftAt: Date?

    /// Finishing setup opens Home with a gentle settle, as if the screen has just been prepared.
    private var homeTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.97))
    }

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
                        .transition(homeTransition)
                } else {
                    OnboardingFlow()
                        .transition(.opacity)
                }
            }

            if scenePhase != .active, services.auth.phase != .signedOut, services.settings.value.hidesContentInAppSwitcher {
                PrivacyShield()
                    .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.4), value: services.auth.phase)
        .animation(.smooth(duration: 0.6), value: services.onboarding.isComplete)
        .animation(.easeInOut(duration: 0.12), value: scenePhase == .active)
        .sensoryFeedback(.success, trigger: services.onboarding.isComplete) { _, isComplete in isComplete }
        .onChange(of: scenePhase) { _, phase in
            // The microphone is never kept open once the app is not in front.
            if phase != .active {
                services.voice.end(reason: .leftApp)
                services.voice.stopReadingAloud()
            }
            switch phase {
            case .background:
                leftAt = .now
            case .active:
                if let leftAt {
                    services.auth.lockIfAway(for: Date.now.timeIntervalSince(leftAt), after: services.settings.value.autoLock.seconds)
                }
                leftAt = nil
            default:
                break
            }
        }
    }
}
