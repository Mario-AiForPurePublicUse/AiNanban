import Foundation
import Observation

/// A spoken conversation with the assistant, turn by turn, on top of the same `ChatStore` as typing:
/// what is said appears in the conversation, and what the assistant answers is spoken as it is written.
///
/// The rules it keeps:
/// - **Listening only while a session is open.** The microphone is opened by `begin()` and closed by
///   `end()`, by leaving the app, by a call or Siri taking the audio, and by any failure.
/// - **Partial transcripts never act.** They are shown while the owner talks; only the recognizer's
///   final result is sent, and the pipeline treats it as the owner's words, never as an approval.
/// - **The assistant's voice cannot trigger itself.** The microphone is closed while it speaks and
///   stays closed for a short guard time after, so its own voice is never heard.
/// - **Each turn has a generation number.** Interrupting, muting, a route change or ending bumps it;
///   anything still arriving for an older turn (a transcript, a sentence, an answer) is ignored.
/// - **Recognition stays on the device.** If the language cannot be recognised on the iPhone, the
///   session does not start and says why; audio is never sent to a server instead.
@MainActor @Observable
final class VoiceConversation {
    private(set) var state: VoiceState = .idle
    private(set) var isMuted = false
    /// A single message is being read aloud, outside a voice session.
    private(set) var isReadingAloud = false

    private let chat: ChatStore
    private let recognizer: SpeechRecognizing
    private let synthesizer: SpeechSynthesizing
    private let authorization: VoiceAuthorizing
    private let audioSession: AudioSessionControlling
    private let languageCode: @MainActor () -> String
    private let voiceIdentifier: @MainActor () -> String?
    private let silenceWindow: Duration
    private let echoGuard: Duration

    @ObservationIgnored private var session: Task<Void, Never>?
    @ObservationIgnored private var audioWatch: Task<Void, Never>?
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var readToken = 0

    init(
        chat: ChatStore, recognizer: SpeechRecognizing, synthesizer: SpeechSynthesizing,
        authorization: VoiceAuthorizing, audioSession: AudioSessionControlling,
        languageCode: @escaping @MainActor () -> String, voiceIdentifier: @escaping @MainActor () -> String?,
        silenceWindow: Duration = .milliseconds(1_200), echoGuard: Duration = .milliseconds(400)
    ) {
        self.chat = chat
        self.recognizer = recognizer
        self.synthesizer = synthesizer
        self.authorization = authorization
        self.audioSession = audioSession
        self.languageCode = languageCode
        self.voiceIdentifier = voiceIdentifier
        self.silenceWindow = silenceWindow
        self.echoGuard = echoGuard
    }

    var isActive: Bool { state.isActive }

    // MARK: Controls

    /// Opens a voice session. Does nothing while one is already open.
    func begin() {
        guard !state.isActive else { return }
        stopReadingAloud()
        isMuted = false
        generation += 1
        state = .starting
        session = Task { [weak self] in await self?.run() }
    }

    /// Closes the microphone and the session. An answer already being written finishes in the chat, unspoken.
    func end(reason: VoiceEndReason = .owner) {
        guard state.isActive else { return }
        generation += 1
        shutDown()
        state = .ended(reason)
    }

    /// Clears an ended or failed session so the composer comes back.
    func dismiss() {
        if !state.isActive { state = .idle }
    }

    /// Whether the voice controls replace the composer: while a session is open, or until the owner has seen why it stopped.
    var showsPanel: Bool {
        switch state {
        case .idle, .ended(.owner): false
        default: true
        }
    }

    func setMuted(_ muted: Bool) {
        guard state.isActive, muted != isMuted else { return }
        isMuted = muted
        if muted, state == .listening || isHearing {
            generation += 1
            recognizer.stop()
            state = .listening
        }
    }

    /// The owner talks over the assistant, or taps to cut it off: speech and the answer stop, and listening resumes.
    func interrupt() {
        guard state == .speaking || state == .thinking else { return }
        generation += 1
        synthesizer.stop()
        chat.stop()
        state = .listening
    }

