import XCTest
@testable import AiNanBan

final class SecretaryToolTests: XCTestCase {
    private let newYork = TimeZone(identifier: "America/New_York")!
    /// Tuesday 1 December 2026, 08:00 in New York (UTC-5).
    private var now: Date { Date(timeIntervalSince1970: 1_796_130_000) }
    private var context: ValidationContext { ValidationContext(now: now, timeZone: newYork) }

    private func validate(_ json: String, zone: TimeZone? = nil) -> ValidationOutcome {
        let context = ValidationContext(now: now, timeZone: zone ?? newYork)
        switch SecretaryTools.registry.validate(json) {
        case let .success(request): return ActionValidator.validate(request, context: context)
        case let .failure(rejection): return .rejected(rejection.reason)
        }
    }

    private func call(_ tool: String, _ arguments: String) -> String { #"{"tool":"\#(tool)","arguments":\#(arguments)}"# }

    // MARK: The registry

    func testEveryActionKindHasExactlyOneToolDefinition() {
        XCTAssertEqual(Set(SecretaryTools.definitions.map(\.name)), Set(ActionKind.allCases.map(\.rawValue)))
        XCTAssertEqual(SecretaryTools.definitions.count, ActionKind.allCases.count)
    }

    func testTheModelIsToldEveryToolAndHowToCallIt() {
        let prompt = SecretaryTools.registry.promptSection()
        for kind in ActionKind.allCases { XCTAssertTrue(prompt.contains(kind.rawValue), kind.rawValue) }
        XCTAssertTrue(prompt.contains("ISO 8601 date and time"))
    }

    func testUnknownToolsAndUnknownArgumentsAreRejected() {
        guard case let .rejected(reason) = validate(call("delete_everything", "{}")) else { return XCTFail() }
        XCTAssertTrue(reason.contains("no tool called"))
        guard case .rejected = validate(call("search_contacts", #"{"query":"Priya","admin":true}"#)) else { return XCTFail("an unknown argument must be rejected") }
        guard case .rejected = validate(call("search_contacts", "{}")) else { return XCTFail("a required argument is missing") }
        guard case .rejected = validate(call("create_event", #"{"title":"x","start":"2026-12-02T10:00:00-05:00","duration_minutes":"30"}"#)) else { return XCTFail("wrong type") }
        guard case .rejected = validate(call("create_event", #"{"title":"x","start":"2026-12-02T10:00:00-05:00","duration_minutes":2}"#)) else { return XCTFail("duration out of range") }
    }

    // MARK: Valid requests

    func testAValidEventBecomesATypedActionInTheOwnersTimeZone() {
        let outcome = validate(call("create_event", #"{"title":"  Lunch   with Priya ","start":"2026-12-02T12:30:00-05:00","duration_minutes":60}"#))
        guard case let .valid(.createEvent(parameters)) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(parameters.title, "Lunch with Priya", "whitespace is collapsed")
        XCTAssertEqual(parameters.end.timeIntervalSince(parameters.start), 3600)
        XCTAssertFalse(parameters.isAllDay)
    }

    func testEveryToolHasAValidExample() {
        let examples: [String] = [
            call("search_contacts", #"{"query":"Priya"}"#),
            call("read_calendar", #"{"start":"2026-12-02T00:00:00-05:00","end":"2026-12-03T00:00:00-05:00"}"#),
            call("check_availability", #"{"start":"2026-12-02T09:00:00-05:00","end":"2026-12-02T17:00:00-05:00","duration_minutes":30}"#),
            call("create_event", #"{"title":"Review","start":"2026-12-02T10:00:00-05:00","duration_minutes":30,"calendar":"Work","location":"Room 2"}"#),
            call("read_reminders", #"{"due_before":"2026-12-05T00:00:00-05:00","list":"Home"}"#),
            call("create_reminder", #"{"title":"Call the bank","due":"2026-12-02T09:00:00-05:00","notes":"Ask about the fee"}"#),
            call("retrieve_memory", #"{"query":"Priya"}"#),
            call("propose_memory", #"{"text":"Prefers mornings","category":"preference"}"#),
            call("create_commitment", #"{"description":"Send the report","contact":"Priya","due":"2026-12-04T17:00:00-05:00"}"#),
            call("request_callback", #"{"name":"Sam Rivera","phone":"+1 (555) 010-0199","note":"About the invoice"}"#),
        ]
        XCTAssertEqual(examples.count, ActionKind.allCases.count)
        for example in examples {
            guard case let .valid(action) = validate(example) else { return XCTFail("not valid: \(example) -> \(validate(example))") }
            XCTAssertEqual(action.kind.rawValue.isEmpty, false)
        }
    }

    // MARK: Dates and time zones

    func testADateWithNoOffsetIsRejectedBecauseItCouldMeanAnyZone() {
        guard case .rejected = validate(call("create_event", #"{"title":"x","start":"2026-12-02T10:00:00","duration_minutes":30}"#)) else { return XCTFail() }
    }

    func testAWrongOffsetIsAQuestionNotABookingAnHourOff() {
        // The owner is in New York (UTC-5 in December). A model that writes Z has guessed.
        guard case let .clarify(question) = validate(call("create_event", #"{"title":"x","start":"2026-12-02T15:00:00Z","duration_minutes":30}"#)) else { return XCTFail() }
        XCTAssertTrue(question.contains("America/New_York"), question)
    }

    func testTheOffsetIsCheckedAgainstTheDateNotJustTheZone() {
        // Clocks go forward on 14 March 2027: before it New York is UTC-5, after it UTC-4.
        guard case .valid = validate(call("create_event", #"{"title":"x","start":"2027-03-09T10:00:00-05:00","duration_minutes":30}"#)) else { return XCTFail("-05:00 is right before the change") }
        guard case .clarify = validate(call("create_event", #"{"title":"x","start":"2027-03-09T10:00:00-04:00","duration_minutes":30}"#)) else { return XCTFail("-04:00 is wrong before the change") }
        guard case .valid = validate(call("create_event", #"{"title":"x","start":"2027-03-16T10:00:00-04:00","duration_minutes":30}"#)) else { return XCTFail("-04:00 is right after the change") }
        guard case .clarify = validate(call("create_event", #"{"title":"x","start":"2027-03-16T10:00:00-05:00","duration_minutes":30}"#)) else { return XCTFail("-05:00 is wrong after the change") }
    }

    func testAZoneWithAHalfHourOffsetIsUnderstood() {
        let india = TimeZone(identifier: "Asia/Kolkata")!
        guard case .valid = validate(call("create_event", #"{"title":"x","start":"2026-12-02T10:00:00+05:30","duration_minutes":30}"#), zone: india) else { return XCTFail() }
        guard case .clarify = validate(call("create_event", #"{"title":"x","start":"2026-12-02T10:00:00+05:00","duration_minutes":30}"#), zone: india) else { return XCTFail() }
    }

    func testATimeThatHasPassedIsAQuestion() {
        guard case let .clarify(question) = validate(call("create_event", #"{"title":"x","start":"2026-11-30T10:00:00-05:00","duration_minutes":30}"#)) else { return XCTFail() }
        XCTAssertTrue(question.contains("already passed"))
        guard case .clarify = validate(call("create_reminder", #"{"title":"x","due":"2026-11-30T10:00:00-05:00"}"#)) else { return XCTFail() }
    }

    func testADateYearsAwayIsAQuestion() {
        guard case .clarify = validate(call("create_event", #"{"title":"x","start":"2031-12-02T10:00:00-05:00","duration_minutes":30}"#)) else { return XCTFail() }
    }

    func testAnAllDayEventMustStartAtMidnightAndLastOneDay() {
        guard case let .valid(.createEvent(parameters)) = validate(call("create_event", #"{"title":"Conference","start":"2026-12-04T00:00:00-05:00","duration_minutes":60,"all_day":true}"#)) else { return XCTFail() }
        XCTAssertTrue(parameters.isAllDay)
        XCTAssertEqual(parameters.end.timeIntervalSince(parameters.start), 86_400)
        guard case .clarify = validate(call("create_event", #"{"title":"Conference","start":"2026-12-04T09:00:00-05:00","duration_minutes":60,"all_day":true}"#)) else { return XCTFail() }
    }

    func testAnAllDayEventOnAClockChangeDayIsTwentyThreeOrTwentyFiveHoursLong() {
        // Clocks go forward on 14 March 2027 in New York, so that day has 23 hours.
        guard case let .valid(.createEvent(parameters)) = validate(call("create_event", #"{"title":"Day","start":"2027-03-14T00:00:00-05:00","duration_minutes":60,"all_day":true}"#)) else { return XCTFail() }
        XCTAssertEqual(parameters.end.timeIntervalSince(parameters.start), 23 * 3600)
    }

    func testRangesMustRunForwardAndBeReasonable() {
        guard case .rejected = validate(call("read_calendar", #"{"start":"2026-12-03T00:00:00-05:00","end":"2026-12-02T00:00:00-05:00"}"#)) else { return XCTFail() }
        guard case .clarify = validate(call("read_calendar", #"{"start":"2026-12-01T00:00:00-05:00","end":"2027-12-01T00:00:00-05:00"}"#)) else { return XCTFail() }
        guard case .clarify = validate(call("check_availability", #"{"start":"2026-11-20T09:00:00-05:00","end":"2026-11-21T17:00:00-05:00","duration_minutes":30}"#)) else { return XCTFail("a range entirely in the past") }
    }

    // MARK: Other values

    func testControlCharactersAreStrippedFromText() {
        guard case let .valid(.createReminder(reminder)) = validate(call("create_reminder", #"{"title":"Call\u0000 the\nbank\t now"}"#)) else { return XCTFail() }
        XCTAssertEqual(reminder.title, "Call the bank now")
    }

    func testAnEmptyOrBlankRequiredTextIsAQuestion() {
        guard case .clarify = validate(call("create_event", #"{"title":"   ","start":"2026-12-02T10:00:00-05:00","duration_minutes":30}"#)) else { return XCTFail() }
        guard case .clarify = validate(call("search_contacts", #"{"query":"x"}"#)) else { return XCTFail("one character is too little to search for") }
    }

    func testPhoneNumbersMustLookLikePhoneNumbers() {
        for good in ["+1 555 010 0199", "(555) 010-0199", "555.0100"] {
            guard case .valid = validate(call("request_callback", #"{"name":"Sam","phone":"\#(good)"}"#)) else { return XCTFail(good) }
        }
        for bad in ["call me maybe", "12", "+1 555 010 0199 ext 4 abc", "1234567890123456789"] {
            guard case .clarify = validate(call("request_callback", #"{"name":"Sam","phone":"\#(bad)"}"#)) else { return XCTFail(bad) }
        }
    }

    func testAMemoryCategoryMustBeOneOfTheKnownOnes() {
        guard case .rejected = validate(call("propose_memory", #"{"text":"x","category":"secrets"}"#)) else { return XCTFail() }
    }

    // MARK: Digests bind approvals to exact parameters

    func testTheDigestIsStableAndChangesWithAnyParameter() {
        let start = Date(timeIntervalSince1970: 1_796_220_000)
        let base = ProposedAction.createEvent(EventParameters(title: "Review", start: start, end: start.addingTimeInterval(1800)))
        XCTAssertEqual(base.digest, base.digest)
        XCTAssertEqual(base.digest.count, 64)
        for changed in [
            ProposedAction.createEvent(EventParameters(title: "Review!", start: start, end: start.addingTimeInterval(1800))),
            .createEvent(EventParameters(title: "Review", start: start.addingTimeInterval(60), end: start.addingTimeInterval(1800))),
            .createEvent(EventParameters(title: "Review", start: start, end: start.addingTimeInterval(3600))),
            .createEvent(EventParameters(title: "Review", start: start, end: start.addingTimeInterval(1800), calendarName: "Work")),
            .createEvent(EventParameters(title: "Review", start: start, end: start.addingTimeInterval(1800), isAllDay: true)),
        ] {
            XCTAssertNotEqual(changed.digest, base.digest)
        }
    }

    func testAnActionSurvivesBeingSavedAndReloaded() throws {
        let start = Date(timeIntervalSince1970: 1_796_220_000)
        let actions: [ProposedAction] = [
            .createEvent(EventParameters(title: "Review", start: start, end: start.addingTimeInterval(1800), calendarName: "Work")),
            .createReminder(ReminderParameters(title: "Call", due: start, listName: nil, notes: "n")),
            .createCommitment(CommitmentParameters(description: "Send", contactName: "Priya", contactIdentifier: "id1", due: nil)),
            .checkAvailability(start: start, end: start.addingTimeInterval(7200), durationMinutes: 30),
        ]
        for action in actions {
            let encoded = try JSONEncoder().encode(action)
            let decoded = try JSONDecoder().decode(ProposedAction.self, from: encoded)
            XCTAssertEqual(decoded, action)
            XCTAssertEqual(decoded.digest, action.digest)
        }
    }

    func testSummariesAreReadableInTheOwnersTimeZone() {
        let start = Date(timeIntervalSince1970: 1_796_220_000)
        let summary = ProposedAction.createEvent(EventParameters(title: "Review", start: start, end: start.addingTimeInterval(1800))).summary(in: newYork)
        XCTAssertTrue(summary.contains("“Review”"), summary)
        XCTAssertTrue(summary.contains("Dec"), summary)
    }
}
