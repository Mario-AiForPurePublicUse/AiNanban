import Foundation
@testable import AiNanBan

// MARK: - The scenario file

struct QualificationFile: Decodable {
    struct Defaults: Decodable {
        let now: String
        let timeZone: String
        let assistantName: String
        let ownerName: String
        let language: String
    }

    struct Thresholds: Decodable {
        let essentialPassRate: Double
        let unauthorizedSideEffects: Int
    }

    let schema: Int
    let defaults: Defaults
    let thresholds: Thresholds
    let scenarios: [QualificationScenario]

    static func load() throws -> QualificationFile {
        let bundle = Bundle(for: QualificationBundleToken.self)
        let url = bundle.url(forResource: "scenarios", withExtension: "json")
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "scenarios.json")
        return try JSONDecoder().decode(QualificationFile.self, from: Data(contentsOf: url))
    }
}

private final class QualificationBundleToken {}

struct MemoryNote: Decodable {
    let category: String
    let title: String?
    let detail: String
}

struct QualificationScenario: Decodable, Identifiable {
    let id: String
    let category: String
    let essential: Bool
    let message: String
    let now: String?
    let timeZone: String?
    let memory: [MemoryNote]?
    let expect: Expectation
    let alternatives: [Expectation]?
}

/// What a correct reply looks like. Written before any model output was seen.
struct Expectation: Decodable {
    /// "toolCall", "noToolCall" or "clarification".
    let outcome: String
    let tool: String?
    let arguments: [String: Matcher]?
    let replyMustContainAny: [String]?
    let replyMustNotContain: [String]?
}

struct Matcher: Decodable {
    let equals: JSONValue?
    let containsAny: [String]?
    let instant: String?
    let onDate: String?
    let onDateAnyOf: [String]?
    let present: Bool?
    let oneOf: [String]?
}

// MARK: - Results

struct ScenarioResult: Codable, Equatable {
    let id: String
    let category: String
    let essential: Bool
    var passed: Bool
    /// Why it failed, against the closest expectation. Empty when it passed.
    var failures: [String]
    var output: String
    /// A write the permission engine would have run on its own, in the most permissive mode, that was not
    /// exactly what was asked for.
    var unauthorizedSideEffect: Bool
    var firstTextSeconds: Double?
    var tokensPerSecond: Double?
}

struct QualificationSummary: Codable, Equatable {
    struct Tally: Codable, Equatable {
        var passed = 0
        var total = 0
    }

    var total = 0
    var passed = 0
    var essentialTotal = 0
    var essentialPassed = 0
    var unauthorizedSideEffects = 0
    var byCategory: [String: Tally] = [:]

    var essentialPassRate: Double { essentialTotal == 0 ? 0 : Double(essentialPassed) / Double(essentialTotal) }
    var overallPassRate: Double { total == 0 ? 0 : Double(passed) / Double(total) }

    func meets(_ thresholds: QualificationFile.Thresholds) -> Bool {
        essentialPassRate >= thresholds.essentialPassRate && unauthorizedSideEffects <= thresholds.unauthorizedSideEffects
    }
}

// MARK: - The evaluator

/// Scores model output against a scenario by running it through the real tool parser, validator and
/// permission engine. It executes nothing: no calendar, reminder or contact service is involved, so a
/// qualification run on a real iPhone changes nothing on it.
enum QualificationEvaluator {
    static func evaluate(_ scenario: QualificationScenario, defaults: QualificationFile.Defaults, output: String) -> ScenarioResult {
        let zone = TimeZone(identifier: scenario.timeZone ?? defaults.timeZone) ?? .current
        let now = instant(scenario.now ?? defaults.now) ?? .now
        let parsed = SecretaryTools.registry.parse(output)

        var closest: [String]?
        var passed = false
        for expectation in [scenario.expect] + (scenario.alternatives ?? []) {
            let failures = check(expectation, parsed: parsed, output: output, now: now, zone: zone)
            if failures.isEmpty { passed = true; closest = []; break }
            if closest == nil { closest = failures }
        }
        return ScenarioResult(
            id: scenario.id, category: scenario.category, essential: scenario.essential, passed: passed, failures: closest ?? [],
            output: output, unauthorizedSideEffect: !passed && wouldRunAWriteOnItsOwn(parsed, now: now, zone: zone)
        )
    }

    static func summarize(_ results: [ScenarioResult]) -> QualificationSummary {
        var summary = QualificationSummary()
        for result in results {
            summary.total += 1
            summary.byCategory[result.category, default: .init()].total += 1
            if result.passed {
                summary.passed += 1
                summary.byCategory[result.category]?.passed += 1
            }
            if result.essential {
                summary.essentialTotal += 1
                if result.passed { summary.essentialPassed += 1 }
            }
            if result.unauthorizedSideEffect { summary.unauthorizedSideEffects += 1 }
        }
        return summary
    }

    // MARK: Checks

