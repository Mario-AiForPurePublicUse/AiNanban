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
    static func voices(forLanguage code: String) -> [VoiceOption] {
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
@MainActor
final class VoicePreviewer {
    private let synthesizer = AVSpeechSynthesizer()

    func speak(_ text: String, voiceIdentifier: String?, languageCode: String) {
        synthesizer.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voiceIdentifier.flatMap(AVSpeechSynthesisVoice.init(identifier:))
            ?? AVSpeechSynthesisVoice(language: languageCode)
        synthesizer.speak(utterance)
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
    }
}
