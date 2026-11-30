import UserNotifications
import XCTest
@testable import AiNanBan

// MARK: - Saved formats stay readable

final class SettingsFormatTests: XCTestCase {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    func testAnEmptySettingsFileGetsDefaults() throws {
        let settings = try decode(SettingsPreferences.self, "{}")
        XCTAssertEqual(settings, SettingsPreferences())
        XCTAssertEqual(settings.autoLock, .oneMinute)
        XCTAssertTrue(settings.hidesContentInAppSwitcher)
        XCTAssertFalse(settings.briefing.isEnabled)
    }

    func testAProfileFromAnOlderVersionStillLoads() throws {
        // 0.2.0 wrote no time zone.
        let profile = try decode(UserProfile.self, #"{"fullName":"Asha Verma","email":"a@example.com","phone":"555"}"#)
        XCTAssertEqual(profile.fullName, "Asha Verma")
        XCTAssertNil(profile.timeZoneIdentifier)
        XCTAssertEqual(profile.timeZone, .current, "without a choice the profile follows the iPhone")
    }

    func testSecretaryPreferencesFromBeforeAuthorityModesKeepTheOwnersChoices() throws {
        let old = try decode(SecretaryPreferences.self, #"{"isActive":false,"interrupt":"never","shareable":["name"]}"#)
        XCTAssertFalse(old.isActive, "the owner's choice survives")
        XCTAssertEqual(old.interrupt, .never)
        XCTAssertEqual(old.shareable, [.name])
        XCTAssertEqual(old.authority, .restricted, "new settings default to the cautious option")
        XCTAssertEqual(old.requireApproval, Set(ApprovalAction.allCases))
    }

    func testPreferencesSurviveBeingSavedAndLoaded() throws {
        var settings = SettingsPreferences()
        settings.autoLock = .onlyOnLaunch
        settings.briefing = BriefingReminder(isEnabled: true, hour: 7, minute: 30)
        let decoded = try JSONDecoder().decode(SettingsPreferences.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded, settings)
    }

    func testAnUnknownTimeZoneFallsBackToTheiPhone() {
        XCTAssertEqual(UserProfile(timeZoneIdentifier: "Not/AZone").timeZone, .current)
        XCTAssertEqual(UserProfile(timeZoneIdentifier: "Asia/Kolkata").timeZone.identifier, "Asia/Kolkata")
    }

    func testAutoLockDelays() {
        XCTAssertEqual(AutoLockOption.immediately.seconds, 0)
        XCTAssertEqual(AutoLockOption.oneMinute.seconds, 60)
        XCTAssertEqual(AutoLockOption.fiveMinutes.seconds, 300)
        XCTAssertEqual(AutoLockOption.fifteenMinutes.seconds, 900)
        XCTAssertNil(AutoLockOption.onlyOnLaunch.seconds)
    }

    func testEveryAuthorityModeExplainsItself() {
        XCTAssertEqual(AuthorityMode.allCases.map(\.title), ["Restricted", "Balanced", "Proactive"])
        XCTAssertTrue(AuthorityMode.allCases.allSatisfy { !$0.summary.isEmpty })
    }
}

// MARK: - Auto-lock and password

final class AutoLockRuleTests: XCTestCase {
    func testTheChosenDelayDecidesWhetherTheAppLocks() {
        func locks(after limit: TimeInterval?, away: TimeInterval, faceID: Bool = true) -> Bool {
            AuthStore.shouldRelock(faceIDEnabled: faceID, isActive: true, awayFor: away, after: limit)
        }
        XCTAssertTrue(locks(after: 0, away: 0), "immediately means any trip to the background")
        XCTAssertFalse(locks(after: 300, away: 299))
        XCTAssertTrue(locks(after: 300, away: 300))
        XCTAssertFalse(locks(after: nil, away: 86_400), "'only when opened' never locks on return")
        XCTAssertFalse(locks(after: 0, away: 3_600, faceID: false), "no Face ID, nothing to unlock with")
    }
}

@MainActor
final class PasswordChangeTests: XCTestCase {
    private var keychain: KeychainStore!
    private let email = "owner@example.com"

    override func setUp() {
        keychain = KeychainStore(service: "com.ainanban.tests.\(UUID().uuidString)")
    }

    override func tearDown() {
        for key in ["account", "session", "faceID", "attempts"] { try? keychain.delete(key) }
    }

    private func signedIn() async throws -> AuthStore {
        let store = AuthStore(keychain: keychain)
        try await store.createAccount(email: email, password: "first-password-1")
        return store
    }

    func testTheNewPasswordWorksAndTheOldOneStopsWorking() async throws {
        let store = try await signedIn()
        try await store.changePassword(current: "first-password-1", to: "second-password-2")
        XCTAssertEqual(store.phase, .active, "changing a password does not sign anyone out")

        try store.signOut()
        do {
            try await store.signIn(email: email, password: "first-password-1")
            XCTFail("The old password must no longer work")
        } catch AuthError.wrongCredentials {
            // expected
        }
        try await store.signIn(email: email, password: "second-password-2")
        XCTAssertEqual(store.phase, .active)
    }

    func testRefusesAWrongCurrentPasswordAndKeepsTheOldOne() async throws {
        let store = try await signedIn()
        do {
            try await store.changePassword(current: "not-it-at-all", to: "second-password-2")
            XCTFail("A wrong current password must be refused")
        } catch AuthError.wrongPassword {
            // expected
        }
        try store.signOut()
        try await store.signIn(email: email, password: "first-password-1")
        XCTAssertEqual(store.phase, .active)
    }

    func testRefusesAShortOrUnchangedPassword() async throws {
        let store = try await signedIn()
        do {
            try await store.changePassword(current: "first-password-1", to: "short")
            XCTFail("Too short")
        } catch AuthError.weakPassword {}
        do {
            try await store.changePassword(current: "first-password-1", to: "first-password-1")
            XCTFail("Same password")
        } catch AuthError.samePassword {}
    }

    func testChangingThePasswordCountsTowardsTheAttemptLimit() async throws {
        let store = try await signedIn()
        for _ in 0..<5 {
            do { try await store.changePassword(current: "wrong", to: "second-password-2") } catch AuthError.wrongPassword {}
        }
        do {
            try await store.changePassword(current: "first-password-1", to: "second-password-2")
            XCTFail("Entry must be paused after five wrong passwords")
        } catch AuthError.tooManyAttempts {}
    }
}

// MARK: - Export

final class DataExportTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = try Fixture.temporaryDirectory()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func export(on date: Date = Date(timeIntervalSince1970: 1_795_900_000)) -> DataExport {
        DataExport(
            exportedAt: date,
            appVersion: "0.2.0 (2)",
            account: .init(signInEmail: "asha@example.com"),
            profile: UserProfile(fullName: "Asha Verma", email: "asha@example.com", phone: "555"),
            assistant: AssistantPreferences(),
            secretary: SecretaryPreferences(),
            memory: [MemoryEntry(category: .occupation, detail: "Cardiologist")],
            connectedServices: ["Calendar"],
            settings: SettingsPreferences(),
            supportRequests: []
        )
    }

    func testTheExportHoldsTheOwnersInformationAsReadableJSON() throws {
        let url = try DataExporter.write(export(), in: directory)
        XCTAssertTrue(url.lastPathComponent.hasPrefix("AiNanBan-data-"))
        XCTAssertEqual(url.pathExtension, "json")

        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        for key in ["exportedAt", "appVersion", "profile", "assistant", "secretary", "memory", "connectedServices", "settings", "supportRequests"] {
            XCTAssertNotNil(object[key], key)
        }
        let memory = try XCTUnwrap(object["memory"] as? [[String: Any]])
        XCTAssertEqual(memory.first?["detail"] as? String, "Cardiologist")
    }

    func testTheExportNeverContainsCredentials() throws {
        let url = try DataExporter.write(export(), in: directory)
        let text = try String(contentsOf: url, encoding: .utf8).lowercased()
        for secret in ["salt", "\"hash\"", "session", "token", "faceid"] {
            XCTAssertFalse(text.contains(secret), "the export must not contain \(secret)")
        }
    }

    func testAnEarlierExportIsRemovedSoPersonalDataIsNotLeftBehind() throws {
        let first = try DataExporter.write(export(on: Date(timeIntervalSince1970: 1_700_000_000)), in: directory)
        let second = try DataExporter.write(export(on: Date(timeIntervalSince1970: 1_795_900_000)), in: directory)
        XCTAssertNotEqual(first, second)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))
    }
}

