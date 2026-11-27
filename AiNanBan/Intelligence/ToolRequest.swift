import Foundation

/// A JSON value, as found in a tool request's arguments.
enum JSONValue: Codable, Equatable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case null
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([JSONValue].self) { self = .array(value) }
        else { self = .object(try container.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .string(value): try container.encode(value)
        case let .number(value): try container.encode(value)
        case let .bool(value): try container.encode(value)
        case .null: try container.encodeNil()
        case let .array(value): try container.encode(value)
        case let .object(value): try container.encode(value)
        }
    }
}

struct ToolParameter: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case string(maxLength: Int)
        case integer(range: ClosedRange<Int>)
        case boolean
        /// ISO 8601 date and time, for example `2026-12-01T15:00:00Z`.
        case dateTime
        case oneOf([String])
    }

    let name: String
    let kind: Kind
    let isRequired: Bool
}

/// What the model is allowed to ask for. A definition says which tool, with which arguments;
/// it does not run anything. Execution belongs to native code, behind the permission engine.
struct ToolDefinition: Equatable, Sendable {
    let name: String
    let summary: String
    let parameters: [ToolParameter]
}

/// A request that passed validation. It is a proposal: nothing has been done yet.
struct ToolRequest: Equatable, Sendable {
    let tool: String
    let arguments: [String: JSONValue]
}

struct ToolRejection: Equatable, Sendable, LocalizedError {
    let tool: String?
    let reason: String

    var errorDescription: String? {
        tool.map { "Rejected \($0): \(reason)" } ?? "Rejected tool request: \(reason)"
    }
}

/// Finds tool requests in model output and checks each one against the registered definitions.
///
/// The model writes `<tool_call>{"tool": "...", "arguments": {...}}</tool_call>`. Anything that
/// is not valid JSON, names an unknown tool, has unknown or missing arguments, or has a value
/// of the wrong type or size is rejected with a reason. Text inside calls is data supplied by the
/// model, which may itself have been steered by a caller's words or an email, so it is never
/// trusted as an instruction: it only ever becomes a `ToolRequest` for the permission engine to judge.
struct ToolRegistry: Sendable {
    let definitions: [ToolDefinition]
    var maxCallsPerReply = 3

    private static let opening = "<tool_call>"
    private static let closing = "</tool_call>"

    /// The text that tells the model which tools exist and how to call them.
    func promptSection() -> String {
        guard !definitions.isEmpty else { return "" }
        var lines = ["To act, reply with <tool_call>{\"tool\": NAME, \"arguments\": {...}}</tool_call> and nothing else. Available tools:"]
        for definition in definitions {
            let parameters = definition.parameters
                .map { "\($0.name)\($0.isRequired ? "" : "?"): \(Self.describe($0.kind))" }
                .joined(separator: ", ")
            lines.append("- \(definition.name)(\(parameters)): \(definition.summary)")
        }
        return lines.joined(separator: "\n")
    }

    /// Every tool call in `output`, each either validated or rejected.
    func parse(_ output: String) -> [Result<ToolRequest, ToolRejection>] {
        var results: [Result<ToolRequest, ToolRejection>] = []
        var remaining = output[...]
        while let open = remaining.range(of: Self.opening) {
            let afterOpen = remaining[open.upperBound...]
            guard let close = afterOpen.range(of: Self.closing) else {
                results.append(.failure(ToolRejection(tool: nil, reason: "A tool call was started but never closed.")))
                break
            }
            if results.count >= maxCallsPerReply {
                results.append(.failure(ToolRejection(tool: nil, reason: "More than \(maxCallsPerReply) tool calls in one reply.")))
                break
            }
            results.append(validate(String(afterOpen[..<close.lowerBound])))
            remaining = afterOpen[close.upperBound...]
        }
        return results
    }

    func validate(_ json: String) -> Result<ToolRequest, ToolRejection> {
        let body = json.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = body.data(using: .utf8),
              let parsed = try? JSONDecoder().decode(JSONValue.self, from: data),
              case let .object(object) = parsed else {
            return .failure(ToolRejection(tool: nil, reason: "The tool call is not a JSON object."))
        }
        guard case let .string(name)? = object["tool"] else {
            return .failure(ToolRejection(tool: nil, reason: "The tool call has no \"tool\" name."))
        }
        guard let definition = definitions.first(where: { $0.name == name }) else {
            return .failure(ToolRejection(tool: name, reason: "There is no tool called \(name)."))
        }
        var arguments: [String: JSONValue] = [:]
        if let supplied = object["arguments"] {
            guard case let .object(values) = supplied else {
                return .failure(ToolRejection(tool: name, reason: "\"arguments\" must be an object."))
            }
            arguments = values
        }
        if let unknown = arguments.keys.sorted().first(where: { key in !definition.parameters.contains { $0.name == key } }) {
            return .failure(ToolRejection(tool: name, reason: "Unknown argument \"\(unknown)\"."))
        }
        for parameter in definition.parameters {
            guard let value = arguments[parameter.name] else {
                if parameter.isRequired {
                    return .failure(ToolRejection(tool: name, reason: "Missing required argument \"\(parameter.name)\"."))
                }
                continue
            }
            if let problem = Self.problem(with: value, for: parameter) {
                return .failure(ToolRejection(tool: name, reason: "Argument \"\(parameter.name)\" \(problem)."))
            }
        }
        return .success(ToolRequest(tool: name, arguments: arguments))
    }

    private static func problem(with value: JSONValue, for parameter: ToolParameter) -> String? {
        switch (parameter.kind, value) {
        case let (.string(maxLength), .string(text)):
            return text.count > maxLength ? "is longer than \(maxLength) characters" : nil
        case let (.integer(range), .number(number)):
            guard number == number.rounded(), range.contains(Int(number)) else { return "must be a whole number from \(range.lowerBound) to \(range.upperBound)" }
            return nil
        case (.boolean, .bool):
            return nil
        case let (.dateTime, .string(text)):
            return ISO8601DateFormatter().date(from: text) == nil ? "is not an ISO 8601 date and time" : nil
        case let (.oneOf(options), .string(text)):
            return options.contains(text) ? nil : "must be one of \(options.joined(separator: ", "))"
        default:
            return "has the wrong type"
        }
    }

    private static func describe(_ kind: ToolParameter.Kind) -> String {
        switch kind {
        case .string: "text"
        case let .integer(range): "whole number \(range.lowerBound)-\(range.upperBound)"
        case .boolean: "true or false"
        case .dateTime: "ISO 8601 date and time"
        case let .oneOf(options): options.joined(separator: " | ")
        }
    }
}
