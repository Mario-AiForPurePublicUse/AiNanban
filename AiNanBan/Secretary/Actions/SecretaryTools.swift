import Foundation

/// The tools a model may ask for. A definition says which tool and which arguments; it runs nothing.
/// Dates are ISO 8601 with an explicit offset (`2026-12-01T15:00:00-05:00`), so a missing time zone
/// is rejected rather than guessed.
enum SecretaryTools {
    static let definitions: [ToolDefinition] = [
        ToolDefinition(name: "search_contacts", summary: "Find people in the owner's Contacts by name.", parameters: [
            ToolParameter(name: "query", kind: .string(maxLength: 80), isRequired: true),
        ]),
        ToolDefinition(name: "read_calendar", summary: "List the owner's calendar events in a time range.", parameters: [
            ToolParameter(name: "start", kind: .dateTime, isRequired: true),
            ToolParameter(name: "end", kind: .dateTime, isRequired: true),
        ]),
        ToolDefinition(name: "check_availability", summary: "Find free time slots of a given length inside a time range.", parameters: [
            ToolParameter(name: "start", kind: .dateTime, isRequired: true),
            ToolParameter(name: "end", kind: .dateTime, isRequired: true),
            ToolParameter(name: "duration_minutes", kind: .integer(range: 5...480), isRequired: true),
        ]),
        ToolDefinition(name: "create_event", summary: "Add an event to the owner's calendar.", parameters: [
            ToolParameter(name: "title", kind: .string(maxLength: 120), isRequired: true),
            ToolParameter(name: "start", kind: .dateTime, isRequired: true),
            ToolParameter(name: "duration_minutes", kind: .integer(range: 5...1440), isRequired: true),
            ToolParameter(name: "all_day", kind: .boolean, isRequired: false),
            ToolParameter(name: "calendar", kind: .string(maxLength: 80), isRequired: false),
            ToolParameter(name: "location", kind: .string(maxLength: 120), isRequired: false),
        ]),
        ToolDefinition(name: "read_reminders", summary: "List the owner's incomplete reminders.", parameters: [
            ToolParameter(name: "due_before", kind: .dateTime, isRequired: false),
            ToolParameter(name: "list", kind: .string(maxLength: 80), isRequired: false),
        ]),
        ToolDefinition(name: "create_reminder", summary: "Add a reminder.", parameters: [
            ToolParameter(name: "title", kind: .string(maxLength: 120), isRequired: true),
            ToolParameter(name: "due", kind: .dateTime, isRequired: false),
            ToolParameter(name: "list", kind: .string(maxLength: 80), isRequired: false),
            ToolParameter(name: "notes", kind: .string(maxLength: 300), isRequired: false),
        ]),
        ToolDefinition(name: "retrieve_memory", summary: "Recall notes the owner has stored about a topic.", parameters: [
            ToolParameter(name: "query", kind: .string(maxLength: 120), isRequired: true),
        ]),
        ToolDefinition(name: "propose_memory", summary: "Suggest a fact to remember. The owner must approve it.", parameters: [
            ToolParameter(name: "text", kind: .string(maxLength: 300), isRequired: true),
            ToolParameter(name: "category", kind: .oneOf(MemoryCategory.allCases.map(\.rawValue)), isRequired: false),
        ]),
        ToolDefinition(name: "create_commitment", summary: "Track something the owner has committed to do.", parameters: [
            ToolParameter(name: "description", kind: .string(maxLength: 200), isRequired: true),
            ToolParameter(name: "contact", kind: .string(maxLength: 80), isRequired: false),
            ToolParameter(name: "due", kind: .dateTime, isRequired: false),
        ]),
        ToolDefinition(name: "request_callback", summary: "Note that someone should be called back.", parameters: [
            ToolParameter(name: "name", kind: .string(maxLength: 80), isRequired: true),
            ToolParameter(name: "phone", kind: .string(maxLength: 30), isRequired: false),
            ToolParameter(name: "note", kind: .string(maxLength: 200), isRequired: false),
            ToolParameter(name: "when", kind: .dateTime, isRequired: false),
        ]),
    ]

    static let registry = ToolRegistry(definitions: definitions)
}

