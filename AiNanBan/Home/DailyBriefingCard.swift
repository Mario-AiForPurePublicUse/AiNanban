import SwiftUI

/// Today's real appointments and reminders from the connectors the owner has turned on.
struct DailyBriefingCard: View {
    let digest: TodayDigest
    let calendarConnected: Bool
    let remindersConnected: Bool
    let onChooseConnections: () -> Void

    private struct Metric: Identifiable {
        let id: String
        let value: Int
    }

    private var metrics: [Metric] {
        var result: [Metric] = []
        if calendarConnected { result.append(Metric(id: "Appointments", value: digest.appointmentCount)) }
        if remindersConnected { result.append(Metric(id: "Reminders due", value: digest.remindersDueCount)) }
        return result
    }

    private var summary: String {
        var parts: [String] = []
        if calendarConnected, digest.appointmentCount > 0 {
            parts.append("\(digest.appointmentCount) \(digest.appointmentCount == 1 ? "appointment" : "appointments")")
        }
        if remindersConnected, digest.remindersDueCount > 0 {
            parts.append("\(digest.remindersDueCount) \(digest.remindersDueCount == 1 ? "reminder" : "reminders") due")
        }
        guard !parts.isEmpty else { return "Nothing on your plate today." }
        return "You have \(parts.joined(separator: " and ")) today."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Eyebrow("Daily briefing")

            if !calendarConnected && !remindersConnected {
                Text("Connect your calendar or reminders and I'll brief you on your day here.")
                    .font(.system(.title3, design: .serif))
                    .fixedSize(horizontal: false, vertical: true)
                Button("Choose connections", action: onChooseConnections)
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .tint(Theme.accentFill)
            } else {
                Text(summary)
                    .font(.system(.title3, design: .serif))
                    .fixedSize(horizontal: false, vertical: true)

                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 110), spacing: 8, alignment: .topLeading)],
                    alignment: .leading,
                    spacing: 14
                ) {
                    ForEach(metrics) { metric in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(metric.value)")
                                .font(.system(.title2, design: .rounded, weight: .semibold))
                                .monospacedDigit()
                            Text(metric.id)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }

                if let next = digest.nextAppointment {
                    Label {
                        Text("Next: \(next.title) at \(next.start.formatted(date: .omitted, time: .shortened))")
                    } icon: {
                        Image(systemName: "calendar")
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }

                if !digest.overdueReminderTitles.isEmpty {
                    Divider()
                    VStack(alignment: .leading, spacing: 14) {
                        Eyebrow("Overdue")
                        ForEach(digest.overdueReminderTitles, id: \.self) { title in
                            HStack(alignment: .top, spacing: 12) {
                                Circle()
                                    .fill(Theme.accent)
                                    .frame(width: 8, height: 8)
                                    .padding(.top, 6)
                                    .accessibilityHidden(true)
                                Text(title).font(.subheadline.weight(.semibold))
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .cardSurface()
    }
}
