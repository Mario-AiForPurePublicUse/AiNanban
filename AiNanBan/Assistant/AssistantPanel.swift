import SwiftUI

/// Name, voice, language and style. Shown in onboarding and in Settings.
struct AssistantPanel: View {
    @Environment(AssistantStore.self) private var assistant
    @Environment(ProfileStore.self) private var profile

    @State private var previewer = VoicePreviewer()
    @State private var voices: [VoiceOption] = []

    var body: some View {
        @Bindable var assistant = assistant

        VStack(alignment: .leading, spacing: 24) {
            SetupCard(
                title: "Identity",
                footer: "Leave the second field empty and I'll use the first name on your account."
            ) {
                TextInput(title: "My name", text: $assistant.value.name, prompt: "AiNanBan")
                TextInput(
                    title: "What should I call you?",
                    text: $assistant.value.addressUserAs,
                    prompt: profile.value.firstName.isEmpty ? "Your name" : profile.value.firstName
                )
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
                            ForEach(voices) { voice in
                                Text("\(voice.name) · \(voice.quality)").tag(String?.some(voice.id))
                            }
                        }
                    } label: {
                        MenuLabel(text: selectedVoiceName(assistant.value.voiceIdentifier))
                    }
                }
                Button {
                    previewer.speak(
                        assistant.value.language.greeting(for: assistant.value.name),
                        voiceIdentifier: assistant.value.voiceIdentifier,
                        languageCode: assistant.value.languageCode
                    )
                } label: {
                    Label("Hear \(assistant.value.name.isEmpty ? "this voice" : assistant.value.name) say hello", systemImage: "play.fill")
                }
                .buttonStyle(QuietButtonStyle())
            }
            .task(id: assistant.value.languageCode) {
                voices = VoiceCatalog.voices(forLanguage: assistant.value.languageCode)
                if let selected = assistant.value.voiceIdentifier, !voices.contains(where: { $0.id == selected }) {
                    assistant.value.voiceIdentifier = nil
                }
            }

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

    private func selectedVoiceName(_ identifier: String?) -> String {
        guard let voice = voices.first(where: { $0.id == identifier }) else { return "System default" }
        return "\(voice.name) · \(voice.quality)"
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