struct ValidationContext: Sendable {
    var now: Date
    /// The owner's time zone. Offsets in model output are checked against it.
    var timeZone: TimeZone
    /// How far ahead a date may be before it is treated as a mistake.
    var horizon: TimeInterval = 2 * 365 * 24 * 3600
}

enum ValidationOutcome: Equatable, Sendable {
    case valid(ProposedAction)
    /// Something is ambiguous or implausible. Ask the owner; do not guess.
    case clarify(String)
    /// The request cannot be a valid action.
    case rejected(String)
}

/// Turns a type-checked tool request into a typed action, or asks a question. Nothing here consults
/// the model and nothing here has a side effect.
enum ActionValidator {
    static func validate(_ request: ToolRequest, context: ValidationContext) -> ValidationOutcome {
        guard let kind = ActionKind(rawValue: request.tool) else {
            return .rejected("There is no tool called \(request.tool).")
        }
        let args = request.arguments
        switch kind {
        case .searchContacts:
            guard let query = text(args["query"]), query.count >= 2 else { return .clarify("Whose name should I look up?") }
            return .valid(.searchContacts(query: query))

        case .readCalendar:
            guard let start = date(args["start"]), let end = date(args["end"]) else { return .rejected("A time range is required.") }
            if let problem = zoneProblem([start, end], context) { return .clarify(problem) }
            guard end.date > start.date else { return .rejected("The end of the range must be after its start.") }
            guard end.date.timeIntervalSince(start.date) <= 62 * 24 * 3600 else { return .clarify("That is a long range. Which days should I look at?") }
            return .valid(.readCalendar(start: start.date, end: end.date))

        case .checkAvailability:
            guard let start = date(args["start"]), let end = date(args["end"]), let minutes = integer(args["duration_minutes"]) else {
                return .rejected("A time range and a duration are required.")
            }
            if let problem = zoneProblem([start, end], context) { return .clarify(problem) }
            guard end.date > start.date else { return .rejected("The end of the range must be after its start.") }
            guard end.date > context.now else { return .clarify("That range has already passed. Which days should I look at?") }
            guard end.date.timeIntervalSince(start.date) <= 31 * 24 * 3600 else { return .clarify("That is a long range. Which days should I look at?") }
            return .valid(.checkAvailability(start: start.date, end: end.date, durationMinutes: minutes))

        case .createEvent:
            guard let title = title(args["title"]) else { return .clarify("What should I call the event?") }
            guard let start = date(args["start"]), let minutes = integer(args["duration_minutes"]) else {
                return .clarify("When should it start, and for how long?")
            }
            if let problem = zoneProblem([start], context) { return .clarify(problem) }
            if let problem = futureProblem(start.date, context, what: "That time") { return .clarify(problem) }
            let allDay = bool(args["all_day"]) ?? false
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = context.timeZone
            var begin = start.date
            var finish = start.date.addingTimeInterval(TimeInterval(minutes * 60))
            if allDay {
                guard calendar.startOfDay(for: begin) == begin else { return .clarify("An all-day event starts at midnight. Which day do you mean?") }
                finish = calendar.date(byAdding: .day, value: 1, to: begin) ?? finish
            } else {
                begin = start.date
            }
            return .valid(.createEvent(EventParameters(
                title: title, start: begin, end: finish, isAllDay: allDay,
                calendarName: text(args["calendar"]), location: text(args["location"])
            )))

        case .readReminders:
            var due: Date?
            if let value = args["due_before"] {
                guard let parsed = date(value) else { return .rejected("due_before is not a valid date.") }
                if let problem = zoneProblem([parsed], context) { return .clarify(problem) }
                due = parsed.date
            }
            return .valid(.readReminders(dueBefore: due, list: text(args["list"])))

        case .createReminder:
            guard let title = title(args["title"]) else { return .clarify("What should the reminder say?") }
            var due: Date?
            if let value = args["due"] {
                guard let parsed = date(value) else { return .rejected("due is not a valid date.") }
                if let problem = zoneProblem([parsed], context) { return .clarify(problem) }
                if let problem = futureProblem(parsed.date, context, what: "That time") { return .clarify(problem) }
                due = parsed.date
            }
            return .valid(.createReminder(ReminderParameters(title: title, due: due, listName: text(args["list"]), notes: text(args["notes"]))))

        case .retrieveMemory:
            guard let query = text(args["query"]), !query.isEmpty else { return .clarify("What should I look for?") }
            return .valid(.retrieveMemory(query: query))

        case .proposeMemory:
            guard let value = text(args["text"]), !value.isEmpty else { return .rejected("There is nothing to remember.") }
            return .valid(.proposeMemory(text: value, category: text(args["category"])))

        case .createCommitment:
            guard let description = title(args["description"]) else { return .clarify("What is the commitment?") }
            var due: Date?
            if let value = args["due"] {
                guard let parsed = date(value) else { return .rejected("due is not a valid date.") }
                if let problem = zoneProblem([parsed], context) { return .clarify(problem) }
                due = parsed.date
            }
            return .valid(.createCommitment(CommitmentParameters(description: description, contactName: text(args["contact"]), due: due)))

        case .requestCallback:
            guard let name = text(args["name"]), !name.isEmpty else { return .clarify("Who should be called back?") }
            var phone: String?
            if let raw = text(args["phone"]) {
                guard isPlausiblePhone(raw) else { return .clarify("That phone number doesn't look right. What is it?") }
                phone = raw
            }
            var when: Date?
            if let value = args["when"] {
                guard let parsed = date(value) else { return .rejected("when is not a valid date.") }
                if let problem = zoneProblem([parsed], context) { return .clarify(problem) }
                when = parsed.date
            }
            return .valid(.requestCallback(CallbackParameters(name: name, phone: phone, note: text(args["note"]), when: when)))
        }
    }

