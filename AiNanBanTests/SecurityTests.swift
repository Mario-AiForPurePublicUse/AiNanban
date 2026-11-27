import XCTest
@testable import AiNanBan

final class AttemptLimiterTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 1_000_000)

    func testFourWrongPasswordsDoNotLock() {
        var limiter = AttemptLimiter()
        for _ in 0..<4 { limiter.recordFailure(now: now) }
        XCTAssertNil(limiter.retryAfter(now: now))
    }

    func testTheFifthWrongPasswordLocksForThirtySeconds() {
        var limiter = AttemptLimiter()
        for _ in 0..<5 { limiter.recordFailure(now: now) }
        XCTAssertEqual(limiter.retryAfter(now: now), 30)
        XCTAssertEqual(limiter.retryAfter(now: now.addingTimeInterval(10)), 20)
        XCTAssertNil(limiter.retryAfter(now: now.addingTimeInterval(31)), "the lock expires")
    }

    func testEachFurtherWrongPasswordDoublesTheWaitUpToAQuarterHour() {
        var limiter = AttemptLimiter()
        var waits: [TimeInterval] = []
        for _ in 0..<12 {
            limiter.recordFailure(now: now)
            waits.append(limiter.retryAfter(now: now) ?? 0)
        }
        XCTAssertEqual(Array(waits[4...8]), [30, 60, 120, 240, 480])
        XCTAssertEqual(waits[9...].max(), 900, "the wait never exceeds 15 minutes")
    }

    func testSurvivesBeingSavedAndLoaded() throws {
        var limiter = AttemptLimiter()
        for _ in 0..<5 { limiter.recordFailure(now: now) }
        let decoded = try JSONDecoder().decode(AttemptLimiter.self, from: JSONEncoder().encode(limiter))
        XCTAssertEqual(decoded, limiter)
    }
}

@MainActor
final class AuthSecurityTests: XCTestCase {
    private var keychain: KeychainStore!
    private let email = "owner@example.com"
    private let password = "correct-horse-1"

    override func setUp() {
        keychain = KeychainStore(service: "com.ainanban.tests.\(UUID().uuidString)")
    }

    override func tearDown() {
        for key in ["account", "session", "faceID", "attempts"] { try? keychain.delete(key) }
    }

    private func signedOutStore() async throws -> AuthStore {
        let store = AuthStore(keychain: keychain)
        try await store.createAccount(email: email, password: password)
        try store.signOut()
        return store
    }

    private func wrongSignIns(_ count: Int, on store: AuthStore) async {
        for _ in 0..<count {
            do {
                try await store.signIn(email: email, password: "wrong-password")
                XCTFail("A wrong password must not sign in")
            } catch AuthError.wrongCredentials {
                // expected
            } catch {
                XCTFail("Unexpected error \(error)")
            }
        }
    }

    func testPasswordEntryLocksAfterFiveWrongPasswordsEvenForTheRightOne() async throws {
        let store = try await signedOutStore()
        await wrongSignIns(5, on: store)

        do {
            try await store.signIn(email: email, password: password)
            XCTFail("The correct password must still be refused during the lock")
        } catch let AuthError.tooManyAttempts(retryAfter) {
            XCTAssertGreaterThan(retryAfter, 25)
            XCTAssertLessThanOrEqual(retryAfter, 30)
        }
        XCTAssertEqual(store.phase, .signedOut)
    }

    func testTheLockSurvivesRestartingTheApp() async throws {
        let first = try await signedOutStore()
        await wrongSignIns(5, on: first)

        let relaunched = AuthStore(keychain: keychain)
        do {
            try await relaunched.signIn(email: email, password: password)
            XCTFail("Quitting the app must not clear the lock")
        } catch AuthError.tooManyAttempts {
            // expected
        }
    }

    func testACorrectPasswordClearsTheCount() async throws {
        let store = try await signedOutStore()
        await wrongSignIns(4, on: store)
        try await store.signIn(email: email, password: password)
        try store.signOut()

        await wrongSignIns(4, on: store)
        try await store.signIn(email: email, password: password)
        XCTAssertEqual(store.phase, .active, "four wrong attempts after a success are not five in a row")
    }

    func testThePasswordCheckBeforeDeletionIsLimitedToo() async throws {
        let store = AuthStore(keychain: keychain)
        try await store.createAccount(email: email, password: password)

        for _ in 0..<5 {
            do {
                try await store.confirmPassword("wrong-password")
                XCTFail("A wrong password must not confirm")
            } catch AuthError.wrongPassword {
                // expected
            }
        }
        do {
            try await store.confirmPassword(password)
            XCTFail("Confirmation must be locked")
        } catch AuthError.tooManyAttempts {
            // expected
        }
    }

    func testDeletingTheAccountClearsTheLock() async throws {
        let store = try await signedOutStore()
        await wrongSignIns(5, on: store)
        try store.deleteAccount()

        try await store.createAccount(email: email, password: password)
        XCTAssertEqual(store.phase, .active)
        try store.signOut()
        try await store.signIn(email: email, password: password)
        XCTAssertEqual(store.phase, .active, "a new account starts with a clean count")
    }

