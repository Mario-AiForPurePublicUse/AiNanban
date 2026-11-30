import AVFoundation
import Foundation

enum CommunicationStyle: String, Codable, CaseIterable, Identifiable {
    case warm, concise, formal, casual

    var id: String { rawValue }

    var title: String {
        switch self {
        case .warm: "Warm and friendly"
        case .concise: "Brief and efficient"
        case .formal: "Polished and formal"
        case .casual: "Relaxed and casual"
        }
    }

    var summary: String {
        switch self {
        case .warm: "Kind, personal, a little conversational."
        case .concise: "Short answers. Straight to the point."
        case .formal: "Professional wording for every caller."
        case .casual: "Easygoing, like a trusted friend."
        }
    }
}

struct AssistantLanguage: Identifiable, Hashable {
    let code: String
    let name: String
    let greeting: String

    var id: String { code }

    func greeting(for assistantName: String) -> String {
        greeting.replacingOccurrences(of: "{name}", with: assistantName)
    }

    static let all: [AssistantLanguage] = [
        AssistantLanguage(code: "en-US", name: "English", greeting: "Hello, I'm {name}."),
        AssistantLanguage(code: "es-ES", name: "Spanish", greeting: "Hola, soy {name}."),
        AssistantLanguage(code: "fr-FR", name: "French", greeting: "Bonjour, je suis {name}."),
        AssistantLanguage(code: "de-DE", name: "German", greeting: "Hallo, ich bin {name}."),
        AssistantLanguage(code: "it-IT", name: "Italian", greeting: "Ciao, sono {name}."),
        AssistantLanguage(code: "pt-BR", name: "Portuguese", greeting: "Olá, eu sou {name}."),
        AssistantLanguage(code: "hi-IN", name: "Hindi", greeting: "नमस्ते, मैं {name} हूँ।"),
        AssistantLanguage(code: "ta-IN", name: "Tamil", greeting: "வணக்கம், நான் {name}."),
        AssistantLanguage(code: "zh-CN", name: "Chinese", greeting: "你好，我是{name}。"),
        AssistantLanguage(code: "ja-JP", name: "Japanese", greeting: "こんにちは、{name}です。"),
        AssistantLanguage(code: "ko-KR", name: "Korean", greeting: "안녕하세요, 저는 {name}입니다."),
        AssistantLanguage(code: "ar-SA", name: "Arabic", greeting: "مرحباً، أنا {name}."),
    ]

    static var deviceDefault: AssistantLanguage {
        let device = Locale.current.language.languageCode?.identifier
        return all.first { Locale(identifier: $0.code).language.languageCode?.identifier == device } ?? all[0]
    }

    static func named(_ code: String) -> AssistantLanguage {
        all.first { $0.code == code } ?? deviceDefault
    }
}

struct AssistantPreferences: Codable, Equatable {
    var name = "AiNanBan"
    /// How the assistant addresses the owner. Empty means "use the first name from the profile".
    var addressUserAs = ""
    var languageCode = AssistantLanguage.deviceDefault.code
    var voiceIdentifier: String?
    var style: CommunicationStyle = .warm

    var language: AssistantLanguage { AssistantLanguage.named(languageCode) }
}

typealias AssistantStore = PersistedValue<AssistantPreferences>

extension AssistantStore {
    convenience init() {
        self.init(fileName: "assistant.json", defaultValue: AssistantPreferences())
    }
}

struct VoiceOption: Identifiable, Hashable {
    let id: String
    let name: String
    let quality: String
}

/// The system text-to-speech voices installed for a language.
enum VoiceCatalog {
    enum Result: Equatable, Sendable {
        case loaded([VoiceOption])
        /// The system did not answer in time. The reason is shown to the owner as it is.
        case unavailable(String)
    }

    /// Lists the voices without ever blocking the caller. The system call waits on a speech
    /// service, and when that service is slow or stuck it would otherwise freeze the screen.
    static func load(
        forLanguage code: String,
        timeout: TimeInterval = 3,
        provider: @escaping @Sendable (String) -> [VoiceOption] = VoiceCatalog.systemVoices(forLanguage:)
    ) async -> Result {
        guard let voices = await Unblocked.run(timeout: timeout, { provider(code) }) else {
            return .unavailable("The system's voice service did not answer within \(Int(timeout)) seconds.")
        }
        return .loaded(voices)
    }

    /// Blocking. Call only through `load`.
    static func systemVoices(forLanguage code: String) -> [VoiceOption] {
        let language = Locale(identifier: code).language.languageCode?.identifier
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { Locale(identifier: $0.language).language.languageCode?.identifier == language }
            .filter { !$0.voiceTraits.contains(.isNoveltyVoice) }
            .sorted { ($0.quality.rawValue, $1.name) > ($1.quality.rawValue, $0.name) }
            .map { VoiceOption(id: $0.identifier, name: $0.name, quality: qualityLabel($0.quality)) }
    }

    private static func qualityLabel(_ quality: AVSpeechSynthesisVoiceQuality) -> String {
        switch quality {
        case .premium: "Premium"
        case .enhanced: "Enhanced"
        default: "Standard"
        }
    }
}

/// Plays a short sample so the owner can hear a voice. Uses the system synthesizer only.
/// Looking a voice up also talks to the speech service, so it happens off the main thread
/// and gives up after a few seconds instead of freezing the screen.
@MainActor
final class VoicePreviewer {
    private var synthesizer: AVSpeechSynthesizer?

    private struct ResolvedVoice: @unchecked Sendable {
        let voice: AVSpeechSynthesisVoice?
    }

    /// Returns a reason if nothing could be played, nil when speech has started.
    func speak(_ text: String, voiceIdentifier: String?, languageCode: String, timeout: TimeInterval = 3) async -> String? {
        let resolved = await Unblocked.run(timeout: timeout) {
            ResolvedVoice(voice: voiceIdentifier.flatMap(AVSpeechSynthesisVoice.init(identifier:))
                ?? AVSpeechSynthesisVoice(language: languageCode))
        }
        guard let resolved else {
            return "The system's voice service did not answer within \(Int(timeout)) seconds, so there is nothing to play."
        }
        let synthesizer = synthesizer ?? AVSpeechSynthesizer()
        self.synthesizer = synthesizer
        synthesizer.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = resolved.voice
        synthesizer.speak(utterance)
        return nil
    }

    func stop() {
        synthesizer?.stopSpeaking(at: .immediate)
    }
}
