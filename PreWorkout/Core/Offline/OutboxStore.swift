import Foundation

/// Queue files per user, outside Caches so logging out or clearing the cache does not lose writes.
enum OutboxStore {
    enum LoadResult {
        /// `damaged`: parts were unreadable; the original file was kept as a backup.
        case loaded([OutboxItem], damaged: Bool)
        /// The file exists but cannot be read now (phone locked since restart).
        case unavailable
    }

    enum List: String {
        case queue = ""
        /// Writes the server rejected, waiting for the user to retry or discard them.
        case failed = ".failed"
    }

    /// Serial background queue for writes: `Outbox` is a `@MainActor` class, so
    /// encoding + writing the queue file there blocked the UI on every offline
    /// save. Saves run here in submission order (a later snapshot can never be
    /// overtaken by an earlier one); `load` and `removeAll` wait on the same queue.
    private static let writeQueue = DispatchQueue(label: "preworkout.outbox.write")

    private static func file(_ userId: String, _ list: List) -> URL? {
        guard let base = try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        ) else { return nil }
        let dir = base.appendingPathComponent("preworkout-outbox", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safe = userId.unicodeScalars
            .map { CharacterSet.alphanumerics.contains($0) || $0 == "-" ? String($0) : "_" }
            .joined()
        return dir.appendingPathComponent(safe + list.rawValue + ".json")
    }

    static func load(userId: String, list: List = .queue) -> LoadResult {
        writeQueue.sync { loadNow(userId: userId, list: list) }
    }

    private static func loadNow(userId: String, list: List) -> LoadResult {
        guard let file = file(userId, list) else { return .unavailable }
        guard FileManager.default.fileExists(atPath: file.path) else { return .loaded([], damaged: false) }
        guard let data = try? Data(contentsOf: file) else { return .unavailable }
        let (items, damaged) = decode(data)
        if damaged {
            let backup = file.deletingPathExtension()
                .appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970)).json")
            try? data.write(to: backup, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        return .loaded(items, damaged: damaged)
    }

    /// Keeps every readable item, so one bad entry does not lose the queue.
    static func decode(_ data: Data) -> (items: [OutboxItem], damaged: Bool) {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        guard let entries = try? decoder.decode([Entry].self, from: data) else { return ([], true) }
        let items = entries.compactMap(\.item)
        return (items, items.count != entries.count)
    }

    static func encode(_ items: [OutboxItem]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return try encoder.encode(items)
    }

    private struct Entry: Decodable {
        let item: OutboxItem?
        init(from decoder: Decoder) throws { item = try? OutboxItem(from: decoder) }
    }

    static func save(_ items: [OutboxItem], userId: String, list: List = .queue) {
        writeQueue.async { saveNow(items, userId: userId, list: list) }
    }

    /// Changes the stored queue of an account that is no longer signed in.
    static func update(userId: String, _ change: @escaping @Sendable ([OutboxItem]) -> [OutboxItem]) {
        writeQueue.async {
            guard case .loaded(let items, _) = loadNow(userId: userId, list: .queue) else { return }
            saveNow(change(items), userId: userId, list: .queue)
        }
    }

    private static func saveNow(_ items: [OutboxItem], userId: String, list: List) {
        guard let file = file(userId, list) else { return }
        if items.isEmpty {
            try? FileManager.default.removeItem(at: file)
            return
        }
        // Same protection class as the live session: readable by the
        // background HealthKit refresh after first unlock.
        try? encode(items).write(
            to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
    }

    /// Removes the queues of a deleted account, backups included; other accounts of this
    /// phone keep theirs. Runs on the write queue, after any pending save, so nothing is
    /// recreated afterwards.
    static func removeAll(userId: String) {
        writeQueue.sync {
            guard let queue = file(userId, .queue) else { return }
            // Every file of the account starts with its id and a dot, which an id cannot contain.
            let prefix = queue.deletingPathExtension().lastPathComponent + "."
            let folder = queue.deletingLastPathComponent()
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.lastPathComponent.hasPrefix(prefix) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }
}
