import SwiftUI

/// Upcoming appointments and reminders, what is waiting for the owner, and what the secretary is
/// tracking. Everything here comes from the owner's real services (or, in the simulator, from sample
/// data that says so).
struct ScheduleScreen: View {
    @Environment(ScheduleStore.self) private var schedule
    @Environment(ActionCenter.self) private var actions
    @Environment(CommitmentStore.self) private var commitments
    @State private var showsActivity = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if schedule.isDemonstration {
                        Label("Sample data: this simulator is using demonstration calendars and reminders.", systemImage: "theatermasks")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    approvals
                    upcoming
                    reminders
                    tracked
                    SetupCard {
                        Button { showsActivity = true } label: { NavRowLabel(title: "Activity Center", symbol: "clock.arrow.circlepath") }
                            .buttonStyle(.plain)
                    }
                }
                .padding(20)
            }
            .background(Theme.background)
            .navigationTitle("Schedule")
            .refreshable { await schedule.refresh() }
            .task { await schedule.refresh() }
            .onChange(of: actions.records.map(\.state)) { Task { await schedule.refresh() } }
            .sheet(isPresented: $showsActivity) { ActivityCenterScreen() }
        }
    }

    // MARK: Sections

    @ViewBuilder
    private var approvals: some View {
        if !actions.pending.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Eyebrow("Waiting for you").padding(.horizontal, 4)
                ForEach(actions.pending) { record in ActionCardView(actionID: record.id) }
            }
        }
    }

    private var upcoming: some View {
        SetupCard(title: "Next 7 days") {
            switch schedule.calendarAccess {
            case .fullAccess:
                if schedule.events.isEmpty {
                    Text(schedule.hasLoaded ? "Nothing on your calendar." : "Loading…").font(.subheadline).foregroundStyle(.secondary)
                }
                ForEach(schedule.events) { event in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(event.title).font(.subheadline.weight(.medium))
                            Text(event.calendarTitle).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 12)
                        Text(event.isAllDay ? event.start.formatted(date: .abbreviated, time: .omitted) : event.start.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                    }
                    .accessibilityElement(children: .combine)
                }
            case .writeOnly:
                accessMessage("I can add events you approve, but I can't see your calendar, so I can't show it or check what's free.", button: "Allow full access") { await schedule.requestCalendar() }
            case .notDetermined:
                accessMessage("Allow calendar access to see what's coming up.", button: "Allow calendar access") { await schedule.requestCalendar() }
            case .denied:
                accessMessage("Calendar access was refused. You can allow it in iOS Settings.", button: "Open iOS Settings") { openSettings() }
            }
            if let problem = schedule.problem { InlineMessage(text: problem) }
        }
    }

    private var reminders: some View {
        SetupCard(title: "Reminders due") {
            switch schedule.remindersAccess {
            case .granted:
                if schedule.reminders.isEmpty { Text("Nothing due.").font(.subheadline).foregroundStyle(.secondary) }
                ForEach(schedule.reminders) { reminder in
                    HStack(alignment: .firstTextBaseline) {
                        Label(reminder.title, systemImage: "circle").font(.subheadline)
                        Spacer(minLength: 12)
                        if let due = reminder.due { Text(due.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary) }
                    }
                    .accessibilityElement(children: .combine)
                }
            case .notDetermined:
                accessMessage("Allow Reminders access to see what's due.", button: "Allow Reminders access") { await schedule.requestReminders() }
            case .denied:
                accessMessage("Reminders access was refused. You can allow it in iOS Settings.", button: "Open iOS Settings") { openSettings() }
            }
        }
    }

    private var tracked: some View {
        SetupCard(title: "Commitments and callbacks") {
            if commitments.open.isEmpty {
                Text("Nothing is being tracked. When you ask me to track something or note a callback, it appears here.").font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(commitments.open) { item in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Label(item.summary, systemImage: item.kind == .callback ? "phone.arrow.down.left" : "checkmark.seal").font(.subheadline.weight(.medium))
                        Spacer(minLength: 8)
                        if let due = item.due { Text(due.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary) }
                    }
                    if let next = item.nextAction { Text(next).font(.footnote).foregroundStyle(.secondary) }
                    if let note = item.note { Text(note).font(.footnote).foregroundStyle(.secondary) }
                    HStack {
                        Button("Done") { commitments.setStatus(.done, for: item.id) }
                        Button("Dismiss") { commitments.setStatus(.dismissed, for: item.id) }
                    }
                    .buttonStyle(.bordered)
                    .font(.footnote)
                }
                .accessibilityElement(children: .contain)
            }
        }
    }

    private func accessMessage(_ text: String, button: String, action: @escaping () async -> Void) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(text).font(.subheadline).foregroundStyle(.secondary)
            Button(button) { Task { await action() } }.buttonStyle(.bordered).tint(Theme.accent)
        }
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
    }
}
