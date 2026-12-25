import Foundation

/// Lets identical reads that run at the same time share one request. A write calls `forget`
/// when it starts and when it ends, so a later reader never gets an answer from before it.
/// All state is behind `lock`.
final class SharedRequests<Value: Sendable>: @unchecked Sendable {
    /// `token`: another account never shares an answer.
    struct Key: Hashable, Sendable {
        var token: String?
        var path: String
        var etag: String?
    }

    private final class Entry: @unchecked Sendable {
        let task: Task<Value, Error>
        var readers = 1

        init(task: Task<Value, Error>) { self.task = task }
    }

    private let lock = NSLock()
    private var running: [Key: Entry] = [:]

    /// The answer to `key`, from a running request or a new one made with `load`. The request
    /// is cancelled only when everyone waiting for it is.
    func value(for key: Key, load: @escaping @Sendable () async throws -> Value) async throws -> Value {
        let entry = join(key, load)
        return try await withTaskCancellationHandler {
            defer { finish(entry, key: key) }
            let value = try await entry.task.value
            try Task.checkCancellation()
            return value
        } onCancel: {
            leave(entry, key: key)
        }
    }

    /// Later readers start a new request; the running ones still get their answer.
    func forget() {
        lock.withLock { running.removeAll() }
    }

    private func join(_ key: Key, _ load: @escaping @Sendable () async throws -> Value) -> Entry {
        lock.withLock {
            if let entry = running[key] {
                entry.readers += 1
                return entry
            }
            let entry = Entry(task: Task { try await load() })
            running[key] = entry
            return entry
        }
    }

    private func finish(_ entry: Entry, key: Key) {
        lock.withLock {
            if running[key] === entry { running[key] = nil }
        }
    }

    private func leave(_ entry: Entry, key: Key) {
        lock.withLock {
            entry.readers -= 1
            guard entry.readers == 0 else { return }
            if running[key] === entry { running[key] = nil }
            entry.task.cancel()
        }
    }
}
