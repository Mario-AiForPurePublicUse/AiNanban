import SwiftUI

/// The guided questions that seed the assistant's personal memory. Every answer is saved as an
/// entry the owner can review, edit and delete from the Memory tab.
struct AboutYouPanel: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            SetupCard(title: "Work") {
                AnswerField(category: .occupation, prompt: "For example, product designer")
                AnswerField(category: .organization, prompt: "For example, a design studio")
            }
            SetupCard(title: "Background") {
                AnswerField(category: .background, prompt: "A few lines are plenty", multiline: true)
            }
            WorkingHoursCard()
            SetupCard(title: "Availability") {
                AnswerField(category: .availability, prompt: "For example, I'm offline on Sunday mornings", multiline: true)
            }
            RelationshipsCard()
            SetupCard(
                title: "Preferences",
                footer: "Everything here becomes my memory of you. It stays on this iPhone, and you can edit or delete it any time in Memory."
            ) {
                AnswerField(category: .preference, prompt: "For example, I prefer mornings for meetings", multiline: true)
                AnswerField(category: .communication, prompt: "For example, text before calling", multiline: true)
            }
        }
    }
}

/// One free-text question backed by a single memory entry.
private struct AnswerField: View {
    @Environment(MemoryStore.self) private var memory

    let category: MemoryCategory
    let prompt: String
    var multiline = false

    @State private var draft = ""

    var body: some View {
        TextInput(title: category.prompt, text: $draft, prompt: prompt, multiline: multiline)
            .onAppear { draft = memory.answer(for: category) }
            .onChange(of: draft) { _, newValue in memory.setAnswer(newValue, for: category) }
    }
}

struct RelationshipsCard: View {
    @Environment(MemoryStore.self) private var memory

    @State private var name = ""
    @State private var detail = ""

    var body: some View {
        SetupCard(title: "Important people") {
            ForEach(memory.entries(in: .relationship)) { entry in
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.title).font(.body.weight(.semibold))
                        if !entry.detail.isEmpty {
                            Text(entry.detail).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button {
                        memory.delete(entry.id)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("Remove \(entry.title)")
                }
            }
            TextInput(title: "Name", text: $name, prompt: "Who matters to you?")
            TextInput(title: "How are they important?", text: $detail, prompt: "For example, my sister, or my best client")
            Button("Add person") {
                memory.add(MemoryEntry(
                    category: .relationship,
                    title: name.trimmingCharacters(in: .whitespacesAndNewlines),
                    detail: detail.trimmingCharacters(in: .whitespacesAndNewlines)
                ))
                name = ""
                detail = ""
            }
            .buttonStyle(QuietButtonStyle())
            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }
}

struct WorkingHoursCard: View {
    @Environment(SecretaryStore.self) private var secretary

    var body: some View {
        @Bindable var secretary = secretary

        SetupCard(
            title: "Working hours",
            footer: "I use these to decide when to handle requests and when to offer someone an appointment."
        ) {
            Toggle(
                "I keep regular working hours",
                isOn: Binding(
                    get: { secretary.value.workingHours != nil },
                    set: { secretary.value.workingHours = $0 ? WorkingHours() : nil }
                )
            )
            .tint(Theme.accent)

            if let hours = Binding($secretary.value.workingHours) {
                WeekdayPicker(selection: hours.weekdays)
                HStack(spacing: 12) {
                    DatePicker("Start", selection: minutes(hours.startMinutes), displayedComponents: .hourAndMinute)
                    DatePicker("End", selection: minutes(hours.endMinutes), displayedComponents: .hourAndMinute)
                }
                .datePickerStyle(.compact)
                .tint(Theme.accent)
            }
        }
    }

    /// A time-of-day stored as minutes after midnight, edited with a `DatePicker`.
    private func minutes(_ stored: Binding<Int>) -> Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(bySettingHour: stored.wrappedValue / 60, minute: stored.wrappedValue % 60, second: 0, of: .now) ?? .now
            },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                stored.wrappedValue = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            }
        )
    }
}

private struct WeekdayPicker: View {
    @Binding var selection: Set<Int>

    private var orderedWeekdays: [Int] {
        let first = Calendar.current.firstWeekday
        return (0..<7).map { ($0 + first - 1) % 7 + 1 }
    }

    var body: some View {
        HStack(spacing: 6) {
            ForEach(orderedWeekdays, id: \.self) { weekday in
                let isOn = selection.contains(weekday)
                Button {
                    if isOn { selection.remove(weekday) } else { selection.insert(weekday) }
                } label: {
                    Text(Calendar.current.veryShortWeekdaySymbols[weekday - 1])
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(isOn ? Color.white : Color.primary)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(isOn ? Theme.accentFill : Theme.field, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Calendar.current.weekdaySymbols[weekday - 1])
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
    }
}
