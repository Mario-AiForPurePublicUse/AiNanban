import XCTest
@testable import AiNanBan

@MainActor
final class ChatStoreTests: XCTestCase {
    private var directory: URL!
    private var engine: FakeEngine!
    private var intelligence: IntelligenceStore!
    private var memory: MemoryStore!
    private var chat: ChatStore!

    override func setUp() async throws {
        directory = try Fixture.temporaryDirectory()
        let storage = ModelStorage(root: directory.appending(path: "Models", directoryHint: .isDirectory))
        engine = FakeEngine()
        StubProtocol.reset(StubProtocol.honestServer)
        var downloader = ModelDownloader(storage: storage)
        downloader.makeConfiguration = { _ in StubProtocol.configuration() }
        intelligence = IntelligenceStore(
            engine: engine, runtime: .testingMLX, storage: storage, downloader: downloader,
            network: NetworkMonitor(startsMonitoring: false),
            recordDirectory: directory.appending(path: "Device", directoryHint: .isDirectory),
            catalog: [Fixture.model()],
            capability: { DeviceCapability(memoryBytes: 8_000_000_000, freeStorageBytes: 50_000_000_000) }
        )
        intelligence.confirmInstall()
        await eventually { intelligence.isReady }
        await engine.configure(chunks: ["Hello ", "there."])

        memory = MemoryStore(directory: directory.appending(path: "Customer", directoryHint: .isDirectory))
        chat = ChatStore(intelligence: intelligence, assistant: AssistantStore(), profile: ProfileStore(), memory: memory)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testStreamsAnAnswerIntoTheConversation() async {
        chat.send("  Hi  ")
        await eventually { !chat.isReplying }

        XCTAssertEqual(chat.messages.map(\.role), [.user, .assistant])
        XCTAssertEqual(chat.messages[0].text, "Hi", "input is trimmed")
        XCTAssertEqual(chat.messages[1].text, "Hello there.")
        XCTAssertFalse(chat.messages[1].isStreaming)
        XCTAssertFalse(chat.messages[1].wasStopped)
        XCTAssertNotNil(chat.lastMetrics)
    }

    func testIgnoresEmptyInputAndASecondSendWhileReplying() async {
        chat.send("   ")
        XCTAssertTrue(chat.messages.isEmpty)

        await engine.configure(delay: .milliseconds(50))
        chat.send("first")
        chat.send("second")
        XCTAssertEqual(chat.messages.filter { $0.role == .user }.count, 1)
        await eventually { !chat.isReplying }
    }

    func testStoppingKeepsTheWrittenTextAndStopsTheEngine() async {
        await engine.configure(chunks: (1...50).map { "word\($0) " }, delay: .milliseconds(20))
        chat.send("Tell me a story")
        await eventually { (chat.messages.last?.text.count ?? 0) > 0 }

        chat.stop()
        await eventually { !chat.isReplying }

        let reply = chat.messages[1]
        XCTAssertTrue(reply.wasStopped)
        XCTAssertFalse(reply.isStreaming)
        XCTAssertFalse(reply.text.isEmpty)
        XCTAssertLessThan(reply.text.split(separator: " ").count, 50, "generation was cut short")

        // The engine stops producing: the text no longer grows once the stop has settled.
        let settled = chat.messages[1].text
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(chat.messages[1].text, settled)
    }

    func testAnswersAgainRightAfterBeingStoppedAndKeepsTheContext() async {
        await engine.configure(chunks: (1...50).map { "word\($0) " }, delay: .milliseconds(20))
        chat.send("First question")
        await eventually { (chat.messages.last?.text.count ?? 0) > 0 }
        chat.stop()
        await eventually { !chat.isReplying }

        await engine.configure(chunks: ["Second ", "answer."], delay: .zero)
        chat.send("Second question")
        await eventually { !chat.isReplying }

        XCTAssertEqual(chat.messages.last?.text, "Second answer.")
        let sent = await engine.lastMessages
        XCTAssertEqual(sent.first?.role, .system)
        let turns = sent.dropFirst()
        XCTAssertEqual(turns.map(\.role), [.user, .assistant, .user], "the stopped answer stays in the history")
        XCTAssertTrue(turns.first?.content.contains("First question") == true)
    }

    func testRetrievesOnlyRelevantMemoryIntoThePrompt() async {
        memory.add(MemoryEntry(category: .relationship, title: "Priya", detail: "Sister. Lives in Chennai."))
        memory.add(MemoryEntry(category: .occupation, detail: "Cardiologist."))
        defer { memory.deleteEverything() }

        chat.send("When should I call Priya?")
        await eventually { !chat.isReplying }

        let system = await engine.lastMessages.first?.content ?? ""
        XCTAssertTrue(system.contains("Priya"), system)
        XCTAssertFalse(system.contains("Cardiologist"), "unrelated memory is not sent to the model")
    }

    func testShowsTheRealReasonWhenTheModelIsNotReady() async {
        await intelligence.engine.unload()
        let blocked = IntelligenceStore(
            engine: engine, runtime: .testingMLX, storage: ModelStorage(root: directory.appending(path: "Empty", directoryHint: .isDirectory)),
            network: NetworkMonitor(startsMonitoring: false),
            recordDirectory: directory.appending(path: "Device2", directoryHint: .isDirectory),
            catalog: [Fixture.model()],
            capability: { DeviceCapability(memoryBytes: 8_000_000_000, freeStorageBytes: 50_000_000_000) }
        )
        let unready = ChatStore(intelligence: blocked, assistant: AssistantStore(), profile: ProfileStore(), memory: memory)
        unready.send("Hello")
        await eventually { !unready.isReplying }

        XCTAssertEqual(unready.messages.map(\.role), [.user, .error])
        XCTAssertTrue(unready.messages[1].text.contains("isn't installed"), unready.messages[1].text)
    }

    func testClearingDropsTheConversationAndStopsTheAnswer() async {
        await engine.configure(chunks: (1...50).map { "word\($0) " }, delay: .milliseconds(20))
        chat.send("Hello")
        await eventually { (chat.messages.last?.text.count ?? 0) > 0 }

        chat.clear()
        XCTAssertTrue(chat.messages.isEmpty)
        XCTAssertFalse(chat.isReplying)
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(chat.messages.isEmpty, "a late chunk must not bring the old conversation back")
    }
}
