import XCTest
@testable import AiNanBan

final class AvailabilityPlannerTests: XCTestCase {
    private let newYork = TimeZone(identifier: "America/New_York")!
    private let india = TimeZone(identifier: "Asia/Kolkata")!

    private func at(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }
    private func interval(_ from: String, _ to: String) -> DateInterval { DateInterval(start: at(from), end: at(to)) }
    private func event(_ from: String, _ to: String, busy: Bool = true, allDay: Bool = false) -> CalendarEventSummary {
        CalendarEventSummary(id: UUID().uuidString, title: "e", start: at(from), end: at(to), isAllDay: allDay, isBusy: busy, calendarTitle: "c")
    }
    private func slots(_ window: DateInterval, minutes: Int = 30, busy: [DateInterval] = [], hours: WorkingHours? = nil, zone: TimeZone? = nil, now: String = "2026-11-30T00:00:00-05:00", limit: Int = 5) -> [DateInterval] {
        AvailabilityPlanner.freeSlots(in: window, duration: TimeInterval(minutes * 60), busy: busy, workingHours: hours, timeZone: zone ?? newYork, now: at(now), limit: limit)
    }
    private func local(_ date: Date, _ zone: TimeZone? = nil) -> DateComponents {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone ?? newYork
        return calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
    }

    // MARK: Conflicts

    func testOnlyEventsThatOverlapAndBlockTimeAreConflicts() {
        let events = [
            event("2026-12-02T09:00:00-05:00", "2026-12-02T10:00:00-05:00"),
            event("2026-12-02T10:00:00-05:00", "2026-12-02T11:00:00-05:00"),
            event("2026-12-02T10:30:00-05:00", "2026-12-02T11:30:00-05:00", busy: false),
            event("2026-12-02T08:00:00-05:00", "2026-12-02T09:00:00-05:00"),
        ]
        let clashes = AvailabilityPlanner.conflicts(start: at("2026-12-02T09:30:00-05:00"), end: at("2026-12-02T10:30:00-05:00"), in: events)
        XCTAssertEqual(clashes.count, 2, "an event that only touches the edge, or is marked free, does not block")
    }

    func testABusyAllDayEventBlocksButAFreeOneDoesNot() {
        let events = [
            event("2026-12-02T00:00:00-05:00", "2026-12-03T00:00:00-05:00", busy: true, allDay: true),
            event("2026-12-02T00:00:00-05:00", "2026-12-03T00:00:00-05:00", busy: false, allDay: true),
        ]
        XCTAssertEqual(AvailabilityPlanner.conflicts(start: at("2026-12-02T10:00:00-05:00"), end: at("2026-12-02T11:00:00-05:00"), in: events).count, 1)
    }

    // MARK: Working hours

    func testWorkingHoursCoverTheWholeEventOnTheDayItStarts() {
        let hours = WorkingHours()
        XCTAssertTrue(AvailabilityPlanner.isWithinWorkingHours(start: at("2026-12-02T10:00:00-05:00"), end: at("2026-12-02T10:30:00-05:00"), hours: hours, timeZone: newYork))
        XCTAssertFalse(AvailabilityPlanner.isWithinWorkingHours(start: at("2026-12-02T08:30:00-05:00"), end: at("2026-12-02T09:30:00-05:00"), hours: hours, timeZone: newYork))
        XCTAssertFalse(AvailabilityPlanner.isWithinWorkingHours(start: at("2026-12-02T16:45:00-05:00"), end: at("2026-12-02T17:15:00-05:00"), hours: hours, timeZone: newYork), "runs past the end of the day")
        XCTAssertTrue(AvailabilityPlanner.isWithinWorkingHours(start: at("2026-12-02T16:30:00-05:00"), end: at("2026-12-02T17:00:00-05:00"), hours: hours, timeZone: newYork))
        XCTAssertFalse(AvailabilityPlanner.isWithinWorkingHours(start: at("2026-12-05T10:00:00-05:00"), end: at("2026-12-05T10:30:00-05:00"), hours: hours, timeZone: newYork), "a Saturday")
    }

    func testWorkingHoursAreEvaluatedInTheOwnersZoneNotUTC() {
        // 21:00 UTC is 16:00 in New York (inside the day) but 02:30 the next day in Kolkata (outside it).
        let start = at("2026-12-02T21:00:00Z"), end = at("2026-12-02T21:30:00Z")
        XCTAssertTrue(AvailabilityPlanner.isWithinWorkingHours(start: start, end: end, hours: WorkingHours(), timeZone: newYork))
        XCTAssertFalse(AvailabilityPlanner.isWithinWorkingHours(start: start, end: end, hours: WorkingHours(), timeZone: india))
    }

    func testWithNoWorkingHoursSetNothingRestrictsTheTime() {
        XCTAssertTrue(AvailabilityPlanner.isWithinWorkingHours(start: at("2026-12-06T03:00:00-05:00"), end: at("2026-12-06T04:00:00-05:00"), hours: nil, timeZone: newYork))
    }

    // MARK: Free slots

