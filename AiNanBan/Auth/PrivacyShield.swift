import SwiftUI

/// Covers the app whenever it is not the active scene, so what iOS captures for the app switcher
/// (and what someone sees over the owner's shoulder during a Control Center swipe) shows the orb,
/// not their messages, calendar or memory.
struct PrivacyShield: View {
    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            CompanionOrb(mood: .resting, size: 96)
        }
        .accessibilityHidden(true)
    }
}
