import XCTest
@testable import AiNanBan

// MARK: - The history bundled with this build

final class BundledReleaseHistoryTests: XCTestCase {
    private func bundled() throws -> ReleaseHistory {
        try ReleaseHistory.bundled()
    }

    func testTheHistoryIsBundledAndReadable() throws {
        let history = try bundled()
        XCTAssertEqual(history.schema, ReleaseHistory.supportedSchema)
        XCTAssertFalse(history.releases.isEmpty)
    }

    func testTheNewestEntryIsTheInstalledVersionAndBuild() throws {
        // AppInfo reads the bundle's own metadata, so this fails if the Xcode project, the source of
        // truth and the bundled history ever disagree.
        let newest = try XCTUnwrap(bundled().releases.first)
        XCTAssertEqual(newest.version, AppInfo.version)
        XCTAssertEqual(String(newest.build), AppInfo.build)
    }

    func testVersionsAndBuildsStrictlyDecreaseDownTheList() throws {
        let releases = try bundled().releases
        let versions = try releases.map { try XCTUnwrap(SemanticVersion($0.version), $0.version) }
        for (newer, older) in zip(versions, versions.dropFirst()) { XCTAssertGreaterThan(newer, older) }
        for (newer, older) in zip(releases, releases.dropFirst()) { XCTAssertGreaterThan(newer.build, older.build) }
    }

    func testEveryReleaseHasATitleASummaryAndAtLeastOneChange() throws {
        for release in try bundled().releases {
            XCTAssertFalse(release.title.isEmpty, release.version)
            XCTAssertFalse(release.summary.isEmpty, release.version)
            let changes = release.sections.filter { $0.category != .limitations }
            XCTAssertFalse(changes.isEmpty, "\(release.version) has no release notes")
        }
    }

    func testAReleasedVersionHasADateAndAnUnreleasedOneDoesNot() throws {
        for release in try bundled().releases {
            XCTAssertEqual(release.released, release.date != nil, release.version)
            if release.released { XCTAssertNotNil(release.dateText, "\(release.version) has an unreadable date") }
        }
    }

    func testCustomerTextCarriesNoInternalDetail() throws {
        let forbidden = ["\\.swift", "\\.json", "\\.py", "/Users/", "`", "https?://", "[0-9a-fA-F]{32,}", "TODO", "FIXME"]
        for release in try bundled().releases {
            let texts = [release.title, release.summary] + release.sections.flatMap(\.items)
            for text in texts {
                for pattern in forbidden {
                    XCTAssertNil(text.range(of: pattern, options: .regularExpression), "\(release.version): '\(text)' matches \(pattern)")
                }
            }
        }
    }

    func testTheBundledFileCarriesNoEngineeringNotesOrGitEvidence() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "ReleaseHistory", withExtension: "json") ?? Bundle.main.url(forResource: "ReleaseHistory", withExtension: "json", subdirectory: "Resources"))
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(text.contains("engineering"))
        XCTAssertFalse(text.contains("evidence"))
    }

    func testTheInstalledEntryIsFound() throws {
        let history = try bundled()
        XCTAssertEqual(history.release(installed: AppInfo.version)?.version, AppInfo.version)
        XCTAssertEqual(history.release(installed: "99.0.0")?.version, history.releases.first?.version, "falls back to the newest entry")
    }
}

// MARK: - Reading and describing a history

final class ReleaseHistoryFormatTests: XCTestCase {
    func testAMissingResourceIsReportedAsMissing() {
        // The test bundle itself has no release history.
        XCTAssertThrowsError(try ReleaseHistory.bundled(in: Bundle(for: Self.self))) {
            XCTAssertEqual($0 as? ReleaseHistoryError, .missing)
        }
    }

    func testUnreadableDataIsReportedWithItsReason() {
        XCTAssertThrowsError(try ReleaseHistory.decode(Data("{".utf8))) {
            guard case let .unreadable(reason)? = $0 as? ReleaseHistoryError else { return XCTFail("\($0)") }
            XCTAssertFalse(reason.isEmpty)
        }
    }