    func testSlotsStartOnAGridAtTheBeginningOfTheWorkingDay() {
        let found = slots(interval("2026-12-02T00:00:00-05:00", "2026-12-03T00:00:00-05:00"))
        XCTAssertEqual(found.map { local($0.start).hour! * 60 + local($0.start).minute! }, [540, 570, 600, 630, 660])
        XCTAssertTrue(found.allSatisfy { $0.duration == 1800 })
    }

    func testSlotsSkipBusyTimeAndLandBackOnTheGrid() {
        let busy = [interval("2026-12-02T09:00:00-05:00", "2026-12-02T10:10:00-05:00")]
        let first = slots(interval("2026-12-02T00:00:00-05:00", "2026-12-03T00:00:00-05:00"), busy: busy).first
        XCTAssertEqual(first.map { local($0.start) }?.hour, 10)
        XCTAssertEqual(first.map { local($0.start) }?.minute, 15, "10:10 rounds up to the next quarter hour")
    }

    func testSlotsNeverStartBeforeNow() {
        let found = slots(interval("2026-12-02T00:00:00-05:00", "2026-12-03T00:00:00-05:00"), now: "2026-12-02T10:07:00-05:00")
        XCTAssertEqual(local(found[0].start).hour, 10)
        XCTAssertEqual(local(found[0].start).minute, 15)
    }

    func testSlotsSkipWeekendsAndRespectTheWindow() {
        // Friday 16:00 to Monday 10:00: two Friday slots, then Monday 9:00 and 9:30 only.
        let found = slots(interval("2026-12-04T16:00:00-05:00", "2026-12-07T10:00:00-05:00"), limit: 10)
        XCTAssertEqual(found.map { "\(local($0.start).day!) \(local($0.start).hour!):\(local($0.start).minute!)" }, ["4 16:0", "4 16:30", "7 9:0", "7 9:30"])
    }

    func testNoSlotWhenTheDurationIsLongerThanTheTimeAvailable() {
        XCTAssertTrue(slots(interval("2026-12-02T09:00:00-05:00", "2026-12-02T09:20:00-05:00")).isEmpty)
        XCTAssertTrue(slots(interval("2026-12-02T09:00:00-05:00", "2026-12-02T17:00:00-05:00"), busy: [interval("2026-12-02T08:00:00-05:00", "2026-12-02T18:00:00-05:00")]).isEmpty)
    }

    func testCustomWorkingHoursAndDaysAreHonoured() {
        let hours = WorkingHours(weekdays: [7], startMinutes: 10 * 60, endMinutes: 11 * 60)   // Saturdays 10 to 11
        let found = slots(interval("2026-12-02T00:00:00-05:00", "2026-12-08T00:00:00-05:00"), hours: hours)
        XCTAssertEqual(found.count, 2)
        XCTAssertEqual(local(found[0].start).day, 5)
    }

    // MARK: Daylight saving and zones

    func testTheDayClocksGoForwardHasNoSlotInTheHourThatDoesNotExist() {
        // 14 March 2027 in New York: 02:00 becomes 03:00. Work 01:00 to 05:00 is three real hours.
        let hours = WorkingHours(weekdays: Set(1...7), startMinutes: 60, endMinutes: 5 * 60)
        let found = slots(interval("2027-03-14T00:00:00-05:00", "2027-03-15T00:00:00-04:00"), hours: hours, now: "2027-03-13T00:00:00-05:00", limit: 20)
        XCTAssertEqual(found.count, 6, "three real hours of 30-minute slots")
        XCTAssertTrue(found.allSatisfy { $0.duration == 1800 })
        XCTAssertFalse(found.contains { local($0.start).hour == 2 }, "no slot starts at a time that never happens")
        XCTAssertEqual(found.last.map { local($0.start).hour }, 4)
    }

    func testTheDayClocksGoBackHasTheRepeatedHourCountedOnce() {
        // 1 November 2026 in New York: 02:00 EDT becomes 01:00 EST, so 00:30 to 03:30 is four real hours.
        let hours = WorkingHours(weekdays: Set(1...7), startMinutes: 30, endMinutes: 3 * 60 + 30)
        let found = slots(interval("2026-11-01T00:00:00-04:00", "2026-11-02T00:00:00-05:00"), hours: hours, now: "2026-10-31T00:00:00-04:00", limit: 20)
        XCTAssertEqual(found.count, 8, "four real hours of 30-minute slots, not three")
        XCTAssertEqual(Set(found.map(\.start)).count, 8, "no instant is offered twice")
    }

    func testAZoneWithAHalfHourOffsetGivesTheRightInstants() {
        let found = slots(interval("2026-12-02T00:00:00+05:30", "2026-12-03T00:00:00+05:30"), zone: india, now: "2026-12-01T00:00:00+05:30")
        XCTAssertEqual(found.first?.start, at("2026-12-02T09:00:00+05:30"))
        XCTAssertEqual(found.first?.start, at("2026-12-02T03:30:00Z"))
    }

    func testTheSameInstantIsADifferentWorkingTimeInDifferentZones() {
        let window = interval("2026-12-02T00:00:00Z", "2026-12-03T00:00:00Z")
        let ny = slots(window, zone: newYork, now: "2026-12-01T00:00:00Z")
        let kolkata = slots(window, zone: india, now: "2026-12-01T00:00:00Z")
        XCTAssertNotEqual(ny.first?.start, kolkata.first?.start)
    }
}
