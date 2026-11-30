import XCTest
@testable import AiNanBan

// MARK: - Tool-call filter and message mapping

final class ToolCallFilterTests: XCTestCase {
    private let call = #"<tool_call>{"tool":"create_reminder","arguments":{"title":"x"}}</tool_call>"#

    func testRemovesACompleteCallAndKeepsTheWords() {
        XCTAssertEqual(ToolCallFilter.visible("I can add that. \(call)"), "I can add that.")
        XCTAssertEqual(ToolCallFilter.visible("Before \(call) after"), "Before  after")
    }

    func testHidesACallThatIsStillArriving() {
        XCTAssertEqual(ToolCallFilter.visible(#"Sure. <tool_call>{"tool":"create_rem"#), "Sure.")
        XCTAssertEqual(ToolCallFilter.visible("Sure. <tool_ca"), "Sure.")
        XCTAssertEqual(ToolCallFilter.visible("Sure. <"), "Sure.")
    }

    func testRemovesEveryCall() {
        XCTAssertEqual(ToolCallFilter.visible("A \(call) B \(call)"), "A  B")
        XCTAssertEqual(ToolCallFilter.visible(call), "", "a reply that is only a call has no words")
    }

    func testLeavesOrdinaryTextAlone() {
        XCTAssertEqual(ToolCallFilter.visible("x < y and y > z"), "x < y and y > z")
        XCTAssertEqual(ToolCallFilter.visible("  Hello  "), "Hello")
        XCTAssertEqual(ToolCallFilter.visible(""), "")
    }
}

final class FloatingSurfaceStyleTests: XCTestCase {
    func testReduceTransparencyAlwaysGivesASolidSurface() {
        XCTAssertEqual(FloatingSurfaceStyle.resolve(reduceTransparency: true, glassAvailable: true), .solid)
        XCTAssertEqual(FloatingSurfaceStyle.resolve(reduceTransparency: true, glassAvailable: false), .solid)
    }

    func testGlassWhereTheSystemHasItAndAMaterialElsewhere() {
        XCTAssertEqual(FloatingSurfaceStyle.resolve(reduceTransparency: false, glassAvailable: true), .glass)
        XCTAssertEqual(FloatingSurfaceStyle.resolve(reduceTransparency: false, glassAvailable: false), .material)
    }
}

@MainActor
final class MessageMappingTests: XCTestCase {
    func testAMessageSurvivesBeingSavedAndLoaded() {
        let action = UUID()
        let message = ChatMessage(role: .assistant, text: "Done.", wasStopped: true, source: .demonstration, actionIDs: [action])
        let restored = ChatMessage(message.stored)
        XCTAssertEqual(restored, message)
        XCTAssertFalse(restored.isStreaming, "a saved message is never mid-stream")
    }

    func testUnknownRolesAndSourcesFromAnotherVersionDegradeSafely() {
        let stored = StoredMessage(id: UUID(), role: "something-new", text: "Hi", createdAt: .now, source: "future")
        let message = ChatMessage(stored)
        XCTAssertEqual(message.role, .notice, "an unknown role is shown as a quiet notice, never as the assistant speaking")
        XCTAssertEqual(message.source, .owner)
    }

    func testConversationTitleIsTheFirstThingTheOwnerSaid() {
        func message(_ role: String, _ text: String) -> StoredMessage { StoredMessage(id: UUID(), role: role, text: text, createdAt: .now, source: "owner") }
        let long = String(repeating: "word ", count: 30)
        XCTAssertEqual(Conversation(id: UUID(), createdAt: .now, updatedAt: .now, messages: [message("assistant", "Hello"), message("user", "  Book a table  ")]).title, "Book a table")
        XCTAssertEqual(Conversation(id: UUID(), createdAt: .now, updatedAt: .now, messages: [message("user", long)]).title.count, 48)
        XCTAssertEqual(Conversation(id: UUID(), createdAt: .now, updatedAt: .now, messages: []).title, "New conversation")
    }

    func testOlderSettingsFilesGetTheDefaultRetention() throws {
        let legacy = try JSONDecoder().decode(SettingsPreferences.self, from: Data(#"{"autoLock":"fiveMinutes"}"#.utf8))
        XCTAssertEqual(legacy.conversationRetention, .keep)
        let chosen = try JSONDecoder().decode(SettingsPreferences.self, from: Data(#"{"conversationRetention":"sevenDays"}"#.utf8))
        XCTAssertEqual(chosen.conversationRetention, .sevenDays)
    }
}

// MARK: - ConversationStore

@MainActor
final class ConversationStoreTests: XCTestCase {
    private var directory: URL!
    private var retention: ConversationRetention = .keep

    override func setUpWithError() throws {
        directory = try Fixture.temporaryDirectory()
        retention = .keep
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeStore() -> ConversationStore {
        ConversationStore(directory: directory, retention: { [unowned self] in retention })
    }

    private func messages(_ count: Int, from start: Int = 0) -> [StoredMessage] {
        (start..<(start + count)).map { StoredMessage(id: UUID(), role: $0.isMultiple(of: 2) ? "user" : "assistant", text: "message \($0)", createdAt: .now, source: "owner") }
    }

    func testAConversationSurvivesRelaunch() {
        let store = makeStore()
        let id = UUID()
        let saved = messages(4)
        store.upsert(id: id, messages: saved)
        store.flush()

        let relaunched = makeStore()
        XCTAssertEqual(relaunched.conversation(id)?.messages, saved)
        XCTAssertEqual(relaunched.latest()?.id, id)
    }

    func testUpsertUpdatesTheSameConversationInsteadOfAddingAnother() {
        let store = makeStore()
        let id = UUID()
        store.upsert(id: id, messages: messages(2))
        store.upsert(id: id, messages: messages(5))
        XCTAssertEqual(store.conversations.count, 1)
        XCTAssertEqual(store.conversation(id)?.messages.count, 5)
    }

    func testLatestIsTheMostRecentlyUpdated() {
        let store = makeStore()
        let older = UUID(), newer = UUID()
        store.upsert(id: older, messages: messages(2), now: Date(timeIntervalSince1970: 1_000))
        store.upsert(id: newer, messages: messages(2), now: Date(timeIntervalSince1970: 2_000))
        XCTAssertEqual(store.latest()?.id, newer)
        store.upsert(id: older, messages: messages(3), now: Date(timeIntervalSince1970: 3_000))
        XCTAssertEqual(store.latest()?.id, older)
    }

    func testNothingIsSavedWhenTheOwnerChoseNotToSave() {
        retention = .doNotSave
        let store = makeStore()
        store.upsert(id: UUID(), messages: messages(3))
        XCTAssertTrue(store.conversations.isEmpty)
        XCTAssertNil(store.latest())

        // Switching to "don't save" also clears what was kept before.
        retention = .keep
        store.upsert(id: UUID(), messages: messages(3))
        XCTAssertEqual(store.conversations.count, 1)
        retention = .doNotSave
        store.prune()
        XCTAssertTrue(store.conversations.isEmpty)
    }

    func testAnEmptyConversationIsNotSaved() {
        let store = makeStore()
        store.upsert(id: UUID(), messages: [])
        XCTAssertTrue(store.conversations.isEmpty)
    }

    func testPruneRemovesOnlyConversationsOlderThanTheRetentionPeriod() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let store = makeStore()
        let old = UUID(), recent = UUID()
        store.upsert(id: old, messages: messages(2), now: now.addingTimeInterval(-8 * 86_400))
        store.upsert(id: recent, messages: messages(2), now: now.addingTimeInterval(-2 * 86_400))

        retention = .thirtyDays
        store.prune(now: now)
        XCTAssertEqual(store.conversations.count, 2, "eight days is inside thirty")

        retention = .sevenDays
        store.prune(now: now)
        XCTAssertEqual(store.conversations.map(\.id), [recent])

        retention = .keep
        store.prune(now: now.addingTimeInterval(400 * 86_400))
        XCTAssertEqual(store.conversations.count, 1, "keep means keep")
    }

    func testALongConversationKeepsOnlyTheNewestMessages() {
        let store = makeStore()
        let id = UUID()
        let all = messages(ConversationStore.maxMessagesPerConversation + 25)
        store.upsert(id: id, messages: all)
        let kept = store.conversation(id)?.messages ?? []
        XCTAssertEqual(kept.count, ConversationStore.maxMessagesPerConversation)
        XCTAssertEqual(kept.first?.text, "message 25")
        XCTAssertEqual(kept.last?.text, all.last?.text)
    }

    func testSavingALongConversationRepeatedlyDoesNotBlockTheMainThread() {
        let store = makeStore()
        let id = UUID()
        let long = messages(ConversationStore.maxMessagesPerConversation)
        let started = ContinuousClock.now
        for _ in 0..<50 { store.upsert(id: id, messages: long) }
        let elapsed = started.duration(to: .now)
        store.flush()
        XCTAssertLessThan(elapsed, .seconds(2), "writes happen on a background queue")
        XCTAssertEqual(makeStore().conversation(id)?.messages.count, long.count)
    }

    func testDeleteAndDeleteAll() {
        let store = makeStore()
        let a = UUID(), b = UUID()
        store.upsert(id: a, messages: messages(2))
        store.upsert(id: b, messages: messages(2))
        store.delete(a)
        XCTAssertEqual(store.conversations.map(\.id), [b])
        store.deleteAll()
        XCTAssertTrue(store.conversations.isEmpty)
        store.flush()
        XCTAssertTrue(makeStore().conversations.isEmpty, "deletion is saved")
    }

    func testAnotherAccountNeverSeesTheConversationsAndTheyAreKept() throws {
        let store = makeStore()
        XCTAssertEqual(try store.adopt(accountKey: "acct-A"), .claimed)
        store.upsert(id: UUID(), messages: messages(2))
        store.flush()

        let reopened = makeStore()
        guard case .quarantined = try reopened.adopt(accountKey: "acct-B") else { return XCTFail("a different account must not adopt the file") }
        XCTAssertTrue(reopened.conversations.isEmpty)
        let aside = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.contains("other-account") }
        XCTAssertEqual(aside.count, 1, "the first account's conversations are set aside, not deleted")
    }

    func testAnUnreadableFileIsReportedAndSetAside() throws {
        try Data("not json".utf8).write(to: directory.appending(path: "conversations.json"))
        let store = makeStore()
        XCTAssertTrue(store.conversations.isEmpty)
        XCTAssertNotNil(store.loadError, "the owner is told, rather than silently losing history")
    }
}

// MARK: - ChatStore: persistence and conversation management

@MainActor
class MessagingTestCase: XCTestCase {
    var directory: URL!
    var engine: FakeEngine!
    var intelligence: IntelligenceStore!
    var memory: MemoryStore!
    var conversations: ConversationStore!
    var retention: ConversationRetention = .keep

    override func setUp() async throws {
        directory = try Fixture.temporaryDirectory()
        retention = .keep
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
        conversations = makeConversations()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func makeConversations() -> ConversationStore {
        ConversationStore(directory: directory.appending(path: "Conversations", directoryHint: .isDirectory), retention: { [unowned self] in retention })
    }

    func makeChat(actions: ActionCenter? = nil, conversations: ConversationStore? = nil) -> ChatStore {
        ChatStore(
            intelligence: intelligence, assistant: AssistantStore(), profile: ProfileStore(), memory: memory,
            actions: actions, conversations: conversations ?? self.conversations, flushInterval: .milliseconds(5)
        )
    }

    func send(_ text: String, on chat: ChatStore) async {
        chat.send(text)
        await eventually { !chat.isReplying }
    }
}

@MainActor
final class ChatConversationTests: MessagingTestCase {
    func testAnExchangeIsSavedAndRestoredByANewChatStore() async throws {
        let chat = makeChat()
        await send("What can you do?", on: chat)
        conversations.flush()

        let relaunched = makeChat(conversations: makeConversations())
        relaunched.restoreLatest()
        XCTAssertEqual(relaunched.messages.map(\.text), ["What can you do?", "Hello there."])
        XCTAssertEqual(relaunched.conversationID, chat.conversationID, "the same conversation is continued")
        XCTAssertTrue(relaunched.messages.allSatisfy { !$0.isStreaming })

        await send("And then?", on: relaunched)
        XCTAssertEqual(relaunched.messages.count, 4, "the conversation continues after being restored")
        let sent = await engine.lastMessages
        XCTAssertEqual(sent.dropFirst().map(\.role), [.user, .assistant, .user], "restored turns are part of the context")
    }

    func testNothingIsSavedWhenTheOwnerChoseNotToSave() async {
        retention = .doNotSave
        let chat = makeChat()
        await send("Private question", on: chat)
        conversations.flush()
        XCTAssertEqual(chat.messages.count, 2, "the conversation still works on screen")
        XCTAssertTrue(makeConversations().conversations.isEmpty)
    }

    func testAStoppedAnswerIsSavedAsStoppedNotAsStreaming() async {
        await engine.configure(chunks: (1...50).map { "word\($0) " }, delay: .milliseconds(20))
        let chat = makeChat()
        chat.send("Tell me a story")
        await eventually { (chat.messages.last?.text.count ?? 0) > 0 }
        chat.stop()
        await eventually { !chat.isReplying }
        conversations.flush()

        let saved = makeConversations().latest()?.messages.last
        XCTAssertEqual(saved?.wasStopped, true)
        XCTAssertEqual(saved?.text, chat.messages.last?.text)
    }

    func testNewConversationKeepsTheOldOneAndStartsEmpty() async {
        let chat = makeChat()
        await send("First topic", on: chat)
        let first = chat.conversationID

        chat.newConversation()
        XCTAssertTrue(chat.messages.isEmpty)
        XCTAssertNotEqual(chat.conversationID, first)
        XCTAssertNotNil(conversations.conversation(first), "the earlier conversation can still be reviewed")

        await send("Second topic", on: chat)
        let context = await engine.lastMessages
        XCTAssertFalse(context.contains { $0.content.contains("First topic") }, "a new conversation does not carry the old one as context")
        XCTAssertEqual(conversations.conversations.count, 2)
    }

    func testOpeningAnEarlierConversationShowsItAndContinuesIt() async throws {
        let chat = makeChat()
        await send("Alpha", on: chat)
        let alpha = chat.conversationID
        chat.newConversation()
        await send("Beta", on: chat)

        chat.open(try XCTUnwrap(conversations.conversation(alpha)))
        XCTAssertEqual(chat.messages.first?.text, "Alpha")
        XCTAssertEqual(chat.conversationID, alpha)
        await send("Alpha again", on: chat)
        XCTAssertEqual(conversations.conversation(alpha)?.messages.count, 4)
    }

    func testDeletingTheOpenConversationClearsTheScreen() async {
        let chat = makeChat()
        await send("Hello", on: chat)
        let id = chat.conversationID
        chat.deleteConversation(id)
        XCTAssertTrue(chat.messages.isEmpty)
        XCTAssertNil(conversations.conversation(id))
        XCTAssertNotEqual(chat.conversationID, id)
    }

    func testDeletingAnotherConversationLeavesTheOpenOneAlone() async {
        let chat = makeChat()
        await send("One", on: chat)
        let one = chat.conversationID
        chat.newConversation()
        await send("Two", on: chat)

        chat.deleteConversation(one)
        XCTAssertEqual(chat.messages.count, 2)
        XCTAssertEqual(conversations.conversations.count, 1)
    }

    func testRetryAfterAFailureDoesNotRepeatTheOwnersMessage() async {
        let blocked = IntelligenceStore(
            engine: engine, runtime: .testingMLX, storage: ModelStorage(root: directory.appending(path: "Empty", directoryHint: .isDirectory)),
            network: NetworkMonitor(startsMonitoring: false),
            recordDirectory: directory.appending(path: "Device2", directoryHint: .isDirectory),
            catalog: [Fixture.model()],
            capability: { DeviceCapability(memoryBytes: 8_000_000_000, freeStorageBytes: 50_000_000_000) }
        )
        let chat = ChatStore(intelligence: blocked, assistant: AssistantStore(), profile: ProfileStore(), memory: memory)
        await send("Hello", on: chat)
        XCTAssertEqual(chat.messages.map(\.role), [.user, .error])

        chat.retry()
        await eventually { !chat.isReplying }
        XCTAssertEqual(chat.messages.map(\.role), [.user, .error], "one owner message and one result, not a growing pile")
    }

    func testRegenerateReplacesTheLastAnswerWithoutRepeatingTheQuestion() async {
        let chat = makeChat()
        await send("Question", on: chat)
        await engine.configure(chunks: ["A ", "different ", "answer."])
        chat.regenerate()
        await eventually { !chat.isReplying }

        XCTAssertEqual(chat.messages.map(\.role), [.user, .assistant])
        XCTAssertEqual(chat.messages.last?.text, "A different answer.")
        let context = await engine.lastMessages
        XCTAssertEqual(context.dropFirst().map(\.role), [.user], "the old answer is not part of its own regeneration")
    }

    func testTheDraftIsKeptWhileTheConversationIsClosed() {
        let chat = makeChat()
        chat.draft = "half-written"
        chat.newConversation()
        XCTAssertEqual(chat.draft, "half-written", "starting a new conversation does not throw away unsent text")
    }
}

// MARK: - ChatStore with actions (simulator builds only: they use the in-memory services)

#if targetEnvironment(simulator)
@MainActor
final class ChatActionTests: MessagingTestCase {
    private var harness: ActionHarness!

    override func setUp() async throws {
        try await super.setUp()
        harness = try ActionHarness()
    }

    private func toolCall(_ tool: String, _ arguments: String) -> String { #"<tool_call>{"tool":"\#(tool)","arguments":\#(arguments)}</tool_call>"# }

    private func configureReply(_ text: String, call: String, delay: Duration = .zero) async {
        await engine.configure(chunks: [text + " ", String(call.prefix(11)), String(call.dropFirst(11))], delay: delay)
    }

    func testAReplyWithACallShowsCleanWordsAndOneActionCard() async {
        await configureReply("I can set that up.", call: toolCall("create_reminder", ActionHarness.reminderArguments))
        let chat = makeChat(actions: harness.center)
        await send("Remind me to call the bank", on: chat)

        let reply = chat.messages[1]
        XCTAssertEqual(reply.text, "I can set that up.")
        XCTAssertFalse(reply.text.contains("tool_call"))
        XCTAssertEqual(reply.actionIDs.count, 1)
        XCTAssertEqual(harness.center.record(reply.actionIDs[0])?.state, .awaitingApproval, "in Restricted mode nothing is created until the owner approves")
        XCTAssertEqual(harness.reminders.createCount, 0)
    }

    func testStoppingAnAnswerNeverProposesAnAction() async {
        let call = toolCall("create_reminder", ActionHarness.reminderArguments)
        let fillers = (1...50).map { "word\($0) " }
        await engine.configure(chunks: ["Sure. "] + fillers + [call], delay: .milliseconds(20))
        let chat = makeChat(actions: harness.center)
        chat.send("Remind me")
        await eventually { (chat.messages.last?.text.count ?? 0) > 0 }
        chat.stop()
        await eventually { !chat.isReplying }

        XCTAssertTrue(harness.center.records.isEmpty, "an unfinished answer proposes nothing")
        XCTAssertEqual(chat.messages[1].actionIDs, [])
        XCTAssertTrue(chat.messages[1].wasStopped)
    }

    func testRegeneratingDoesNotCreateASecondAction() async {
        await configureReply("I can set that up.", call: toolCall("create_reminder", ActionHarness.reminderArguments))
        let chat = makeChat(actions: harness.center)
        await send("Remind me to call the bank", on: chat)
        let first = chat.messages[1].actionIDs

        chat.regenerate()
        await eventually { !chat.isReplying }

        XCTAssertEqual(harness.center.records.count, 1, "the same proposal is recognised, not repeated")
        XCTAssertEqual(chat.messages.map(\.role), [.user, .assistant])
        XCTAssertEqual(chat.messages[1].actionIDs, first, "the regenerated answer shows the action that already exists")
    }

    func testAnUnknownToolIsReportedAndNothingRuns() async {
        await configureReply("Done.", call: toolCall("delete_everything", "{}"))
        let chat = makeChat(actions: harness.center)
        await send("Clean up", on: chat)

        XCTAssertTrue(harness.center.records.isEmpty)
        XCTAssertEqual(chat.messages.last?.role, .notice)
        XCTAssertTrue(chat.messages.last?.text.contains("can't") == true, chat.messages.last?.text ?? "")
    }

    func testAnAmbiguousRequestBecomesAQuestionNotAGuess() async {
        let mismatched = #"{"title":"Review","start":"2026-12-02T10:00:00+09:00","duration_minutes":30}"#
        await configureReply("Booking that.", call: toolCall("create_event", mismatched))
        let chat = makeChat(actions: harness.center)
        await send("Book a review", on: chat)

        XCTAssertTrue(harness.center.records.isEmpty)
        XCTAssertEqual(chat.messages.map(\.role), [.user, .assistant, .assistant], "the assistant asks what it needs to know")
        XCTAssertEqual(harness.calendar.createCount, 0)
    }

    func testActionCardsSurviveRelaunch() async {
        await configureReply("I can set that up.", call: toolCall("create_reminder", ActionHarness.reminderArguments))
        let chat = makeChat(actions: harness.center)
        await send("Remind me to call the bank", on: chat)
        let ids = chat.messages[1].actionIDs
        conversations.flush()

        let relaunched = makeChat(actions: harness.restart(), conversations: makeConversations())
        relaunched.restoreLatest()
        XCTAssertEqual(relaunched.messages[1].actionIDs, ids)
        XCTAssertEqual(harness.center.record(ids[0])?.state, .awaitingApproval, "the card still points at the real, persisted action")
    }

    func testAnActionFromTheTextIsMarkedAsTypedByTheOwner() async {
        await configureReply("I can set that up.", call: toolCall("create_reminder", ActionHarness.reminderArguments))
        let chat = makeChat(actions: harness.center)
        await send("Remind me to call the bank", on: chat)
        XCTAssertEqual(harness.center.records.first?.origin, .ownerTyped)
    }
}

final class DemonstrationScriptTests: XCTestCase {
    private let zone = TimeZone(identifier: "America/New_York")!
    private let now = Date(timeIntervalSince1970: 1_796_130_000)

    /// Every phrase that produces a tool call must produce one the real validator accepts, so the
    /// demonstration exercises the same pipeline a model's output would.
    func testEveryScriptedProposalPassesTheRealValidator() {
        let phrases = [
            "Schedule a meeting tomorrow", "Find a free 30 minutes this week", "Are you available then?", "What's on my calendar tomorrow?",
            "Remind me to call the bank at 9", "Call back Priya", "Look up a contact", "Track a commitment for me",
        ]
        let context = ValidationContext(now: now, timeZone: zone)
        for phrase in phrases {
            let reply = DemonstrationScript.reply(to: phrase, now: now, timeZone: zone)
            XCTAssertNil(reply.failure, phrase)
            let text = reply.chunks.joined()
            XCTAssertTrue(text.hasPrefix(DemonstrationEngine.label), "every demonstration reply is labelled: \(phrase)")
            let parsed = SecretaryTools.registry.parse(text)
            XCTAssertEqual(parsed.count, 1, phrase)
            guard case let .success(request)? = parsed.first else { XCTFail("\(phrase): \(parsed)"); continue }
            guard case .valid = ActionValidator.validate(request, context: context) else { XCTFail("\(phrase) did not validate"); continue }
        }
    }

    func testUnrecognisedTextGetsALabelledReplyWithNoAction() {
        let reply = DemonstrationScript.reply(to: "What is the capital of France?", now: now, timeZone: zone)
        let text = reply.chunks.joined()
        XCTAssertTrue(text.hasPrefix(DemonstrationEngine.label))
        XCTAssertTrue(SecretaryTools.registry.parse(text).isEmpty)
    }

    func testTheErrorAndLongTriggersBehaveAsDocumented() {
        XCTAssertNotNil(DemonstrationScript.reply(to: "demo:error", now: now, timeZone: zone).failure)
        let long = DemonstrationScript.reply(to: "demo:long", now: now, timeZone: zone)
        XCTAssertGreaterThan(long.chunks.count, 50, "long enough, at 35 ms a chunk, to stop it halfway by hand")
        XCTAssertTrue(long.chunks.joined().hasPrefix(DemonstrationEngine.label))
    }
}
#endif

// MARK: - Export

final class ConversationExportTests: XCTestCase {
    func testSavedConversationsAreInTheExportAsText() throws {
        let directory = try Fixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let stored = StoredMessage(id: UUID(), role: "user", text: "Remind me to call the bank", createdAt: Date(timeIntervalSince1970: 1_795_900_000), source: "owner")
        let conversation = Conversation(id: UUID(), createdAt: stored.createdAt, updatedAt: stored.createdAt, messages: [stored])
        let export = DataExport(
            exportedAt: .now, appVersion: "0.5.0 (5)", account: .init(signInEmail: nil), profile: UserProfile(), assistant: AssistantPreferences(),
            secretary: SecretaryPreferences(), memory: [], connectedServices: [], settings: SettingsPreferences(), supportRequests: [],
            conversations: [conversation]
        )
        let url = try DataExporter.write(export, in: directory)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let saved = try XCTUnwrap(object["conversations"] as? [[String: Any]])
        let messages = try XCTUnwrap(saved.first?["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.first?["text"] as? String, "Remind me to call the bank")
        let text = try String(contentsOf: url, encoding: .utf8).lowercased()
        XCTAssertFalse(text.contains("audio"), "sound is never kept, so it is never exported")
    }
}
