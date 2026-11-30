import Foundation

struct EngineMessage: Equatable, Sendable {
    enum Role: String, Sendable { case system, user, assistant }

    let role: Role
    let content: String
}

struct GenerationOptions: Equatable, Sendable {
    var maxTokens = 512
    var temperature: Float = 0.6
    var topP: Float = 0.95
}

struct GenerationMetrics: Equatable, Sendable {
    enum StopReason: String, Sendable { case endOfText, maxTokens, cancelled }

    var promptTokens = 0
    var generatedTokens = 0
    /// Seconds from the request to the first piece of text. Includes processing the prompt.
    var firstTextSeconds: Double?
    var totalSeconds = 0.0
    var tokensPerSecond = 0.0
    var stopReason: StopReason = .endOfText
}

enum GenerationEvent: Sendable {
    case text(String)
    case finished(GenerationMetrics)
}

enum EngineError: LocalizedError {
    case notLoaded
    case loadFailed(stage: String, underlying: String)
    /// The real runtime cannot run in this environment. Thrown before any MLX call is made.
    case runtimeUnavailable(RuntimeUnavailability)

    var errorDescription: String? {
        switch self {
        case .notLoaded:
            "No language model is loaded."
        case let .loadFailed(stage, underlying):
            "Loading the language model failed while \(stage): \(underlying)"
        case let .runtimeUnavailable(reason):
            reason.explanation
        }
    }
}

/// The seam between the app and whatever runs the language model. Everything above this
/// (chat, voice, tool proposals) depends only on the protocol, so replacing the model or the
/// framework underneath touches one file.
///
/// A generation stops when the consumer of its stream stops: cancelling the task that iterates
/// the stream, or breaking out of the loop, halts decoding.
protocol InferenceEngine: Sendable {
    var isLoaded: Bool { get async }
    func load(from directory: URL) async throws
    func unload() async
    func generate(messages: [EngineMessage], options: GenerationOptions) -> AsyncThrowingStream<GenerationEvent, Error>
}

/// Resident memory of this process in bytes (`phys_footprint`, the figure iOS enforces limits on).
enum ProcessMemory {
    static func footprintBytes() -> UInt64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : nil
    }
}