    // MARK: Values

    private struct ParsedDate {
        var date: Date
        /// The offset the model wrote, in seconds.
        var offset: Int
    }

    private static func text(_ value: JSONValue?) -> String? {
        guard case let .string(raw)? = value else { return nil }
        // Line breaks and tabs become spaces; every other control character is dropped.
        var cleaned = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) { cleaned.append(" ") }
            else if !CharacterSet.controlCharacters.contains(scalar) { cleaned.append(scalar) }
        }
        let collapsed = String(cleaned).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return collapsed.isEmpty ? nil : collapsed
    }

    private static func title(_ value: JSONValue?) -> String? { text(value) }

    private static func integer(_ value: JSONValue?) -> Int? {
        guard case let .number(number)? = value, number == number.rounded() else { return nil }
        return Int(number)
    }

    private static func bool(_ value: JSONValue?) -> Bool? {
        guard case let .bool(flag)? = value else { return nil }
        return flag
    }

    private static func date(_ value: JSONValue?) -> ParsedDate? {
        guard case let .string(raw)? = value, let date = ISO8601DateFormatter().date(from: raw) else { return nil }
        return ParsedDate(date: date, offset: offsetSeconds(in: raw) ?? 0)
    }

    private static func offsetSeconds(in iso: String) -> Int? {
        if iso.hasSuffix("Z") { return 0 }
        guard iso.count >= 6 else { return nil }
        let tail = iso.suffix(6)
        guard let sign = tail.first, sign == "+" || sign == "-", tail.dropFirst(3).first == ":",
              let hours = Int(tail.dropFirst().prefix(2)), let minutes = Int(tail.suffix(2)) else { return nil }
        return (sign == "-" ? -1 : 1) * (hours * 3600 + minutes * 60)
    }

    /// A model that writes `Z` for a New York owner has probably guessed. Ask rather than book an hour off.
    private static func zoneProblem(_ dates: [ParsedDate], _ context: ValidationContext) -> String? {
        for parsed in dates {
            let expected = context.timeZone.secondsFromGMT(for: parsed.date)
            if parsed.offset != expected {
                return "That time was given in a different time zone than yours (\(context.timeZone.identifier)). What local time do you mean?"
            }
        }
        return nil
    }

    private static func futureProblem(_ date: Date, _ context: ValidationContext, what: String) -> String? {
        if date < context.now.addingTimeInterval(-60) { return "\(what) has already passed. When would you like it?" }
        if date > context.now.addingTimeInterval(context.horizon) { return "\(what) is a long way off. Which date do you mean?" }
        return nil
    }

    private static func isPlausiblePhone(_ raw: String) -> Bool {
        let allowed = CharacterSet(charactersIn: "0123456789+()-. ")
        guard raw.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return false }
        let digits = raw.filter(\.isNumber).count
        return (3...15).contains(digits)
    }
}
