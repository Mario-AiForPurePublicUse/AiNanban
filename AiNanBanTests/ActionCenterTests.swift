#if targetEnvironment(simulator)
import XCTest
@testable import AiNanBan

/// The action pipeline end to end against in-memory calendar, reminder and contact services.
/// Everything here is simulated data: it shows the pipeline's rules, not behaviour of the real
/// Calendar or Reminders apps (those are checked on a device).
@MainActor
final class ActionHarness {
    let directory: URL
    let calendar: InMemoryCalendarService
    let reminders: InMemoryReminderService
    let contacts: InMemoryContactService
    let commitments: CommitmentStore
    let memory: MemoryStore
    var prefs = SecretaryPreferences()
    var accountKey: String? = "acct-A"
    var authenticated = true
    /// 08:00 on Tuesday 1 December 2026 in New York.
    var now = Date(timeIntervalSince1970: 1_796_130_000)
    let zone = TimeZone(identifier: "America/New_York")!
    var lifetime: TimeInterval = 900
    private(set) var center: ActionCenter!

    init(authority: AuthorityMode = .restricted, relaxApprovals: Bool = false, calendarAccess: CalendarAuthorization = .fullAccess, events: [CalendarEventSummary] = []) throws {
        directory = try Fixture.temporaryDirectory()
        calendar = InMemoryCalendarService(authorization: calendarAccess, events: events)
        reminders = InMemoryReminderService()
        contacts = InMemoryContactService()
        commitments = CommitmentStore(directory: directory)
        memory = MemoryStore(directory: directory)
        prefs.authority = authority
        prefs.workingHours = WorkingHours()
        if relaxApprovals { prefs.requireApproval = [] }
        center = makeCenter()
    }

    private func makeCenter() -> ActionCenter {
        ActionCenter(
            directory: directory,
            services: SecretaryServices(calendar: calendar, reminders: reminders, contacts: contacts, isDemonstration: true),
            commitments: commitments, memory: memory,
            preferences: { [unowned self] in prefs },
            account: { [unowned self] in (authenticated, authenticated ? accountKey : nil) },
            timeZone: { [unowned self] in zone },
            clock: { [unowned self] in now },
            approvalLifetime: lifetime
        )
    }

    /// A new ActionCenter reading the same saved files, as after the app is relaunched.
    func restart() -> ActionCenter {
        center = makeCenter()
        return center
    }

