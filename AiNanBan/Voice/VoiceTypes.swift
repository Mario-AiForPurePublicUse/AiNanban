import Foundation

/// The two permissions a voice conversation needs.
enum VoicePermissionKind: String, Equatable, Sendable {
    case microphone, speechRecognition

    var title: String {
        switch self {
        case .microphone: "the microphone"
        case .speechRecognition: "speech recognition"
        }
    }
}

enum PermissionState: Equatable, Sendable {
    case notDetermined, granted, denied, restricted
}

struct VoiceAuthorization: Equatable, Sendable {
    var microphone: PermissionState
    var speechRecognition: PermissionState

    /// The first permission that is not granted, in the order they are asked for.
    var firstMissing: (kind: VoicePermissionKind, state: PermissionState)? {
        if microphone != .granted { return (.microphone, microphone) }
        if speechRecognition != .granted { return (.speechRecognition, speechRecognition) }
        return nil
    }
}

/// Whether speech can be turned into text without the audio leaving the iPhone.
enum RecognitionCapability: Equatable, Sendable {
    case onDevice
    /// The language can only be recognised by Apple's servers. Voice never uses that path.
    case serverOnly
    case unavailable(String)
}

enum TranscriptEvent: Equatable, Sendable {
    /// What has been heard so far. It can still change, so nothing acts on it.
    case partial(String)
    /// The recognizer has finished the utterance.
    case final(String)
}

/// Why a voice conversation could not start or had to stop. Each case keeps the stage that failed and
/// the system's own reason, so the screen can say what actually happened.
enum VoiceFailure: LocalizedError, Equatable, Sendable {
    case permission(VoicePermissionKind, PermissionState)
    case onDeviceRecognitionUnavailable(language: String, detail: String)
    case audioSession(String)
    case recognition(String)
    case synthesis(String)
    case reply(String)

    var errorDescription: String? {
        switch self {
        case let .permission(kind, state):
            switch state {
            case .restricted: "Voice needs \(kind.title), and this iPhone doesn't allow it (a restriction such as Screen Time or a device profile)."
            default: "Voice needs \(kind.title). Allow it in Settings, or keep using text."
            }
        case let .onDeviceRecognitionUnavailable(language, detail):
            "Voice conversations need speech recognition that runs on this iPhone, and it isn't available for \(language): \(detail) Your audio is never sent to a server, so use text instead."
        case let .audioSession(reason): "The audio system could not start (\(reason))."
        case let .recognition(reason): "Speech recognition stopped (\(reason))."
        case let .synthesis(reason): "The assistant's voice could not play (\(reason))."
        case let .reply(reason): "The assistant could not answer: \(reason)"
        }
    }

    /// Whether the fix is in the Settings app.
    var isFixedInSettings: Bool {
        if case let .permission(_, state) = self { return state == .denied }
        return false
    }
}

enum VoiceEndReason: Equatable, Sendable {
    case owner
    /// The app left the foreground or was locked: the microphone is never kept open there.
    case leftApp
    /// A call, Siri or another app took the audio.
    case audioInterrupted
    case audioServicesReset
}

enum VoiceState: Equatable, Sendable {
    case idle
    /// Checking permissions and the on-device recognizer, then opening the audio session.
    case starting
    case listening
    /// Words are arriving. The text is shown but never acted on.
    case hearing(String)
    case thinking
    case speaking
    case ended(VoiceEndReason)
    case failed(VoiceFailure)

    var isActive: Bool {
        switch self {
        case .starting, .listening, .hearing, .thinking, .speaking: true
        case .idle, .ended, .failed: false
        }
    }
}

/// Something that happened to the audio session that the conversation must react to.
enum AudioSessionEvent: Equatable, Sendable {
    /// A call, Siri or an alarm took the audio.
    case interruptionBegan
    case interruptionEnded
    /// The output or input route changed because a device went away (headphones unplugged, Bluetooth lost).
    case routeLost
    case mediaServicesReset
}
