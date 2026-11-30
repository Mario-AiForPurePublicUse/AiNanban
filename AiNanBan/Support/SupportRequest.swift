import Foundation
import UIKit

enum SupportConfig {
    static let address = "support@aiforpurepublicuse.ai"
}

enum SupportCategory: String, Codable, CaseIterable, Identifiable {
    case bug, feature, question, feedback

    var id: String { rawValue }

    var title: String {
        switch self {
        case .bug: "Report a bug"
        case .feature: "Request a feature"
        case .question: "Ask a question"
        case .feedback: "Share feedback"
        }
    }

    var symbol: String {
        switch self {
        case .bug: "ladybug"
        case .feature: "lightbulb"
        case .question: "questionmark.bubble"
        case .feedback: "heart.text.square"
        }
    }

    /// Words used in the email subject so the support team can sort the mailbox.
    var subjectLabel: String {
        switch self {
        case .bug: "Bug report"
        case .feature: "Feature request"
        case .question: "Question"
        case .feedback: "Feedback"
        }
    }

    var prompt: String {
        switch self {
        case .bug: "What happened, and what did you expect? What were you doing just before?"
        case .feature: "What would you like AiNanBan to do?"
        case .question: "What would you like to know?"
        case .feedback: "What's on your mind?"
        }
    }
}

struct SupportRequest: Identifiable, Codable, Equatable {
    enum Status: String, Codable {
        /// The email was prepared but the owner has not said they sent it.
        case prepared
        /// The owner confirmed the email was sent from their Mail app.
        case sent
    }

    var id = UUID()
    var reference: String
    var category: SupportCategory
    var message: String
    var contactName: String
    var contactEmail: String
    var createdAt = Date.now
    var appVersion: String
    /// Present only when the owner chose to include diagnostics; this is exactly what was added.
    var diagnostics: String?
    var status = Status.prepared
}

/// A short, unique, readable reference the owner can quote: `ANB-251128-K7Q2M`.
enum SupportReference {
    private static let alphabet = Array("ABCDEFGHJKMNPQRSTUVWXYZ23456789")

    static func make<G: RandomNumberGenerator>(now: Date = .now, using generator: inout G) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyMMdd"
        let day = formatter.string(from: now)
        let tail = String((0..<5).map { _ in alphabet.randomElement(using: &generator)! })
        return "ANB-\(day)-\(tail)"
    }

    static func make(now: Date = .now) -> String {
        var generator = SystemRandomNumberGenerator()
        return make(now: now, using: &generator)
    }
}

/// What gets sent, and nothing else. No memory, calendar, contacts, calls or conversations are
/// ever added; diagnostics are added only when the owner ticked the box, and they are shown first.
enum SupportComposer {
    static func diagnostics(modelStatus: String, now: Date = .now) -> String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return [
            "App version: \(version) (\(build))",
            "iOS: \(UIDevice.current.systemVersion)",
            "Device: \(deviceIdentifier())",
            "Language: \(Locale.current.identifier)",
            "On-device model: \(modelStatus)",
        ].joined(separator: "\n")
    }

    static func deviceIdentifier() -> String {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return "\(simulated) (simulator)" }
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: &system.machine) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
    }

    static func subject(for request: SupportRequest) -> String {
        "[\(request.reference)] \(request.category.subjectLabel)"
    }

    static func body(for request: SupportRequest) -> String {
        var lines = [
            "Reference: \(request.reference)",
            "Category: \(request.category.subjectLabel)",
            "App version: \(request.appVersion)",
            "",
            request.message,
            "",
            "From: \(request.contactName) <\(request.contactEmail)>",
        ]
        if let diagnostics = request.diagnostics {
            lines += ["", "Diagnostics (included at the sender's request):", diagnostics]
        }
        return lines.joined(separator: "\n")
    }

    /// A `mailto:` link that opens the owner's Mail app with everything filled in. Nothing is sent
    /// until they press Send there.
    static func mailURL(for request: SupportRequest) -> URL? {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = SupportConfig.address
        components.queryItems = [
            URLQueryItem(name: "subject", value: subject(for: request)),
            URLQueryItem(name: "body", value: body(for: request)),
        ]
        return components.url
    }
}

typealias SupportStore = PersistedValue<[SupportRequest]>

extension SupportStore {
    convenience init() {
        self.init(fileName: "support.json", defaultValue: [])
    }

    func add(_ request: SupportRequest) {
        value.insert(request, at: 0)
    }

    func markSent(_ id: SupportRequest.ID) {
        guard let index = value.firstIndex(where: { $0.id == id }) else { return }
        value[index].status = .sent
    }

    func delete(_ id: SupportRequest.ID) {
        value.removeAll { $0.id == id }
    }
}
