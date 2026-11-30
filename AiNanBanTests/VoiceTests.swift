import XCTest
@testable import AiNanBan

// MARK: - Fakes for the hardware

@MainActor
final class FakeRecognizer: SpeechRecognizing {
    var capabilityResult: RecognitionCapability = .onDevice
    var startError: Error?
    /// When true, `finishUtterance()` delivers the last partial as the final result, as the real recognizer does.
    var deliversFinalOnFinish = true
    private(set) var isListening = false
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var finishCount = 0
    private var lastPartial = ""
    private var continuation: AsyncThrowingStream<TranscriptEvent, Error>.Continuation?

    func capability(languageCode: String) -> RecognitionCapability { capabilityResult }

    func start(languageCode: String) throws -> AsyncThrowingStream<TranscriptEvent, Error> {
        if let startError { throw startError }
        startCount += 1
        isListening = true
        lastPartial = ""
        let (stream, continuation) = AsyncThrowingStream<TranscriptEvent, Error>.makeStream()
        self.continuation = continuation
        return stream
    }

    func finishUtterance() {
        finishCount += 1
        guard deliversFinalOnFinish else { return }
        continuation?.yield(.final(lastPartial))
        continuation?.finish()
    }

    func stop() {
        stopCount += 1
        isListening = false
        continuation?.finish()
        continuation = nil
    }

    // What the owner does, from a test.
    func hear(_ text: String) {
        lastPartial = text
        continuation?.yield(.partial(text))
    }

    func deliverFinal(_ text: String) {
        continuation?.yield(.final(text))
        continuation?.finish()
    }

    func fail(_ error: Error) {
        continuation?.finish(throwing: error)
        continuation = nil
    }
}

@MainActor
final class FakeSynthesizer: SpeechSynthesizing {
    private(set) var spoken: [String] = []
    private(set) var isSpeaking = false
    private(set) var stopCount = 0
    /// When true, speech continues until the test calls `finishSpeaking()`.
    var holdsSpeech = false
    var failure: Error?
    /// Called as each piece of speech starts, to look at the rest of the world at that moment.
    var onSpeak: (@MainActor (String) -> Void)?
    private var waiting: CheckedContinuation<Void, Error>?

    func speak(_ text: String, languageCode: String, voiceIdentifier: String?) async throws {
        spoken.append(text)
        isSpeaking = true
        defer { isSpeaking = false }
        onSpeak?(text)
        if let failure { throw failure }
        if !holdsSpeech { return }
        try await withCheckedThrowingContinuation { waiting = $0 }
    }

    func finishSpeaking() {
        let pending = waiting
        waiting = nil
        pending?.resume()
    }

    func stop() {
        stopCount += 1
        let pending = waiting
        waiting = nil
        pending?.resume(throwing: CancellationError())
    }
}

@MainActor
final class FakeAuthorization: VoiceAuthorizing {
    var state: VoiceAuthorization
    var afterRequest: VoiceAuthorization
    /// When set, `request()` waits for the test to open the gate, like a permission prompt on screen.
    var gate: AsyncStream<Void>?
    private(set) var requestCount = 0

    init(_ state: VoiceAuthorization = VoiceAuthorization(microphone: .granted, speechRecognition: .granted), afterRequest: VoiceAuthorization? = nil) {
        self.state = state
        self.afterRequest = afterRequest ?? state
    }

    func current() -> VoiceAuthorization { state }

    func request() async -> VoiceAuthorization {
        requestCount += 1
        if let gate { for await _ in gate { break } }
        state = afterRequest
        return state
    }
}

@MainActor
final class FakeAudioSession: AudioSessionControlling {
    var activateError: Error?
    private(set) var activations: [Bool] = []
    private(set) var deactivateCount = 0
    let events: AsyncStream<AudioSessionEvent>
    private let continuation: AsyncStream<AudioSessionEvent>.Continuation

    init() {
        (events, continuation) = AsyncStream.makeStream()
    }

    func activate(capturing: Bool) throws {
        if let activateError { throw activateError }
        activations.append(capturing)
    }