    func testAnUnknownSchemaIsRefusedRatherThanGuessed() {
        XCTAssertThrowsError(try ReleaseHistory.decode(Data(#"{"schema":2,"releases":[]}"#.utf8))) {
            XCTAssertEqual($0 as? ReleaseHistoryError, .unsupportedSchema(2))
        }
    }

    func testOnlyCategoriesWithEntriesAreShownInDisplayOrder() {
        let release = ReleaseHistory.Release(
            version: "1.0.0", build: 1, released: true, date: "2026-11-27", title: "t", summary: "s",
            features: ["a"], improvements: [], fixes: nil, security: ["b"], compatibility: nil, limitations: ["c"]
        )
        XCTAssertEqual(release.sections.map(\.category), [.features, .security, .limitations])
    }

    func testTheStatusLineSaysWhereAVersionStands() {
        var release = ReleaseHistory.Release(version: "1.0.0", build: 1, released: false, title: "t", summary: "s")
        XCTAssertEqual(release.statusText, "Not released yet")
        release.includedIn = "1.1.0"
        XCTAssertEqual(release.statusText, "Included in 1.1.0")
        release.released = true
        release.includedIn = nil
        release.date = "2026-11-27"
        XCTAssertTrue(release.statusText.hasPrefix("Released "))
        XCTAssertTrue(release.statusText.contains("27"), "the date must not slip a day across time zones: \(release.statusText)")
        XCTAssertTrue(release.statusText.contains("2026"))
    }

    func testSemanticVersionsParseStrictlyAndCompareNumerically() {
        XCTAssertEqual(SemanticVersion("0.10.0"), SemanticVersion("0.10.0"))
        XCTAssertGreaterThan(SemanticVersion("0.10.0")!, SemanticVersion("0.9.0")!, "10 is greater than 9, not smaller as text")
        XCTAssertGreaterThan(SemanticVersion("1.0.0")!, SemanticVersion("0.99.99")!)
        for bad in ["", "1", "1.2", "1.2.3.4", "1.2.x", "1..3", "-1.0.0", "1.2.3-beta", " 1.2.3"] {
            XCTAssertNil(SemanticVersion(bad), bad)
        }
    }
}

// MARK: - What's New after an update

final class WhatsNewRuleTests: XCTestCase {
    private func release(_ version: String, includedIn: String? = nil) -> ReleaseHistory.Release {
        ReleaseHistory.Release(version: version, build: 1, released: includedIn == nil, includedIn: includedIn, title: version, summary: version, features: ["x"])
    }

    /// 0.4.0 contains 0.3.0, which was never released on its own.
    private var history: ReleaseHistory {
        ReleaseHistory(schema: 1, releases: [release("0.4.0"), release("0.3.0", includedIn: "0.4.0"), release("0.2.0"), release("0.1.0")])
    }

    private func announced(installed: String, last: String?, finished: Bool = true) -> [String] {
        WhatsNew.announcement(in: history, installed: installed, lastAnnounced: last, setupFinished: finished).map(\.version)
    }

    func testAnUpdateAnnouncesEverythingSinceTheLastVersionShown() {
        XCTAssertEqual(announced(installed: "0.4.0", last: "0.2.0"), ["0.4.0", "0.3.0"])
        XCTAssertEqual(announced(installed: "0.4.0", last: "0.3.0"), ["0.4.0"])
    }

    func testNothingIsAnnouncedTwice() {
        XCTAssertEqual(announced(installed: "0.4.0", last: "0.4.0"), [])
    }

    func testANewCustomerIsAnnouncedNothing() {
        XCTAssertEqual(announced(installed: "0.4.0", last: nil, finished: false), [])
        XCTAssertEqual(announced(installed: "0.4.0", last: "0.2.0", finished: false), [])
    }

    func testAnUpdateFromABuildThatRecordedNothingAnnouncesThisVersionAndWhatItAbsorbed() {
        XCTAssertEqual(announced(installed: "0.4.0", last: nil), ["0.4.0", "0.3.0"])
        XCTAssertEqual(announced(installed: "0.2.0", last: nil), ["0.2.0"])
    }

    func testAVersionNewerThanTheRunningOneIsNeverAnnounced() {
        XCTAssertEqual(announced(installed: "0.3.0", last: "0.1.0"), ["0.3.0", "0.2.0"])
    }

    func testADowngradeAnnouncesNothing() {
        XCTAssertEqual(announced(installed: "0.2.0", last: "0.4.0"), [])
    }

    func testUnreadableVersionsAnnounceNothing() {
        XCTAssertEqual(announced(installed: "banana", last: "0.1.0"), [])
        XCTAssertEqual(announced(installed: "0.4.0", last: "banana"), [])
    }
}

@MainActor
final class WhatsNewStoreTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = try Fixture.temporaryDirectory()
    }

