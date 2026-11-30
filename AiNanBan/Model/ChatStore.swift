import Foundation
import Observation

struct ChatMessage: Identifiable, Equatable {
    enum Role: String { case user, assistant, error, notice }
    /// Who produced it. A demonstration reply is never presented as model output.
    enum Source: String { case owner, model, demonstration }

    var id = UUID()
    var role: Role
    var text: String
    var createdAt = Date.now
    /// The assistant is still writing this message.
    var isStreaming = false
    /// The owner stopped the answer before it finished. The text is what had been written.
    var wasStopped = false
    var source: Source = .owner
    /// Actions this message led to, shown as cards under it.
    var actionIDs: [UUID] = []

    var stored: StoredMessage {
        StoredMessage(id: id, role: role.rawValue, text: text, createdAt: createdAt, wasStopped: wasStopped, source: source.rawValue, actionIDs: actionIDs)
    }

    init(id: UUID = UUID(), role: Role, text: String, createdAt: Date = .now, isStreaming: Bool = false, wasStopped: Bool = false, source: Source = .owner, actionIDs: [UUID] = []) {
        self.id = id
        self.role = role
        self.text = text
        self.createdAt = createdAt
        self.isStreaming = isStreaming
        self.wasStopped = wasStopped
        self.source = source
        self.actionIDs = actionIDs
    }

    init(_ stored: StoredMessage) {
        self.init(
            id: stored.id, role: Role(rawValue: stored.role) ?? .notice, text: stored.text, createdAt: stored.createdAt,
            wasStopped: stored.wasStopped, source: Source(rawValue: stored.source) ?? .owner, actionIDs: stored.actionIDs
        )
    }
}

/// Hides tool calls from what the owner reads. The model writes `<tool_call>…</tool_call>` to ask
/// for an action; that is for the app, not for display, and an unfinished one is hidden too.
enum ToolCallFilter {
    private static let opening = "<tool_call>"
    private static let closing = "</tool_call>"

