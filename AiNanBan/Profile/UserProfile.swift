import Foundation

/// Who the account belongs to. Entered during sign-up; never hardcoded.
struct UserProfile: Codable, Equatable {
    var fullName = ""
    var email = ""
    var phone = ""
    /// An IANA identifier such as "Asia/Kolkata". Nil means "follow this iPhone".
    var timeZoneIdentifier: String?

    init(fullName: String = "", email: String = "", phone: String = "", timeZoneIdentifier: String? = nil) {
        self.fullName = fullName
        self.email = email
        self.phone = phone
        self.timeZoneIdentifier = timeZoneIdentifier
    }

    // Every key is optional so files written by an older version still load.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        fullName = try values.decodeIfPresent(String.self, forKey: .fullName) ?? ""
        email = try values.decodeIfPresent(String.self, forKey: .email) ?? ""
        phone = try values.decodeIfPresent(String.self, forKey: .phone) ?? ""
        timeZoneIdentifier = try values.decodeIfPresent(String.self, forKey: .timeZoneIdentifier)
    }

    var firstName: String {
        fullName.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
    }

    /// The chosen time zone, or this iPhone's when none was chosen or the identifier is unknown.
    var timeZone: TimeZone {
        timeZoneIdentifier.flatMap(TimeZone.init(identifier:)) ?? .current
    }
}

typealias ProfileStore = PersistedValue<UserProfile>

extension ProfileStore {
    convenience init() {
        self.init(fileName: "profile.json", defaultValue: UserProfile())
    }
}