    func deactivate() { deactivateCount += 1 }
    func send(_ event: AudioSessionEvent) { continuation.yield(event) }
}

struct FakeSystemError: LocalizedError {
    let text: String
    var errorDescription: String? { text }
}

// MARK: - Segmenter and failure descriptions

final class SpeechSegmenterTests: XCTestCase {
    func testASentenceIsSpokenOnceItsEndIsFollowedBySpace() {
        var segmenter = SpeechSegmenter()
        XCTAssertEqual(segmenter.push("Hello"), [])
        XCTAssertEqual(segmenter.push("Hello there."), [], "a full stop at the very end could still become 3.5")
        XCTAssertEqual(segmenter.push("Hello there. How"), ["Hello there."])
        XCTAssertEqual(segmenter.push("Hello there. How are you? Fine"), ["How are you?"])
    }

    func testDecimalsAndAbbreviationsMidWordAreNotSplit() {
        var segmenter = SpeechSegmenter()
        XCTAssertEqual(segmenter.push("It costs 3.5 dollars. Next"), ["It costs 3.5 dollars."])
    }

    func testFinishSpeaksWhatIsLeft() {
        var segmenter = SpeechSegmenter()
        XCTAssertEqual(segmenter.push("One. Two"), ["One."])
        XCTAssertEqual(segmenter.finish("One. Two"), ["Two"])
        var single = SpeechSegmenter()
        XCTAssertEqual(single.finish("Just this"), ["Just this"])
        XCTAssertEqual(single.finish("Just this"), [], "nothing is spoken twice")
    }

    func testNewlinesEndSentencesAndBlankPiecesAreDropped() {
        var segmenter = SpeechSegmenter()
        XCTAssertEqual(segmenter.push("First line\n\nSecond line\nThird"), ["First line", "Second line"])
    }

    func testALongRunOnIsCutSoItStillStartsSpeaking() {
        var segmenter = SpeechSegmenter()
        segmenter.longestSentence = 40
        let text = "this is a very long run on sentence without any end mark at all, and it keeps going and going"
        let pieces = segmenter.push(text)
        XCTAssertFalse(pieces.isEmpty)
        XCTAssertTrue(pieces.allSatisfy { $0.count <= 60 })
        let all = pieces + segmenter.finish(text)
        XCTAssertEqual(all.joined(separator: " "), text.replacingOccurrences(of: "  ", with: " "), "cutting loses nothing")
    }

    func testFormattingMarksAreNotReadAloud() {
        XCTAssertEqual(SpeechSegmenter.speakable("**Bold** and `code` # Title"), "Bold and code Title")
        XCTAssertEqual(SpeechSegmenter.speakable("  a   b \n c "), "a b c")
    }

    func testAShorterReplacementTextStartsOver() {
        var segmenter = SpeechSegmenter()
        _ = segmenter.push("A long first answer. And more")
        XCTAssertEqual(segmenter.push("New. Text"), ["New."])
    }
}

final class VoiceFailureTests: XCTestCase {
    func testEveryFailureNamesItsStageAndTheRealReason() {
        XCTAssertTrue(VoiceFailure.permission(.microphone, .denied).errorDescription?.contains("microphone") == true)
        XCTAssertTrue(VoiceFailure.permission(.speechRecognition, .restricted).errorDescription?.contains("restriction") == true)
        XCTAssertTrue(VoiceFailure.audioSession("category failed").errorDescription?.contains("category failed") == true)
        XCTAssertTrue(VoiceFailure.recognition("kAFAssistantErrorDomain 1101: boom").errorDescription?.contains("kAFAssistantErrorDomain 1101") == true)
        XCTAssertTrue(VoiceFailure.synthesis("voice service").errorDescription?.contains("voice service") == true)
        XCTAssertTrue(VoiceFailure.reply("not installed").errorDescription?.contains("not installed") == true)
        let onDevice = VoiceFailure.onDeviceRecognitionUnavailable(language: "Tamil", detail: "no model.").errorDescription ?? ""
        XCTAssertTrue(onDevice.contains("Tamil") && onDevice.contains("no model.") && onDevice.contains("never sent to a server"), onDevice)
    }

