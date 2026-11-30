import XCTest
@testable import AiNanBan

/// Every row of the permission matrix in docs/permissions.md. The engine is a pure function, so each
/// row is one call.
final class PermissionEngineTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_796_220_000)

    private var event: ProposedAction { .createEvent(EventParameters(title: "Review", start: start, end: start.addingTimeInterval(1800))) }
    private var reminder: ProposedAction { .createReminder(ReminderParameters(title: "Call")) }
    private var commitment: ProposedAction { .createCommitment(CommitmentParameters(description: "Send the report")) }
    private var callback: ProposedAction { .requestCallback(CallbackParameters(name: "Sam")) }
    private var memory: ProposedAction { .proposeMemory(text: "Prefers mornings", category: nil) }
    private var contactSearch: ProposedAction { .searchContacts(query: "Priya") }
    private var availability: ProposedAction { .checkAvailability(start: start, end: start.addingTimeInterval(7200), durationMinutes: 30) }

    private func facts(
        calendar: CalendarAuthorization = .fullAccess, reminders: SystemAccess = .granted, contacts: SystemAccess = .granted,
        availability: ActionFacts.Availability = .free, inHours: Bool = true, writable: Bool = true
    ) -> ActionFacts {
        ActionFacts(calendar: calendar, reminders: reminders, contacts: contacts, availability: availability, withinWorkingHours: inHours, targetCalendarWritable: writable)
    }

    private func context(
        _ authority: AuthorityMode, master: Bool = true, approvals: Set<ApprovalAction> = [], authenticated: Bool = true, facts: ActionFacts? = nil
    ) -> PermissionContext {
        PermissionContext(isAuthenticated: authenticated, authority: authority, masterSwitchOn: master, requireApproval: approvals, facts: facts ?? self.facts())
    }

    private func decide(_ action: ProposedAction, _ origin: RequestOrigin, _ context: PermissionContext) -> PermissionDecision {
        PermissionEngine.decide(action, origin: origin, context: context)
    }

    private func assertAllowed(_ decision: PermissionDecision, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        guard case .allowed = decision else { return XCTFail("expected allowed, got \(decision). \(message)", file: file, line: line) }
    }
    private func assertApproval(_ decision: PermissionDecision, _ code: String? = nil, file: StaticString = #filePath, line: UInt = #line) {
        guard case let .requiresApproval(reason) = decision else { return XCTFail("expected requiresApproval, got \(decision)", file: file, line: line) }
        if let code { XCTAssertEqual(reason.code, code, file: file, line: line) }
    }
    private func assertDenied(_ decision: PermissionDecision, _ code: String? = nil, file: StaticString = #filePath, line: UInt = #line) {
        guard case let .denied(reason) = decision else { return XCTFail("expected denied, got \(decision)", file: file, line: line) }
        if let code { XCTAssertEqual(reason.code, code, file: file, line: line) }
    }

    // MARK: Identity and origin come first

    func testNothingHappensWithoutAnAuthenticatedOwner() {
        for authority in AuthorityMode.allCases {
            for action in [contactSearch, reminder, event, memory] {
                assertDenied(decide(action, .ownerTyped, context(authority, authenticated: false)), "not-authenticated")
            }
        }
    }

    func testExternalContentCanNeverRequestAnyActionInAnyMode() {
        for authority in AuthorityMode.allCases {
            for master in [true, false] {
                for kind in ActionKind.allCases {
                    let action = sample(kind)
                    assertDenied(decide(action, .external, context(authority, master: master)), "external-origin")
                }
            }
        }
    }

    func testAPartialTranscriptNeverActs() {
        for authority in AuthorityMode.allCases {
            for kind in ActionKind.allCases {
                assertDenied(decide(sample(kind), .ownerVoicePartial, context(authority)), "partial-transcript")
            }
        }
    }

    func testAFinishedSpokenRequestIsTreatedLikeATypedOne() {
        for authority in AuthorityMode.allCases {
            for kind in ActionKind.allCases {
                XCTAssertEqual(
                    decide(sample(kind), .ownerVoiceFinal, context(authority)),
                    decide(sample(kind), .ownerTyped, context(authority)), "\(authority) \(kind)"
                )
            }
        }
    }

    // MARK: Restricted

    func testRestrictedLetsTheOwnerReadButChecksBeforeAnyWrite() {
        let c = context(.restricted)
        for read in [contactSearch, availability, .readCalendar(start: start, end: start.addingTimeInterval(3600)), .readReminders(dueBefore: nil, list: nil), .retrieveMemory(query: "x")] {
            assertAllowed(decide(read, .ownerTyped, c), "\(read.kind)")
        }
        for write in [event, reminder, commitment, callback, memory] {
            assertApproval(decide(write, .ownerTyped, c))
        }
    }

    func testRestrictedNeverActsOnItsOwn() {
        for kind in ActionKind.allCases {
            assertDenied(decide(sample(kind), .autonomous, context(.restricted)), "autonomy-needs-proactive")
        }
    }

    // MARK: Balanced

    func testBalancedDoesLowRiskRoutineWritesTheOwnerAskedFor() {
        let c = context(.balanced)
        for write in [reminder, commitment, callback] { assertAllowed(decide(write, .ownerTyped, c), "\(write.kind)") }
    }

    func testBalancedNeverRemembersWithoutConfirmation() {
        assertApproval(decide(memory, .ownerTyped, context(.balanced)), "memory-needs-confirmation")
    }

    func testBalancedBooksAnEventOnlyWhenEveryLowRiskConditionIsVerified() {
        assertAllowed(decide(event, .ownerTyped, context(.balanced)))
        assertApproval(decide(event, .ownerTyped, context(.balanced, facts: facts(availability: .conflicts(1)))), "conflict")
        assertApproval(decide(event, .ownerTyped, context(.balanced, facts: facts(availability: .conflicts(3)))), "conflict")
        assertApproval(decide(event, .ownerTyped, context(.balanced, facts: facts(availability: .unknown))), "availability-unknown")
        assertApproval(decide(event, .ownerTyped, context(.balanced, facts: facts(calendar: .writeOnly, availability: .unknown))), "availability-unknown")
        assertApproval(decide(event, .ownerTyped, context(.balanced, facts: facts(inHours: false))), "outside-working-hours")
        assertDenied(decide(event, .ownerTyped, context(.balanced, facts: facts(writable: false))), "calendar-not-writable")
    }

    func testTheOwnersOwnRuleToApproveAppointmentsAlwaysWins() {
        for authority in [AuthorityMode.balanced, .proactive] {
            assertApproval(decide(event, .ownerTyped, context(authority, approvals: [.acceptAppointments])), "owner-requires-approval")
        }
    }

    func testBalancedNeverActsOnItsOwn() {
        for kind in ActionKind.allCases {
            assertDenied(decide(sample(kind), .autonomous, context(.balanced)), "autonomy-needs-proactive")
        }
    }

    // MARK: Proactive

    func testProactiveActsOnItsOwnOnlyWithTheMasterSwitchOn() {
        for kind in ActionKind.allCases {
            assertDenied(decide(sample(kind), .autonomous, context(.proactive, master: false)), "autonomy-off")
        }
    }

    func testProactiveDoesRoutineWorkOnItsOwn() {
        let c = context(.proactive)
        for routine in [contactSearch, reminder, commitment, callback, availability] {
            assertAllowed(decide(routine, .autonomous, c), "\(routine.kind)")
        }
        assertAllowed(decide(event, .autonomous, c), "a free event within hours")
    }

    func testProactiveStillAsksForEventsThatAreNotClearlyRoutine() {
        assertApproval(decide(event, .autonomous, context(.proactive, facts: facts(availability: .conflicts(1)))), "conflict")
        assertApproval(decide(event, .autonomous, context(.proactive, facts: facts(inHours: false))), "outside-working-hours")
        assertApproval(decide(event, .autonomous, context(.proactive, approvals: [.acceptAppointments])), "owner-requires-approval")
    }

    func testProactiveNeverRemembersOnItsOwn() {
        assertApproval(decide(memory, .autonomous, context(.proactive)), "memory-needs-confirmation")
    }

    func testTheMasterSwitchOffKeepsTheOwnersDirectRequestsWorking() {
        // It disables independent action only. What the owner asks for follows the authority mode.
        for authority in AuthorityMode.allCases {
            let c = context(authority, master: false)
            assertAllowed(decide(contactSearch, .ownerTyped, c))
            XCTAssertEqual(decide(reminder, .ownerTyped, c), decide(reminder, .ownerTyped, context(authority)))
        }
    }

    // MARK: Connectors

    func testAvailabilityNeedsFullCalendarAccessNotWriteOnly() {
        for authority in AuthorityMode.allCases {
            assertAllowed(decide(availability, .ownerTyped, context(authority, facts: facts(calendar: .fullAccess))))
            assertDenied(decide(availability, .ownerTyped, context(authority, facts: facts(calendar: .writeOnly))), "calendar-read-not-granted")
            assertDenied(decide(availability, .ownerTyped, context(authority, facts: facts(calendar: .denied))), "calendar-access-denied")
            assertDenied(decide(availability, .ownerTyped, context(authority, facts: facts(calendar: .notDetermined))), "calendar-access-not-requested")
        }
    }

    func testWriteOnlyAccessIsEnoughToAddAnEventButNotToCheckForConflicts() {
        let writeOnly = context(.restricted, facts: facts(calendar: .writeOnly, availability: .unknown))
        assertApproval(decide(event, .ownerTyped, writeOnly), "restricted-write")
        assertDenied(decide(event, .ownerTyped, context(.restricted, facts: facts(calendar: .denied))), "calendar-access-denied")
        assertDenied(decide(event, .ownerTyped, context(.restricted, facts: facts(calendar: .notDetermined))), "calendar-access-not-requested")
    }

    func testRemindersAndContactsNeedTheirOwnAccess() {
        for authority in AuthorityMode.allCases {
            assertDenied(decide(reminder, .ownerTyped, context(authority, facts: facts(reminders: .denied))), "reminders-access-denied")
            assertDenied(decide(contactSearch, .ownerTyped, context(authority, facts: facts(contacts: .notDetermined))), "contacts-access-not-requested")
        }
    }

    func testActionsThatNeedNoConnectorAreNotBlockedByTheirAbsence() {
        let none = facts(calendar: .denied, reminders: .denied, contacts: .denied)
        assertAllowed(decide(.retrieveMemory(query: "x"), .ownerTyped, context(.restricted, facts: none)))
        assertAllowed(decide(commitment, .ownerTyped, context(.balanced, facts: none)))
    }

    // MARK: Versions

    func testChangingAnyPermissionChangesThePermissionVersion() {
        let base = PermissionEngine.permissionVersion(authority: .balanced, masterSwitchOn: true, requireApproval: [], facts: facts())
        XCTAssertEqual(base, PermissionEngine.permissionVersion(authority: .balanced, masterSwitchOn: true, requireApproval: [], facts: facts()))
        let changes = [
            PermissionEngine.permissionVersion(authority: .restricted, masterSwitchOn: true, requireApproval: [], facts: facts()),
            PermissionEngine.permissionVersion(authority: .balanced, masterSwitchOn: false, requireApproval: [], facts: facts()),
            PermissionEngine.permissionVersion(authority: .balanced, masterSwitchOn: true, requireApproval: [.acceptAppointments], facts: facts()),
            PermissionEngine.permissionVersion(authority: .balanced, masterSwitchOn: true, requireApproval: [], facts: facts(calendar: .writeOnly)),
            PermissionEngine.permissionVersion(authority: .balanced, masterSwitchOn: true, requireApproval: [], facts: facts(reminders: .denied)),
        ]
        XCTAssertEqual(Set(changes + [base]).count, 6)
    }

    // MARK: Helpers

    private func sample(_ kind: ActionKind) -> ProposedAction {
        switch kind {
        case .searchContacts: contactSearch
        case .readCalendar: .readCalendar(start: start, end: start.addingTimeInterval(3600))
        case .checkAvailability: availability
        case .createEvent: event
        case .readReminders: .readReminders(dueBefore: nil, list: nil)
        case .createReminder: reminder
        case .retrieveMemory: .retrieveMemory(query: "x")
        case .proposeMemory: memory
        case .createCommitment: commitment
        case .requestCallback: callback
        }
    }
}