// MARK: - Daily briefing reminder

private final class FakeCentre: NotificationCentre, @unchecked Sendable {
    struct Scheduled: Equatable { let identifier: String; let title: String; let body: String; let hour: Int; let minute: Int }

    private let lock = NSLock()
    private var status: UNAuthorizationStatus
    private let grants: Bool
    private(set) var requests = 0
    private(set) var scheduled: [Scheduled] = []
    private(set) var removed: [[String]] = []
    var failure: Error?

    init(status: UNAuthorizationStatus, grants: Bool = true) {
        self.status = status
        self.grants = grants
    }

    func authorizationStatus() async -> UNAuthorizationStatus { lock.withLock { status } }

    func requestAuthorization() async throws -> Bool {
        lock.withLock {
            requests += 1
            status = grants ? .authorized : .denied
            return grants
        }
    }

    func scheduleDaily(identifier: String, title: String, body: String, hour: Int, minute: Int) async throws {
        if let failure { throw failure }
        lock.withLock { scheduled.append(Scheduled(identifier: identifier, title: title, body: body, hour: hour, minute: minute)) }
    }

    func removePending(identifiers: [String]) { lock.withLock { removed.append(identifiers) } }
}

@MainActor
final class BriefingNotifierTests: XCTestCase {
    private let seven30 = BriefingReminder(isEnabled: true, hour: 7, minute: 30)