    func testOnlyADeniedPermissionIsFixedInSettings() {
        XCTAssertTrue(VoiceFailure.permission(.microphone, .denied).isFixedInSettings)
        XCTAssertFalse(VoiceFailure.permission(.microphone, .restricted).isFixedInSettings)
        XCTAssertFalse(VoiceFailure.recognition("x").isFixedInSettings)
    }

    func testAuthorizationReportsTheFirstMissingPermissionInAskingOrder() {
        XCTAssertNil(VoiceAuthorization(microphone: .granted, speechRecognition: .granted).firstMissing)
        XCTAssertEqual(VoiceAuthorization(microphone: .denied, speechRecognition: .denied).firstMissing?.kind, .microphone)
        XCTAssertEqual(VoiceAuthorization(microphone: .granted, speechRecognition: .notDetermined).firstMissing?.kind, .speechRecognition)
    }
}

// MARK: - The conversation

@MainActor
final class VoiceConversationTests: MessagingTestCase {
    private var recognizer: FakeRecognizer!
    private var synthesizer: FakeSynthesizer!
    private var authorization: FakeAuthorization!
    private var audio: FakeAudioSession!
    private var chat: ChatStore!
    private var voice: VoiceConversation!

    override func setUp() async throws {
        try await super.setUp()
        recognizer = FakeRecognizer()
        synthesizer = FakeSynthesizer()
        authorization = FakeAuthorization()
        audio = FakeAudioSession()
        chat = makeChat()
        voice = makeVoice(chat: chat)
    }

    override func tearDown() async throws {
        voice.end()
        voice.stopReadingAloud()
        try await super.tearDown()
    }

    private func makeVoice(chat: ChatStore) -> VoiceConversation {
        VoiceConversation(
            chat: chat, recognizer: recognizer, synthesizer: synthesizer, authorization: authorization, audioSession: audio,
            languageCode: { "en-US" }, voiceIdentifier: { nil }, silenceWindow: .milliseconds(40), echoGuard: .zero
        )
    }

    private func startListening() async {
        voice.begin()
        await eventually { recognizer.isListening }
    }

    /// The owner says something and stops talking.
    private func say(_ words: String) async {
        recognizer.hear(words)
        await eventually { recognizer.finishCount > 0 || !recognizer.isListening }
    }

    // MARK: Starting

    func testADeniedMicrophoneStopsTheSessionWithTheRealReason() async {
        authorization.state = VoiceAuthorization(microphone: .denied, speechRecognition: .granted)
        voice.begin()
        await eventually { if case .failed = voice.state { true } else { false } }

        XCTAssertEqual(voice.state, .failed(.permission(.microphone, .denied)))
        XCTAssertEqual(recognizer.startCount, 0, "nothing listens without permission")
        XCTAssertTrue(audio.activations.isEmpty)
        XCTAssertTrue(voice.showsPanel, "the owner is shown why, with text as the way forward")
        XCTAssertEqual(authorization.requestCount, 0, "a denied permission is not asked again; Settings is the way")
    }

    func testARestrictedSpeechPermissionIsNamedAsARestriction() async {
        authorization.state = VoiceAuthorization(microphone: .granted, speechRecognition: .restricted)
        voice.begin()
        await eventually { if case .failed = voice.state { true } else { false } }
        XCTAssertEqual(voice.state, .failed(.permission(.speechRecognition, .restricted)))
        XCTAssertTrue(voice.statusText.contains("restriction"))
    }

    func testPermissionsAreRequestedWhenNotYetDecided() async {
        authorization = FakeAuthorization(
            VoiceAuthorization(microphone: .notDetermined, speechRecognition: .notDetermined),
            afterRequest: VoiceAuthorization(microphone: .granted, speechRecognition: .granted)
        )
        voice = makeVoice(chat: chat)
        await startListening()
        XCTAssertEqual(authorization.requestCount, 1)
        XCTAssertEqual(voice.state, .listening)
    }

