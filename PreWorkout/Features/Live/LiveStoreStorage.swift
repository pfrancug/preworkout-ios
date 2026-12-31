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

    private static func folder() -> URL? {
        guard let dir = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true) else { return nil }
        let folder = dir.appendingPathComponent("live", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private static func url(_ person: String) -> URL? {
        let safe = person.replacingOccurrences(of: "/", with: "_")
        return folder()?.appendingPathComponent("\(safe).json")
    }

    static func read(_ person: String) -> LiveSession? {
        guard let url = url(person) else { return nil }
        // After queued writes, so a quick person switch never reads an older draft.
        return writeQueue.sync { read(at: url) }
    }

    static func write(_ session: LiveSession?, person: String) {
        guard let url = url(person) else { return }
        write(session, at: url)
    }

    /// Where a draft that can't be decoded is kept, out of the way of new writes.
    static func backupURL(for url: URL) -> URL {
        url.deletingPathExtension().appendingPathExtension("unreadable")
    }

    /// Reads a draft. One that doesn't decode is set aside, not lost: when there
    /// is no newer draft it is tried again (an app update may read it).
    static func read(at url: URL) -> LiveSession? {
        let files = FileManager.default
        let backup = backupURL(for: url)
        if let data = try? Data(contentsOf: url) {
            if let session = try? JSONDecoder().decode(LiveSession.self, from: data) { return session }
            try? files.removeItem(at: backup)
            try? files.moveItem(at: url, to: backup)
            return nil
        }
        guard !files.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: backup),
              let session = try? JSONDecoder().decode(LiveSession.self, from: data) else { return nil }
        try? files.moveItem(at: backup, to: url)
        return session
    }

    /// nil removes the draft. A session that fails to encode leaves the last
    /// good draft in place.
    static func write(_ session: LiveSession?, at url: URL) {
        guard let session else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        guard let data = try? JSONEncoder().encode(session) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Rewrites an exercise id in every stored draft (an exercise created
    /// offline got its server id). Runs on `writeQueue`.
    static func remapExercise(from old: String, to new: String) {
        guard let folder = folder(),
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
        for url in files where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url),
                  var session = try? JSONDecoder().decode(LiveSession.self, from: data) else { continue }
            let before = session
            session.remapExercise(from: old, to: new)
            if session != before { write(session, at: url) }
        }
    }

    /// True when the draft of this workout is stored for any person.
    static func hasDraft(_ sessionId: String) -> Bool {
        writeQueue.sync {
            guard let folder = folder(),
                  let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return false }
            return files.contains { url in
                guard url.pathExtension == "json", let data = try? Data(contentsOf: url) else { return false }
                return (try? JSONDecoder().decode(LiveSession.self, from: data))?.id == sessionId
            }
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