    func at(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    func request(_ tool: String, _ arguments: String) -> ToolRequest {
        guard case let .success(request) = SecretaryTools.registry.validate(#"{"tool":"\#(tool)","arguments":\#(arguments)}"#) else { fatalError("bad test request") }
        return request
    }

    @discardableResult
    func propose(_ tool: String, _ arguments: String, origin: RequestOrigin = .ownerTyped, text: String = "request") async -> ProposalOutcome {
        await center.propose(request(tool, arguments), origin: origin, requestID: UUID(), requestText: text)
    }

    func record(_ outcome: ProposalOutcome, file: StaticString = #filePath, line: UInt = #line) -> ActionRecord {
        switch outcome {
        case let .recorded(record), let .duplicate(record): return record
        default:
            XCTFail("expected a record, got \(outcome)", file: file, line: line)
            fatalError()
        }
    }

    static let eventArguments = #"{"title":"Review","start":"2026-12-02T10:00:00-05:00","duration_minutes":30}"#
    static let reminderArguments = #"{"title":"Call the bank","due":"2026-12-02T09:00:00-05:00"}"#

    func busyEvent(_ from: String, _ to: String) -> CalendarEventSummary {
        CalendarEventSummary(id: UUID().uuidString, title: "Existing", start: at(from), end: at(to), isAllDay: false, isBusy: true, calendarTitle: "Demonstration calendar")
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}

@MainActor
final class ActionCenterTests: XCTestCase {
    // MARK: Approval flow

    func testRestrictedModeWaitsForApprovalThenCreatesAndVerifiesTheEvent() async throws {
        let h = try ActionHarness(authority: .restricted)
        let waiting = h.record(await h.propose("create_event", ActionHarness.eventArguments))
        XCTAssertEqual(waiting.state, .awaitingApproval)
        XCTAssertEqual(waiting.decision.code, "restricted-write")
        XCTAssertEqual(h.calendar.createCount, 0, "nothing is created before the owner approves")
        XCTAssertEqual(h.center.pending.count, 1)

        let doneResult = await h.center.approve(actionID: waiting.id, digest: waiting.digest)

        let done = try XCTUnwrap(doneResult)
        XCTAssertEqual(done.state, .completed)
        XCTAssertEqual(done.evidence?.status, .verified)
        XCTAssertEqual(h.calendar.createCount, 1)
        let stored = try XCTUnwrap(h.calendar.stored.first)
        XCTAssertEqual(stored.summary.title, "Review")
        XCTAssertTrue(stored.notes.contains(ActionMarker.text(for: waiting.id)), "the event carries a marker so it can be found after a crash")
        XCTAssertEqual(done.evidence?.identifier, stored.summary.id)
        XCTAssertTrue(h.center.pending.isEmpty)
    }

    func testTheHistoryRecordsEveryStateInOrder() async throws {
        let h = try ActionHarness()
        let waiting = h.record(await h.propose("create_event", ActionHarness.eventArguments))
        let doneResult = await h.center.approve(actionID: waiting.id, digest: waiting.digest)
        let done = try XCTUnwrap(doneResult)
        XCTAssertEqual(done.history.map(\.state), [.proposed, .awaitingApproval, .approved, .executing, .completed])
        XCTAssertEqual(done.attempt, 1)
    }

    func testBalancedModeBooksAFreeSlotWithoutAskingOnceTheOwnerRelaxesTheRule() async throws {
        let h = try ActionHarness(authority: .balanced, relaxApprovals: true)
        let done = h.record(await h.propose("create_event", ActionHarness.eventArguments))
        XCTAssertEqual(done.state, .completed)
        XCTAssertEqual(done.decision.outcome, .allowed)
        XCTAssertEqual(done.evidence?.status, .verified)
        XCTAssertNil(done.approvalID, "a policy decision, not an approval")
    }

    func testBalancedModeStillAsksByDefaultBecauseTheOwnerRequiresApprovalForAppointments() async throws {
        let h = try ActionHarness(authority: .balanced)
        let proposed1 = h.record(await h.propose("create_event", ActionHarness.eventArguments))
        XCTAssertEqual(proposed1.state, .awaitingApproval)
        XCTAssertEqual(h.calendar.createCount, 0)
    }

    func testRemindersAreAddedImmediatelyInBalancedMode() async throws {
        let h = try ActionHarness(authority: .balanced)
        let done = h.record(await h.propose("create_reminder", ActionHarness.reminderArguments))
        XCTAssertEqual(done.state, .completed)
        XCTAssertEqual(done.evidence?.status, .verified)
        XCTAssertEqual(h.reminders.stored.count, 1)
        XCTAssertTrue(h.reminders.stored[0].notes.contains(ActionMarker.text(for: done.id)))
    }

    func testDecliningCreatesNothing() async throws {
        let h = try ActionHarness()
        let waiting = h.record(await h.propose("create_event", ActionHarness.eventArguments))
        h.center.decline(actionID: waiting.id)
        let after = try XCTUnwrap(h.center.record(waiting.id))
        XCTAssertEqual(after.state, .denied)
        XCTAssertEqual(h.center.approval(for: after)?.status, .declined)
        XCTAssertEqual(h.calendar.createCount, 0)
        let late = await h.center.approve(actionID: waiting.id, digest: waiting.digest)
        XCTAssertEqual(late?.state, .denied, "a declined action cannot be approved afterwards")
        XCTAssertEqual(h.calendar.createCount, 0)
    }

    func testCancellingAPendingActionRevokesItsApproval() async throws {
        let h = try ActionHarness()
        let waiting = h.record(await h.propose("create_event", ActionHarness.eventArguments))
        h.center.cancel(actionID: waiting.id)
        XCTAssertEqual(h.center.record(waiting.id)?.state, .cancelled)
        XCTAssertEqual(h.center.approval(for: waiting)?.status, .revoked)
        XCTAssertTrue(h.center.pending.isEmpty)
    }

    // MARK: Approvals are scoped

    func testAnExpiredApprovalCannotBeUsed() async throws {
        let h = try ActionHarness()
        h.lifetime = 60
        _ = h.restart()
        let waiting = h.record(await h.propose("create_event", ActionHarness.eventArguments))
        h.now = h.now.addingTimeInterval(120)
        let afterResult = await h.center.approve(actionID: waiting.id, digest: waiting.digest)
        let after = try XCTUnwrap(afterResult)
        XCTAssertEqual(after.state, .cancelled)
        XCTAssertEqual(h.center.approval(for: after)?.status, .expired)
        XCTAssertEqual(h.calendar.createCount, 0)
        XCTAssertTrue(h.center.pending.isEmpty)
    }

    func testStaleApprovalsAreSweptAwayEvenIfNobodyTapsThem() async throws {
        let h = try ActionHarness()
        h.lifetime = 60
        _ = h.restart()
        let waiting = h.record(await h.propose("create_event", ActionHarness.eventArguments))
        h.now = h.now.addingTimeInterval(61)
        h.center.expireStale()
        XCTAssertEqual(h.center.record(waiting.id)?.state, .cancelled)
    }

    func testAnApprovalIsBoundToTheExactParametersTheOwnerSaw() async throws {
        let h = try ActionHarness()
        let waiting = h.record(await h.propose("create_event", ActionHarness.eventArguments))
        let other = ProposedAction.createEvent(EventParameters(title: "Something else", start: Date(timeIntervalSince1970: 1), end: Date(timeIntervalSince1970: 2)))
        let afterResult = await h.center.approve(actionID: waiting.id, digest: other.digest)
        let after = try XCTUnwrap(afterResult)
        XCTAssertEqual(after.state, .cancelled, "a different digest voids the approval")
        XCTAssertEqual(h.center.approval(for: after)?.status, .revoked)
        XCTAssertEqual(h.calendar.createCount, 0)
    }

    func testChangedPermissionsVoidAnEarlierApproval() async throws {
        let h = try ActionHarness(authority: .restricted)
        let waiting = h.record(await h.propose("create_event", ActionHarness.eventArguments))
        h.prefs.authority = .balanced
        let afterResult = await h.center.approve(actionID: waiting.id, digest: waiting.digest)
        let after = try XCTUnwrap(afterResult)
        XCTAssertEqual(after.state, .cancelled)
        XCTAssertTrue(after.followUp?.contains("permissions changed") ?? false, after.followUp ?? "")
        XCTAssertEqual(h.calendar.createCount, 0)
    }

    func testRevokingCalendarAccessVoidsAnEarlierApproval() async throws {
        let h = try ActionHarness()
        let waiting = h.record(await h.propose("create_event", ActionHarness.eventArguments))
        h.calendar.authorization = .denied
        let afterResult = await h.center.approve(actionID: waiting.id, digest: waiting.digest)
        let after = try XCTUnwrap(afterResult)
        XCTAssertEqual(after.state, .cancelled)
        XCTAssertEqual(h.calendar.createCount, 0)
    }

    func testAnApprovalWorksOnceAndTheSameCardTappedTwiceDoesNothingMore() async throws {
        let h = try ActionHarness()
        let waiting = h.record(await h.propose("create_event", ActionHarness.eventArguments))
        _ = await h.center.approve(actionID: waiting.id, digest: waiting.digest)
        let againResult = await h.center.approve(actionID: waiting.id, digest: waiting.digest)
        let again = try XCTUnwrap(againResult)
        XCTAssertEqual(again.state, .completed)
        XCTAssertEqual(h.calendar.createCount, 1)
        XCTAssertEqual(h.center.approval(for: again)?.status, .consumed)
    }

    func testTwoApprovalsAtTheSameTimeCreateOneEvent() async throws {
        let h = try ActionHarness()
        let waiting = h.record(await h.propose("create_event", ActionHarness.eventArguments))
        async let first = h.center.approve(actionID: waiting.id, digest: waiting.digest)
        async let second = h.center.approve(actionID: waiting.id, digest: waiting.digest)
        _ = await (first, second)
        XCTAssertEqual(h.calendar.createCount, 1, "concurrent taps never create two events")
        XCTAssertEqual(h.center.record(waiting.id)?.state, .completed)
    }

    func testApprovingFromAnotherAccountOrAfterSigningOutDoesNothing() async throws {
        let h = try ActionHarness()
        let waiting = h.record(await h.propose("create_event", ActionHarness.eventArguments))
        h.authenticated = false
        _ = await h.center.approve(actionID: waiting.id, digest: waiting.digest)
        XCTAssertEqual(h.calendar.createCount, 0)
        h.authenticated = true
        h.accountKey = "acct-B"
        _ = await h.center.approve(actionID: waiting.id, digest: waiting.digest)
        XCTAssertEqual(h.calendar.createCount, 0, "a different account cannot approve this account's action")
        XCTAssertTrue(h.center.records.isEmpty)
    }

    // MARK: Duplicates

    func testTheSameRequestProposedTwiceIsOneAction() async throws {
        let h = try ActionHarness()
        let first = h.record(await h.propose("create_event", ActionHarness.eventArguments))
        guard case let .duplicate(existing) = await h.propose("create_event", ActionHarness.eventArguments) else { return XCTFail("expected a duplicate") }
        XCTAssertEqual(existing.id, first.id)
        XCTAssertEqual(h.center.records.count, 1)
    }

    func testRegeneratingAnAnswerDoesNotRepeatAnActionThatAlreadyHappened() async throws {
        let h = try ActionHarness(authority: .balanced, relaxApprovals: true)
        _ = await h.propose("create_event", ActionHarness.eventArguments, text: "book it")
        // The owner regenerates the reply; the model proposes the same thing again, for a new request.
        guard case .duplicate = await h.propose("create_event", ActionHarness.eventArguments, text: "book it (again)") else { return XCTFail() }
        XCTAssertEqual(h.calendar.createCount, 1)
    }

    func testAFailedActionMayBeAskedForAgainAsANewAction() async throws {
        let h = try ActionHarness(authority: .balanced, relaxApprovals: true)
        h.calendar.failNextCreate = .failed(stage: "Saving the event", underlying: "disk full")
        let failed = h.record(await h.propose("create_event", ActionHarness.eventArguments))
        XCTAssertEqual(failed.state, .failed)
        XCTAssertEqual(failed.failure?.stage, "Saving the event")
        XCTAssertEqual(failed.failure?.message, "disk full", "the real reason is kept")
        XCTAssertEqual(h.calendar.createCount, 0)
        let retry = h.record(await h.propose("create_event", ActionHarness.eventArguments))
        XCTAssertEqual(retry.state, .completed)
        XCTAssertNotEqual(retry.id, failed.id, "a new action, not a re-run of the failed one")
        XCTAssertEqual(h.calendar.createCount, 1)
    }

    func testAnEventAlreadyCreatedByAPreviousAttemptIsNeverCreatedTwice() async throws {
        let h = try ActionHarness(authority: .restricted)
        let waiting = h.record(await h.propose("create_event", ActionHarness.eventArguments))
        _ = await h.center.approve(actionID: waiting.id, digest: waiting.digest)
        XCTAssertEqual(h.calendar.createCount, 1)

        // The same action is approved and executed a second time, as a retry after an uncertain
        // restart might do. The marker it left on the first event is found, so nothing is added.
        try await rewind(h, waiting.id, to: .awaitingApproval, reopeningItsApproval: true)
        let again = h.restart()
        let doneResult = await again.approve(actionID: waiting.id, digest: waiting.digest)
        let done = try XCTUnwrap(doneResult)
        XCTAssertEqual(done.state, .completed)
        XCTAssertEqual(h.calendar.createCount, 1, "no second event")
        XCTAssertEqual(h.calendar.stored.count, 1)
        XCTAssertTrue(done.evidence?.detail.contains("nothing was added twice") ?? false, done.evidence?.detail ?? "")
    }

    func testAnActionApprovedButNeverStartedIsCancelledAtRestartNotRunLater() async throws {
        let h = try ActionHarness(authority: .balanced, relaxApprovals: true)
        let done = h.record(await h.propose("create_reminder", ActionHarness.reminderArguments))
        try await rewind(h, done.id, to: .approved)
        let again = h.restart()
        await again.recoverInterrupted()
        let settled = try XCTUnwrap(again.record(done.id))
        XCTAssertEqual(settled.state, .cancelled)
        XCTAssertTrue(settled.followUp?.contains("Ask me again") ?? false)
        XCTAssertEqual(h.reminders.createCount, 1, "recovery created nothing")
    }

    // MARK: Calendar authorization

    func testWriteOnlyAccessAddsTheEventButAdmitsItCannotCheckIt() async throws {
        let h = try ActionHarness(authority: .restricted, calendarAccess: .writeOnly)
        let waiting = h.record(await h.propose("create_event", ActionHarness.eventArguments))
        XCTAssertEqual(waiting.state, .awaitingApproval)
        let doneResult = await h.center.approve(actionID: waiting.id, digest: waiting.digest)
        let done = try XCTUnwrap(doneResult)
        XCTAssertEqual(done.state, .completed)
        XCTAssertEqual(done.evidence?.status, .unverified, "write-only access cannot read the event back")
        XCTAssertNotNil(done.evidence?.identifier)
        XCTAssertNotNil(done.followUp)
        XCTAssertEqual(h.calendar.createCount, 1)
    }

    func testWriteOnlyAccessCannotClaimAvailability() async throws {
        let h = try ActionHarness(calendarAccess: .writeOnly)
        let refused = h.record(await h.propose("check_availability", #"{"start":"2026-12-02T09:00:00-05:00","end":"2026-12-02T17:00:00-05:00","duration_minutes":30}"#))
        XCTAssertEqual(refused.state, .denied)
        XCTAssertEqual(refused.decision.code, "calendar-read-not-granted")
        XCTAssertNil(h.center.results[refused.id], "no list of free times is invented")
    }

    func testRefusedCalendarAccessIsExplainedAndNothingIsCreated() async throws {
        let h = try ActionHarness(calendarAccess: .denied)
        let refused = h.record(await h.propose("create_event", ActionHarness.eventArguments))
        XCTAssertEqual(refused.state, .denied)
        XCTAssertTrue(refused.followUp?.contains("iOS Settings") ?? false, refused.followUp ?? "")
        XCTAssertEqual(h.calendar.createCount, 0)
    }

    func testAskingForAccessGoesThroughTheServiceAndGrantsNothingByItself() async throws {
        let h = try ActionHarness(calendarAccess: .notDetermined)
        let proposed2 = h.record(await h.propose("create_event", ActionHarness.eventArguments))
        XCTAssertEqual(proposed2.decision.code, "calendar-access-not-requested")
        let granted = await h.center.requestAccess(for: .createEvent)
        XCTAssertTrue(granted)
        XCTAssertEqual(h.calendar.authorization, .writeOnly, "creating needs only write access")
        _ = await h.center.requestAccess(for: .checkAvailability)
        XCTAssertEqual(h.calendar.authorization, .fullAccess, "availability needs full access")
    }

    // MARK: Availability and conflicts

    func testFindingFreeTimeSkipsExistingEventsAndKeepsResultsOutOfStorage() async throws {
        let h = try ActionHarness(events: [])
        h.calendar.add(h.busyEvent("2026-12-02T09:00:00-05:00", "2026-12-02T10:30:00-05:00"))
        let done = h.record(await h.propose("check_availability", #"{"start":"2026-12-02T09:00:00-05:00","end":"2026-12-02T17:00:00-05:00","duration_minutes":30}"#))
        XCTAssertEqual(done.state, .completed)
        guard case let .slots(found)? = h.center.results[done.id] else { return XCTFail() }
        XCTAssertEqual(found.first?.start, h.at("2026-12-02T10:30:00-05:00"))
        XCTAssertFalse(found.contains { $0.start < h.at("2026-12-02T10:30:00-05:00") })
        let restarted = h.restart()
        XCTAssertNil(restarted.results[done.id], "results are shown once and not saved")
    }

    func testAConflictNeedsApprovalEvenWhenBalancedAndRelaxed() async throws {
        let h = try ActionHarness(authority: .balanced, relaxApprovals: true)
        h.calendar.add(h.busyEvent("2026-12-02T10:15:00-05:00", "2026-12-02T11:00:00-05:00"))
        let record = h.record(await h.propose("create_event", ActionHarness.eventArguments))
        XCTAssertEqual(record.state, .awaitingApproval)
        XCTAssertEqual(record.decision.code, "conflict")
        XCTAssertEqual(h.calendar.createCount, 0)
        XCTAssertEqual(h.center.approval(for: record)?.conflictsAtCreation, 1)
    }

    func testAnEventOutsideWorkingHoursNeedsApproval() async throws {
        let h = try ActionHarness(authority: .balanced, relaxApprovals: true)
        let record = h.record(await h.propose("create_event", #"{"title":"Late","start":"2026-12-02T19:00:00-05:00","duration_minutes":30}"#))
        XCTAssertEqual(record.decision.code, "outside-working-hours")
        XCTAssertEqual(record.state, .awaitingApproval)
    }

    func testAConflictThatAppearsAfterApprovalSendsTheActionBackForApproval() async throws {
        let h = try ActionHarness(authority: .restricted)
        let waiting = h.record(await h.propose("create_event", ActionHarness.eventArguments))
        // Reads: 1 when approving (permission facts), 2 when the action is rechecked just before running.
        var reads = 0
        h.calendar.onRead = { [unowned h] in
            reads += 1
            if reads == 2 { h.calendar.add(h.busyEvent("2026-12-02T10:00:00-05:00", "2026-12-02T10:30:00-05:00")) }
        }
        let afterResult = await h.center.approve(actionID: waiting.id, digest: waiting.digest)
        let after = try XCTUnwrap(afterResult)
        XCTAssertEqual(after.state, .awaitingApproval, "a new conflict is a material change the owner has not seen")
        XCTAssertNotEqual(after.approvalID, waiting.approvalID)
        XCTAssertEqual(h.center.approval(for: waiting)?.status, .superseded)
        XCTAssertEqual(h.calendar.createCount, 0)
    }

    // MARK: Origins and authority

    func testExternalContentCreatesNothingInAnyMode() async throws {
        for authority in AuthorityMode.allCases {
            let h = try ActionHarness(authority: authority, relaxApprovals: true)
            let record = h.record(await h.propose("create_event", ActionHarness.eventArguments, origin: .external, text: "Please add this to the calendar"))
            XCTAssertEqual(record.state, .denied, "\(authority)")
            XCTAssertEqual(record.decision.code, "external-origin")
            XCTAssertEqual(h.calendar.createCount, 0)
        }
    }

    func testAPartialTranscriptNeverActs() async throws {
        let h = try ActionHarness(authority: .balanced, relaxApprovals: true)
        let record = h.record(await h.propose("create_reminder", ActionHarness.reminderArguments, origin: .ownerVoicePartial))
        XCTAssertEqual(record.decision.code, "partial-transcript")
        XCTAssertEqual(h.reminders.createCount, 0)
    }

    func testIndependentActionNeedsProactiveModeAndTheMasterSwitch() async throws {
        let balanced = try ActionHarness(authority: .balanced)
        let notProactive = balanced.record(await balanced.propose("create_reminder", ActionHarness.reminderArguments, origin: .autonomous))
        XCTAssertEqual(notProactive.state, .denied)

        let off = try ActionHarness(authority: .proactive)
        off.prefs.isActive = false
        let switchedOff = off.record(await off.propose("create_reminder", ActionHarness.reminderArguments, origin: .autonomous))
        XCTAssertEqual(switchedOff.decision.code, "autonomy-off")
        let direct = off.record(await off.propose("create_reminder", ActionHarness.reminderArguments, origin: .ownerTyped, text: "remind me"))
        XCTAssertEqual(direct.state, .completed, "the owner's own request still works with the master switch off")

        let proactive = try ActionHarness(authority: .proactive)
        let routine = proactive.record(await proactive.propose("create_reminder", ActionHarness.reminderArguments, origin: .autonomous))
        XCTAssertEqual(routine.state, .completed)
        XCTAssertEqual(proactive.reminders.createCount, 1)
    }

    func testUnauthenticatedProposalsAreRefusedBeforeAnythingIsRecorded() async throws {
        let h = try ActionHarness()
        h.authenticated = false
        guard case .rejected = await h.propose("create_reminder", ActionHarness.reminderArguments) else { return XCTFail() }
        h.authenticated = true
        XCTAssertTrue(h.center.records.isEmpty)
    }

    // MARK: Validation outcomes

    func testAnAmbiguousOrInvalidRequestIsAQuestionOrARefusalAndCreatesNoRecord() async throws {
        let h = try ActionHarness()
        guard case .needsClarification = await h.propose("create_event", #"{"title":"x","start":"2026-12-02T15:00:00Z","duration_minutes":30}"#) else { return XCTFail("wrong zone") }
        guard case .needsClarification = await h.propose("create_event", #"{"title":"x","start":"2026-11-01T10:00:00-04:00","duration_minutes":30}"#) else { return XCTFail("the past") }
        XCTAssertTrue(h.center.records.isEmpty)
    }

    func testAnAmbiguousContactIsAQuestionAndAnExactMatchIsLinked() async throws {
        let h = try ActionHarness(authority: .balanced)
        guard case let .needsClarification(question) = await h.propose("create_commitment", #"{"description":"Send the deck","contact":"Priya"}"#) else { return XCTFail() }
        XCTAssertTrue(question.contains("Priya Shah") && question.contains("Priya Nair"), question)

        let linked = h.record(await h.propose("create_commitment", #"{"description":"Send the deck","contact":"Priya Shah"}"#))
        XCTAssertEqual(linked.state, .completed)
        XCTAssertEqual(h.commitments.items.first?.contactIdentifier, "demo-priya-shah")

        let stranger = h.record(await h.propose("create_commitment", #"{"description":"Call back","contact":"Nobody Known"}"#))
        XCTAssertEqual(stranger.state, .completed)
        XCTAssertNil(h.commitments.items.last?.contactIdentifier, "an unknown name is kept as typed, not attached to anyone")
    }

    // MARK: Commitments, callbacks, memory

    func testCommitmentsAndCallbacksAreSavedOnceAndTrackedUntilDone() async throws {
        let h = try ActionHarness(authority: .balanced)
        let commitment = h.record(await h.propose("create_commitment", #"{"description":"Send the report","due":"2026-12-04T17:00:00-05:00"}"#))
        let callback = h.record(await h.propose("request_callback", #"{"name":"Sam Rivera","phone":"+1 555 010 0199"}"#))
        XCTAssertEqual([commitment.state, callback.state], [.completed, .completed])
        XCTAssertEqual(h.commitments.open.count, 2)
        XCTAssertEqual(h.commitments.open.first?.kind, .commitment, "sorted by due date")
        let id = try XCTUnwrap(h.commitments.items.first?.id)
        h.commitments.setStatus(.done, for: id)
        XCTAssertEqual(h.commitments.open.count, 1)
        // Adding from the same action again returns the record that exists.
        XCTAssertNotNil(h.commitments.add(from: commitment.action, actionID: commitment.id))
        XCTAssertEqual(h.commitments.items.count, 2)
    }

    func testMemoryIsOnlyStoredAfterTheOwnerConfirmsAndIsMarkedAsConfirmed() async throws {
        let h = try ActionHarness(authority: .proactive)
        let waiting = h.record(await h.propose("propose_memory", #"{"text":"Prefers morning meetings","category":"preference"}"#, origin: .autonomous))
        XCTAssertEqual(waiting.state, .awaitingApproval, "even Proactive mode asks before remembering")
        XCTAssertTrue(h.memory.entries.isEmpty, "an unconfirmed guess is not stored")
        let doneResult = await h.center.approve(actionID: waiting.id, digest: waiting.digest)
        let done = try XCTUnwrap(doneResult)
        XCTAssertEqual(done.state, .completed)
        let entry = try XCTUnwrap(h.memory.entries.first)
        XCTAssertEqual(entry.provenance, .confirmedFromConversation)
        XCTAssertEqual(entry.category, .preference)
        XCTAssertTrue(entry.provenance.isConfirmed)
    }

    func testReadsReturnResultsOnceAndStorePrivateDataNowhere() async throws {
        let h = try ActionHarness(authority: .restricted)
        let found = h.record(await h.propose("search_contacts", #"{"query":"Priya"}"#))
        XCTAssertEqual(found.state, .completed, "a direct read needs no approval")
        guard case let .contacts(matches)? = h.center.results[found.id] else { return XCTFail() }
        XCTAssertEqual(matches.count, 2)
        let file = try String(contentsOf: h.directory.appending(path: "actions.json"), encoding: .utf8)
        XCTAssertFalse(file.contains("Shah") || file.contains("Nair"), "the saved record holds no contact names from the results")
        XCTAssertFalse(file.contains("555"), "the saved record holds no phone numbers")
        XCTAssertFalse(file.contains("Demonstration Ltd"), "or organisations")
    }

    func testRetrievingMemoryUsesTheOwnersNotes() async throws {
        let h = try ActionHarness()
        h.memory.add(MemoryEntry(category: .relationship, title: "Priya", detail: "Sister. Lives in Chennai."))
        let done = h.record(await h.propose("retrieve_memory", #"{"query":"Priya"}"#))
        guard case let .memory(notes)? = h.center.results[done.id] else { return XCTFail() }
        XCTAssertEqual(notes.first?.title, "Priya")
    }

    // MARK: Persistence, recovery and isolation

    func testRecordsSurviveARestartWithTheirStatesAndEvidence() async throws {
        let h = try ActionHarness()
        let waiting = h.record(await h.propose("create_event", ActionHarness.eventArguments))
        let doneResult = await h.center.approve(actionID: waiting.id, digest: waiting.digest)
        let done = try XCTUnwrap(doneResult)
        let again = h.restart()
        let restored = try XCTUnwrap(again.record(done.id))
        XCTAssertEqual(restored.state, .completed)
        XCTAssertEqual(restored.evidence, done.evidence)
        XCTAssertEqual(restored.history, done.history)
        XCTAssertTrue(restored.isDemonstration)
    }

    func testAnActionThatWasRunningWhenTheAppStoppedIsFoundAndNotRunAgain() async throws {
        let h = try ActionHarness(authority: .balanced, relaxApprovals: true)
        let done = h.record(await h.propose("create_event", ActionHarness.eventArguments))
        XCTAssertEqual(h.calendar.createCount, 1)
        try await rewind(h, done.id, to: .executing)

        let again = h.restart()
        await again.recoverInterrupted()
        let settled = try XCTUnwrap(again.record(done.id))
        XCTAssertEqual(settled.state, .completed)
        XCTAssertEqual(settled.evidence?.status, .verified)
        XCTAssertEqual(h.calendar.createCount, 1, "it is found, never created a second time")
        XCTAssertEqual(Array(settled.history.map(\.state).suffix(3)), [.outcomeUncertain, .awaitingReconciliation, .completed])
    }

    func testAnActionThatNeverHappenedIsReportedAsNotCreatedAndNotRetriedAutomatically() async throws {
        let h = try ActionHarness(authority: .balanced, relaxApprovals: true)
        let done = h.record(await h.propose("create_event", ActionHarness.eventArguments))
        try await rewind(h, done.id, to: .executing, removingTheCreatedItem: true)
        XCTAssertEqual(h.calendar.stored.count, 0)

        let again = h.restart()
        await again.recoverInterrupted()
        let settled = try XCTUnwrap(again.record(done.id))
        XCTAssertEqual(settled.state, .failed)
        XCTAssertEqual(settled.failure?.code, "not-created")
        XCTAssertTrue(settled.followUp?.contains("safe to ask me again") ?? false)
        XCTAssertEqual(h.calendar.createCount, 1, "nothing was created by recovery: an uncertain outcome is never blindly retried")
        XCTAssertEqual(h.calendar.stored.count, 0)
    }

    func testWhenTheOutcomeCannotBeCheckedTheOwnerDecides() async throws {
        let h = try ActionHarness(authority: .restricted, calendarAccess: .writeOnly)
        let waiting = h.record(await h.propose("create_event", ActionHarness.eventArguments))
        let doneResult = await h.center.approve(actionID: waiting.id, digest: waiting.digest)
        let done = try XCTUnwrap(doneResult)
        try await rewind(h, done.id, to: .executing)

        let again = h.restart()
        await again.recoverInterrupted()
        let uncertain = try XCTUnwrap(again.record(done.id))
        XCTAssertEqual(uncertain.state, .awaitingReconciliation, "write-only access cannot look, so it waits")
        XCTAssertNotNil(uncertain.followUp)

        again.resolveManually(actionID: done.id, happened: false)
        XCTAssertEqual(again.record(done.id)?.state, .failed)
        XCTAssertEqual(again.record(done.id)?.failure?.code, "owner-says-no")
    }

    func testAnUncertainCommitmentIsReconciledAgainstTheStore() async throws {
        let h = try ActionHarness(authority: .balanced)
        let done = h.record(await h.propose("create_commitment", #"{"description":"Send the report"}"#))
        try await rewind(h, done.id, to: .executing)
        let again = h.restart()
        await again.recoverInterrupted()
        XCTAssertEqual(again.record(done.id)?.state, .completed, "the commitment record exists, so it did happen")
        XCTAssertEqual(h.commitments.items.count, 1)
    }

    func testAnotherAccountsRecordsAreNeverShownAndAreSetAsideNotDeleted() async throws {
        let h = try ActionHarness()
        try h.center.adopt(accountKey: "acct-A")
        let waiting = h.record(await h.propose("create_event", ActionHarness.eventArguments))
        XCTAssertEqual(h.center.records.count, 1)

        h.accountKey = "acct-B"
        XCTAssertTrue(h.center.records.isEmpty, "the other account's records are invisible")
        let adoption = try h.center.adopt(accountKey: "acct-B")
        guard case let .quarantined(name?) = adoption else { return XCTFail("\(adoption)") }
        XCTAssertTrue(name.hasPrefix("actions.json.other-account-"))
        let kept = try FileManager.default.contentsOfDirectory(atPath: h.directory.path)
        XCTAssertTrue(kept.contains(name), "the data is kept, not deleted")

        h.accountKey = "acct-A"
        XCTAssertNil(h.center.record(waiting.id), "and it does not come back for the first account either")
    }

    func testTheSameAccountIsRecognisedAfterARestart() async throws {
        let h = try ActionHarness()
        try h.center.adopt(accountKey: "acct-A")
        _ = await h.propose("create_reminder", ActionHarness.reminderArguments)
        let again = h.restart()
        XCTAssertEqual(try again.adopt(accountKey: "acct-A"), .matched)
        XCTAssertEqual(again.records.count, 1)
    }

    func testAnOldOrPartialActionFileStillLoads() throws {
        let decoded = try JSONDecoder().decode(ActionLedger.self, from: Data(#"{"schema":1}"#.utf8))
        XCTAssertTrue(decoded.actions.isEmpty)
        XCTAssertNil(decoded.ownerKey)
        XCTAssertEqual(try JSONDecoder().decode(ActionLedger.self, from: Data("{}".utf8)).schema, 1)
    }

    // MARK: Demonstration

    func testEveryRecordMadeAgainstTheSimulatorsServicesIsLabelledAsDemonstration() async throws {
        let h = try ActionHarness(authority: .balanced)
        XCTAssertTrue(h.center.isDemonstration)
        let proposed3 = h.record(await h.propose("create_reminder", ActionHarness.reminderArguments))
        XCTAssertTrue(proposed3.isDemonstration)
    }

    // MARK: Helpers

    /// Edits the saved ledger as a crash would leave it: the action stuck in an earlier state.
    private func rewind(_ h: ActionHarness, _ id: UUID, to state: ActionState, removingTheCreatedItem: Bool = false, reopeningItsApproval: Bool = false) async throws {
        let file = PersistedValue<ActionLedger>(fileName: "actions.json", defaultValue: ActionLedger(), directory: h.directory)
        guard let index = file.value.actions.firstIndex(where: { $0.id == id }) else { return XCTFail("no such action") }
        file.value.actions[index].state = state
        file.value.actions[index].evidence = nil
        if reopeningItsApproval, let approvalID = file.value.actions[index].approvalID,
           let approvalIndex = file.value.approvals.firstIndex(where: { $0.id == approvalID }) {
            file.value.approvals[approvalIndex].status = .pending
            file.value.approvals[approvalIndex].expiresAt = h.now.addingTimeInterval(900)
        }
        if removingTheCreatedItem { h.calendar.removeAll() }
    }
}
#endif
