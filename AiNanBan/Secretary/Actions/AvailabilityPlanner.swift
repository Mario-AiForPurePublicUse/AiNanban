import Foundation

/// Free-time and conflict calculations. Pure functions of their inputs, with the time zone passed
/// in, so daylight-saving changes and different zones can be tested without a calendar.
///
/// Day boundaries are found with `Calendar` in the owner's zone, never by adding 24 hours, because
/// a day is 23 or 25 hours long when clocks change.
enum AvailabilityPlanner {
    /// Events that overlap `[start, end)` and block time. Free-time events and events that only touch
    /// the edges do not count.
    static func conflicts(start: Date, end: Date, in events: [CalendarEventSummary]) -> [CalendarEventSummary] {
        events.filter { $0.isBusy && $0.start < end && $0.end > start }
    }

    /// Whether `[start, end)` falls inside the owner's working hours on the day it starts. Returns
    /// true when no working hours are set, because then nothing restricts the time.
    static func isWithinWorkingHours(start: Date, end: Date, hours: WorkingHours?, timeZone: TimeZone) -> Bool {
        guard let hours else { return true }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard hours.weekdays.contains(calendar.component(.weekday, from: start)) else { return false }
        guard let window = workingWindow(on: start, hours: hours, calendar: calendar) else { return false }
        return start >= window.start && end <= window.end
    }

    /// Up to `limit` free slots of `duration` seconds inside `window`, within working hours, not
    /// before `now`, and not overlapping any busy interval. Slots start on a `step` grid within
    /// each working day, so offers look like 9:00, 9:30, 10:00 rather than 9:07.
    static func freeSlots(
        in window: DateInterval,
        duration: TimeInterval,
        busy: [DateInterval],
        workingHours: WorkingHours?,
        timeZone: TimeZone,
        now: Date,
        step: TimeInterval = 900,
        limit: Int = 5
    ) -> [DateInterval] {
        guard duration > 0, window.duration >= duration, limit > 0 else { return [] }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let hours = workingHours ?? WorkingHours()
        let sortedBusy = busy.sorted { $0.start < $1.start }

        var slots: [DateInterval] = []
        var day = calendar.startOfDay(for: max(window.start, now))
        let lastDay = calendar.startOfDay(for: window.end)
        while day <= lastDay, slots.count < limit {
            defer { day = calendar.date(byAdding: .day, value: 1, to: day) ?? window.end.addingTimeInterval(1) }
            guard hours.weekdays.contains(calendar.component(.weekday, from: day)),
                  let working = workingWindow(on: day, hours: hours, calendar: calendar) else { continue }
            let lower = max(working.start, window.start, now)
            let upper = min(working.end, window.end)
            guard upper.timeIntervalSince(lower) >= duration else { continue }

            // First grid point at or after `lower`, counted from the start of the working window.
            let offset = lower.timeIntervalSince(working.start)
            var candidate = working.start.addingTimeInterval((offset / step).rounded(.up) * step)
            while candidate.addingTimeInterval(duration) <= upper, slots.count < limit {
                let slot = DateInterval(start: candidate, duration: duration)
                if let clash = sortedBusy.first(where: { $0.start < slot.end && $0.end > slot.start }) {
                    // Jump past the clash and back onto the grid.
                    let after = clash.end.timeIntervalSince(working.start)
                    candidate = working.start.addingTimeInterval((after / step).rounded(.up) * step)
                } else {
                    slots.append(slot)
                    candidate = candidate.addingTimeInterval(max(duration, step))
                }
            }
        }
        return slots
    }

    private static func workingWindow(on day: Date, hours: WorkingHours, calendar: Calendar) -> DateInterval? {
        let startOfDay = calendar.startOfDay(for: day)
        func moment(_ minutes: Int) -> Date? {
            calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: startOfDay)
        }
        guard let start = moment(hours.startMinutes), var end = moment(hours.endMinutes) else { return nil }
        if hours.endMinutes >= 24 * 60, let midnight = calendar.date(byAdding: .day, value: 1, to: startOfDay) { end = midnight }
        return end > start ? DateInterval(start: start, end: end) : nil
    }
}
