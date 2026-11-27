import XCTest
@testable import AiNanBan

final class KnowledgeRetrieverTests: XCTestCase {
    private let entries = [
        MemoryEntry(category: .relationship, title: "Priya", detail: "Sister. Lives in Chennai."),
        MemoryEntry(category: .occupation, detail: "Cardiologist at a city hospital."),
        MemoryEntry(category: .availability, detail: "Not available on Friday afternoons."),
        MemoryEntry(category: .preference, detail: "Likes meetings kept to thirty minutes."),
    ]

    func testFindsTheEntryThatSharesWordsWithTheQuestion() {
        let result = KnowledgeRetriever.relevant(to: "What does my sister Priya do?", in: entries)
        XCTAssertEqual(result.first?.title, "Priya")
    }

    func testNamesOutrankPlainWordMatches() {
        let result = KnowledgeRetriever.relevant(to: "priya friday", in: entries)
        XCTAssertEqual(result.first?.title, "Priya")
        XCTAssertEqual(result.count, 2)
    }

    func testAnUnrelatedQuestionGetsNoPersonalNotes() {
        XCTAssertTrue(KnowledgeRetriever.relevant(to: "What is the capital of France?", in: entries).isEmpty)
        XCTAssertTrue(KnowledgeRetriever.relevant(to: "", in: entries).isEmpty)
    }

    func testStopWordsDoNotCreateMatches() {
        XCTAssertTrue(KnowledgeRetriever.relevant(to: "what is the and for", in: entries).isEmpty)
    }

    func testRespectsTheLimitAndTheCharacterBudget() {
        let many = (0..<10).map { MemoryEntry(category: .preference, detail: "coffee note \($0) " + String(repeating: "x", count: 300)) }
        XCTAssertEqual(KnowledgeRetriever.relevant(to: "coffee", in: many, limit: 3, characterBudget: 5_000).count, 3)
        XCTAssertEqual(KnowledgeRetriever.relevant(to: "coffee", in: many, limit: 3).count, 2, "the default budget trims to what fits")
        XCTAssertEqual(KnowledgeRetriever.relevant(to: "coffee", in: many, limit: 10, characterBudget: 700).count, 2)
    }
}

final class PromptBuilderTests: XCTestCase {
    func testSystemPromptNamesTheAssistantTheOwnerAndTheirStyle() {
        let prompt = PromptBuilder.system(PromptContext(assistantName: "Sol", ownerName: "Asha", style: .concise, languageName: "French"))
        XCTAssertTrue(prompt.contains("You are Sol, the personal secretary of Asha."))
        XCTAssertTrue(prompt.contains("Speak in French."))
        XCTAssertTrue(prompt.contains("Be brief and efficient."))
        XCTAssertFalse(prompt.contains("Private notes"), "no notes section when nothing was retrieved")
    }

    func testSystemPromptNeverClaimsActionsThatCannotBeTaken() {
        let prompt = PromptBuilder.system(PromptContext(assistantName: "Sol", ownerName: "", style: .warm, languageName: "English"))
        XCTAssertTrue(prompt.contains("cannot yet send messages"))
        XCTAssertTrue(prompt.contains("your owner"), "falls back when the name is unknown instead of inventing one")
    }

    func testRetrievedNotesAreListedWithTheirCategory() {
        let notes = [MemoryEntry(category: .relationship, title: "Priya", detail: "Sister.")]
        let prompt = PromptBuilder.system(PromptContext(assistantName: "Sol", ownerName: "Asha", style: .warm, languageName: "English", knowledge: notes))
        XCTAssertTrue(prompt.contains("- Relationships, Priya: Sister."))
    }

    func testConversationAlternatesAndStartsWithTheUser() {
        let turns = [
            EngineMessage(role: .assistant, content: "stray"),
            EngineMessage(role: .user, content: "one"),
            EngineMessage(role: .user, content: "two"),
            EngineMessage(role: .assistant, content: "answer"),
            EngineMessage(role: .user, content: "three"),
        ]
        let result = PromptBuilder.conversation(from: turns)
        XCTAssertEqual(result.map(\.role), [.user, .assistant, .user])
        XCTAssertEqual(result[0].content, "one\ntwo", "consecutive turns from one role are joined")
    }

    func testConversationDropsEmptyAndSystemTurns() {
        let result = PromptBuilder.conversation(from: [
            EngineMessage(role: .system, content: "ignored"),
            EngineMessage(role: .user, content: "hello"),
            EngineMessage(role: .assistant, content: ""),
        ])
        XCTAssertEqual(result, [EngineMessage(role: .user, content: "hello")])
    }

    func testConversationKeepsTheNewestTurnsWithinTheBudget() {
        let turns = (0..<20).flatMap { index in
            [EngineMessage(role: .user, content: "question \(index) " + String(repeating: "x", count: 200)),
             EngineMessage(role: .assistant, content: "answer \(index) " + String(repeating: "y", count: 200))]
        }
        let result = PromptBuilder.conversation(from: turns, characterBudget: 1_000)
        XCTAssertLessThan(result.count, turns.count)
        XCTAssertEqual(result.first?.role, .user)
        XCTAssertTrue(result.last?.content.hasPrefix("answer 19") == true, "the most recent turn is always kept")
    }
}