    static func visible(_ raw: String) -> String {
        var text = raw
        while let open = text.range(of: opening) {
            if let close = text.range(of: closing, range: open.upperBound..<text.endIndex) {
                text.removeSubrange(open.lowerBound..<close.upperBound)
            } else {
                text.removeSubrange(open.lowerBound..<text.endIndex)
            }
        }
        // A tag still arriving: "<", "<to", "<tool_ca"…
        for length in stride(from: min(opening.count - 1, text.count), through: 1, by: -1) {
            if opening.hasPrefix(String(text.suffix(length))) { text.removeLast(length); break }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// What happens to an answer while it is written, for a listener that needs to follow it as it
/// goes (the voice conversation speaks it). Every event names the reply it belongs to.
enum ReplyEvent: Equatable {
    /// All the words the owner can read so far, tool calls removed.
    case text(replyID: UUID, visible: String)
    /// Something the assistant added after the reply: a question it needs answered, or a note that an action could not be taken.
    case addendum(replyID: UUID, text: String)
    /// The answer is complete (or was stopped) and anything it proposed has been handled.
    case finished(replyID: UUID, stopped: Bool)
    case failed(replyID: UUID, reason: String)
}

/// The conversation with the assistant: streams an answer as it is written, can stop it at any
/// moment, keeps the exchange for context and for later, and hands any actions the assistant
/// proposes to the permission pipeline. It never executes anything itself.
@MainActor @Observable
final class ChatStore {
    private(set) var messages: [ChatMessage] = []
    private(set) var isReplying = false
    /// Timing of the most recent answer, for the Local Intelligence screen.
    private(set) var lastMetrics: GenerationMetrics?
    /// What the owner has typed and not sent. Survives closing the conversation.
    var draft = ""
    private(set) var conversationID = UUID()
    /// Told about each answer as it is written. At most one listener; the voice conversation.
    @ObservationIgnored var replyObserver: (@MainActor (ReplyEvent) -> Void)?

    private let intelligence: IntelligenceStore
    private let assistant: AssistantStore
    private let profile: ProfileStore
    private let memory: MemoryStore
    private let actions: ActionCenter?
    private let conversations: ConversationStore?
    @ObservationIgnored private var generation: Task<Void, Never>?
    /// The reply being written. A finished or abandoned answer only resets state if it is still this one.
    @ObservationIgnored private var activeReplyID: UUID?
    /// Words are shown at most this often while streaming, so a fast model does not redraw the screen per token.
    @ObservationIgnored private let flushInterval: Duration

    init(
        intelligence: IntelligenceStore, assistant: AssistantStore, profile: ProfileStore, memory: MemoryStore,
        actions: ActionCenter? = nil, conversations: ConversationStore? = nil, flushInterval: Duration = .milliseconds(60)
    ) {
        self.intelligence = intelligence
        self.assistant = assistant
        self.profile = profile
        self.memory = memory
        self.actions = actions
        self.conversations = conversations
        self.flushInterval = flushInterval
    }

    // MARK: Conversations

    /// Stops any answer being written and drops the conversation from the screen (on sign-out or
    /// account deletion). What was saved stays saved for this account.
    func clear() {
        generation?.cancel()
        generation = nil
        activeReplyID = nil
        messages.removeAll()
        lastMetrics = nil
        isReplying = false
        draft = ""
        conversationID = UUID()
    }

    /// Picks the conversation up where the owner left it.
    func restoreLatest() {
        guard messages.isEmpty, let latest = conversations?.latest() else { return }
        open(latest)
    }

    func open(_ conversation: Conversation) {
        stopAndSettle()
        conversationID = conversation.id
        messages = conversation.messages.map(ChatMessage.init)
    }

    func newConversation() {
        persist()
        stopAndSettle()
        messages.removeAll()
        conversationID = UUID()
    }

    func deleteConversation(_ id: UUID) {
        conversations?.delete(id)
        if id == conversationID {
            stopAndSettle()
            messages.removeAll()
            conversationID = UUID()
        }
    }

    // MARK: Sending

    /// Starts an answer. Returns immediately; the reply streams into `messages`. False when nothing was
    /// started (empty text, or an answer is still being written).
    @discardableResult
    func send(_ text: String, origin: RequestOrigin = .ownerTyped) -> Bool {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !isReplying else { return false }
        let message = ChatMessage(role: .user, text: prompt)
        messages.append(message)
        beginReply(to: message, origin: origin)
        return true
    }

    /// How many actions this reply proposed that are still waiting for the owner to approve.
    func pendingApprovalCount(replyID: UUID) -> Int {
        guard let actions, let reply = messages.first(where: { $0.id == replyID }) else { return 0 }
        return reply.actionIDs.filter { actions.record($0)?.state == .awaitingApproval }.count
    }

    /// The id of the reply being written, right after `send` returned true.
    var activeReply: UUID? { activeReplyID }

    /// Asks again after a failure, without repeating the owner's message.
    func retry() {
        guard !isReplying, messages.last?.role == .error,
              let user = messages.dropLast().last(where: { $0.role == .user }) else { return }
        messages.removeLast()
        beginReply(to: user, origin: .ownerTyped)
    }

    /// Writes the last answer again. Actions the first answer led to are not undone and not repeated:
    /// an identical proposal is recognised and shows the action that already exists.
    func regenerate() {
        guard !isReplying, let index = messages.lastIndex(where: { $0.role == .assistant }),
              let user = messages[..<index].last(where: { $0.role == .user }) else { return }
        messages.removeSubrange(index...)
        beginReply(to: user, origin: .ownerTyped)
    }

    /// Stops the answer being written. What was written so far stays.
    func stop() {
        generation?.cancel()
    }

    private func stopAndSettle() {
        generation?.cancel()
        generation = nil
        activeReplyID = nil
        isReplying = false
    }

    private func beginReply(to user: ChatMessage, origin: RequestOrigin) {
        let history = messages.prefix { $0.id != user.id }
        let reply = ChatMessage(role: .assistant, text: "", isStreaming: true)
        messages.append(reply)
        isReplying = true
        activeReplyID = reply.id
        persist()
        generation = Task { [weak self] in
            await self?.answer(user.text, history: Array(history), replyID: reply.id, userMessageID: user.id, origin: origin)
        }
    }

    // MARK: Generating

    private func answer(_ prompt: String, history: [ChatMessage], replyID: UUID, userMessageID: UUID, origin: RequestOrigin) async {
        defer {
            if activeReplyID == replyID {
                activeReplyID = nil
                isReplying = false
                generation = nil
            }
        }
        do {
            let engine = try await intelligence.readyEngine()
            let source: ChatMessage.Source = intelligence.phase.isDemonstrationMode ? .demonstration : .model
            update(replyID) { $0.source = source }
            let request = makeRequest(for: prompt, history: history)

            var raw = ""
            let clock = ContinuousClock()
            var lastFlush = clock.now
            for try await event in engine.generate(messages: request, options: GenerationOptions()) {
                guard messages.contains(where: { $0.id == replyID }) else { return }
                switch event {
                case let .text(chunk):
                    raw += chunk
                    if lastFlush.duration(to: clock.now) >= flushInterval {
                        lastFlush = clock.now
                        let visible = ToolCallFilter.visible(raw)
                        update(replyID) { $0.text = visible }
                        replyObserver?(.text(replyID: replyID, visible: visible))
                    }
                case let .finished(metrics):
                    lastMetrics = metrics
                }
            }
            let stopped = Task.isCancelled
            let visible = ToolCallFilter.visible(raw)
            update(replyID) {
                $0.text = visible
                $0.isStreaming = false
                $0.wasStopped = stopped
            }
            replyObserver?(.text(replyID: replyID, visible: visible))
            // An unfinished reply proposes nothing: stopping an answer never starts an action.
            if !stopped { await handleProposals(in: raw, replyID: replyID, userMessageID: userMessageID, prompt: prompt, origin: origin) }
            persist()
            replyObserver?(.finished(replyID: replyID, stopped: stopped))
        } catch {
            settleAsError(replyID, error)
            persist()
            replyObserver?(.failed(replyID: replyID, reason: error.localizedDescription))
        }
    }

    private func handleProposals(in raw: String, replyID: UUID, userMessageID: UUID, prompt: String, origin: RequestOrigin) async {
        guard let actions else { return }
        for result in SecretaryTools.registry.parse(raw) {
            switch result {
            case let .failure(rejection):
                let note = "I tried to do something I can't: \(rejection.reason)"
                messages.append(ChatMessage(role: .notice, text: note))
                replyObserver?(.addendum(replyID: replyID, text: note))
            case let .success(toolRequest):
                switch await actions.propose(toolRequest, origin: origin, requestID: userMessageID, requestText: prompt) {
                case let .recorded(record), let .duplicate(record):
                    update(replyID) { if !$0.actionIDs.contains(record.id) { $0.actionIDs.append(record.id) } }
                case let .needsClarification(question):
                    messages.append(ChatMessage(role: .assistant, text: question, source: messages.first { $0.id == replyID }?.source ?? .model))
                    replyObserver?(.addendum(replyID: replyID, text: question))
                case let .rejected(reason):
                    let note = "I couldn't do that: \(reason)"
                    messages.append(ChatMessage(role: .notice, text: note))
                    replyObserver?(.addendum(replyID: replyID, text: note))
                }
            }
        }
    }

    private func makeRequest(for prompt: String, history: [ChatMessage]) -> [EngineMessage] {
        let owner = assistant.value.addressUserAs.trimmingCharacters(in: .whitespacesAndNewlines)
        let context = PromptContext(
            assistantName: assistant.value.name,
            ownerName: owner.isEmpty ? profile.value.firstName : owner,
            style: assistant.value.style,
            languageName: assistant.value.language.name,
            timeZone: profile.value.timeZone,
            toolSection: actions == nil ? "" : SecretaryTools.registry.promptSection(),
            knowledge: KnowledgeRetriever.relevant(to: prompt, in: memory.entries)
        )
        let past: [EngineMessage] = history.compactMap { message in
            switch message.role {
            case .user: EngineMessage(role: .user, content: message.text)
            case .assistant where !message.text.isEmpty: EngineMessage(role: .assistant, content: message.text)
            case .assistant, .error, .notice: nil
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

    private func persist() {
        conversations?.upsert(id: conversationID, messages: messages.filter { !$0.isStreaming }.map(\.stored))
    }
}

extension IntelligencePhase {
    var isDemonstrationMode: Bool { if case .demonstration = self { true } else { false } }
}