    private func settings() -> SettingsStore {
        SettingsStore(fileName: "settings.json", defaultValue: SettingsPreferences(), directory: directory)
    }

    private func history() -> ReleaseHistory {
        ReleaseHistory(schema: 1, releases: [
            .init(version: "0.4.0", build: 4, released: false, title: "t", summary: "s", features: ["x"]),
            .init(version: "0.3.0", build: 3, released: true, date: "2026-11-28", title: "t", summary: "s", features: ["y"]),
        ])
    }

    private func store(_ settings: SettingsStore, installed: String = "0.4.0", finished: Bool = true) -> WhatsNewStore {
        WhatsNewStore(settings: settings, history: history(), installedVersion: installed, setupFinished: finished)
    }

    func testAnUpdateIsAnnouncedOnceAndThenRemembered() {
        let saved = settings()
        saved.value.lastAnnouncedVersion = "0.3.0"
        let first = store(saved)
        XCTAssertEqual(first.pending.map(\.version), ["0.4.0"])

        first.acknowledge()
        XCTAssertTrue(first.pending.isEmpty)
        XCTAssertEqual(saved.value.lastAnnouncedVersion, "0.4.0")

        // The next launch, reading the same saved file.
        XCTAssertTrue(store(settings()).pending.isEmpty, "the announcement came back after it was dismissed")
    }

    func testDismissingWithoutAcknowledgingShowsItAgainNextLaunch() {
        let saved = settings()
        saved.value.lastAnnouncedVersion = "0.3.0"
        _ = store(saved)
        XCTAssertEqual(store(settings()).pending.map(\.version), ["0.4.0"], "nothing was recorded, so it is still new to the customer")
    }

    func testANewCustomerGetsTheVersionRecordedAndNothingAnnounced() {
        let saved = settings()
        let fresh = store(saved, finished: false)
        XCTAssertTrue(fresh.pending.isEmpty)
        fresh.recordIfNothingPending()
        XCTAssertEqual(saved.value.lastAnnouncedVersion, "0.4.0")
    }

    func testRecordingNeverSwallowsAPendingAnnouncement() {
        let saved = settings()
        saved.value.lastAnnouncedVersion = "0.3.0"
        let updating = store(saved)
        updating.recordIfNothingPending()
        XCTAssertEqual(saved.value.lastAnnouncedVersion, "0.3.0")
        XCTAssertEqual(updating.pending.count, 1)
    }

    func testWithoutAHistoryNothingIsAnnounced() {
        let saved = settings()
        saved.value.lastAnnouncedVersion = "0.3.0"
        let store = WhatsNewStore(settings: saved, history: nil, installedVersion: "0.4.0", setupFinished: true)
        XCTAssertTrue(store.pending.isEmpty)
    }

    func testASettingsFileFromBeforeTheVersionWasRecordedStillLoads() throws {
        let old = try JSONDecoder().decode(SettingsPreferences.self, from: Data(#"{"autoLock":"fiveMinutes"}"#.utf8))
        XCTAssertEqual(old.autoLock, .fiveMinutes)
        XCTAssertNil(old.lastAnnouncedVersion)
    }
}
