import Foundation

// Shapes mirror `shared/types.ts` of the web app (JSON is camelCase).

struct Account: Codable, Equatable {
    let id: String
    let name: String
    let email: String?
    let appleLinked: Bool
    let isAdmin: Bool
}

struct AuthSession: Codable {
    let required: Bool
    let authenticated: Bool
    let user: Account?
}

struct AppleAuthResponse: Decodable {
    let token: String
    let user: Account
}

struct UserSettings: Codable, Equatable {
    var name: String
    var lastName: String = ""
    /// Computed by the server from `birthDate` (read-only); legacy free-text age otherwise.
    var age: String
    /// ISO `yyyy-MM-dd`, or nil when not set.
    var birthDate: String? = nil
    var height: String
    /// "male" | "female" | ""
    var sex: String
    var avatarUrl: String?
    /// TDEE activity factor, or nil when not set.
    var activity: Double? = nil
    /// Current calculator weight (kg) as text, or empty.
    var weight: String = ""
    /// Exercise collections (datasets) selected in exercise pickers, server
    /// tokens; nil = field absent (keep stored selection), [] = all enabled.
    var exerciseCollections: [String]? = nil

    var displayName: String {
        let parts = [name, lastName].map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return parts.joined(separator: " ")
    }

    private enum CodingKeys: String, CodingKey {
        case name, lastName, age, birthDate, height, sex, avatarUrl, activity, weight, exerciseCollections
    }

    init(name: String, lastName: String = "", age: String, birthDate: String? = nil, height: String, sex: String, avatarUrl: String? = nil, activity: Double? = nil, weight: String = "", exerciseCollections: [String]? = nil) {
        self.name = name
        self.lastName = lastName
        self.age = age
        self.birthDate = birthDate
        self.height = height
        self.sex = sex
        self.avatarUrl = avatarUrl
        self.activity = activity
        self.weight = weight
        self.exerciseCollections = exerciseCollections
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        lastName = try c.decodeIfPresent(String.self, forKey: .lastName) ?? ""
        age = Limits.cleanAge(try c.decodeIfPresent(String.self, forKey: .age) ?? "")
        birthDate = try c.decodeIfPresent(String.self, forKey: .birthDate)
        height = Limits.cleanHeight(try c.decodeIfPresent(String.self, forKey: .height) ?? "")
        sex = try c.decodeIfPresent(String.self, forKey: .sex) ?? ""
        avatarUrl = try c.decodeIfPresent(String.self, forKey: .avatarUrl)
        activity = c.lenientDouble(.activity, NumericLimit(min: 1, max: 2))
        weight = Limits.cleanWeight(try c.decodeIfPresent(String.self, forKey: .weight) ?? "")
        exerciseCollections = try c.decodeIfPresent([String].self, forKey: .exerciseCollections)
    }

    /// `birthDate` is always sent (null clears it): the server then knows this is a new client
    /// and does not treat `age` as a legacy edit.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(lastName, forKey: .lastName)
        try c.encode(age, forKey: .age)
        // An expired date is left out, so the server keeps it and accepts the other fields.
        if birthDate.map({ BirthDate.validAge(from: $0) != nil }) ?? true {
            try c.encode(birthDate, forKey: .birthDate)
        }
        try c.encode(height, forKey: .height)
        try c.encode(sex, forKey: .sex)
        try c.encodeIfPresent(avatarUrl, forKey: .avatarUrl)
        try c.encodeIfPresent(activity, forKey: .activity)
        try c.encode(weight, forKey: .weight)
        // Omitted when nil: the server then keeps the stored selection.
        try c.encodeIfPresent(exerciseCollections, forKey: .exerciseCollections)
    }
}

struct Person: Decodable, Identifiable, Hashable {
    let id: String
    let isOwner: Bool
    let createdAt: String
    let name: String
    let lastName: String
    let age: String
    let birthDate: String?
    let height: String
    let sex: String
    let avatarUrl: String?
    let activity: Double?
    let weight: String

    var displayName: String {
        let parts = [name, lastName].map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if !parts.isEmpty { return parts.joined(separator: " ") }
        return isOwner ? String(localized: "Me") : id
    }

    private enum CodingKeys: String, CodingKey {
        case id, isOwner, createdAt, name, lastName, age, birthDate, height, sex, avatarUrl, activity, weight
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        isOwner = try c.decodeIfPresent(Bool.self, forKey: .isOwner) ?? false
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        lastName = try c.decodeIfPresent(String.self, forKey: .lastName) ?? ""
        age = Limits.cleanAge(try c.decodeIfPresent(String.self, forKey: .age) ?? "")
        birthDate = try c.decodeIfPresent(String.self, forKey: .birthDate)
        height = Limits.cleanHeight(try c.decodeIfPresent(String.self, forKey: .height) ?? "")
        sex = try c.decodeIfPresent(String.self, forKey: .sex) ?? ""
        avatarUrl = try c.decodeIfPresent(String.self, forKey: .avatarUrl)
        activity = c.lenientDouble(.activity, NumericLimit(min: 1, max: 2))
        weight = Limits.cleanWeight(try c.decodeIfPresent(String.self, forKey: .weight) ?? "")
    }
}

struct ActivityCategory: Codable, Identifiable, Hashable {
    let id: String
    var icon: String
    var name: String
    var color: String
    var archived: Bool?
}