    func testTheLockMessageSaysHowLongToWait() {
        let message = AuthError.tooManyAttempts(retryAfter: 30).errorDescription ?? ""
        XCTAssertTrue(message.contains("30 seconds"), message)
    }

    func testRelocksOnlyWhenFaceIDIsOnTheAppIsOpenAndTheOwnerWasAway() {
        let limit = AuthStore.relockAfterAway
        XCTAssertTrue(AuthStore.shouldRelock(faceIDEnabled: true, isActive: true, awayFor: limit))
        XCTAssertFalse(AuthStore.shouldRelock(faceIDEnabled: true, isActive: true, awayFor: limit - 1), "a quick glance away does not lock")
        XCTAssertFalse(AuthStore.shouldRelock(faceIDEnabled: false, isActive: true, awayFor: 3_600), "without Face ID there is nothing to unlock with")
        XCTAssertFalse(AuthStore.shouldRelock(faceIDEnabled: true, isActive: false, awayFor: 3_600), "a signed-out app has nothing to lock")
    }

    func testLockIfAwayLeavesAnAppWithoutFaceIDOpen() async throws {
        let store = AuthStore(keychain: keychain)
        try await store.createAccount(email: email, password: password)
        store.lockIfAway(for: 3_600)
        XCTAssertEqual(store.phase, .active)
    }
}

final class DownloadSecurityTests: XCTestCase {
    private var root: URL!
    private var storage: ModelStorage!

    override func setUpWithError() throws {
        root = try Fixture.temporaryDirectory()
        storage = ModelStorage(root: root)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func downloader() -> ModelDownloader {
        var downloader = ModelDownloader(storage: storage)
        downloader.retryDelays = [.milliseconds(1)]
        downloader.makeConfiguration = { _ in StubProtocol.configuration() }
        return downloader
    }

    func testRefusesARedirectToAnUnencryptedAddressAndNeverLeaksItsToken() async throws {
        StubProtocol.reset { _ in .init(redirectTo: URL(string: "http://insecure.example.com/file?signature=SECRET-TOKEN")!) }
        do {
            try await downloader().download(Fixture.model(), allowsCellular: false, callbacks: .init())
            XCTFail("A downgrade to HTTP must fail the download")
        } catch let failure as TransferFailure {
            XCTAssertEqual(failure.code, "insecure-redirect")
            XCTAssertTrue(failure.detail.contains("insecure.example.com"))
            XCTAssertFalse(failure.detail.contains("SECRET-TOKEN"), "signed tokens never reach error messages")
            XCTAssertFalse(failure.isTransient, "a downgrade is not retried")
        }
    }

    func testRefusesFileNamesThatEscapeTheModelFolder() async throws {
        StubProtocol.reset(StubProtocol.honestServer)
        let evil = ApprovedModel(
            id: "evil", displayName: "Evil", repository: "x/y", revision: String(repeating: "a", count: 40),
            files: [ModelFileSpec(path: "../../escape.json", bytes: 1, sha256: String(repeating: "0", count: 64))],
            minimumMemoryBytes: 1, license: Fixture.model().license
        )
        do {
            try await downloader().download(evil, allowsCellular: false, callbacks: .init())
            XCTFail("A path outside the model folder must be refused")
        } catch let failure as TransferFailure {
            XCTAssertEqual(failure.code, "unsafe-path")
        }
        XCTAssertTrue(StubProtocol.requests.isEmpty, "nothing is fetched for an unsafe path")
    }

    func testPathSafetyRules() {
        func safe(_ path: String) -> Bool { ModelFileSpec(path: path, bytes: 1, sha256: "").hasSafePath }
        XCTAssertTrue(safe("model.safetensors"))
        XCTAssertTrue(safe("sub/dir/config.json"))
        XCTAssertFalse(safe(""))
        XCTAssertFalse(safe("/etc/passwd"))
        XCTAssertFalse(safe("../config.json"))
        XCTAssertFalse(safe("a/../../b"))
    }

    func testEveryApprovedModelUsesSafePaths() {
        for model in ModelCatalog.approved {
            XCTAssertTrue(model.files.allSatisfy(\.hasSafePath), model.id)
        }
    }

    func testTheDownloadSessionCarriesNoIdentityAndStaysOffMeteredNetworks() {
        let strict = ModelDownloader.defaultConfiguration(allowsCellular: false)
        XCTAssertFalse(strict.httpShouldSetCookies)
        XCTAssertNil(strict.httpCookieStorage)
        XCTAssertNil(strict.urlCredentialStorage)
        XCTAssertNil(strict.urlCache)
        XCTAssertEqual(strict.tlsMinimumSupportedProtocolVersion, .TLSv12)
        XCTAssertTrue(strict.waitsForConnectivity)
        XCTAssertFalse(strict.allowsCellularAccess)
        XCTAssertFalse(strict.allowsExpensiveNetworkAccess)
        XCTAssertFalse(strict.allowsConstrainedNetworkAccess)

        let allowed = ModelDownloader.defaultConfiguration(allowsCellular: true)
        XCTAssertTrue(allowed.allowsCellularAccess)
        XCTAssertTrue(allowed.allowsExpensiveNetworkAccess)
        XCTAssertNil(allowed.httpCookieStorage, "allowing cellular never turns identity back on")
    }
}