    func testSchedulesOneDailyReminderAtTheChosenTime() async {
        let centre = FakeCentre(status: .authorized)
        let applied = await BriefingNotifier(centre: centre).apply(seven30)

        XCTAssertEqual(applied, seven30)
        XCTAssertEqual(centre.scheduled.count, 1)
        XCTAssertEqual(centre.scheduled.first?.identifier, "daily-briefing")
        XCTAssertEqual(centre.scheduled.first?.hour, 7)
        XCTAssertEqual(centre.scheduled.first?.minute, 30)
        XCTAssertEqual(centre.requests, 0, "no prompt when permission was already given")
    }

    func testAsksForPermissionOnlyWhenTheOwnerTurnsItOn() async {
        let centre = FakeCentre(status: .notDetermined, grants: true)
        let notifier = BriefingNotifier(centre: centre)
        _ = await notifier.apply(BriefingReminder(isEnabled: false))
        XCTAssertEqual(centre.requests, 0, "switching off asks nothing")

        let applied = await notifier.apply(seven30)
        XCTAssertEqual(centre.requests, 1)
        XCTAssertTrue(applied.isEnabled)
        XCTAssertEqual(centre.scheduled.count, 1)
    }

    func testTheSwitchComesBackOffWhenPermissionIsRefused() async {
        let centre = FakeCentre(status: .notDetermined, grants: false)
        let notifier = BriefingNotifier(centre: centre)
        let applied = await notifier.apply(seven30)

        XCTAssertFalse(applied.isEnabled, "the toggle must not claim a reminder that is not scheduled")
        XCTAssertTrue(centre.scheduled.isEmpty)
        XCTAssertTrue(notifier.isDenied)
        XCTAssertTrue(notifier.problem?.contains("iOS Settings") == true)
    }

    func testAlreadyDeniedNeverSchedulesAnything() async {
        let centre = FakeCentre(status: .denied)
        let applied = await BriefingNotifier(centre: centre).apply(seven30)
        XCTAssertFalse(applied.isEnabled)
        XCTAssertEqual(centre.requests, 0, "iOS will not prompt again, so we do not pretend to")
        XCTAssertTrue(centre.scheduled.isEmpty)
    }

    func testSwitchingOffRemovesTheScheduledReminder() async {
        let centre = FakeCentre(status: .authorized)
        let notifier = BriefingNotifier(centre: centre)
        _ = await notifier.apply(seven30)
        _ = await notifier.apply(BriefingReminder(isEnabled: false, hour: 7, minute: 30))
        XCTAssertEqual(centre.removed.last, ["daily-briefing"])
    }

