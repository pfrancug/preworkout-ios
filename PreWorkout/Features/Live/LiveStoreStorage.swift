import Foundation

/// On-disk persistence of the live-session draft: one JSON file per person
/// in the application-support `live` folder. Storage runs on the serial
/// background write queue (see `LiveStore.afterChange`), so these helpers
/// touch only FileManager and local encoder/decoder instances, never
/// actor-isolated state.
enum LiveStoreStorage {
    /// Serial background queue for session persistence (S7): writes run in
    /// submission order off the main actor, so a newer snapshot is never
    /// overtaken by an older one. `deleteAll` waits on it too.
    static let writeQueue = DispatchQueue(label: "preworkout.live.write")

    private static func url(_ person: String) -> URL? {
        guard let dir = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true) else { return nil }
        let folder = dir.appendingPathComponent("live", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let safe = person.replacingOccurrences(of: "/", with: "_")
        return folder.appendingPathComponent("\(safe).json")
    }

    static func read(_ person: String) -> LiveSession? {
        guard let url = url(person), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(LiveSession.self, from: data)
    }

    static func write(_ session: LiveSession?, person: String) {
        guard let url = url(person) else { return }
        if let session, let data = try? JSONEncoder().encode(session) {
            try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } else {
            try? FileManager.default.removeItem(at: url)
        }
    }

    static func deleteAll() {
        // Wait for queued background writes first, then remove: a pending
        // save must not recreate the directory after account deletion.
        writeQueue.sync {
            guard let dir = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false) else { return }
            try? FileManager.default.removeItem(at: dir.appendingPathComponent("live", isDirectory: true))
        }
    }
}
