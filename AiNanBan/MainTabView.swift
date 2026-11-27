import SwiftUI

private enum AppTab: Hashable {
    case home, calls, schedule, memory, settings
}

/// The signed-in app: five tabs. Calls and Schedule are placeholders that say what is missing.
struct MainTabView: View {
    let chat: ChatStore

    @State private var selection: AppTab = .home

    var body: some View {
        TabView(selection: $selection) {
            Tab("Home", systemImage: "house", value: AppTab.home) {
                HomeView(chat: chat, onSeeAllActivity: { selection = .calls })
            }
            Tab("Calls", systemImage: "phone", value: AppTab.calls) {
                TabPlaceholder(
                    title: "Calls",
                    systemImage: "phone",
                    message: "Call handling isn't available yet. iOS doesn't let apps answer or intercept calls, so it needs a different approach."
                )
            }
            Tab("Schedule", systemImage: "calendar", value: AppTab.schedule) {
                TabPlaceholder(
                    title: "Schedule",
                    systemImage: "calendar",
                    message: "Scheduling isn't built yet. Appointments I book for you will appear here."
                )
            }
            Tab("Memory", systemImage: "brain", value: AppTab.memory) {
                MemoryTab()
            }
            Tab("Settings", systemImage: "gearshape", value: AppTab.settings) {
                SettingsView()
            }
        }
        .tint(Theme.accent)
    }
}

/// Stand-in for a tab that is not built yet.
private struct TabPlaceholder: View {
    let title: String
    let systemImage: String
    let message: String

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            Text(message)
        }
        .background(Theme.background.ignoresSafeArea())
    }
}