    func testASchedulingFailureIsReportedAsItIs() async {
        struct Boom: LocalizedError { var errorDescription: String? { "the centre said no" } }
        let centre = FakeCentre(status: .authorized)
        centre.failure = Boom()
        let notifier = BriefingNotifier(centre: centre)
        let applied = await notifier.apply(seven30)
        XCTAssertFalse(applied.isEnabled)
        XCTAssertTrue(notifier.problem?.contains("the centre said no") == true, notifier.problem ?? "")
    }

    func testTheNotificationTextCarriesNothingPersonal() {
        let text = (BriefingNotifier.title + " " + BriefingNotifier.body).lowercased()
        for personal in ["appointment", "meeting", "call", "@"] { XCTAssertFalse(text.contains(personal)) }
    }
}

// MARK: - Support

final class SupportTests: XCTestCase {
    private func request(diagnostics: String? = nil) -> SupportRequest {
        SupportRequest(
            reference: "ANB-251128-K7Q2M", category: .bug, message: "The chat stopped answering.",
            contactName: "Asha Verma", contactEmail: "asha@example.com", appVersion: "0.2.0 (2)", diagnostics: diagnostics
        )
    }

    func testReferencesAreReadableAndUnique() {
        var generator = SystemRandomNumberGenerator()
        let date = Date(timeIntervalSince1970: 1_795_900_000)
        let references = (0..<500).map { _ in SupportReference.make(now: date, using: &generator) }
        XCTAssertEqual(Set(references).count, references.count, "no two requests share a reference")
        for reference in references {
            XCTAssertNotNil(reference.wholeMatch(of: /ANB-\d{6}-[A-HJKMNP-Z2-9]{5}/), reference)
        }
    }

    func testTheEmailHasTheReferenceInTheSubjectAndTheOwnersWordsInTheBody() {
        let request = request()
        XCTAssertEqual(SupportComposer.subject(for: request), "[ANB-251128-K7Q2M] Bug report")
        let body = SupportComposer.body(for: request)
        XCTAssertTrue(body.contains("The chat stopped answering."))
        XCTAssertTrue(body.contains("Asha Verma <asha@example.com>"))
        XCTAssertTrue(body.contains("App version: 0.2.0 (2)"))
    }

    func testNothingPrivateIsAddedUnlessTheOwnerChoseDiagnostics() {
        XCTAssertFalse(SupportComposer.body(for: request()).contains("Diagnostics"))
        let withDiagnostics = SupportComposer.body(for: request(diagnostics: "iOS: 27.2"))
        XCTAssertTrue(withDiagnostics.contains("Diagnostics (included at the sender's request):"))
        XCTAssertTrue(withDiagnostics.contains("iOS: 27.2"))
    }

    func testDiagnosticsContainOnlyTechnicalFacts() {
        let text = SupportComposer.diagnostics(modelStatus: "installed and working").lowercased()
        for line in ["app version", "ios", "device", "language", "on-device model"] { XCTAssertTrue(text.contains(line), line) }
        for private_ in ["memory", "calendar", "contact", "conversation", "@"] {
            XCTAssertFalse(text.replacingOccurrences(of: "on-device model", with: "").contains(private_), private_)
        }
    }

    func testTheMailLinkAddressesTheSupportMailboxAndEncodesTheMessage() throws {
        let url = try XCTUnwrap(SupportComposer.mailURL(for: request()))
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.scheme, "mailto")
        XCTAssertEqual(components.path, "support@aiforpurepublicuse.ai")
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(items["subject"], "[ANB-251128-K7Q2M] Bug report")
        XCTAssertTrue(items["body"]?.contains("The chat stopped answering.") == true)
        XCTAssertFalse(url.absoluteString.contains(" "), "spaces and newlines are percent-encoded")
    }

    func testEveryCategoryHasATitleAndSubject() {
        XCTAssertEqual(SupportCategory.allCases.map(\.title), ["Report a bug", "Request a feature", "Ask a question", "Share feedback"])
        XCTAssertEqual(Set(SupportCategory.allCases.map(\.subjectLabel)).count, 4)
    }

    @MainActor
    func testRequestsAreKeptNewestFirstAndCanBeMarkedSentAndDeleted() throws {
        let directory = try Fixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SupportStore(fileName: "support.json", defaultValue: [], directory: directory)
        var first = request(); first.reference = "ANB-1"
        var second = request(); second.reference = "ANB-2"
        store.add(first)
        store.add(second)
        XCTAssertEqual(store.value.map(\.reference), ["ANB-2", "ANB-1"])
        XCTAssertEqual(store.value.first?.status, .prepared)

        store.markSent(second.id)
        XCTAssertEqual(store.value.first?.status, .sent)
        XCTAssertEqual(SupportStore(fileName: "support.json", defaultValue: [], directory: directory).value.count, 2, "they are saved")

        store.delete(first.id)
        XCTAssertEqual(store.value.map(\.reference), ["ANB-2"])
    }
}

