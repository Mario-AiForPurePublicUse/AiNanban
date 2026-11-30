import SwiftUI

/// One secretary action shown inside the conversation and in the Activity Center. Both show the same
/// record, so the two can never disagree. Approve is bound to the digest of the action on the card.
struct ActionCardView: View {
    let actionID: UUID
    /// Puts text in the message box, so the owner can change a request or pick a suggested time.
    var onSuggest: (String) -> Void = { _ in }

    @Environment(ActionCenter.self) private var actions
    @State private var isWorking = false
    @State private var accessGranted = false

    var body: some View {
        if let record = actions.record(actionID) {
            card(record)
        }
    }

    // MARK: Card

    private func card(_ record: ActionRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: record.kind.symbol)
                    .font(.headline)
                    .foregroundStyle(Theme.accent)
                    .frame(width: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(record.kind.title).font(.subheadline.weight(.semibold))
                    Text(StatusStyle(record.state).label).font(.caption.weight(.semibold)).foregroundStyle(StatusStyle(record.state).tint)
                }
                Spacer(minLength: 0)
            }

            Text(record.action.summary(in: actions.displayTimeZone))
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)

            if record.isDemonstration {
                Label("Demonstration: sample data. Nothing real was changed.", systemImage: "theatermasks")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            details(record)
            controls(record)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.08)) }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func details(_ record: ActionRecord) -> some View {
        switch record.state {
        case .awaitingApproval:
            if let approval = actions.approval(for: record) {
                if let reason = record.followUp { Text(reason).font(.footnote).foregroundStyle(.secondary) }
                Text("\(approval.target). Expires \(approval.expiresAt.formatted(.relative(presentation: .named))).")
                    .font(.caption).foregroundStyle(.secondary)
            }
        case .completed:
            if let evidence = record.evidence {
                Label(evidence.detail, systemImage: evidence.status == .verified ? "checkmark.seal.fill" : "exclamationmark.circle")
                    .font(.footnote)
                    .foregroundStyle(evidence.status == .verified ? Theme.available : Theme.busy)
            }
            results(for: record)
            if let followUp = record.followUp { Text(followUp).font(.footnote).foregroundStyle(.secondary) }
        case .failed:
            if let failure = record.failure {
                Text("\(failure.stage.prefix(1).uppercased() + failure.stage.dropFirst()) didn't work: \(failure.message)").font(.footnote).foregroundStyle(Theme.danger)
            }
            if let followUp = record.followUp { Text(followUp).font(.footnote).foregroundStyle(.secondary) }
        case .denied, .cancelled:
            Text(record.followUp ?? record.decision.explanation).font(.footnote).foregroundStyle(.secondary)
        case .awaitingReconciliation, .outcomeUncertain:
            Text(record.followUp ?? "The app stopped while this was running. I'm checking whether it happened.").font(.footnote).foregroundStyle(Theme.busy)
        case .proposed, .approved, .executing:
            ProgressView().controlSize(.small)
        }
    }

    @ViewBuilder
    private func controls(_ record: ActionRecord) -> some View {
        switch record.state {
        case .awaitingApproval:
            HStack(spacing: 10) {
                Button {
                    isWorking = true
                    Task { await actions.approve(actionID: record.id, digest: record.digest); isWorking = false }
                } label: {
                    Text("Approve").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accentFill)
                .disabled(isWorking)
                .accessibilityLabel("Approve: \(record.action.summary(in: actions.displayTimeZone))")

                Button {
                    actions.decline(actionID: record.id)
                } label: {
                    Text("Decline").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .tint(.secondary)
                .accessibilityLabel("Decline: \(record.action.summary(in: actions.displayTimeZone))")

                Button {
                    actions.cancel(actionID: record.id)
                    onSuggest("Instead, ")
                } label: {
                    Text("Change").font(.subheadline.weight(.semibold)).frame(minHeight: 44)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Change this request")
                .accessibilityHint("Cancels it so you can say what to do instead")
            }
        case .denied:
            if record.decision.code.hasSuffix("-not-requested") {
                Button(accessGranted ? "Access allowed. Ask me again." : "Allow access") {
                    Task { accessGranted = await actions.requestAccess(for: record.kind) }
                }
                .buttonStyle(.bordered)
                .disabled(accessGranted)
            }
        case .awaitingReconciliation:
            HStack {
                Button("It was created") { actions.resolveManually(actionID: record.id, happened: true) }
                Button("It wasn't") { actions.resolveManually(actionID: record.id, happened: false) }
            }
            .buttonStyle(.bordered)
        case .failed, .cancelled:
            Button("Try again") { onSuggest("Please try that again: \(record.action.summary(in: actions.displayTimeZone))") }
                .buttonStyle(.borderless)
        default:
            EmptyView()
        }
    }

    // MARK: Results of reads

    @ViewBuilder
    private func results(for record: ActionRecord) -> some View {
        let zone = actions.displayTimeZone
        switch actions.results[record.id] {
        case let .contacts(matches)?:
            ForEach(matches) { match in
                VStack(alignment: .leading, spacing: 1) {
                    Text(match.name).font(.subheadline.weight(.medium))
                    if let detail = [match.organization, match.phone].compactMap({ $0 }).joined(separator: " · ").nilIfEmpty {
                        Text(detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        case let .slots(slots)?:
            ForEach(slots, id: \.start) { slot in
                Button {
                    onSuggest("Schedule it for \(slot.start.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: zone)))")
                } label: {
                    Label(slot.start.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: zone)), systemImage: "clock")
                        .frame(minHeight: 44, alignment: .leading)
                }
                .buttonStyle(.bordered)
                .accessibilityHint("Puts this time in the message box")
            }
        case let .events(events)?:
            ForEach(events) { event in
                HStack {
                    Text(event.title).font(.subheadline)
                    Spacer()
                    Text(event.start.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: zone))).font(.caption).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
        case let .reminders(reminders)?:
            ForEach(reminders) { reminder in
                Label(reminder.title, systemImage: "circle").font(.subheadline)
            }
        case let .memory(notes)?:
            ForEach(notes) { note in
                VStack(alignment: .leading, spacing: 1) {
                    Text(note.detail).font(.subheadline)
                    Text(note.provenance.title).font(.caption).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
        case let .message(text)?:
            Text(text).font(.subheadline)
        case nil:
            EmptyView()
        }
    }
}

/// Colour and wording for an action's state, shared by the card and the Activity Center.
struct StatusStyle {
    let label: String
    let tint: Color

    init(_ state: ActionState) {
        label = state.title
        switch state {
        case .completed: tint = Theme.available
        case .failed, .denied: tint = Theme.danger
        case .awaitingApproval, .outcomeUncertain, .awaitingReconciliation: tint = Theme.busy
        default: tint = Theme.standby
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
