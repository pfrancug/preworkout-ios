import Foundation

/// Progress of a Health import that was interrupted (app backgrounded or dropped connection).
/// Only used to show where it resumes: what to send is decided from the anchor and the
/// server's diary, so a leftover checkpoint can never hide a newer weigh-in.
struct HealthSyncCheckpoint: Codable {
    var person: String
    var uploadedDates: [String]
    var importFinished: Bool
    var total: Int
}

enum HealthSyncCheckpointStore {
    private static func file(person: String) -> URL? {
        guard let base = try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        ) else { return nil }
        let dir = base.appendingPathComponent("preworkout-healthsync", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let user = DiskCache.currentUserId() ?? "unknown"
        return dir.appendingPathComponent(safe(user) + "." + safe(person) + ".json")
    }

    private static func safe(_ value: String) -> String {
        value.unicodeScalars
            .map { CharacterSet.alphanumerics.contains($0) || $0 == "-" ? String($0) : "_" }
            .joined()
    }

    static func load(person: String) -> HealthSyncCheckpoint? {
        guard let file = file(person: person), let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(HealthSyncCheckpoint.self, from: data)
    }

    static func save(_ checkpoint: HealthSyncCheckpoint) {
        guard let file = file(person: checkpoint.person) else { return }
        // Same protection class as the live session: the background HealthKit
        // refresh must be able to resume from this checkpoint after first unlock.
        try? JSONEncoder().encode(checkpoint).write(
            to: file,
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
    }

    /// Every account and person (sign-out, account deletion).
    static func removeAll() {
        guard let base = try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false
        ) else { return }
        try? FileManager.default.removeItem(at: base.appendingPathComponent("preworkout-healthsync", isDirectory: true))
    }

    static func clear(person: String) {
        guard let file = file(person: person) else { return }
        try? FileManager.default.removeItem(at: file)
    }
}