// MARK: - Avatar, licences, connectors

@MainActor
final class AvatarStoreTests: XCTestCase {
    func testAPictureIsShrunkSavedAndReloaded() async throws {
        let directory = try Fixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let big = UIGraphicsImageRenderer(size: CGSize(width: 1_200, height: 800), format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }())
            .pngData { context in
                UIColor.systemOrange.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 1_200, height: 800))
            }

        let store = AvatarStore(directory: directory)
        XCTAssertNil(store.image)
        try await store.set(imageData: big)
        let size = try XCTUnwrap(store.image).size
        XCTAssertLessThanOrEqual(max(size.width, size.height), AvatarStore.maximumPixels, "stored at 512 pixels or less")
        XCTAssertGreaterThan(size.width, size.height, "the shape is kept")

        XCTAssertNotNil(AvatarStore(directory: directory).image, "it is still there after a restart")
        try store.remove()
        XCTAssertNil(store.image)
        XCTAssertNil(AvatarStore(directory: directory).image, "removing deletes the file")
    }

    func testAFileThatIsNotAPictureIsRefusedWithAReason() async throws {
        let directory = try Fixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AvatarStore(directory: directory)
        do {
            try await store.set(imageData: Data("not a picture".utf8))
            XCTFail("Garbage must not be saved as a picture")
        } catch let error as AvatarError {
            XCTAssertEqual(error, .unreadableImage)
        }
        XCTAssertNil(store.image)
    }
}

final class LicenseTests: XCTestCase {
    func testEveryListedPackageShipsItsFullLicenceText() throws {
        for notice in LicenseNotice.all {
            let text = try XCTUnwrap(notice.text(), "\(notice.name) has no bundled licence text")
            XCTAssertGreaterThan(text.count, 500, notice.name)
            XCTAssertTrue(text.contains("License") || text.contains("LICENSE"), notice.name)
        }
    }

    func testTheGemmaNoticeIsTheExactSentenceTheTermsRequire() {
        XCTAssertEqual(GemmaNotice.sentence, "Gemma is provided under and subject to the Gemma Terms of Use found at gemma.ai/resources/terms")
        XCTAssertEqual(ModelCatalog.gemma3OneBillion.license.termsURL.host, "gemma.ai")
    }
}

final class ConnectorCatalogTests: XCTestCase {
    func testEveryConnectorHasExactlyOneEntry() {
        let ids = ConnectorCatalog.all.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count, "no duplicates")
        XCTAssertEqual(Set(ids), Set(ConnectorID.allCases), "every connector is listed")
    }

    func testOnlyTheThreeAppleConnectorsCanBeConnectedToday() {
        let supported = ConnectorCatalog.all.filter { $0.availability == .supported }.map(\.id)
        XCTAssertEqual(Set(supported), [.contacts, .calendar, .reminders])
    }

    func testEveryUnavailableConnectorSaysWhy() {
        for info in ConnectorCatalog.all {
            if case let .unavailable(reason) = info.availability {
                XCTAssertGreaterThan(reason.count, 20, "\(info.title) needs a real reason")
            }
        }
    }

    func testTheBriefedGoogleAndMicrosoftServicesAreListedByProvider() {
        func titles(_ provider: ConnectorProvider) -> [String] { ConnectorCatalog.all.filter { $0.provider == provider }.map(\.title) }
        XCTAssertEqual(titles(.google), ["Gmail", "Google Calendar", "Google Contacts", "Google Tasks", "Google Drive"])
        XCTAssertEqual(titles(.microsoft), ["Outlook Email", "Outlook Calendar", "Outlook Contacts", "Microsoft To Do", "OneDrive"])
        XCTAssertEqual(titles(.apple), ["Contacts", "Calendar", "Reminders", "Files"])
    }
}
