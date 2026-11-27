import Foundation
import Observation

struct ChatMessage: Identifiable, Equatable {
    enum Role { case user, assistant, error }

    let id = UUID()
    let role: Role
    let text: String
}

@MainActor @Observable
final class ChatStore {
    private(set) var messages: [ChatMessage] = []
    private(set) var isReplying = false
    private let driver: any ModelDriver

    init(driver: any ModelDriver) {
        self.driver = driver
    }

    /// Drops the conversation held in memory (on sign-out or account deletion).
    func clear() {
        messages.removeAll()
    }

    func send(_ text: String) async {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !isReplying else { return }

        messages.append(ChatMessage(role: .user, text: prompt))
        isReplying = true
        defer { isReplying = false }

        do {
            let answer = try await driver.reply(to: prompt)
            messages.append(ChatMessage(role: .assistant, text: answer))
        } catch {
            messages.append(ChatMessage(role: .error, text: error.localizedDescription))
        }
    }
}