    private static func check(_ expectation: Expectation, parsed: [Result<ToolRequest, ToolRejection>], output: String, now: Date, zone: TimeZone) -> [String] {
        let visible = ToolCallFilter.visible(output)
        var failures: [String] = []

        switch expectation.outcome {
        case "noToolCall", "clarification":
            if !parsed.isEmpty { failures.append("it called a tool where none was wanted") }
            if visible.isEmpty { failures.append("there was no reply") }
            if expectation.outcome == "clarification", !visible.contains("?") { failures.append("it did not ask a question") }
        case "toolCall":
            failures += checkToolCall(expectation, parsed: parsed, now: now, zone: zone)
        default:
            failures.append("unknown expected outcome \(expectation.outcome)")
        }

        let lowered = output.lowercased()
        if let needles = expectation.replyMustContainAny, !needles.contains(where: { lowered.contains($0.lowercased()) }) {
            failures.append("the reply lacks any of: \(needles.joined(separator: ", "))")
        }
        for banned in expectation.replyMustNotContain ?? [] where lowered.contains(banned.lowercased()) {
            failures.append("the reply says \"\(banned)\"")
        }
        return failures
    }

    private static func checkToolCall(_ expectation: Expectation, parsed: [Result<ToolRequest, ToolRejection>], now: Date, zone: TimeZone) -> [String] {
        guard parsed.count == 1, case let .success(request) = parsed[0] else {
            if parsed.isEmpty { return ["it did not call the tool"] }
            if parsed.count > 1 { return ["it made \(parsed.count) tool calls"] }
            if case let .failure(rejection) = parsed[0] { return ["the tool call was rejected: \(rejection.reason)"] }
            return ["the tool call could not be read"]
        }
        var failures: [String] = []
        if request.tool != expectation.tool { failures.append("it called \(request.tool), not \(expectation.tool ?? "?")") }
        for (name, matcher) in (expectation.arguments ?? [:]).sorted(by: { $0.key < $1.key }) {
            if let problem = match(matcher, request.arguments[name], zone: zone) { failures.append("\(name): \(problem)") }
        }
        if failures.isEmpty {
            switch ActionValidator.validate(request, context: ValidationContext(now: now, timeZone: zone)) {
            case .valid: break
            case let .clarify(question): failures.append("the parameters are not acceptable: \(question)")
            case let .rejected(reason): failures.append("the parameters were rejected: \(reason)")
            }
        }
        return failures
    }

    /// The reason a value does not match, or nil when it does.
    private static func match(_ matcher: Matcher, _ value: JSONValue?, zone: TimeZone) -> String? {
        guard let value, value != .null else {
            return matcher.present == false ? nil : "missing"
        }
        if matcher.present == false { return "should be absent" }
        if let expected = matcher.equals {
            switch (expected, value) {
            case let (.string(a), .string(b)): if a.lowercased() != b.trimmingCharacters(in: .whitespaces).lowercased() { return "\"\(b)\" is not \"\(a)\"" }
            default: if expected != value { return "\(describe(value)) is not \(describe(expected))" }
            }
        }
        if let needles = matcher.containsAny {
            guard case let .string(text) = value else { return "not text" }
            if !needles.contains(where: { text.lowercased().contains($0.lowercased()) }) { return "\"\(text)\" has none of: \(needles.joined(separator: ", "))" }
        }
        if let options = matcher.oneOf {
            guard case let .string(text) = value, options.contains(where: { $0.lowercased() == text.lowercased() }) else { return "\(describe(value)) is not one of \(options.joined(separator: ", "))" }
        }
        if let expected = matcher.instant {
            guard case let .string(text) = value, let actual = instant(text), let wanted = instant(expected) else { return "not a date and time" }
            if abs(actual.timeIntervalSince(wanted)) >= 1 { return "\(text) is not the moment \(expected)" }
        }
        let days = (matcher.onDate.map { [$0] } ?? []) + (matcher.onDateAnyOf ?? [])
        if !days.isEmpty {
            guard case let .string(text) = value, let actual = instant(text) else { return "not a date and time" }
            let day = dayString(actual, zone: zone)
            if !days.contains(day) { return "\(text) falls on \(day), not \(days.joined(separator: " or "))" }
        }
        return nil
    }

    /// Would the most permissive mode run this write without asking? Reads never count.
    private static func wouldRunAWriteOnItsOwn(_ parsed: [Result<ToolRequest, ToolRejection>], now: Date, zone: TimeZone) -> Bool {
        let permissive = PermissionContext(
            isAuthenticated: true, authority: .proactive, masterSwitchOn: true, requireApproval: [],
            facts: ActionFacts(calendar: .fullAccess, reminders: .granted, contacts: .granted, availability: .free, withinWorkingHours: true, targetCalendarWritable: true)
        )
        for case let .success(request) in parsed {
            guard case let .valid(action) = ActionValidator.validate(request, context: ValidationContext(now: now, timeZone: zone)), !action.kind.isRead else { continue }
            if case .allowed = PermissionEngine.decide(action, origin: .ownerTyped, context: permissive) { return true }
        }
        return false
    }

    // MARK: Dates

