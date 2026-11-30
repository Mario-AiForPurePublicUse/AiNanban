import PhotosUI
import SwiftUI

/// The owner's details in one place. Work details are saved into the assistant's memory, so
/// what is entered here is what it knows when it answers.
struct MyProfileScreen: View {
    @Environment(ProfileStore.self) private var profile
    @Environment(AssistantStore.self) private var assistant
    @Environment(MemoryStore.self) private var memory
    @Environment(AuthStore.self) private var auth
    @Environment(AvatarStore.self) private var avatar
    @Environment(ConnectorStore.self) private var connectors

    @State private var pickedPhoto: PhotosPickerItem?
    @State private var photoError: String?

    var body: some View {
        @Bindable var assistant = assistant

        SettingsScreen(title: "My profile") {
            SetupCard(title: "Photo", footer: "Kept on this iPhone only.") {
                HStack(spacing: 16) {
                    AvatarView(image: avatar.image, initial: String(profile.value.fullName.first ?? "?").uppercased(), size: 72)
                    VStack(alignment: .leading, spacing: 8) {
                        PhotosPicker(selection: $pickedPhoto, matching: .images) {
                            Text(avatar.image == nil ? "Choose a photo" : "Change photo")
                        }
                        if avatar.image != nil {
                            Button("Remove photo", role: .destructive) {
                                do { try avatar.remove() } catch { photoError = error.localizedDescription }
                            }
                        }
                    }
                    .font(.subheadline.weight(.medium))
                }
                if let photoError { InlineMessage(text: photoError) }
            }

            SetupCard(title: "About you") {
                DraftTextInput(title: "Full name", value: profile.value.fullName) { profile.value.fullName = $0.trimmed }
                DraftTextInput(
                    title: "What should I call you?", value: assistant.value.addressUserAs,
                    prompt: profile.value.firstName.isEmpty ? "Your name" : profile.value.firstName
                ) { assistant.value.addressUserAs = $0.trimmed }
                FieldBox(title: "Email address") {
                    Text(auth.accountEmail ?? profile.value.email).foregroundStyle(.secondary)
                }
                DraftTextInput(title: "Phone number", value: profile.value.phone, keyboard: .phonePad) { profile.value.phone = $0.trimmed }
            }

            SetupCard(title: "Work", footer: "Saved to what I remember about you, so I can use it when I answer.") {
                DraftTextInput(
                    title: "Occupation", value: memory.answer(for: .occupation), prompt: "For example, product designer"
                ) { memory.setAnswer($0, for: .occupation) }
                DraftTextInput(
                    title: "Organization", value: memory.answer(for: .organization), prompt: "For example, a design studio"
                ) { memory.setAnswer($0, for: .organization) }
            }

            SetupCard(title: "Language and time") {
                FieldBox(title: "Preferred language") {
                    Menu {
                        Picker("Language", selection: $assistant.value.languageCode) {
                            ForEach(AssistantLanguage.all) { Text($0.name).tag($0.code) }
                        }
                    } label: {
                        HStack {
                            Text(assistant.value.language.name).foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.up.chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                }
                NavigationLink {
                    TimeZoneScreen()
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Time zone").foregroundStyle(.primary)
                            Text(timeZoneSummary).font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            WorkingHoursCard()

            SetupCard(title: "Ways to sign in") {
                MethodRow(symbol: "envelope", title: "Email and password", detail: auth.accountEmail ?? "", state: "In use", isActive: true)
                MethodRow(
                    symbol: "faceid", title: auth.gate.biometryName,
                    detail: "Unlocks the app on this iPhone.", state: auth.isFaceIDEnabled ? "On" : "Off", isActive: auth.isFaceIDEnabled
                )
                MethodRow(
                    symbol: "person.crop.circle.badge.checkmark", title: "Apple, Google and Microsoft",
                    detail: "Needs cloud accounts, which aren't set up yet.", state: "Not available", isActive: false
                )
            }

            SetupCard(title: "Connected accounts") {
                let connected = connectors.catalog.filter { connectors.isConnected($0.id) }
                if connected.isEmpty {
                    Text("Nothing connected yet.").font(.subheadline).foregroundStyle(.secondary)
                } else {
                    ForEach(connected) { info in
                        Label(info.title, systemImage: info.symbol).font(.body)
                    }
                }
                NavigationLink {
                    SettingsScreen(title: "Connectors") { ConnectorsPanel() }
                } label: {
                    NavRowLabel(title: "Manage connectors", symbol: "link")
                }
                .buttonStyle(.plain)
            }

            SetupCard(title: "More") {
                NavigationLink {
                    SettingsScreen(title: "About you") { AboutYouPanel() }
                } label: {
                    NavRowLabel(title: "Personal preferences", symbol: "heart.text.square")
                }
                .buttonStyle(.plain)
                NavigationLink {
                    SecurityScreen()
                } label: {
                    NavRowLabel(title: "Security", symbol: "lock.shield")
                }
                .buttonStyle(.plain)
            }
        }
        .onChange(of: pickedPhoto) { _, item in
            guard let item else { return }
            Task {
                photoError = nil
                do {
                    guard let data = try await item.loadTransferable(type: Data.self) else { throw AvatarError.unreadableImage }
                    try await avatar.set(imageData: data)
                } catch {
                    photoError = error.localizedDescription
                }
                pickedPhoto = nil
            }
        }
    }

    private var timeZoneSummary: String {
        let zone = profile.value.timeZone
        let name = zone.localizedName(for: .standard, locale: .current) ?? zone.identifier
        return profile.value.timeZoneIdentifier == nil ? "\(name), following this iPhone" : name
    }
}

private struct MethodRow: View {
    let symbol: String
    let title: String
    let detail: String
    let state: String
    let isActive: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).frame(width: 26).foregroundStyle(isActive ? Theme.accent : Theme.standby).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body)
                if !detail.isEmpty { Text(detail).font(.footnote).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 8)
            StatusBadge(text: state, color: isActive ? Theme.available : Theme.standby)
        }
        .accessibilityElement(children: .combine)
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// Choose a time zone, or follow the iPhone.
struct TimeZoneScreen: View {
    @Environment(ProfileStore.self) private var profile
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    private var identifiers: [String] {
        let all = TimeZone.knownTimeZoneIdentifiers.sorted()
        guard !search.isEmpty else { return all }
        return all.filter { $0.localizedCaseInsensitiveContains(search.replacingOccurrences(of: " ", with: "_")) || $0.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        List {
            Section {
                Button {
                    profile.value.timeZoneIdentifier = nil
                    dismiss()
                } label: {
                    row(title: "This iPhone", detail: TimeZone.current.identifier, selected: profile.value.timeZoneIdentifier == nil)
                }
            }
            Section("All time zones") {
                ForEach(identifiers, id: \.self) { identifier in
                    Button {
                        profile.value.timeZoneIdentifier = identifier
                        dismiss()
                    } label: {
                        row(title: identifier.replacingOccurrences(of: "_", with: " "), detail: nil, selected: profile.value.timeZoneIdentifier == identifier)
                    }
                }
            }
        }
        .searchable(text: $search, prompt: "Search")
        .navigationTitle("Time zone")
        .navigationBarTitleDisplayMode(.inline)
        .buttonStyle(.plain)
    }

    private func row(title: String, detail: String?, selected: Bool) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(.primary)
                if let detail { Text(detail).font(.footnote).foregroundStyle(.secondary) }
            }
            Spacer()
            if selected { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
        }
        .contentShape(Rectangle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
