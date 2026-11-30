#if targetEnvironment(simulator)
import Foundation

/// A scripted engine for developing and demonstrating the interface in the iOS Simulator, where the
/// real language model cannot run.
///
/// It is **not** a language model and everything it says is labelled that way. It is compiled only
/// into simulator builds, so a build for a physical iPhone cannot contain it, and the factory never
/// selects it anywhere else. It needs no model download and never touches the network.
///
/// It is deterministic: the same message always produces the same reply, so interface behaviour
/// (streaming, stopping, errors, action proposals) can be exercised and tested repeatably.
actor DemonstrationEngine: InferenceEngine {
    /// Present in a binary only when this engine is compiled in. `scripts/validate_build.py` fails a
    /// device build that contains it.
    static let marker = "AINANBAN_DEMONSTRATION_ENGINE_V1"

    /// Prefix on every reply, so a demonstration can never be mistaken for model output.
    static let label = "Demonstration response (no language model is running): "

    private var loaded = false
    private let chunkDelay: Duration

    init(chunkDelay: Duration = .milliseconds(35)) {
        self.chunkDelay = chunkDelay
    }

    var isLoaded: Bool { loaded }

    func load(from directory: URL) async throws {
        loaded = true
    }

    func unload() {
        loaded = false
    }

    private nonisolated static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    nonisolated func generate(
        messages: [EngineMessage],
        options: GenerationOptions
    ) -> AsyncThrowingStream<GenerationEvent, Error> {
        let reply = DemonstrationScript.reply(to: messages.last { $0.role == .user }?.content ?? "")
        let delay = chunkDelay
        return AsyncThrowingStream { continuation in
            let task = Task {
                let clock = ContinuousClock()
                let start = clock.now
                if let failure = reply.failure {
                    try? await Task.sleep(for: delay)
                    continuation.finish(throwing: failure)
                    return
                }
                var first: Double?
                var emitted = 0
                for chunk in reply.chunks {
                    if Task.isCancelled { break }
                    try? await Task.sleep(for: delay)
                    if Task.isCancelled { break }
                    if first == nil { first = Self.seconds(start.duration(to: clock.now)) }
                    continuation.yield(.text(chunk))
                    emitted += 1
                }
                var metrics = GenerationMetrics()
                metrics.generatedTokens = emitted
                metrics.firstTextSeconds = first
                metrics.stopReason = Task.isCancelled ? .cancelled : .endOfText
                continuation.yield(.finished(metrics))
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// The fixed replies. Phrases pick a reply; nothing here understands language.
enum DemonstrationScript {
    struct Reply: Equatable {
        var chunks: [String]
        var failure: DemonstrationFailure?
    }

    struct DemonstrationFailure: LocalizedError, Equatable {
        var errorDescription: String? { "Demonstration error: this failure was requested with the phrase demo:error." }
    }

    /// Trigger phrases, documented in docs/development-environments.md.
    static func reply(to text: String, now: Date = .now, timeZone: TimeZone = .current) -> Reply {
        let lower = text.lowercased()
        if lower.contains("demo:error") { return Reply(chunks: [], failure: DemonstrationFailure()) }
        if lower.contains("demo:long") {
            let sentence = "This is a deliberately long scripted reply so that stopping it halfway can be tried. "
            return Reply(chunks: words(DemonstrationEngine.label + String(repeating: sentence, count: 8)), failure: nil)
        }

        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: now) ?? now
        func at(_ hour: Int) -> String {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            let date = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: tomorrow) ?? tomorrow
            let formatter = ISO8601DateFormatter()
            formatter.timeZone = timeZone
            formatter.formatOptions = [.withInternetDateTime]
            return formatter.string(from: date)
        }

        let proposal: (String, String)?
        if lower.contains("available") || lower.contains("free ") || lower.contains("find a time") {
            proposal = ("Let me look for free times tomorrow.", #"{"tool":"check_availability","arguments":{"start":"\#(at(9))","end":"\#(at(17))","duration_minutes":30}}"#)
        } else if lower.contains("calendar") || lower.contains("what's on") {
            proposal = ("Let me look at your calendar for tomorrow.", #"{"tool":"read_calendar","arguments":{"start":"\#(at(0))","end":"\#(at(23))"}}"#)
        } else if lower.contains("schedule") || lower.contains("book") || lower.contains("meeting") || lower.contains("appointment") {
            proposal = ("I can set that up for tomorrow morning.", #"{"tool":"create_event","arguments":{"title":"Demonstration meeting","start":"\#(at(10))","duration_minutes":30}}"#)
        } else if lower.contains("remind") {
            proposal = ("I can add a reminder for tomorrow morning.", #"{"tool":"create_reminder","arguments":{"title":"Demonstration reminder","due":"\#(at(9))"}}"#)
        } else if lower.contains("call back") || lower.contains("callback") {
            proposal = ("I can note a callback request.", #"{"tool":"request_callback","arguments":{"name":"Demonstration caller","note":"Asked for a call back."}}"#)
        } else if lower.contains("contact") || lower.contains("phone number") {
            proposal = ("Let me look that up in Contacts.", #"{"tool":"search_contacts","arguments":{"query":"Demonstration"}}"#)
        } else if lower.contains("commit") || lower.contains("promise") {
            proposal = ("I can track that as a commitment.", #"{"tool":"create_commitment","arguments":{"description":"Demonstration commitment"}}"#)
        } else {
            proposal = nil
        }

        guard let (sentence, call) = proposal else {
            return Reply(
                chunks: words(DemonstrationEngine.label + "I am a scripted stand-in. Try asking me to schedule a meeting, find a free time, set a reminder, add a contact lookup, track a commitment or note a callback."),
                failure: nil
            )
        }
        return Reply(chunks: words(DemonstrationEngine.label + sentence + " ") + ["<tool_call>", call, "</tool_call>"], failure: nil)
    }

    /// Two words at a time, keeping the spaces, so streaming looks like a model's.
    private static func words(_ text: String) -> [String] {
        let parts = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        var chunks: [String] = []
        var index = 0
        while index < parts.count {
            let end = min(index + 2, parts.count)
            let piece = parts[index..<end].joined(separator: " ")
            chunks.append(end < parts.count ? piece + " " : piece)
            index = end
        }
        return chunks
    }
}
#endif
