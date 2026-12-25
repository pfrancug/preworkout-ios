import Foundation

extension Notification.Name {
    /// Posted after queued writes were sent or rejected (screens reload).
    static let outboxFlushed = Notification.Name("preworkout.outboxFlushed")
    /// Posted when the server gave an offline-created exercise another id than
    /// the one the app chose (older servers). userInfo: "from", "to" (String).
    static let exerciseIdRemapped = Notification.Name("preworkout.exerciseIdRemapped")
}

enum OutboxKind: String, Codable, Sendable {
    case diary, profile, workout, calendarNote, calendarEntry, goal, exercise
}

/// One write that could not be sent (no network) and waits for the connection.
struct OutboxItem: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var kind: OutboxKind
    var personId: String
    /// Same kind + person + key: a later save is combined with the pending one.
    var key: String
    var method: String
    var path: String
    var body: Data?
    var createdAt: Date
    /// A request with this body may have reached the server, so its result is unknown.
    var attempted: Bool = false
    /// Server errors this write alone ran into (see `OutboxRules.maxFailures`).
    var failures: Int = 0
    /// Why the server rejected the write (only in the failed list).
    var message: String? = nil

    enum CodingKeys: String, CodingKey {
        case id, kind, personId, key, method, path, body, createdAt, attempted, failures, message
    }
}

extension OutboxItem {
    /// Queue files of older versions have no `attempted`: assume the write was tried.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decode(String.self, forKey: .id),
            kind: try c.decode(OutboxKind.self, forKey: .kind),
            personId: try c.decode(String.self, forKey: .personId),
            key: try c.decode(String.self, forKey: .key),
            method: try c.decode(String.self, forKey: .method),
            path: try c.decode(String.self, forKey: .path),
            body: try c.decodeIfPresent(Data.self, forKey: .body),
            createdAt: try c.decode(Date.self, forKey: .createdAt),
            attempted: try c.decodeIfPresent(Bool.self, forKey: .attempted) ?? true,
            failures: try c.decodeIfPresent(Int.self, forKey: .failures) ?? 0,
            message: try c.decodeIfPresent(String.self, forKey: .message)
        )
    }
}
