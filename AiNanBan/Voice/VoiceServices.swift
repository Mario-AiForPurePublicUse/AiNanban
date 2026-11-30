import Foundation

// The four things a voice conversation needs from the system. They are protocols so the conversation's
// rules (what may be heard, when, and what happens on interruption) are tested with fakes; the real
// implementations are in SystemVoice.swift and are only exercised on a device.

@MainActor
protocol SpeechRecognizing: AnyObject {
    var isListening: Bool { get }

    func capability(languageCode: String) -> RecognitionCapability

    /// Opens the microphone and returns the transcript of one utterance. The stream ends after its
    /// `.final` event, or without one when `stop()` is called or nothing was said.
    func start(languageCode: String) throws -> AsyncThrowingStream<TranscriptEvent, Error>

    /// The owner has stopped talking: the recognizer delivers what it has as the final result.
    func finishUtterance()

    /// Closes the microphone and drops any recognition in progress.
    func stop()
}

@MainActor
protocol SpeechSynthesizing: AnyObject {
    var isSpeaking: Bool { get }

    /// Speaks one piece of text and returns when it has been spoken. Throws `CancellationError` when stopped.
    func speak(_ text: String, languageCode: String, voiceIdentifier: String?) async throws

    /// Stops at once. A `speak` in progress throws `CancellationError`.
    func stop()
}

@MainActor
protocol VoiceAuthorizing: AnyObject {
    func current() -> VoiceAuthorization
    /// Asks for whatever has not been decided yet, one permission at a time.
    func request() async -> VoiceAuthorization
}

@MainActor
protocol AudioSessionControlling: AnyObject {
    /// Takes the audio. `capturing` is false for playback only (reading a message aloud), which does not touch the microphone.
    func activate(capturing: Bool) throws
    func deactivate()
    /// Interruptions and route changes, for as long as the session is held.
    var events: AsyncStream<AudioSessionEvent> { get }
}