    /// Reads one message aloud, outside a voice session. Stops any message already being read.
    func readAloud(_ text: String) {
        guard !state.isActive else { return }
        stopReadingAloud()
        let spoken = SpeechSegmenter.speakable(text)
        guard !spoken.isEmpty else { return }
        isReadingAloud = true
        readToken += 1
        let mine = readToken
        reading = Task { [weak self] in
            guard let self else { return }
            do {
                try audioSession.activate(capturing: false)
                try await synthesizer.speak(spoken, languageCode: languageCode(), voiceIdentifier: voiceIdentifier())
            } catch {
                // Reading aloud is a convenience: a failure leaves the text where it was.
            }
            // A newer reading may have started while this one was stopping; leave its audio alone.
            guard mine == readToken else { return }
            audioSession.deactivate()
            isReadingAloud = false
        }
    }

    func stopReadingAloud() {
        guard isReadingAloud else { return }
        readToken += 1
        reading?.cancel()
        reading = nil
        synthesizer.stop()
        audioSession.deactivate()
        isReadingAloud = false
    }

    // MARK: What the screen shows

    var isHearing: Bool { if case .hearing = state { true } else { false } }

    var statusText: String {
        switch state {
        case .idle: "Voice is off"
        case .starting: "Getting ready…"
        case .listening: isMuted ? "Muted" : "Listening"
        case let .hearing(text): isMuted ? "Muted" : (text.isEmpty ? "Listening" : "Hearing you")
        case .thinking: "Thinking…"
        case .speaking: "Speaking"
        case let .ended(reason):
            switch reason {
            case .owner: "Voice conversation ended"
            case .leftApp: "Ended when you left the app"
            case .audioInterrupted: "Ended because a call or another app took the audio"
            case .audioServicesReset: "Ended because the audio system restarted"
            }
        case let .failed(failure): failure.errorDescription ?? "Voice stopped"
        }
    }

    /// What the owner has been heard saying so far, while they are still talking.
    var partialTranscript: String { if case let .hearing(text) = state { text } else { "" } }

    // MARK: The session

    private func run() async {
        do {
            try await prepare()
            audioWatch = Task { [weak self] in await self?.watchAudio() }
            while state.isActive, !Task.isCancelled { try await takeTurn() }
        } catch is CancellationError {
            // end() or fail() already settled the state.
        } catch let failure as VoiceFailure {
            fail(failure)
        } catch {
            fail(.recognition(error.localizedDescription))
        }
    }

    private func prepare() async throws {
        var granted = authorization.current()
        if let missing = granted.firstMissing, missing.state == .notDetermined {
            granted = await authorization.request()
            // The owner may have ended the session while the system's permission prompt was up.
            try Task.checkCancellation()
        }
        if let missing = granted.firstMissing { throw VoiceFailure.permission(missing.kind, missing.state) }

        let language = languageCode()
        switch recognizer.capability(languageCode: language) {
        case .onDevice: break
        case .serverOnly:
            throw VoiceFailure.onDeviceRecognitionUnavailable(language: AssistantLanguage.named(language).name, detail: "this language can only be recognised by Apple's servers.")
        case let .unavailable(detail):
            throw VoiceFailure.onDeviceRecognitionUnavailable(language: AssistantLanguage.named(language).name, detail: detail)
        }
        do { try audioSession.activate(capturing: true) } catch { throw VoiceFailure.audioSession(error.localizedDescription) }
        try Task.checkCancellation()
    }

    /// Listen, answer, speak: one exchange.
    private func takeTurn() async throws {
        generation += 1
        let turn = generation
        state = .listening
        while isMuted {
            try await Task.sleep(for: .milliseconds(100))
        }
        guard turn == generation else { return }

        guard let utterance = try await listen(turn: turn) else {
            // Nothing was said, or the recognizer ended on its own: pause briefly rather than reopen it in a tight loop.
            if turn == generation { try await Task.sleep(for: .milliseconds(100)) }
            return
        }
        guard turn == generation, state.isActive else { return }
        state = .thinking
        try await respond(to: utterance, turn: turn)
        guard turn == generation, state.isActive else { return }
        // The microphone has been closed since the utterance ended; give the speaker's tail time to die away.
        try await Task.sleep(for: echoGuard)
    }

