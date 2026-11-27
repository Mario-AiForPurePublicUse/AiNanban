import Foundation
import Observation

struct ChatMessage: Identifiable, Equatable {
    enum Role { case user, assistant, error }

    let id = UUID()
    var role: Role
    var text: String
    /// The assistant is still writing this message.
    var isStreaming = false
    /// The owner stopped the answer before it finished. The text is what had been written.
    var wasStopped = false
}

/// The conversation with the on-device model: streams an answer as it is written, can stop it at
/// any moment, and keeps the exchange so later questions have context.
@MainActor @Observable
final class ChatStore {
    private(set) var messages: [ChatMessage] = []
    private(set) var isReplying = false
    /// Timing of the most recent answer, for the Local Intelligence screen.
    private(set) var lastMetrics: GenerationMetrics?

    private let intelligence: IntelligenceStore
    private let assistant: AssistantStore
    private let profile: ProfileStore
    private let memory: MemoryStore
    @ObservationIgnored private var generation: Task<Void, Never>?
    /// The reply being written. A finished or abandoned answer only resets state if it is still this one.
    @ObservationIgnored private var activeReplyID: UUID?

    init(intelligence: IntelligenceStore, assistant: AssistantStore, profile: ProfileStore, memory: MemoryStore) {
        self.intelligence = intelligence
        self.assistant = assistant
        self.profile = profile
        self.memory = memory
    }

    /// Stops any answer being written and drops the conversation (on sign-out or account deletion).
    func clear() {
        generation?.cancel()
        generation = nil
        activeReplyID = nil
        messages.removeAll()
        lastMetrics = nil
        isReplying = false
    }

    /// Starts an answer. Returns immediately; the reply streams into `messages`.
    func send(_ text: String) {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !isReplying else { return }

        let history = messages
        messages.append(ChatMessage(role: .user, text: prompt))
        let reply = ChatMessage(role: .assistant, text: "", isStreaming: true)
        messages.append(reply)
        isReplying = true
        activeReplyID = reply.id
        generation = Task { [weak self] in
            await self?.answer(prompt, history: history, replyID: reply.id)
        }
    }

    /// Stops the answer being written. What was written so far stays.
    func stop() {
        generation?.cancel()
    }

    // MARK: Generating

    private func answer(_ prompt: String, history: [ChatMessage], replyID: UUID) async {
        defer {
            if activeReplyID == replyID {
                activeReplyID = nil
                isReplying = false
                generation = nil
            }
        }
        do {
            let engine = try await intelligence.readyEngine()
            let request = makeRequest(for: prompt, history: history)
            for try await event in engine.generate(messages: request, options: GenerationOptions()) {
                guard messages.contains(where: { $0.id == replyID }) else { return }
                switch event {
                case let .text(chunk): update(replyID) { $0.text += chunk }
                case let .finished(metrics): lastMetrics = metrics
                }
            }
            update(replyID) {
                $0.isStreaming = false
                $0.wasStopped = Task.isCancelled
            }
        } catch {
            settleAsError(replyID, error)
        }
    }

    private func makeRequest(for prompt: String, history: [ChatMessage]) -> [EngineMessage] {
        let owner = assistant.value.addressUserAs.trimmingCharacters(in: .whitespacesAndNewlines)
        let context = PromptContext(
            assistantName: assistant.value.name,
            ownerName: owner.isEmpty ? profile.value.firstName : owner,
            style: assistant.value.style,
            languageName: assistant.value.language.name,
            knowledge: KnowledgeRetriever.relevant(to: prompt, in: memory.entries)
        )
        let past: [EngineMessage] = history.compactMap { message in
            switch message.role {
            case .user: EngineMessage(role: .user, content: message.text)
            case .assistant: EngineMessage(role: .assistant, content: message.text)
            case .error: nil
            }
        }
        let turns = PromptBuilder.conversation(from: past + [EngineMessage(role: .user, content: prompt)])
        return [EngineMessage(role: .system, content: PromptBuilder.system(context))] + turns
    }

    private func update(_ id: UUID, _ change: (inout ChatMessage) -> Void) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        change(&messages[index])
    }

    /// Turns the unfinished reply into the real reason it failed.
    private func settleAsError(_ id: UUID, _ error: Error) {
        update(id) {
            $0.role = .error
            $0.text = error.localizedDescription
            $0.isStreaming = false
        }
    }
}
