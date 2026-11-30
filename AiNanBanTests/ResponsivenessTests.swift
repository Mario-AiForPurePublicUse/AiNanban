import XCTest
@testable import AiNanBan

final class UnblockedTests: XCTestCase {
    func testReturnsTheResultWhenTheWorkFinishesInTime() async {
        let value = await Unblocked.run(timeout: 2) { 42 }
        XCTAssertEqual(value, 42)
    }

    func testGivesUpInsteadOfWaitingForWorkThatBlocks() async {
        let release = DispatchSemaphore(value: 0)
        let started = Date.now
        let value: Int? = await Unblocked.run(timeout: 0.3) {
            release.wait()          // stands in for a system service that never answers
            return 1
        }
        let elapsed = Date.now.timeIntervalSince(started)
        release.signal()            // let the abandoned thread finish
        XCTAssertNil(value)
        XCTAssertLessThan(elapsed, 1.5, "the caller must not wait for blocked work")
    }

    func testDropsAResultThatArrivesAfterTheDeadline() async {
        let value: String? = await Unblocked.run(timeout: 0.1) {
            Thread.sleep(forTimeInterval: 0.4)
            return "late"
        }
        XCTAssertNil(value)
    }
}

final class VoiceCatalogTests: XCTestCase {
    func testReturnsVoicesWhenTheServiceAnswers() async {
        let result = await VoiceCatalog.load(forLanguage: "en-US", timeout: 2) { code in
            [VoiceOption(id: "v1", name: "Test voice for \(code)", quality: "Standard")]
        }
        XCTAssertEqual(result, .loaded([VoiceOption(id: "v1", name: "Test voice for en-US", quality: "Standard")]))
    }

    func testReportsUnavailableInsteadOfFreezingWhenTheSpeechServiceHangs() async {
        // This is the freeze seen on Settings → Assistant: the voice list waited on a stuck service
        // from the main thread. The call must come back, with the reason, and leave the app responsive.
        let release = DispatchSemaphore(value: 0)
        let started = Date.now
        let result = await VoiceCatalog.load(forLanguage: "en-US", timeout: 0.3) { _ in
            release.wait()
            return []
        }
        let elapsed = Date.now.timeIntervalSince(started)
        release.signal()
        guard case let .unavailable(reason) = result else { return XCTFail("Expected unavailable, got \(result)") }
        XCTAssertTrue(reason.contains("did not answer"), reason)
        XCTAssertLessThan(elapsed, 1.5)
    }

    @MainActor
    func testTheMainThreadStaysFreeWhileTheServiceIsStuck() async {
        let release = DispatchSemaphore(value: 0)
        var ticks = 0
        let ticker = Task { @MainActor in
            while !Task.isCancelled {
                ticks += 1
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
        _ = await VoiceCatalog.load(forLanguage: "en-US", timeout: 0.5) { _ in release.wait(); return [] }
        ticker.cancel()
        release.signal()
        XCTAssertGreaterThan(ticks, 10, "the main actor kept running while the lookup was stuck (\(ticks) ticks)")
    }
}

@MainActor
final class PersistedValueSafetyTests: XCTestCase {
    private struct Sample: Codable, Equatable {
        var name = ""
        var count = 0
    }

    private var directory: URL!

    override func setUpWithError() throws {
        directory = try Fixture.temporaryDirectory()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func store() -> PersistedValue<Sample> {
        PersistedValue(fileName: "sample.json", defaultValue: Sample(), directory: directory)
    }

    func testSavesAndReloads() {
        let first = store()
        first.value = Sample(name: "Asha", count: 3)
        XCTAssertEqual(store().value, Sample(name: "Asha", count: 3))
        XCTAssertNil(first.saveError)
    }

    func testAnUnreadableFileIsSetAsideAndNeverOverwritten() throws {
        let original = Data(#"{"name": "Asha", "count": "not a number"}"#.utf8)
        try original.write(to: directory.appending(path: "sample.json"))

        let loaded = store()
        XCTAssertEqual(loaded.value, Sample(), "falls back to the default so the app can run")
        let message = try XCTUnwrap(loaded.loadError)
        XCTAssertTrue(message.contains("sample.json.unreadable-"), message)

        // The owner's file is still there, byte for byte, under its new name.
        let kept = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.contains("unreadable") }
        XCTAssertEqual(kept.count, 1)
        XCTAssertEqual(try Data(contentsOf: directory.appending(path: kept[0])), original)

        // Changing something afterwards writes a fresh file and leaves the set-aside one alone.
        loaded.value = Sample(name: "New", count: 1)
        XCTAssertEqual(try Data(contentsOf: directory.appending(path: kept[0])), original)
        XCTAssertEqual(store().value, Sample(name: "New", count: 1))
    }

    func testEraseRemovesTheFileAndRestoresTheDefault() throws {
        let value = store()
        value.value = Sample(name: "Asha", count: 1)
        try value.erase()
        XCTAssertEqual(value.value, Sample())
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appending(path: "sample.json").path))
    }
}