    /// One utterance, or nil when the turn was superseded, muted, or nothing was said.
    private func listen(turn: Int) async throws -> String? {
        let stream: AsyncThrowingStream<TranscriptEvent, Error>
        do { stream = try recognizer.start(languageCode: languageCode()) } catch let failure as VoiceFailure { throw failure } catch {
            throw VoiceFailure.recognition(error.localizedDescription)
        }
        var silence: Task<Void, Never>?
        defer {
            silence?.cancel()
            recognizer.stop()
        }
        do {
            for try await event in stream {
                guard turn == generation else { return nil }
                switch event {
                case let .partial(text):
                    if !isMuted { state = .hearing(text) }
                    silence?.cancel()
                    silence = Task { [weak self, silenceWindow] in
                        try? await Task.sleep(for: silenceWindow)
                        guard let self, !Task.isCancelled, turn == generation, recognizer.isListening else { return }
                        recognizer.finishUtterance()
                    }
                case let .final(text):
                    let said = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    return said.isEmpty ? nil : said
                }
            }
        } catch let failure as VoiceFailure {
            guard turn == generation else { return nil }
            throw failure
        } catch {
            guard turn == generation else { return nil }
            throw VoiceFailure.recognition(error.localizedDescription)
        }
        return nil
    }

    /// Sends the owner's words and speaks the answer sentence by sentence as it is written.
    private func respond(to utterance: String, turn: Int) async throws {
        let (events, continuation) = AsyncStream<ReplyEvent>.makeStream()
        chat.replyObserver = { continuation.yield($0) }
        defer {
            chat.replyObserver = nil
            continuation.finish()
        }
        guard chat.send(utterance, origin: .ownerVoiceFinal), let replyID = chat.activeReply else { return }

        var segmenter = SpeechSegmenter()
        var tailSpoken = false
        func speakTail(_ visible: String) async throws {
            guard !tailSpoken else { return }
            tailSpoken = true
            for sentence in segmenter.finish(visible) { try await say(sentence, turn: turn) }
        }
        var latest = ""

        for await event in events {
            guard turn == generation else { return }
            switch event {
            case let .text(id, visible) where id == replyID:
                latest = visible
                for sentence in segmenter.push(visible) { try await say(sentence, turn: turn) }
            case let .addendum(id, text) where id == replyID:
                try await speakTail(latest)
                try await say(SpeechSegmenter.speakable(text), turn: turn)
            case let .finished(id, stopped) where id == replyID:
                guard !stopped else { return }
                try await speakTail(latest)
                if chat.pendingApprovalCount(replyID: replyID) > 0 {
                    try await say("That is waiting for your approval on the screen.", turn: turn)
                }
                return
            case let .failed(id, reason) where id == replyID:
                throw VoiceFailure.reply(reason)
            default:
                continue
            }
        }
    }

    private func say(_ sentence: String, turn: Int) async throws {
        guard turn == generation, !sentence.isEmpty else { return }
        state = .speaking
        do {
            try await synthesizer.speak(sentence, languageCode: languageCode(), voiceIdentifier: voiceIdentifier())
        } catch is CancellationError {
            return
        } catch let failure as VoiceFailure {
            guard turn == generation else { return }
            throw failure
        } catch {
            guard turn == generation else { return }
            throw VoiceFailure.synthesis(error.localizedDescription)
        }
    }

    // MARK: Audio events and failure

    private func watchAudio() async {
        for await event in audioSession.events {
            switch event {
            case .interruptionBegan: end(reason: .audioInterrupted)
            case .mediaServicesReset: end(reason: .audioServicesReset)
            case .routeLost:
                // Headphones unplugged or a Bluetooth device lost: stop talking, and listen again on the new route.
                guard state.isActive else { continue }
                generation += 1
                synthesizer.stop()
                recognizer.stop()
                state = .listening
            case .interruptionEnded:
                // Listening does not resume by itself after a call: the owner starts again.
                continue
            }
        }
    }

    private func fail(_ failure: VoiceFailure) {
        generation += 1
        shutDown()
        state = .failed(failure)
    }

    private func shutDown() {
        session?.cancel()
        session = nil
        audioWatch?.cancel()
        audioWatch = nil
        recognizer.stop()
        synthesizer.stop()
        audioSession.deactivate()
        isMuted = false
    }
}
