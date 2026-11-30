import SwiftUI

/// The daily briefing reminder. It is a local notification, so it works without any server and
/// carries no personal details.
struct NotificationsScreen: View {
    @Environment(SettingsStore.self) private var settings
    @Environment(BriefingNotifier.self) private var notifier
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    @State private var isWorking = false

    private var time: Binding<Date> {
        Binding {
            Calendar.current.date(from: DateComponents(hour: settings.value.briefing.hour, minute: settings.value.briefing.minute)) ?? .now
        } set: { date in
            var reminder = settings.value.briefing
            reminder.hour = Calendar.current.component(.hour, from: date)
            reminder.minute = Calendar.current.component(.minute, from: date)
            apply(reminder)
        }
    }

    private var isOn: Binding<Bool> {
        Binding {
            settings.value.briefing.isEnabled
        } set: { enabled in
            var reminder = settings.value.briefing
            reminder.isEnabled = enabled
            apply(reminder)
        }
    }

    var body: some View {
        SettingsScreen(title: "Notifications") {
            SetupCard(
                title: "Daily briefing",
                footer: "A reminder to open your briefing. It never shows appointments or names on the lock screen."
            ) {
                ToggleRow(title: "Remind me each day", isOn: isOn)
                    .disabled(isWorking)
                if settings.value.briefing.isEnabled {
                    DatePicker("Time", selection: time, displayedComponents: .hourAndMinute)
                        .disabled(isWorking)
                }
                if let problem = notifier.problem {
                    InlineMessage(text: problem)
                }
                if notifier.isDenied {
                    Button("Open iOS Settings") {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .tint(Theme.accent)
                }
            }

            SetupCard(
                title: "Coming later",
                footer: "Follow-ups, messages and call summaries will get their own switches here when those features exist."
            ) {
                Label("Not built yet", systemImage: "clock").font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .task { await notifier.refresh() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await notifier.refresh() } }
        }
    }

    private func apply(_ reminder: BriefingReminder) {
        isWorking = true
        Task {
            // What is saved is what iOS actually accepted, so the switch never claims a reminder that is not scheduled.
            settings.value.briefing = await notifier.apply(reminder)
            isWorking = false
        }
    }
}