    func testRefusingThePermissionPromptEndsInAFailureNotAListeningSession() async {
        authorization = FakeAuthorization(
            VoiceAuthorization(microphone: .notDetermined, speechRecognition: .notDetermined),
            afterRequest: VoiceAuthorization(microphone: .denied, speechRecognition: .notDetermined)
        )
        voice = makeVoice(chat: chat)
        voice.begin()
        await eventually { if case .failed = voice.state { true } else { false } }
        XCTAssertEqual(voice.state, .failed(.permission(.microphone, .denied)))
        XCTAssertEqual(recognizer.startCount, 0)
    }

    func testEndingWhileThePermissionPromptIsUpNeverOpensTheMicrophone() async {
        let (gate, open) = AsyncStream<Void>.makeStream()
        authorization = FakeAuthorization(
            VoiceAuthorization(microphone: .notDetermined, speechRecognition: .notDetermined),
            afterRequest: VoiceAuthorization(microphone: .granted, speechRecognition: .granted)
        )
        authorization.gate = gate
        voice = makeVoice(chat: chat)
        voice.begin()
        await eventually { authorization.requestCount == 1 }

        voice.end()
        open.yield()
        try? await Task.sleep(for: .milliseconds(150))

        XCTAssertEqual(recognizer.startCount, 0)
        XCTAssertTrue(audio.activations.isEmpty, "the audio session is not taken after the owner has left")
        XCTAssertEqual(voice.state, .ended(.owner))
    }

    func testLanguagesThatCannotBeRecognisedOnTheDeviceNeverFallBackToAServer() async {
        recognizer.capabilityResult = .serverOnly
        voice.begin()
        await eventually { if case .failed = voice.state { true } else { false } }
        guard case let .failed(.onDeviceRecognitionUnavailable(language, detail)) = voice.state else { return XCTFail("\(voice.state)") }
        XCTAssertEqual(language, "English")
        XCTAssertTrue(detail.contains("servers"))
        XCTAssertEqual(recognizer.startCount, 0, "audio is never captured for a server to recognise")
        XCTAssertTrue(voice.statusText.contains("never sent to a server"))
    }

    func testAnUnavailableRecognizerReportsTheSystemsReason() async {
        recognizer.capabilityResult = .unavailable("the recognizer for en-US is not available right now.")
        voice.begin()
        await eventually { if case .failed = voice.state { true } else { false } }
        XCTAssertTrue(voice.statusText.contains("not available right now"), voice.statusText)
    }

    func testAnAudioSessionFailureIsReportedAsAnAudioFailure() async {
        audio.activateError = FakeSystemError(text: "AVAudioSession error 560557684")
        voice.begin()
        await eventually { if case .failed = voice.state { true } else { false } }
        XCTAssertEqual(voice.state, .failed(.audioSession("AVAudioSession error 560557684")))
        XCTAssertEqual(recognizer.startCount, 0)
    }

    func testARecognizerThatCannotStartKeepsItsOwnFailure() async {
        recognizer.startError = VoiceFailure.audioSession("AVAudioEngine did not start: -10868")
        voice.begin()
        await eventually { if case .failed = voice.state { true } else { false } }
        XCTAssertEqual(voice.state, .failed(.audioSession("AVAudioEngine did not start: -10868")), "the stage and code are not rewritten")
        XCTAssertGreaterThan(audio.deactivateCount, 0, "the audio session is released after a failure")
    }

    func testARecognitionErrorMidwayIsReportedWithItsReason() async {
        await startListening()
        recognizer.fail(VoiceFailure.recognition("kAFAssistantErrorDomain 1101: connection invalidated"))
        await eventually { if case .failed = voice.state { true } else { false } }
        XCTAssertEqual(voice.state, .failed(.recognition("kAFAssistantErrorDomain 1101: connection invalidated")))
        XCTAssertFalse(recognizer.isListening)
    }

    // MARK: A turn

    func testASpokenTurnReachesTheChatAndTheAnswerIsSpoken() async {
        await startListening()
        await say("What can you do")
        await eventually { chat.messages.count == 2 && !chat.isReplying }
        await eventually { synthesizer.spoken == ["Hello there."] }

        XCTAssertEqual(chat.messages.first?.text, "What can you do", "spoken words appear in the same conversation")
        XCTAssertEqual(chat.messages.last?.text, "Hello there.")
        await eventually { recognizer.startCount == 2 && recognizer.isListening }
        XCTAssertEqual(voice.state, .listening, "after speaking, listening resumes")
    }

