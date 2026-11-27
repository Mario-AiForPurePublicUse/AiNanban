import Foundation

/// Boundary between the agent and whatever runs the local model.
/// `ChatStore` depends only on this, so the engine behind it (the Locally AI app today)
/// can be replaced without touching UI or conversation state.
protocol ModelDriver: Sendable {
    func reply(to prompt: String) async throws -> String
}

enum ModelDriverError: LocalizedError {
    case shortcutsLaunchFailed(shortcut: String)
    case shortcutFailed(shortcut: String, message: String?)
    case shortcutCancelled(shortcut: String)
    case callbackMissingResult(shortcut: String, callback: URL)
    case unexpectedCallback(callback: URL)

    var errorDescription: String? {
        switch self {
        case let .shortcutsLaunchFailed(shortcut):
            "Opening the Shortcuts app failed: iOS refused the run-shortcut URL for \"\(shortcut)\" (UIApplication.open returned false)."
        case let .shortcutFailed(shortcut, message):
            "Shortcut \"\(shortcut)\" failed: \(message ?? "the x-error callback carried no errorMessage")."
        case let .shortcutCancelled(shortcut):
            "Shortcut \"\(shortcut)\" was cancelled in the Shortcuts app (x-cancel callback)."
        case let .callbackMissingResult(shortcut, callback):
            "Shortcut \"\(shortcut)\" finished, but its x-success callback had no result parameter: \(callback.absoluteString)"
        case let .unexpectedCallback(callback):
            "Received a callback URL this app does not handle: \(callback.absoluteString)"
        }
    }
}