final class ToolRegistryTests: XCTestCase {
    private let registry = ToolRegistry(definitions: [
        ToolDefinition(
            name: "check_availability",
            summary: "See when the owner is free.",
            parameters: [
                ToolParameter(name: "start", kind: .dateTime, isRequired: true),
                ToolParameter(name: "durationMinutes", kind: .integer(range: 5...480), isRequired: true),
                ToolParameter(name: "note", kind: .string(maxLength: 20), isRequired: false),
                ToolParameter(name: "calendar", kind: .oneOf(["apple", "google"]), isRequired: false),
            ]
        ),
    ])

    private func call(_ json: String) -> Result<ToolRequest, ToolRejection> {
        registry.validate(json)
    }

    func testAcceptsAWellFormedCall() throws {
        let request = try call(#"{"tool":"check_availability","arguments":{"start":"2026-12-01T15:00:00Z","durationMinutes":30,"calendar":"apple"}}"#).get()
        XCTAssertEqual(request.tool, "check_availability")
        XCTAssertEqual(request.arguments["durationMinutes"], .number(30))
    }

    func testRejectsUnknownToolsAndArguments() {
        XCTAssertEqual(call(#"{"tool":"delete_everything","arguments":{}}"#), .failure(ToolRejection(tool: "delete_everything", reason: "There is no tool called delete_everything.")))
        guard case let .failure(rejection) = call(#"{"tool":"check_availability","arguments":{"start":"2026-12-01T15:00:00Z","durationMinutes":30,"sendTo":"x"}}"#) else { return XCTFail() }
        XCTAssertEqual(rejection.reason, "Unknown argument \"sendTo\".")
    }

    func testRejectsMissingAndMistypedArguments() {
        guard case let .failure(missing) = call(#"{"tool":"check_availability","arguments":{"durationMinutes":30}}"#) else { return XCTFail() }
        XCTAssertEqual(missing.reason, "Missing required argument \"start\".")

        let cases: [(String, String)] = [
            (#""start":"tomorrow at 3""#, "start"),
            (#""start":"2026-12-01T15:00:00Z","durationMinutes":"30""#, "durationMinutes"),
            (#""start":"2026-12-01T15:00:00Z","durationMinutes":7.5"#, "durationMinutes"),
            (#""start":"2026-12-01T15:00:00Z","durationMinutes":9999"#, "durationMinutes"),
            (#""start":"2026-12-01T15:00:00Z","durationMinutes":30,"note":"this note is far too long to accept""#, "note"),
            (#""start":"2026-12-01T15:00:00Z","durationMinutes":30,"calendar":"outlook""#, "calendar"),
        ]
        for (arguments, argument) in cases {
            guard case let .failure(rejection) = call(#"{"tool":"check_availability","arguments":{\#(arguments)}}"#) else {
                XCTFail("\(arguments) should be rejected")
                continue
            }
            XCTAssertTrue(rejection.reason.contains("\"\(argument)\""), "\(rejection.reason)")
        }
    }

    func testRejectsMalformedJSONAndNonObjects() {
        for bad in ["not json", "[1,2]", #"{"arguments":{}}"#, #"{"tool":5}"#, #"{"tool":"check_availability","arguments":[1]}"#] {
            if case .success = call(bad) { XCTFail("\(bad) should be rejected") }
        }
    }

    func testParsesCallsOutOfSurroundingModelText() {
        let output = """
        Sure, let me look.
        <tool_call>{"tool":"check_availability","arguments":{"start":"2026-12-01T15:00:00Z","durationMinutes":30}}</tool_call>
        """
        let results = registry.parse(output)
        XCTAssertEqual(results.count, 1)
        guard case let .success(request) = results[0] else { return XCTFail("\(results)") }
        XCTAssertEqual(request.tool, "check_availability")
    }

    func testUnclosedAndExcessCallsAreRejectedNotGuessedAt() {
        guard case let .failure(unclosed)? = registry.parse(#"<tool_call>{"tool":"check_availability""#).first else { return XCTFail() }
        XCTAssertEqual(unclosed.reason, "A tool call was started but never closed.")

        let one = #"<tool_call>{"tool":"check_availability","arguments":{"start":"2026-12-01T15:00:00Z","durationMinutes":30}}</tool_call>"#
        let results = registry.parse(String(repeating: one, count: 5))
        XCTAssertEqual(results.count, 4, "three accepted, then one rejection, then it stops reading")
        guard case let .failure(excess) = results[3] else { return XCTFail() }
        XCTAssertTrue(excess.reason.contains("More than 3"))
    }

    func testTextWithoutACallYieldsNothing() {
        XCTAssertTrue(registry.parse("I can't do that yet.").isEmpty)
    }

    func testPromptSectionListsEachToolWithItsParameters() {
        let section = registry.promptSection()
        XCTAssertTrue(section.contains("check_availability(start: ISO 8601 date and time, durationMinutes: whole number 5-480, note?: text, calendar?: apple | google)"))
        XCTAssertEqual(ToolRegistry(definitions: []).promptSection(), "")
    }
}