    func testWordsStillBeingHeardAreShownButNeverSent() async {
        recognizer.deliversFinalOnFinish = false
        let generationsBefore = await engine.generations // the model's own readiness check counts as one
        await startListening()
        recognizer.hear("Cancel all my")
        await eventually { voice.partialTranscript == "Cancel all my" }
        recognizer.hear("Cancel all my meetings")
        await eventually { voice.partialTranscript == "Cancel all my meetings" }
        try? await Task.sleep(for: .milliseconds(150))

        XCTAssertTrue(chat.messages.isEmpty, "a partial transcript is never sent")
        let generationsAfter = await engine.generations
        XCTAssertEqual(generationsAfter, generationsBefore, "the model was never asked anything")
        XCTAssertEqual(voice.statusText, "Hearing you")
    }

    func testAFinalResultWithNoWordsIsNotSent() async {
        await startListening()
        recognizer.deliverFinal("   ")
        await eventually { recognizer.startCount == 2 }
        XCTAssertTrue(chat.messages.isEmpty)
        XCTAssertEqual(voice.state, .listening)
    }

    func testTheMicrophoneIsClosedWhileTheAssistantSpeaks() async {
        var listeningWhileSpeaking: [Bool] = []
        synthesizer.onSpeak = { [recognizer] _ in listeningWhileSpeaking.append(recognizer!.isListening) }
        synthesizer.holdsSpeech = true
        await startListening()
        await say("Hello")
        await eventually { voice.state == .speaking }

        XCTAssertFalse(recognizer.isListening, "the assistant's own voice cannot be heard")
        XCTAssertEqual(recognizer.startCount, 1, "no new recognition starts until the speech is over")
        synthesizer.finishSpeaking()
        await eventually { recognizer.startCount == 2 }
        XCTAssertEqual(listeningWhileSpeaking, [false])
    }

    func testTheAnswerStartsBeingSpokenBeforeItIsFinished() async {
        await engine.configure(chunks: ["First sentence. ", "Second sentence. ", "Third."], delay: .milliseconds(100))
        synthesizer.holdsSpeech = true
        await startListening()
        await say("Tell me")
        await eventually { !synthesizer.spoken.isEmpty }

        XCTAssertEqual(synthesizer.spoken.first, "First sentence.")
        XCTAssertTrue(chat.isReplying, "the answer is still being written while the first sentence is spoken")
        synthesizer.finishSpeaking()
        await eventually { synthesizer.spoken.count == 2 }
        synthesizer.finishSpeaking()
        await eventually { synthesizer.spoken.count == 3 }
        synthesizer.finishSpeaking()
        XCTAssertEqual(synthesizer.spoken, ["First sentence.", "Second sentence.", "Third."])
    }

    func testInterruptingStopsTheSpeechAndTheAnswerAndListensAgain() async {
        await engine.configure(chunks: ["First sentence. ", "Second sentence. ", "Third."], delay: .milliseconds(100))
        synthesizer.holdsSpeech = true
        await startListening()
        await say("Tell me")
        await eventually { voice.state == .speaking }

        voice.interrupt()
        await eventually { !chat.isReplying }
        await eventually { recognizer.startCount == 2 && recognizer.isListening }

        XCTAssertGreaterThan(synthesizer.stopCount, 0)
        XCTAssertEqual(synthesizer.spoken, ["First sentence."], "sentences of the interrupted answer are not spoken afterwards")
        XCTAssertEqual(voice.state, .listening)
        XCTAssertEqual(chat.messages.last?.wasStopped, true)
    }

