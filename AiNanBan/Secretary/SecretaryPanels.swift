import Contacts
import ContactsUI
import SwiftUI

private let preferencesFooter = "Saved on this device. Your authority mode and approvals decide what I do for you today. The timing and interruption choices apply to calls, which aren't handled yet."

/// When the secretary steps in, interrupts, or offers an appointment instead.
struct SecretaryTimingPanel: View {
    @Environment(SecretaryStore.self) private var secretary
    @Environment(ConnectorStore.self) private var connectors

    private var handlingNote: String? {
        switch secretary.value.handling {
        case .whenBusy where !connectors.isConnected(.calendar):
            "Connect Calendar so I can tell when you're busy."
        case .outsideWorkingHours where secretary.value.workingHours == nil:
            "Set your working hours under About you so I know when that is."
        default:
            nil
        }
    }

    var body: some View {
        @Bindable var secretary = secretary

        VStack(alignment: .leading, spacing: 24) {
            SetupCard(title: "When should I handle requests?", footer: handlingNote) {
                ForEach(HandlingMode.allCases) { mode in
                    OptionRow(title: mode.title, isSelected: secretary.value.handling == mode) {
                        secretary.value.handling = mode
                    }
                }
            }
            SetupCard(title: "When may I interrupt you?") {
                ForEach(InterruptPolicy.allCases) { policy in
                    OptionRow(title: policy.title, isSelected: secretary.value.interrupt == policy) {
                        secretary.value.interrupt = policy
                    }
                }
            }
            SetupCard(
                title: "When should I offer an appointment instead?",
                footer: "Instead of putting someone through, I'll offer a time that suits you."
            ) {
                ForEach(ScheduleTrigger.allCases) { trigger in
                    OptionRow(title: trigger.title, isSelected: secretary.value.scheduleInstead.contains(trigger)) {
                        toggle(trigger, in: &secretary.value.scheduleInstead)
                    }
                }
            }
            PriorityContactsCard()
            Text(preferencesFooter)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
        }
    }
}

/// What the secretary may share and which actions need the owner's approval first.
struct SecretaryBoundariesPanel: View {
    @Environment(SecretaryStore.self) private var secretary

    var body: some View {
        @Bindable var secretary = secretary

        VStack(alignment: .leading, spacing: 24) {
            SetupCard(
                title: "What I may share about you",
                footer: "Anything not switched on stays private."
            ) {
                ForEach(SharedInfo.allCases) { info in
                    OptionRow(title: info.title, isSelected: secretary.value.shareable.contains(info)) {
                        toggle(info, in: &secretary.value.shareable)
                    }
                }
            }
            SetupCard(
                title: "I'll ask you first before",
                footer: "Every action starts out needing your approval."
            ) {
                ForEach(ApprovalAction.allCases) { action in
                    OptionRow(title: action.title, isSelected: secretary.value.requireApproval.contains(action)) {
                        toggle(action, in: &secretary.value.requireApproval)
                    }
                }
            }
            Text(preferencesFooter)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
        }
    }
}

/// Both groups together, as shown in Settings.
struct SecretaryPanel: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            SecretaryAuthorityCard()
            SecretaryTimingPanel()
            SecretaryBoundariesPanel()
        }
    }
}

/// How much the secretary may do on its own, and the master switch.
struct SecretaryAuthorityCard: View {
    @Environment(SecretaryStore.self) private var secretary

    var body: some View {
        @Bindable var secretary = secretary

        SetupCard(
            title: "How much may I do on my own?",
            footer: "Moving or cancelling an appointment you already have always needs your approval. These choices are saved now and apply once I can act for you, which isn't built yet."
        ) {
            ToggleRow(
                title: "Let me help",
                subtitle: "Switch off to pause everything I do on my own.",
                isOn: $secretary.value.isActive.animation(.smooth)
            )
            ForEach(AuthorityMode.allCases) { mode in
                OptionRow(title: mode.title, subtitle: mode.summary, isSelected: secretary.value.authority == mode) {
                    secretary.value.authority = mode
                }
            }
        }
    }
}

private func toggle<T: Hashable>(_ item: T, in set: inout Set<T>) {
    if set.contains(item) { set.remove(item) } else { set.insert(item) }
}

// MARK: - Priority contacts

struct PriorityContactsCard: View {
    @Environment(SecretaryStore.self) private var secretary
    @Environment(ConnectorStore.self) private var connectors

    @State private var manualName = ""
    @State private var showingPicker = false

    var body: some View {
        SetupCard(
            title: "Priority contacts",
            footer: "These people get through first. Add them from Contacts or by name."
        ) {
            ForEach(secretary.value.priorityContacts) { contact in
                HStack {
                    Label(contact.name, systemImage: "star.fill")
                        .labelStyle(PriorityLabelStyle())
                    Spacer()
                    Button {
                        secretary.value.priorityContacts.removeAll { $0.id == contact.id }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("Remove \(contact.name)")
                }
            }

            if connectors.isConnected(.contacts) {
                Button("Choose from Contacts", systemImage: "person.crop.circle.badge.plus") {
                    showingPicker = true
                }
                .buttonStyle(QuietButtonStyle())
            } else {
                InlineMessage(text: "Connect Contacts to choose people from your address book.", kind: .info)
            }

            HStack(alignment: .bottom, spacing: 10) {
                TextInput(title: "Add by name", text: $manualName, prompt: "Name")
                Button("Add") {
                    let name = manualName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !name.isEmpty else { return }
                    secretary.value.priorityContacts.append(PriorityContact(name: name))
                    manualName = ""
                }
                .buttonStyle(QuietButtonStyle())
                .disabled(manualName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .sheet(isPresented: $showingPicker) {
            ContactPickerSheet { picked in
                for contact in picked where !secretary.value.priorityContacts.contains(where: { $0.contactIdentifier == contact.contactIdentifier }) {
                    secretary.value.priorityContacts.append(contact)
                }
            }
            .ignoresSafeArea()
        }
    }
}

private struct PriorityLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 10) {
            configuration.icon.foregroundStyle(Theme.busy)
            configuration.title.font(.body)
        }
    }
}

/// The system contact picker. It runs outside the app, so it needs no permission by itself.
private struct ContactPickerSheet: UIViewControllerRepresentable {
    let onPick: ([PriorityContact]) -> Void

    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, dismiss: { dismiss() })
    }

    func makeUIViewController(context: Context) -> CNContactPickerViewController {
        let picker = CNContactPickerViewController()
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: CNContactPickerViewController, context: Context) {}

    final class Coordinator: NSObject, CNContactPickerDelegate {
        let onPick: ([PriorityContact]) -> Void
        let dismiss: () -> Void

        init(onPick: @escaping ([PriorityContact]) -> Void, dismiss: @escaping () -> Void) {
            self.onPick = onPick
            self.dismiss = dismiss
        }

        func contactPicker(_ picker: CNContactPickerViewController, didSelect contacts: [CNContact]) {
            let picked = contacts.map { contact in
                PriorityContact(
                    name: CNContactFormatter.string(from: contact, style: .fullName) ?? contact.organizationName,
                    contactIdentifier: contact.identifier
                )
            }
            onPick(picked)
            dismiss()
        }

        func contactPickerDidCancel(_ picker: CNContactPickerViewController) {
            dismiss()
        }
    }
}
