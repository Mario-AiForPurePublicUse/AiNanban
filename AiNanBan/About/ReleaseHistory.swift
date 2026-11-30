import Foundation

/// A semantic version, MAJOR.MINOR.PATCH.
struct SemanticVersion: Comparable, Hashable, Sendable {
    let major: Int
    let minor: Int
    let patch: Int

    init?(_ text: String) {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
              let major = Int(parts[0]), let minor = Int(parts[1]), let patch = Int(parts[2])
        else { return nil }
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }
}

/// The customer-facing release history, bundled so it works offline.
///
/// `ReleaseHistory.json` is generated from `release/releases.json` by `scripts/release.py`; it holds
/// only text written for customers. Never edit it by hand.
struct ReleaseHistory: Codable, Equatable, Sendable {
    static let supportedSchema = 1

    enum Category: CaseIterable, Hashable, Sendable {
        case features, improvements, fixes, security, compatibility, limitations

        var title: String {
            switch self {
            case .features: "New Features"
            case .improvements: "Improvements"
            case .fixes: "Bug Fixes"
            case .security: "Security Updates"
            case .compatibility: "Compatibility Changes"
            case .limitations: "Known Limitations"
            }
        }

        var symbol: String {
            switch self {
            case .features: "sparkles"
            case .improvements: "arrow.up.circle"
            case .fixes: "wrench.and.screwdriver"
            case .security: "lock.shield"
            case .compatibility: "arrow.triangle.2.circlepath"
            case .limitations: "exclamationmark.circle"
            }
        }
    }

    struct Section: Identifiable, Equatable, Sendable {
        let category: Category
        let items: [String]
        var id: Category { category }
    }

    struct Release: Codable, Equatable, Identifiable, Sendable {
        var version: String
        var build: Int
        /// True once the version has been published. False for a pre-release build.
        var released: Bool
        /// YYYY-MM-DD, present only for a released version.
        var date: String?
        /// For a version that was never released on its own: the later version that delivered it.
        var includedIn: String?
        var title: String
        var summary: String
        var features: [String]?
        var improvements: [String]?
        var fixes: [String]?
        var security: [String]?
        var compatibility: [String]?
        var limitations: [String]?

        var id: String { version }

        /// The categories that actually have entries, in display order.
        var sections: [Section] {
            Category.allCases.compactMap { category in
                let items: [String]? = switch category {
                case .features: features
                case .improvements: improvements
                case .fixes: fixes
                case .security: security
                case .compatibility: compatibility
                case .limitations: limitations
                }
                guard let items, !items.isEmpty else { return nil }
                return Section(category: category, items: items)
            }
        }

        /// The release date in the customer's language, or nil when none is recorded.
        var dateText: String? {
            guard let date, let parsed = try? Date(date, strategy: Date.ISO8601FormatStyle().year().month().day()) else { return nil }
            return parsed.formatted(Date.FormatStyle(date: .long, time: .omitted, timeZone: .gmt))
        }

        /// One line saying where this version stands.
        var statusText: String {
            if let dateText { return "Released \(dateText)" }
            if let includedIn { return "Included in \(includedIn)" }
            return "Not released yet"
        }
    }

    var schema: Int
    var releases: [Release]
}

enum ReleaseHistoryError: LocalizedError, Equatable {
    case missing
    case unreadable(String)
    case unsupportedSchema(Int)

    var errorDescription: String? {
        switch self {
        case .missing: "The release history is missing from this build."
        case let .unreadable(reason): "The release history could not be read: \(reason)"
        case let .unsupportedSchema(found): "The release history uses format \(found), which this version of the app does not understand."
        }
    }
}

extension ReleaseHistory {
    /// Reads the history bundled with the app. Fails with the reason rather than showing an empty list.
    static func bundled(in bundle: Bundle = .main) throws -> ReleaseHistory {
        guard let url = bundle.url(forResource: "ReleaseHistory", withExtension: "json")
            ?? bundle.url(forResource: "ReleaseHistory", withExtension: "json", subdirectory: "Resources")
        else { throw ReleaseHistoryError.missing }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw ReleaseHistoryError.unreadable(error.localizedDescription)
        }
        return try decode(data)
    }

    static func decode(_ data: Data) throws -> ReleaseHistory {
        let history: ReleaseHistory
        do {
            history = try JSONDecoder().decode(ReleaseHistory.self, from: data)
        } catch {
            throw ReleaseHistoryError.unreadable(error.localizedDescription)
        }
        guard history.schema == supportedSchema else { throw ReleaseHistoryError.unsupportedSchema(history.schema) }
        return history
    }

    /// The entry for the installed version, or the newest entry when the bundle has none for it.
    func release(installed version: String) -> Release? {
        releases.first { $0.version == version } ?? releases.first
    }
}

/// Decides which releases to announce after an update. Pure, so each rule can be tested.
enum WhatsNew {
    /// - Parameters:
    ///   - installed: the version running now.
    ///   - lastAnnounced: the version whose changes the customer was last shown, or nil if none is recorded.
    ///   - setupFinished: false while the customer is new to the app and still setting up.
    /// - Returns: the releases to show, newest first. Empty when there is nothing new, when the
    ///   customer is new, or when the app was downgraded.
    static func announcement(in history: ReleaseHistory, installed: String, lastAnnounced: String?, setupFinished: Bool) -> [ReleaseHistory.Release] {
        guard setupFinished, lastAnnounced != installed, let installedVersion = SemanticVersion(installed) else { return [] }
        // Never announce a version newer than the one running.
        let shippedHere = history.releases.filter { release in
            SemanticVersion(release.version).map { $0 <= installedVersion } ?? false
        }
        guard let lastAnnounced else {
            // Updated from a build that did not record what it had shown: announce this version and
            // anything that was folded into it, not the whole history.
            return shippedHere.filter { $0.version == installed || $0.includedIn == installed }
        }
        guard let lastVersion = SemanticVersion(lastAnnounced), lastVersion < installedVersion else { return [] }
        return shippedHere.filter { release in
            SemanticVersion(release.version).map { $0 > lastVersion } ?? false
        }
    }
}
