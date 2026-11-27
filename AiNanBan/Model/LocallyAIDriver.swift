import UIKit

/// Drives Locally AI through the Shortcuts app's x-callback-url scheme.
///
/// Locally AI has no documented API, so the hand-off is a shortcut the user installs:
/// it takes Text input, asks Locally AI, and outputs the answer text.
/// `reply(to:)` opens `shortcuts://x-callback-url/run-shortcut` and suspends until Shortcuts
/// calls back into this app; `handleCallback(_:)` (wired to `onOpenURL`) resumes it.
@MainActor
final class LocallyAIDriver: ModelDriver {
    static let callbackScheme = "ainanban"

    private let shortcutName: String
    private var pending: CheckedContinuation<String, Error>?

    init(shortcutName: String = "AiNanBan Ask") {
        self.shortcutName = shortcutName
    }

    func reply(to prompt: String) async throws -> String {
        let url = runShortcutURL(prompt: prompt)
        return try await withCheckedThrowingContinuation { continuation in
            pending = continuation
            Task {
                if await !UIApplication.shared.open(url) {
                    finish(.failure(ModelDriverError.shortcutsLaunchFailed(shortcut: shortcutName)))
                }
            }
        }
    }

    func handleCallback(_ url: URL) {
        guard url.scheme == Self.callbackScheme, pending != nil else { return }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }

        switch url.host {
        case "success":
            if let result = value("result") {
                finish(.success(result))
            } else {
                finish(.failure(ModelDriverError.callbackMissingResult(shortcut: shortcutName, callback: url)))
            }
        case "cancel":
            finish(.failure(ModelDriverError.shortcutCancelled(shortcut: shortcutName)))
        case "error":
            finish(.failure(ModelDriverError.shortcutFailed(shortcut: shortcutName, message: value("errorMessage"))))
        default:
            finish(.failure(ModelDriverError.unexpectedCallback(callback: url)))
        }
    }

    private func finish(_ result: Result<String, Error>) {
        guard let continuation = pending else { return }
        pending = nil
        continuation.resume(with: result)
    }

    private func runShortcutURL(prompt: String) -> URL {
        let callback = { (host: String) in "\(Self.callbackScheme)://\(host)" }
        let parameters = [
            ("name", shortcutName),
            ("input", "text"),
            ("text", prompt),
            ("x-success", callback("success")),
            ("x-cancel", callback("cancel")),
            ("x-error", callback("error")),
        ]
        let query = parameters
            .map { "\($0.0)=\(Self.encode($0.1))" }
            .joined(separator: "&")
        return URL(string: "shortcuts://x-callback-url/run-shortcut?\(query)")!
    }

    /// Percent-encodes everything except RFC 3986 unreserved ASCII, so `&`, `+`, `=` in a prompt survive.
    private static func encode(_ value: String) -> String {
        let unreserved = CharacterSet(
            charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~"
        )
        return value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? value
    }
}
