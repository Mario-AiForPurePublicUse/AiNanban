import AVFoundation
import Speech

// The real microphone, speech recognizer, voice and audio session. These talk to hardware and system
// services, so they are checked on a physical iPhone, not by the automated tests (which use fakes for
// the same protocols). Every failure is reported with the system's own domain, code and text.

// MARK: - Permissions

@MainActor
final class SystemVoiceAuthorization: VoiceAuthorizing {
    func current() -> VoiceAuthorization {
        VoiceAuthorization(
            microphone: Self.microphone(AVAudioApplication.shared.recordPermission),
            speechRecognition: Self.speech(SFSpeechRecognizer.authorizationStatus())
        )
    }

    func request() async -> VoiceAuthorization {
        if AVAudioApplication.shared.recordPermission == .undetermined {
            _ = await AVAudioApplication.requestRecordPermission()
        }
        // Only ask for speech recognition once the microphone is allowed: a second prompt for a voice
        // conversation that cannot start would be noise.
        if current().microphone == .granted, SFSpeechRecognizer.authorizationStatus() == .notDetermined {
            _ = await Self.requestSpeechAuthorization()
        }
        return current()
    }

    /// The system calls the handler on its own queue. It is built here, outside the main actor: a closure
    /// made inside a main-actor method would inherit the main actor and trap when the system calls it.
    private nonisolated static func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
    }

    private static func microphone(_ permission: AVAudioApplication.recordPermission) -> PermissionState {
        switch permission {
        case .undetermined: .notDetermined
        case .granted: .granted
        default: .denied
        }
    }

    private static func speech(_ status: SFSpeechRecognizerAuthorizationStatus) -> PermissionState {
        switch status {
        case .notDetermined: .notDetermined
        case .authorized: .granted
        case .restricted: .restricted
        default: .denied
        }
    }
}

// MARK: - Recognition

/// Listens with the microphone and recognises on the iPhone. `requiresOnDeviceRecognition` is always set,
/// so the audio is never sent to Apple's servers, even if the language would allow it.
@MainActor
final class SystemSpeechRecognizer: SpeechRecognizing {
    private let engine = AVAudioEngine()
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var continuation: AsyncThrowingStream<TranscriptEvent, Error>.Continuation?
    private var stopping = StopFlag()

    var isListening: Bool { task != nil }

    func capability(languageCode: String) -> RecognitionCapability {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: languageCode)) else {
            return .unavailable("speech recognition has no support for \(languageCode).")
        }
        guard recognizer.isAvailable else { return .unavailable("the recognizer for \(languageCode) is not available right now.") }
        return recognizer.supportsOnDeviceRecognition ? .onDevice : .serverOnly
    }

    func start(languageCode: String) throws -> AsyncThrowingStream<TranscriptEvent, Error> {
        stop()
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: languageCode)), recognizer.isAvailable else {
            throw VoiceFailure.recognition("the recognizer for \(languageCode) is not available")
        }
        guard recognizer.supportsOnDeviceRecognition else {
            throw VoiceFailure.onDeviceRecognitionUnavailable(language: AssistantLanguage.named(languageCode).name, detail: "this iPhone cannot recognise it on the device.")
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else { throw VoiceFailure.audioSession("the microphone reports no input format") }
        input.installTap(onBus: 0, bufferSize: 2_048, format: format, block: Self.makeTap(request))
        engine.prepare()
        do { try engine.start() } catch {
            input.removeTap(onBus: 0)
            throw VoiceFailure.audioSession("AVAudioEngine did not start: \(Self.describe(error))")
        }

        let (stream, continuation) = AsyncThrowingStream<TranscriptEvent, Error>.makeStream()
        let flag = StopFlag()
        stopping = flag
        self.recognizer = recognizer
        self.request = request
        self.continuation = continuation
        task = recognizer.recognitionTask(with: request, resultHandler: Self.makeHandler(continuation, stopping: flag))
        return stream
    }

    func finishUtterance() {
        request?.endAudio()
    }

    func stop() {
        stopping.set()
        // Touching the input node before there is a microphone session would start the audio hardware for nothing.
        if engine.isRunning {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        task?.cancel()
        task = nil
        request = nil
        recognizer = nil
        continuation?.finish()
        continuation = nil
    }

    // These two closures are called by the system on its own queues, so they are built outside the
    // main actor: a closure made here would inherit the main actor and trap when called from there.

    private nonisolated static func makeTap(_ request: SFSpeechAudioBufferRecognitionRequest) -> AVAudioNodeTapBlock {
        { buffer, _ in request.append(buffer) }
    }

    private nonisolated static func makeHandler(
        _ continuation: AsyncThrowingStream<TranscriptEvent, Error>.Continuation, stopping: StopFlag
    ) -> @Sendable (SFSpeechRecognitionResult?, Error?) -> Void {
        { result, error in
            if let result {
                let text = result.bestTranscription.formattedString
                continuation.yield(result.isFinal ? .final(text) : .partial(text))
                if result.isFinal { continuation.finish() }
            }
            if let error {
                let nsError = error as NSError
                // Ending the recognition on purpose, or hearing nothing at all, is not a failure.
                if stopping.isSet || (nsError.domain == "kAFAssistantErrorDomain" && nsError.code == 1_110) {
                    continuation.finish()
                } else {
                    continuation.finish(throwing: VoiceFailure.recognition(describe(error)))
                }
            }
        }
    }

    private nonisolated static func describe(_ error: Error) -> String {
        let nsError = error as NSError
        return "\(nsError.domain) \(nsError.code): \(nsError.localizedDescription)"
    }

    /// Set once when the recognition is ended on purpose; read from the system's callback queue.
    final class StopFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.withLock { value } }
        func set() { lock.withLock { value = true } }
    }
}

