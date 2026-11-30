import XCTest
@testable import AiNanBan

@MainActor
final class PersistenceMigrationTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws { directory = try Fixture.temporaryDirectory() }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

    private func write(_ json: String, to name: String) throws {
        try Data(json.utf8).write(to: directory.appending(path: name))
    }

    // MARK: Memory: version 1 (a bare array) to version 2

    func testMemorySavedByAnEarlierVersionStillLoadsWithEveryEntry() throws {
        try write(#"[{"id":"5C5F7C0E-9A2D-4F11-8C4B-1F4A5D2E7B01","category":"relationship","title":"Priya","detail":"Sister.","updatedAt":786000000},{"category":"occupation","detail":"Cardiologist."}]"#, to: "memory.json")
        let store = MemoryStore(directory: directory)
        XCTAssertNil(store.loadError, store.loadError ?? "")
        XCTAssertEqual(store.entries.count, 2)
        XCTAssertEqual(store.entries[0].title, "Priya")
        XCTAssertEqual(store.entries[0].provenance, .ownerEntered, "everything saved before provenance existed was typed by the owner")
        XCTAssertNil(store.entries[0].source)
    }

    func testMemoryIsRewrittenInTheNewFormatAndStaysReadable() throws {
        try write(#"[{"category":"occupation","detail":"Cardiologist."}]"#, to: "memory.json")
        let store = MemoryStore(directory: directory)
        store.add(MemoryEntry(category: .preference, detail: "Likes mornings", provenance: .confirmedFromConversation, source: "Chat"))
        let text = try String(contentsOf: directory.appending(path: "memory.json"), encoding: .utf8)
        XCTAssertTrue(text.contains("\"schema\":2"), text)
        let reopened = MemoryStore(directory: directory)
        XCTAssertEqual(reopened.entries.map(\.detail), ["Cardiologist.", "Likes mornings"])
        XCTAssertEqual(reopened.entries[1].provenance, .confirmedFromConversation)
        XCTAssertEqual(reopened.entries[1].source, "Chat")
    }

    func testAnUnreadableMemoryFileIsSetAsideAndNeverOverwritten() throws {
        try write("this is not json", to: "memory.json")
        let store = MemoryStore(directory: directory)
        XCTAssertNotNil(store.loadError)
        store.add(MemoryEntry(category: .occupation, detail: "New"))
        let kept = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasPrefix("memory.json.unreadable-") }
        XCTAssertEqual(kept.count, 1)
        XCTAssertEqual(try String(contentsOf: directory.appending(path: kept[0]), encoding: .utf8), "this is not json")
    }

    func testMemoryProvenanceTellsAFactFromAGuess() {
        XCTAssertTrue(MemoryProvenance.ownerEntered.isConfirmed)
        XCTAssertTrue(MemoryProvenance.confirmedFromConversation.isConfirmed)
        XCTAssertFalse(MemoryProvenance.inferred.isConfirmed)
    }

    func testAnInferredNoteIsLabelledAsAGuessInThePrompt() {
        let context = PromptContext(
            assistantName: "Ava", ownerName: "Asha", style: .warm, languageName: "English",
            knowledge: [
                MemoryEntry(category: .preference, detail: "Likes mornings"),
                MemoryEntry(category: .preference, detail: "Dislikes calls", provenance: .inferred),
            ]
        )
        let prompt = PromptBuilder.system(context)
        XCTAssertTrue(prompt.contains("Likes mornings\n") || prompt.hasSuffix("Likes mornings") || prompt.contains("Likes mornings"))
        XCTAssertTrue(prompt.contains("Dislikes calls (an unconfirmed guess)"), prompt)
        XCTAssertFalse(prompt.contains("Likes mornings (an unconfirmed guess)"))
    }

    // MARK: Account ownership

    func testMemoryIsClaimedByTheFirstAccountAndSetAsideFromAnother() throws {
        try write(#"[{"category":"occupation","detail":"Cardiologist."}]"#, to: "memory.json")
        let store = MemoryStore(directory: directory)
        XCTAssertEqual(try store.adopt(accountKey: "acct-A"), .claimed, "existing data belongs to the account that is signed in")
        XCTAssertEqual(try store.adopt(accountKey: "acct-A"), .matched)
        XCTAssertEqual(store.entries.count, 1)

        guard case .quarantined = try store.adopt(accountKey: "acct-B") else { return XCTFail() }
        XCTAssertTrue(store.entries.isEmpty, "a second account never sees the first account's memory")
        let kept = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.contains("other-account") }
        XCTAssertEqual(kept.count, 1, "and the memory is kept, not deleted")
    }

    func testCommitmentsAreIsolatedByAccountToo() throws {
        let store = CommitmentStore(directory: directory)
        try store.adopt(accountKey: "acct-A")
        store.add(from: .createCommitment(CommitmentParameters(description: "Send the report")), actionID: UUID())
        XCTAssertEqual(store.items.count, 1)
        guard case .quarantined = try store.adopt(accountKey: "acct-B") else { return XCTFail() }
        XCTAssertTrue(store.items.isEmpty)
    }

    func testTheAccountKeyIsStableCaseInsensitiveAndNotTheEmail() {
        XCTAssertEqual(AccountKey.make(for: "Asha@Example.com"), AccountKey.make(for: " asha@example.com "))
        XCTAssertNotEqual(AccountKey.make(for: "asha@example.com"), AccountKey.make(for: "ravi@example.com"))
        XCTAssertFalse(AccountKey.make(for: "asha@example.com").contains("asha"))
        XCTAssertEqual(AccountKey.make(for: "asha@example.com").count, 20)
    }

    // MARK: PersistedValue additions

    func testSettingAsideKeepsTheFileAndResetsTheValue() throws {
        let value = PersistedValue<[String]>(fileName: "list.json", defaultValue: [], directory: directory)
        value.value = ["a", "b"]
        let name = try XCTUnwrap(try value.setAsideAndReset(label: "other-account"))
        XCTAssertTrue(value.value.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appending(path: "list.json").path))
        XCTAssertEqual(try String(contentsOf: directory.appending(path: name), encoding: .utf8), #"["a","b"]"#)
    }

    func testBackgroundWritesFinishAndAreVisibleAfterAFlush() throws {
        let value = PersistedValue<[Int]>(fileName: "big.json", defaultValue: [], directory: directory, background: true)
        for index in 0..<50 { value.value.append(index) }
        value.flush()
        let reopened = PersistedValue<[Int]>(fileName: "big.json", defaultValue: [], directory: directory)
        XCTAssertEqual(reopened.value, Array(0..<50), "the last write wins, in order")
        XCTAssertNil(value.saveError)
    }

    func testErasingWaitsForPendingBackgroundWritesSoTheFileCannotReappear() throws {
        let value = PersistedValue<[Int]>(fileName: "big.json", defaultValue: [], directory: directory, background: true)
        for index in 0..<200 { value.value.append(index) }
        try value.erase()
        value.flush()
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appending(path: "big.json").path), "a queued write must not recreate an erased file")
    }
}