    func testAnAnswerThatFailsEndsTheSessionWithTheReason() async {
        let blocked = IntelligenceStore(
            engine: engine, runtime: .testingMLX, storage: ModelStorage(root: directory.appending(path: "EmptyVoice", directoryHint: .isDirectory)),
            network: NetworkMonitor(startsMonitoring: false),
            recordDirectory: directory.appending(path: "DeviceVoice", directoryHint: .isDirectory),
            catalog: [Fixture.model()],
            capability: { DeviceCapability(memoryBytes: 8_000_000_000, freeStorageBytes: 50_000_000_000) }
        )
        chat = ChatStore(intelligence: blocked, assistant: AssistantStore(), profile: ProfileStore(), memory: memory)
        voice = makeVoice(chat: chat)
        await startListening()
        await say("Hello")
        await eventually { if case .failed = voice.state { true } else { false } }

        guard case let .failed(.reply(reason)) = voice.state else { return XCTFail("\(voice.state)") }
        XCTAssertTrue(reason.contains("isn't installed"), reason)
        XCTAssertFalse(recognizer.isListening)
        XCTAssertTrue(synthesizer.spoken.isEmpty, "an error is shown, not read out as if it were an answer")
    }

    func testASpeechFailureIsReportedAsASynthesisFailure() async {
        synthesizer.failure = VoiceFailure.synthesis("the system's voice service did not answer within 3 seconds")
        await startListening()
        await say("Hello")
        await eventually { if case .failed = voice.state { true } else { false } }
        XCTAssertEqual(voice.state, .failed(.synthesis("the system's voice service did not answer within 3 seconds")))
    }

    // MARK: Mute, end, leaving

    func testMutingClosesTheMicrophoneAndUnmutingReopensIt() async {
        recognizer.deliversFinalOnFinish = false
        await startListening()
        recognizer.hear("Hel")
        await eventually { voice.isHearing }

        voice.setMuted(true)
        await eventually { !recognizer.isListening }
        XCTAssertEqual(voice.statusText, "Muted")
        XCTAssertTrue(chat.messages.isEmpty, "nothing heard before muting is sent")
        let starts = recognizer.startCount
        try? await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(recognizer.startCount, starts, "muted means the microphone stays closed")

        voice.setMuted(false)
        await eventually { recognizer.isListening }
        XCTAssertEqual(voice.statusText, "Listening")
    }

    func testEndingClosesEverythingAndNothingRestarts() async {
        await startListening()
        voice.end()

        XCTAssertFalse(recognizer.isListening)
        XCTAssertGreaterThan(synthesizer.stopCount, 0)
        XCTAssertGreaterThan(audio.deactivateCount, 0)
        XCTAssertEqual(voice.state, .ended(.owner))
        XCTAssertFalse(voice.showsPanel, "the composer is back")
        let starts = recognizer.startCount
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(recognizer.startCount, starts, "no listening outside an open session")
    }

    func testEndingWhileTheAssistantIsSpeakingSilencesItAtOnce() async {
        synthesizer.holdsSpeech = true
        await startListening()
        await say("Hello")
        await eventually { voice.state == .speaking }
        voice.end()
        XCTAssertGreaterThan(synthesizer.stopCount, 0)
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(recognizer.startCount, 1)
        XCTAssertFalse(synthesizer.isSpeaking)
    }

    func testLeavingTheAppEndsTheSessionAndSaysWhy() async {
        await startListening()
        voice.end(reason: .leftApp)
        XCTAssertFalse(recognizer.isListening)
        XCTAssertEqual(voice.state, .ended(.leftApp))
        XCTAssertTrue(voice.showsPanel, "the owner sees that it ended, and can start again")
        XCTAssertEqual(voice.statusText, "Ended when you left the app")
        voice.dismiss()
        XCTAssertEqual(voice.state, .idle)
        XCTAssertFalse(voice.showsPanel)
    }

    func testACallOrSiriTakingTheAudioEndsTheSessionAndItDoesNotResumeByItself() async {
        await startListening()
        audio.send(.interruptionBegan)
        await eventually { voice.state == .ended(.audioInterrupted) }
        XCTAssertFalse(recognizer.isListening)

        audio.send(.interruptionEnded)
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(voice.state, .ended(.audioInterrupted), "the microphone does not reopen after a call")
        XCTAssertEqual(recognizer.startCount, 1)
    }

    func testTheAudioSystemRestartingEndsTheSession() async {
        await startListening()
        audio.send(.mediaServicesReset)
        await eventually { voice.state == .ended(.audioServicesReset) }
        XCTAssertFalse(recognizer.isListening)
    }