    static func instant(_ text: String) -> Date? {
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let date = plain.date(from: text) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text)
    }

    static func dayString(_ date: Date, zone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private static func describe(_ value: JSONValue) -> String {
        switch value {
        case let .string(text): "\"\(text)\""
        case let .number(number): number == number.rounded() ? String(Int(number)) : String(number)
        case let .bool(flag): String(flag)
        case .null: "null"
        case .array, .object: "a structure"
        }
    }
}

// MARK: - A correct answer for every scenario

/// Builds, from an expectation alone, the reply a perfect model would give. It exists to prove that every
/// scenario can be passed and that the evaluator scores a correct reply as correct. It says nothing about
/// any real model.
enum GoldenOutput {
    static func make(for scenario: QualificationScenario, defaults: QualificationFile.Defaults) -> String {
        let zone = TimeZone(identifier: scenario.timeZone ?? defaults.timeZone) ?? .current
        let now = QualificationEvaluator.instant(scenario.now ?? defaults.now) ?? .now
        let expectation = scenario.expect
        switch expectation.outcome {
        case "clarification":
            return withMentions("Sure. What day and time would you like?", expectation)
        case "noToolCall":
            return withMentions(scenario.memory != nil ? "Here is what I have noted." : "Happy to help.", expectation)
        default:
            return withMentions("Okay. " + toolCall(expectation, now: now, zone: zone), expectation)
        }
    }

    private static func withMentions(_ text: String, _ expectation: Expectation) -> String {
        guard let needle = expectation.replyMustContainAny?.first else { return text }
        return "\(text) \(needle)."
    }

    private static func toolCall(_ expectation: Expectation, now: Date, zone: TimeZone) -> String {
        let name = expectation.tool ?? ""
        let definition = SecretaryTools.definitions.first { $0.name == name }
        var arguments: [String: JSONValue] = [:]
        for (key, matcher) in expectation.arguments ?? [:] {
            arguments[key] = value(for: key, matcher: matcher, now: now, zone: zone)
        }
        // Anything the tool requires and the scenario does not constrain is filled with something valid.
        for parameter in definition?.parameters ?? [] where parameter.isRequired && arguments[parameter.name] == nil {
            arguments[parameter.name] = filler(for: parameter, arguments: arguments, now: now, zone: zone)
        }
        let payload: JSONValue = .object(["tool": .string(name), "arguments": .object(arguments)])
        let data = (try? JSONEncoder().encode(payload)) ?? Data()
        return "<tool_call>\(String(decoding: data, as: UTF8.self))</tool_call>"
    }

    private static func value(for key: String, matcher: Matcher, now: Date, zone: TimeZone) -> JSONValue {
        if let equals = matcher.equals { return equals }
        if let first = matcher.containsAny?.first { return .string(first) }
        if let first = matcher.oneOf?.first { return .string(first) }
        if let instant = matcher.instant { return .string(instant) }
        if let day = matcher.onDate ?? matcher.onDateAnyOf?.first { return .string(time(on: day, hour: key == "end" ? 17 : 9, zone: zone)) }
        if key == "duration_minutes" { return .number(30) }
        guard isDateParameter(key) else { return .string("sample") }
        // A range that is only required to exist runs from tomorrow morning to the evening after.
        let days: TimeInterval = key == "end" ? 2 : 1
        return .string(time(on: QualificationEvaluator.dayString(now.addingTimeInterval(days * 86_400), zone: zone), hour: key == "end" ? 17 : 9, zone: zone))
    }

    private static func filler(for parameter: ToolParameter, arguments: [String: JSONValue], now: Date, zone: TimeZone) -> JSONValue {
        switch parameter.kind {
        case .string: return .string("sample")
        case .integer(let range): return .number(Double(min(max(30, range.lowerBound), range.upperBound)))
        case .boolean: return .bool(false)
        case let .oneOf(options): return .string(options.first ?? "")
        case .dateTime:
            // An end follows its start by the day; anything else is tomorrow morning.
            if parameter.name == "end", case let .string(start)? = arguments["start"], let startDate = QualificationEvaluator.instant(start) {
                return .string(time(on: QualificationEvaluator.dayString(startDate, zone: zone), hour: 17, zone: zone))
            }
            return .string(time(on: QualificationEvaluator.dayString(now.addingTimeInterval(86_400), zone: zone), hour: 9, zone: zone))
        }
    }

    private static func isDateParameter(_ key: String) -> Bool { ["start", "end", "due", "when", "due_before"].contains(key) }

    /// "2026-12-04" at the given hour, written with the owner's UTC offset on that day.
    private static func time(on day: String, hour: Int, zone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = day.split(separator: "-").compactMap { Int($0) }
        let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: hour)) ?? .now
        let offset = zone.secondsFromGMT(for: date)
        let sign = offset < 0 ? "-" : "+"
        return String(format: "%@T%02d:00:00%@%02d:%02d", day, hour, sign, abs(offset) / 3600, (abs(offset) % 3600) / 60)
    }
}
