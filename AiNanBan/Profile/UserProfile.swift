import Foundation

/// Who the account belongs to. Entered during sign-up; never hardcoded.
struct UserProfile: Codable, Equatable {
    var fullName = ""
    var email = ""
    var phone = ""

    var firstName: String {
        fullName.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
    }
}

typealias ProfileStore = PersistedValue<UserProfile>

extension ProfileStore {
    convenience init() {
        self.init(fileName: "profile.json", defaultValue: UserProfile())
    }
}
