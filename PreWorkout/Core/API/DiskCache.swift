import Foundation

/// On-disk JSON cache for API list responses, keyed by user (and person).
/// Shown immediately, then refreshed in the background with If-None-Match.
enum DiskCache {
    struct Key: Hashable {
        var userId: String
        var personId: String?
        var name: String
    }

    private static let folderName = "preworkout-cache"
    private static let currentName = "current-user.txt"
    /// Memoized current user id. Reading current-user.txt from disk on every
    /// cache lookup put synchronous file IO on the caller's actor (often the
    /// main actor); UserDefaults (system-cached, thread-safe) is consulted
    /// first and the file is read once to populate it. Kept in sync by
    /// `setCurrentUser`/`clearAll` below.
    private static let currentUserDefaultsKey = "preworkout.diskCache.currentUserId"

    private static var root: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent(folderName, isDirectory: true)
    }

    static func currentUserId() -> String? {
        if let memoized = UserDefaults.standard.string(forKey: currentUserDefaultsKey),
           !memoized.isEmpty {
            return memoized
        }
        guard let root, let raw = try? String(contentsOf: root.appendingPathComponent(currentName), encoding: .utf8) else {
            return nil
        }
        let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return nil }
        UserDefaults.standard.set(id, forKey: currentUserDefaultsKey)
        return id
    }

    static func setCurrentUser(_ userId: String) {
        // Set even when the file cannot be written: without a current user
        // offline writes have no queue to go to.
        UserDefaults.standard.set(userId, forKey: currentUserDefaultsKey)
        guard let root else { return }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? Data(userId.utf8).write(
            to: root.appendingPathComponent(currentName),
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
    }

    /// Removes every cached response (logout, account deletion, account switch).
    static func clearAll() {
        UserDefaults.standard.removeObject(forKey: currentUserDefaultsKey)
        guard let root else { return }
        try? FileManager.default.removeItem(at: root)
    }

    static func file(for key: Key) -> URL? {
        guard let root else { return nil }
        var dir = root.appendingPathComponent(safe(key.userId), isDirectory: true)
        if let person = key.personId, !person.isEmpty {
            dir = dir.appendingPathComponent(safe(person), isDirectory: true)
        }
        return dir.appendingPathComponent("\(safe(key.name)).json")
    }

    static func readRaw(_ key: Key) -> (etag: String?, data: Data)? {
        guard let url = file(for: key), let blob = try? Data(contentsOf: url),
              let env = try? JSONDecoder().decode(Envelope.self, from: blob) else { return nil }
        return (env.etag, env.data)
    }

    static func read<T: Decodable>(_ key: Key) -> T? {
        guard let raw = readRaw(key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: raw.data)
    }

    static func read<T: Decodable>(_ name: String, person: String? = nil) -> T? {
        guard let userId = currentUserId() else { return nil }
        return read(Key(userId: userId, personId: person, name: name))
    }


    static func writeRaw(_ key: Key, etag: String?, data: Data) {
        guard let url = file(for: key) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let env = Envelope(etag: etag, data: data, savedAt: Date())
        guard let blob = try? JSONEncoder().encode(env) else { return }
        // Same protection class as the live session (.completeFileProtection-
        // UntilFirstUserAuthentication): readable by background HealthKit
        // refresh after the first unlock, nothing stricter.
        try? blob.write(
            to: url,
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
    }

    static func write<T: Encodable>(_ key: Key, etag: String?, value: T) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        writeRaw(key, etag: etag, data: data)
    }

    /// Keeps the offline copy but forgets its ETag, so the next read fetches the full answer.
    static func markStale(_ key: Key) {
        OptimisticCache.locked {
            guard let cached = readRaw(key), cached.etag != nil else { return }
            writeRaw(key, etag: nil, data: cached.data)
        }
    }

    static func remove(_ key: Key) {
        guard let url = file(for: key) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Allowlist (same pattern as the outbox / weight checkpoint): anything but
    /// alphanumerics and "-" becomes "_", so "..", "/" and "." can never traverse.
    private static func safe(_ raw: String) -> String {
        let mapped = raw.unicodeScalars
            .map { CharacterSet.alphanumerics.contains($0) || $0 == "-" ? String($0) : "_" }
            .joined()
        return mapped.isEmpty ? "_" : mapped
    }

    private struct Envelope: Codable {
        var etag: String?
        var data: Data
        var savedAt: Date
    }
}