final class ActionStateTests: XCTestCase {
    func testTerminalStatesHaveNoWayOut() {
        for state in ActionState.allCases where state.isTerminal {
            XCTAssertEqual(ActionState.transitions[state], [], "\(state)")
            for other in ActionState.allCases { XCTAssertFalse(state.canMove(to: other)) }
        }
    }

    func testEveryStateIsCoveredAndEveryTargetIsARealState() {
        XCTAssertEqual(Set(ActionState.transitions.keys), Set(ActionState.allCases))
        for (_, targets) in ActionState.transitions { XCTAssertTrue(targets.isSubset(of: Set(ActionState.allCases))) }
    }

    func testNothingCanStartRunningWithoutBeingApprovedFirst() {
        for state in ActionState.allCases where state != .approved {
            XCTAssertFalse(state.canMove(to: .executing), "\(state) must not move straight to executing")
        }
        XCTAssertTrue(ActionState.approved.canMove(to: .executing))
    }

    func testAnUncertainOutcomeMustBeReconciledBeforeAnythingElse() {
        XCTAssertEqual(ActionState.transitions[.outcomeUncertain], [.awaitingReconciliation])
        XCTAssertFalse(ActionState.outcomeUncertain.canMove(to: .executing), "an uncertain action is never retried blindly")
        XCTAssertFalse(ActionState.awaitingReconciliation.canMove(to: .executing))
        XCTAssertFalse(ActionState.failed.canMove(to: .executing), "a failed action is re-asked as a new action, not re-run")
    }

    func testOnlyAnExecutingActionCanBecomeUncertain() {
        for state in ActionState.allCases where state != .executing {
            XCTAssertFalse(state.canMove(to: .outcomeUncertain), "\(state)")
        }
    }

    func testEveryStateHasAReadableTitle() {
        for state in ActionState.allCases { XCTAssertFalse(state.title.isEmpty) }
    }
}
