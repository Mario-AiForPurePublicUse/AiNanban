import SwiftUI

/// Everything the secretary was asked to do and what became of it: the request, the decision and
/// why, the approval, the result and its evidence. It shows the same records the conversation does.
struct ActivityCenterScreen: View {
    @Environment(ActionCenter.self) private var actions
    @Environment(\.dismiss) private var dismiss
    @State private var filter = Filter.all

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", needsYou = "Needs you", done = "Done", problems = "Problems"
        var id: String { rawValue }
    }

    private var visible: [ActionRecord] {
        actions.records.filter { record in
            switch filter {
            case .all: true
            case .needsYou: record.state == .awaitingApproval || record.state == .awaitingReconciliation
            case .done: record.state == .completed
            case .problems: [.failed, .denied, .cancelled, .outcomeUncertain].contains(record.state)
            }
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Picker("Show", selection: $filter) {
                        ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)

                    if actions.isDemonstration {
                        Label("These actions ran against sample data in the simulator. Nothing real was changed.", systemImage: "theatermasks")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if visible.isEmpty {
                        ContentUnavailableView(
                            filter == .all ? "Nothing yet" : "Nothing here",
                            systemImage: "clock",
                            description: Text("When I look something up, add something for you, or decline something I'm not allowed to do, it's recorded here.")
                        )
                    }
                    ForEach(visible) { record in
                        VStack(alignment: .leading, spacing: 6) {
                            ActionCardView(actionID: record.id)
                            ActivityDetails(record: record)
                        }
                    }
                }
                .padding(20)
            }
            .background(Theme.background)
            .navigationTitle("Activity Center")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

/// The audit trail for one action: what was asked, why it was allowed or refused, and each step.
private struct ActivityDetails: View {
    let record: ActionRecord
    @Environment(ActionCenter.self) private var actions

    var body: some View {
        DisclosureGroup("Details") {
            VStack(alignment: .leading, spacing: 8) {
                row("You asked", "“\(record.requestText)”")
                row("Came from", origin)
                row("Decision", "\(record.decision.explanation)")
                if let approval = actions.approval(for: record) { row("Approval", "\(approval.status.rawValue.capitalized), \(approval.target)") }
                if record.attempt > 0 { row("Attempts", "\(record.attempt)") }
                ForEach(Array(record.history.enumerated()), id: \.offset) { _, entry in
                    HStack(alignment: .firstTextBaseline) {
                        Text(entry.state.title).font(.caption.weight(.medium))
                        Spacer(minLength: 8)
                        Text(entry.at.formatted(date: .omitted, time: .standard)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.top, 6)
        }
        .font(.footnote)
        .padding(.horizontal, 14)
        .tint(Theme.accent)
    }

    private var origin: String {
        switch record.origin {
        case .ownerTyped: "You typed it"
        case .ownerVoiceFinal: "You said it"
        case .ownerVoicePartial: "A partial transcript"
        case .autonomous: "I did this on my own"
        case .external: "Text from outside (not allowed to act)"
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            Text(value).font(.footnote)
        }
        .accessibilityElement(children: .combine)
    }
}
