import SwiftUI

/// Name, voice, language and style. Shown in onboarding and in Settings.
struct AssistantPanel: View {
    @Environment(AssistantStore.self) private var assistant
    @Environment(ProfileStore.self) private var profile

    private enum VoiceState: Equatable {
        case loading
        case ready([VoiceOption])
        case unavailable(String)

        var voices: [VoiceOption] {
            if case let .ready(voices) = self { voices } else { [] }
        }
    }

    @State private var previewer = VoicePreviewer()
    @State private var voiceState = VoiceState.loading
    @State private var previewProblem: String?
    @State private var isPreviewing = false

    var body: some View {
        @Bindable var assistant = assistant

        VStack(alignment: .leading, spacing: 24) {
            SetupCard(
                title: "Identity",
                footer: "Leave the second field empty and I'll use the first name on your account."
            ) {
                DraftTextInput(title: "My name", value: assistant.value.name, prompt: "AiNanBan") {
                    assistant.value.name = $0.trimmed
                }
                DraftTextInput(
                    title: "What should I call you?",
                    value: assistant.value.addressUserAs,
                    prompt: profile.value.firstName.isEmpty ? "Your name" : profile.value.firstName
                ) { assistant.value.addressUserAs = $0.trimmed }
            }

            SetupCard(title: "Language and voice") {
                FieldBox(title: "Language") {
                    Menu {
                        Picker("Language", selection: $assistant.value.languageCode) {
                            ForEach(AssistantLanguage.all) { language in
                                Text(language.name).tag(language.code)
                            }
                        }
                    } label: {
                        MenuLabel(text: assistant.value.language.name)
                    }
                }
                FieldBox(title: "Voice") {
                    Menu {
                        Picker("Voice", selection: $assistant.value.voiceIdentifier) {
                            Text("System default").tag(String?.none)
                            ForEach(voiceState.voices) { voice in
                                Text("\(voice.name) · \(voice.quality)").tag(String?.some(voice.id))
                            }
                        }
                    } label: {
                        MenuLabel(text: voiceMenuTitle)
                    }
                    .disabled(voiceState == .loading)
                }
                if case let .unavailable(reason) = voiceState {
                    InlineMessage(text: "Couldn't list the installed voices. \(reason) The system default voice is used.", kind: .info)
                    Button("Try again") { Task { await loadVoices() } }
                        .buttonStyle(QuietButtonStyle())
                }
                Button {
                    Task { await preview() }
                } label: {
                    Label(
                        isPreviewing ? "Playing…" : "Hear \(assistant.value.name.isEmpty ? "this voice" : assistant.value.name) say hello",
                        systemImage: "play.fill"
                    )
                }
                .buttonStyle(QuietButtonStyle())
                .disabled(isPreviewing)
                if let previewProblem {
                    InlineMessage(text: previewProblem)
                }
            }
            .task(id: assistant.value.languageCode) { await loadVoices() }

            SetupCard(title: "How I communicate") {
                ForEach(CommunicationStyle.allCases) { style in
                    OptionRow(
                        title: style.title,
                        subtitle: style.summary,
                        isSelected: assistant.value.style == style
                    ) {
                        assistant.value.style = style
                    }
                }
            }
        }
        .onDisappear { previewer.stop() }
    }

    private var voiceMenuTitle: String {
        switch voiceState {
        case .loading:
            return "Loading voices…"
        case .unavailable:
            return "System default"
        case let .ready(voices):
            guard let voice = voices.first(where: { $0.id == assistant.value.voiceIdentifier }) else { return "System default" }
            return "\(voice.name) · \(voice.quality)"
        }
    }

    /// Asks the system for voices in the background, so the screen stays responsive even when
    /// the speech service is slow or stuck.
    private func loadVoices() async {
        voiceState = .loading
        switch await VoiceCatalog.load(forLanguage: assistant.value.languageCode) {
        case let .loaded(voices):
            voiceState = .ready(voices)
            if let selected = assistant.value.voiceIdentifier, !voices.contains(where: { $0.id == selected }) {
                assistant.value.voiceIdentifier = nil
            }
        case let .unavailable(reason):
            voiceState = .unavailable(reason)
        }
    }

    private func preview() async {
        isPreviewing = true
        previewProblem = nil
        previewProblem = await previewer.speak(
            assistant.value.language.greeting(for: assistant.value.name),
            voiceIdentifier: assistant.value.voiceIdentifier,
            languageCode: assistant.value.languageCode
        )
        isPreviewing = false
    }
}

/// The face of a menu inside a `FieldBox`: the current choice and a chevron.
private struct MenuLabel: View {
    let text: String

    var body: some View {
        HStack {
            Text(text)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 8)
            Image(systemName: "chevron.up.chevron.down")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
    }
}
