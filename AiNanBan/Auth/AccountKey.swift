import CryptoKit
import Foundation

/// A stable, non-reversible identifier for the signed-in account, used to stamp everything stored for
/// that account. A stamp that does not match the current account means the data belongs to someone
/// else, and it is set aside instead of being shown.
@MainActor
enum AccountKey {
    static func make(for email: String) -> String {
        let normalized = AuthStore.normalized(email)
        return SHA256.hash(data: Data("ainanban-account:\(normalized)".utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
    }
}

extension AuthStore {
    /// The signed-in account's key, or nil when nobody is signed in and unlocked.
    var currentAccountKey: String? {
        guard phase == .active, let accountEmail else { return nil }
        return AccountKey.make(for: accountEmail)
    }

    var isAuthenticated: Bool { phase == .active }
}

/// Data stamped with the account it belongs to.
protocol AccountOwned {
    var ownerKey: String? { get set }
}

enum AccountAdoption: Equatable {
    /// The data had no owner yet and now belongs to this account.
    case claimed
    case matched
    /// It belonged to a different account and was kept aside under a new name.
    case quarantined(asideAs: String?)
}

extension PersistedValue where Value: AccountOwned {
    /// Claims unowned data, accepts matching data, and sets mismatching data aside.
    @discardableResult
    func adopt(accountKey: String) throws -> AccountAdoption {
        switch value.ownerKey {
        case nil:
            value.ownerKey = accountKey
            return .claimed
        case accountKey?:
            return .matched
        default:
            let name = try setAsideAndReset(label: "other-account")
            value.ownerKey = accountKey
            return .quarantined(asideAs: name)
        }
    }
}
