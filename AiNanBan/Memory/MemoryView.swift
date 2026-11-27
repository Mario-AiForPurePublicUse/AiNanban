import SwiftUI

/// The Memory tab: everything the assistant knows about its owner, with edit and delete.
struct MemoryTab: View {
    var body: some View {
        NavigationStack {
            MemoryView()
                .navigationTitle("Memory")
        }
    }
}

private struct EditorTarget: Identifiable {
    let id = UUID()
    let entry: MemoryEntry
    let isNew: Bool
}

struct MemoryView: View {
    @Environment(MemoryStore.self) private var memory
    @Environment(SecretaryStore.self) private var secretary

    @State private var target: EditorTarget?
    @State private var editingHours = false
    @State private var confirmDeleteAll = false

    private var isEmpty: Bool {
        memory.entries.isEmpty && secretary.value.workingHours == nil
    }

    var body: some View {
        List {
            if isEmpty {
                Section {
                    ContentUnavailableView {
                        Label("Nothing yet", systemImage: "brain")
                    } description: {
                        Text("What you tell me about yourself is kept here, on this iPhone. Use + to add something.")
                    }
                    .listRowBackground(Color.clear)
                }
            }

            if let hours = secretary.value.workingHours {
                Section("Working hours") {
                    Button {
                        editingHours = true
                    } label: {
                        Text(hours.summary).foregroundStyle(.primary)
                    }
                    .buttonStyle(.plain)
                    .swipeActions {
                        Button("Clear", role: .destructive) { secretary.value.workingHours = nil }
                    }
                }
                .listRowBackground(Theme.card)
            }

            ForEach(MemoryCategory.allCases) { category in
                let items = memory.entries(in: category)
                if !items.isEmpty {
                    Section(category.title) {
                        ForEach(items) { entry in
                            Button {
                                target = EditorTarget(entry: entry, isNew: false)
                            } label: {
                                MemoryRow(entry: entry)
                            }
                            .buttonStyle(.plain)
                        }
                        .onDelete { offsets in
                            offsets.map { items[$0].id }.forEach(memory.delete)
                        }
                    }
                    .listRowBackground(Theme.card)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    ForEach(MemoryCategory.allCases) { category in
                        Button("Add \(category.title.lowercased())", systemImage: category.symbol) {
                            target = EditorTarget(entry: MemoryEntry(category: category, detail: ""), isNew: true)
                        }
                    }
                    if !memory.entries.isEmpty {
                        Divider()
                        Button("Delete all memory", systemImage: "trash", role: .destructive) {
                            confirmDeleteAll = true
                        }
                    }
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Add to memory")
            }
        }
        .sheet(item: $target) { target in
            MemoryEntryEditor(entry: target.entry, isNew: target.isNew)
        }
        .sheet(isPresented: $editingHours) {
            NavigationStack {
                ScrollView { WorkingHoursCard().padding(20) }
                    .background(Theme.background)
                    .navigationTitle("Working hours")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { editingHours = false }
                        }
                    }
            }
        }
        .confirmationDialog(
            "Delete everything I remember about you?",
            isPresented: $confirmDeleteAll,
            titleVisibility: .visible
        ) {
            Button("Delete all memory", role: .destructive) { memory.deleteEverything() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This can't be undone. Your working hours and preferences in Settings are not affected.")
        }
    }
}

private struct MemoryRow: View {
    let entry: MemoryEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if entry.category.hasTitle, !entry.title.isEmpty {
                Text(entry.title).font(.body.weight(.semibold)).foregroundStyle(.primary)
                if !entry.detail.isEmpty {
                    Text(entry.detail).font(.subheadline).foregroundStyle(.secondary)
                }
            } else {
                Text(entry.detail).font(.body).foregroundStyle(.primary)
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MemoryEntryEditor: View {
    @Environment(MemoryStore.self) private var memory
    @Environment(\.dismiss) private var dismiss

    let entry: MemoryEntry
    let isNew: Bool

    @State private var title: String
    @State private var detail: String

    init(entry: MemoryEntry, isNew: Bool) {
        self.entry = entry
        self.isNew = isNew
        _title = State(initialValue: entry.title)
        _detail = State(initialValue: entry.detail)
    }

    private var canSave: Bool {
        let hasDetail = !detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasTitle = !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return entry.category.hasTitle ? hasTitle : hasDetail
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    SetupCard {
                        if entry.category.hasTitle {
                            TextInput(title: "Name", text: $title, prompt: "Who?")
                        }
                        TextInput(title: entry.category.prompt, text: $detail, multiline: true)
                    }
                    if !isNew {
                        Button("Delete this memory", role: .destructive) {
                            memory.delete(entry.id)
                            dismiss()
                        }
                        .buttonStyle(QuietButtonStyle())
                        .tint(Theme.danger)
                    }
                }
                .padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.background)
            .navigationTitle(entry.category.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.disabled(!canSave)
                }
            }
        }
    }

    private func save() {
        var updated = entry
        updated.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.detail = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        if isNew { memory.add(updated) } else { memory.update(updated) }
        dismiss()
    }
}

extension WorkingHours {
    var summary: String {
        let calendar = Calendar.current
        let days = (0..<7)
            .map { ($0 + calendar.firstWeekday - 1) % 7 + 1 }
            .filter { weekdays.contains($0) }
            .map { calendar.shortWeekdaySymbols[$0 - 1] }
            .joined(separator: ", ")
        func time(_ minutes: Int) -> String {
            let date = calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: .now) ?? .now
            return date.formatted(date: .omitted, time: .shortened)
        }
        return "\(days.isEmpty ? "No days selected" : days) · \(time(startMinutes)) to \(time(endMinutes))"
    }
}