// MARK: - Speech

/// Speaks with the system voice. Looking a voice up talks to a speech service that can be slow, so it
/// happens off the main thread and gives up after a few seconds with the reason.
@MainActor
final class SystemSpeechSynthesizer: NSObject, SpeechSynthesizing, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var current: AVSpeechUtterance?
    private var continuation: CheckedContinuation<Void, Error>?

    private struct ResolvedVoice: @unchecked Sendable {
        let voice: AVSpeechSynthesisVoice?
    }

    var isSpeaking: Bool { synthesizer.isSpeaking }

    func speak(_ text: String, languageCode: String, voiceIdentifier: String?) async throws {
        let resolved = await Unblocked.run(timeout: 3) {
            ResolvedVoice(voice: voiceIdentifier.flatMap(AVSpeechSynthesisVoice.init(identifier:)) ?? AVSpeechSynthesisVoice(language: languageCode))
        }
        guard let resolved else { throw VoiceFailure.synthesis("the system's voice service did not answer within 3 seconds") }
        try Task.checkCancellation()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let utterance = AVSpeechUtterance(string: text)
            utterance.voice = resolved.voice
            current = utterance
            self.continuation = continuation
            synthesizer.delegate = self
            synthesizer.speak(utterance)
        }
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.settle(id, with: nil) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.settle(id, with: CancellationError()) }
    }

    /// Only the utterance in flight settles the waiting caller; a late callback for an older one is ignored.
    private func settle(_ utterance: ObjectIdentifier, with error: Error?) {
        guard let inFlight = current, ObjectIdentifier(inFlight) == utterance, let continuation else { return }
        self.continuation = nil
        current = nil
        if let error { continuation.resume(throwing: error) } else { continuation.resume() }
    }
}

// MARK: - Audio session

@MainActor
final class SystemAudioSession: AudioSessionControlling {
    func activate(capturing: Bool) throws {
        let session = AVAudioSession.sharedInstance()
        if capturing {
            // Voice-chat mode gives echo cancellation; the speaker, not the earpiece, is the default output.
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
        } else {
            try session.setCategory(.playback, mode: .spokenAudio)
        }
        try session.setActive(true)
    }

    func deactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// A fresh stream each time, so events from before a conversation began are never replayed into it.
    var events: AsyncStream<AudioSessionEvent> {
        AsyncStream { continuation in
            let center = NotificationCenter.default
            let session = AVAudioSession.sharedInstance()
            let tokens = TokenBag()
            tokens.add(center.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: .main) { note in
                guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
                continuation.yield(type == .began ? .interruptionBegan : .interruptionEnded)
            })
            tokens.add(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: .main) { note in
                guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                      AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
                continuation.yield(.routeLost)
            })
            tokens.add(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: session, queue: .main) { _ in
                continuation.yield(.mediaServicesReset)
            })
            continuation.onTermination = { _ in tokens.removeAll() }
        }
    }

    private final class TokenBag: @unchecked Sendable {
        private let lock = NSLock()
        private var tokens: [NSObjectProtocol] = []
        func add(_ token: NSObjectProtocol) { lock.withLock { tokens.append(token) } }
        func removeAll() {
            let all = lock.withLock { defer { tokens.removeAll() }; return tokens }
            all.forEach(NotificationCenter.default.removeObserver)
        }
    }
}