    func testLosingTheHeadphonesWhileSpeakingStopsTheSpeechAndListensOnTheNewRoute() async {
        await engine.configure(chunks: ["First sentence. ", "Second sentence."], delay: .milliseconds(30))
        synthesizer.holdsSpeech = true
        await startListening()
        await say("Hello")
        await eventually { voice.state == .speaking }

        audio.send(.routeLost)
        await eventually { recognizer.startCount == 2 && recognizer.isListening }
        XCTAssertGreaterThan(synthesizer.stopCount, 0)
        XCTAssertEqual(voice.state, .listening)
        XCTAssertEqual(synthesizer.spoken, ["First sentence."])
    }

    // MARK: Reading a message aloud

    func testReadingAMessageAloudUsesPlaybackOnlyAndNeverTheMicrophone() async {
        synthesizer.holdsSpeech = true
        voice.readAloud("Hello **there**")
        await eventually { voice.isReadingAloud && synthesizer.isSpeaking }

        XCTAssertEqual(synthesizer.spoken, ["Hello there"])
        XCTAssertEqual(audio.activations, [false], "playback only: no microphone")
        XCTAssertEqual(recognizer.startCount, 0)

        synthesizer.finishSpeaking()
        await eventually { !voice.isReadingAloud }
        XCTAssertGreaterThan(audio.deactivateCount, 0)
    }

    func testStartingAVoiceSessionStopsAMessageBeingReadAloud() async {
        synthesizer.holdsSpeech = true
        voice.readAloud("A long message")
        await eventually { synthesizer.isSpeaking }
        voice.begin()
        XCTAssertFalse(voice.isReadingAloud)
        await eventually { recognizer.isListening }
        XCTAssertGreaterThan(synthesizer.stopCount, 0)
    }

    func testReadingAloudIsIgnoredDuringASession() async {
        await startListening()
        voice.readAloud("Something")
        XCTAssertFalse(voice.isReadingAloud)
        XCTAssertTrue(synthesizer.spoken.isEmpty)
    }

    func testStoppingReadingAloudSilencesIt() async {
        synthesizer.holdsSpeech = true
        voice.readAloud("A long message")
        await eventually { synthesizer.isSpeaking }
        voice.stopReadingAloud()
        XCTAssertFalse(voice.isReadingAloud)
        XCTAssertGreaterThan(synthesizer.stopCount, 0)
    }
}

#if targetEnvironment(simulator)
@MainActor
final class VoiceActionTests: MessagingTestCase {
    func testSomethingSaidAloudIsProposedAsTheOwnersWordsAndWaitsForATap() async throws {
        let harness = try ActionHarness()
        let toolCall = #"<tool_call>{"tool":"create_reminder","arguments":\#(ActionHarness.reminderArguments)}</tool_call>"#
        await engine.configure(chunks: ["I can add that. ", String(toolCall.prefix(11)), String(toolCall.dropFirst(11))])
        let chat = makeChat(actions: harness.center)
        let recognizer = FakeRecognizer()
        let synthesizer = FakeSynthesizer()
        let voice = VoiceConversation(
            chat: chat, recognizer: recognizer, synthesizer: synthesizer, authorization: FakeAuthorization(), audioSession: FakeAudioSession(),
            languageCode: { "en-US" }, voiceIdentifier: { nil }, silenceWindow: .milliseconds(40), echoGuard: .zero
        )
        defer { voice.end() }
        voice.begin()
        await eventually { recognizer.isListening }
        recognizer.hear("Remind me to call the bank")
        await eventually { synthesizer.spoken.count == 2 }

        XCTAssertEqual(synthesizer.spoken, ["I can add that.", "That is waiting for your approval on the screen."])
        let record = try XCTUnwrap(harness.center.records.first)
        XCTAssertEqual(record.origin, .ownerVoiceFinal)
        XCTAssertEqual(record.state, .awaitingApproval, "speaking never approves anything")
        XCTAssertEqual(harness.reminders.createCount, 0)
    }
}
#endif
