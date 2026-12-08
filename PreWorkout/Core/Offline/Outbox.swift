import Foundation
import Network
import Observation

extension Notification.Name {
    /// Posted after queued writes reached the server (screens reload).
    static let outboxFlushed = Notification.Name("preworkout.outboxFlushed")
}

enum OutboxKind: String, Codable, Sendable {
    case diary, profile, workout, calendarNote, calendarEntry, goal, exercise
}

/// One write that could not be sent (no network) and waits for the connection.
struct OutboxItem: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var kind: OutboxKind
    var personId: String
    /// Same kind + person + key: a later save replaces the pending one.
    var key: String
    var method: String
    var path: String
    var body: Data?
    var createdAt: Date
}

/// What to do with a queued write after the server (or the network) answered.
enum OutboxRules {
    enum Outcome {
        /// Applied (or already applied earlier): remove from the queue.
        case delivered
        /// Network or server trouble: keep, try again later.
        case retry
        /// Session expired: keep, wait for sign-in.
        case unauthorized
        /// Rejected by the server (4xx): drop and tell the user.
        case drop(String)
    }

    /// Numbers a queued body may hold, by JSON key. Anything else must still be finite and below 1e13.
    private static let numberLimits: [String: NumericLimit] = [
        "weight": Limits.bodyWeightKg, "healthWeight": Limits.bodyWeightKg,
        "weightKg": Limits.loadKg, "reps": Limits.reps, "distanceM": Limits.distanceM,
        "rpe": Limits.rpe, "rir": Limits.rir, "attempts": Limits.attempts,
        "durationMin": Limits.sessionMinutes, "durationSeconds": Limits.durationSeconds,
        "holdSeconds": Limits.durationSeconds, "restSeconds": Limits.restSeconds,
        "kcal": Limits.goalKcal, "protein": Limits.goalMacroGrams, "fat": Limits.goalMacroGrams,
        "carbs": Limits.goalMacroGrams,
    ]

    /// False when a queued write carries an absurd or non-finite number (such a
    /// write can never succeed and must not be replayed on every launch).
    static func isSane(_ body: Data?) -> Bool {
        guard let body else { return true }
        guard let object = try? JSONSerialization.jsonObject(with: body) else { return false }
        return isSane(object, key: nil)
    }

    private static func isSane(_ value: Any, key: String?) -> Bool {
        if let dictionary = value as? [String: Any] {
            return dictionary.allSatisfy { isSane($0.value, key: $0.key) }
        }
        if let array = value as? [Any] {
            return array.allSatisfy { isSane($0, key: key) }
        }
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            let x = number.doubleValue
            guard x.isFinite, abs(x) < 1e13 else { return false }
            if let key, let limit = numberLimits[key], x != 0 { return limit.contains(x) }
        }
        return true
    }

    static var rejectedNumberMessage: String {
        String(localized: "The change contained an invalid number and was not saved.")
    }

    static func isNetworkError(_ error: Error) -> Bool {
        if error is URLError { return true }
        return (error as NSError).domain == NSURLErrorDomain
    }

    /// Network failures and temporary HTTP errors (503, 5xx, 408, 429).
    static func isRetryable(_ error: Error) -> Bool {
        if isNetworkError(error) { return true }
        if case APIError.http(let status, let message) = error {
            return APIError.isTransientStatus(status) || APIError.looksLikeDriverMessage(message)
        }
        return false
    }

    static func classify(_ error: Error, method: String) -> Outcome {
        if isRetryable(error) { return .retry }
        switch error {
        case APIError.unauthorized:
            return .unauthorized
        case APIError.http(let status, let message):
            if status == 401 { return .unauthorized }
            if status >= 500 || status == 408 || status == 425 || status == 429 { return .retry }
            // Deleting something that is already gone is a success.
            if status == 404 && method == "DELETE" { return .delivered }
            return .drop(message)
        default:
            return .retry
        }
    }

    /// How a new write coalesces with the pending write of the same logical entity.
    enum CoalesceResult {
        /// Pending create + delete: neither write reaches the server.
        case cancelBoth
        /// Single queued item to store in place of the pending one.
        case merged(OutboxItem)
    }

    /// Coalescence rule: a pending create (POST) absorbs a later PUT/PATCH for
    /// the same entity and stays a POST on the create path; PUT carries the
    /// full body, PATCH fields are merged into it. Any other sequence replaces
    /// method/path/body as before.
    static func coalesce(existing: OutboxItem, method: String, path: String, body: Data?) -> CoalesceResult {
        if existing.method == "POST", method == "DELETE" { return .cancelBoth }
        var merged = existing
        if existing.method == "POST" && (method == "PUT" || method == "PATCH") {
            merged.body = mergedCreateBody(existing.body, incoming: body, method: method)
        } else {
            merged.method = method
            merged.path = path
            merged.body = body
        }
        return .merged(merged)
    }

    /// Body for a create absorbing a later update. Calendar creates wrap the
    /// entry (`{"date": ..., "entry": {...}}`, nil fields omitted), so a PATCH
    /// null removes the entry field rather than writing it into the create.
    private static func mergedCreateBody(_ existing: Data?, incoming: Data?, method: String) -> Data? {
        guard method == "PATCH" else { return incoming }
        guard let existing, let incoming,
              var target = (try? JSONSerialization.jsonObject(with: existing)) as? [String: Any],
              let patch = (try? JSONSerialization.jsonObject(with: incoming)) as? [String: Any]
        else { return existing ?? incoming }
        if var entry = target["entry"] as? [String: Any] {
            for (key, value) in patch {
                if value is NSNull { entry.removeValue(forKey: key) } else { entry[key] = value }
            }
            target["entry"] = entry
        } else {
            for (key, value) in patch { target[key] = value }
        }
        return (try? JSONSerialization.data(withJSONObject: target)) ?? existing
    }

    // MARK: Replay order and temp ids

    /// Temp id of a queued create (`exercise:<tempId>`): the placeholder id an
    /// offline-created exercise stands in with until its POST replays.
    static func tempExerciseId(_ item: OutboxItem) -> String? {
        guard item.kind == .exercise, item.method == "POST", item.key.hasPrefix("exercise:") else { return nil }
        return String(item.key.dropFirst("exercise:".count))
    }

    /// Id of the record a create answered with (additive decode: only needs `id`).
    static func createdId(in response: Data?) -> String? {
        guard let response,
              let object = try? JSONSerialization.jsonObject(with: response) as? [String: Any],
              let id = object["id"] as? String, !id.isEmpty
        else { return nil }
        return id
    }

    /// The order writes replay in: queue order, but a create (POST) goes before
    /// anything queued in the same instant, because a dependent write (aliases,
    /// hidden, update) needs the created record to exist on the server.
    static func replayOrder(_ items: [OutboxItem]) -> [OutboxItem] {
        items.sorted { a, b in
            if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
            return (a.method == "POST" ? 0 : 1) < (b.method == "POST" ? 0 : 1)
        }
    }

    /// Points every write that still addresses a create's temp id at the id the
    /// server assigned, so a queued alias/hidden/update lands instead of hitting
    /// `/exercises/<tempId>/…` (404 → `.drop`, the edit never lands).
    static func remap(_ items: [OutboxItem], tempId: String, serverId: String) -> [OutboxItem] {
        guard !tempId.isEmpty, !serverId.isEmpty else { return items }
        let from = "/exercises/" + seg(tempId)
        let to = "/exercises/" + seg(serverId)
        return items.map { item in
            guard item.kind == .exercise, item.path.hasPrefix(from) else { return item }
            var remapped = item
            remapped.path = to + item.path.dropFirst(from.count)
            return remapped
        }
    }
}

/// Queue file per user, outside Caches so logging out or clearing the cache does not lose writes.
enum OutboxStore {
    /// Serial background queue for writes: `Outbox` is a `@MainActor` class, so
    /// encoding + writing the queue file there blocked the UI on every offline
    /// save. Saves run here in submission order (a later snapshot can never be
    /// overtaken by an earlier one); `removeAll` waits on the same queue so a
    /// pending save can never recreate the directory after account deletion.
    nonisolated(unsafe) private static let writeQueue = DispatchQueue(label: "preworkout.outbox.write")

    private static func file(_ userId: String) -> URL? {
        guard let base = try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        ) else { return nil }
        let dir = base.appendingPathComponent("preworkout-outbox", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safe = userId.unicodeScalars
            .map { CharacterSet.alphanumerics.contains($0) || $0 == "-" ? String($0) : "_" }
            .joined()
        return dir.appendingPathComponent(safe + ".json")
    }

    static func load(userId: String) -> [OutboxItem] {
        guard let file = file(userId), let data = try? Data(contentsOf: file) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return (try? decoder.decode([OutboxItem].self, from: data)) ?? []
    }

    static func save(_ items: [OutboxItem], userId: String) {
        let snapshot = items
        writeQueue.async {
            saveNow(snapshot, userId: userId)
        }
    }

    private static func saveNow(_ items: [OutboxItem], userId: String) {
        guard let file = file(userId) else { return }
        if items.isEmpty {
            try? FileManager.default.removeItem(at: file)
            return
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        if let data = try? encoder.encode(items) {
            // Same protection class as the live session: readable by the
            // background HealthKit refresh after first unlock.
            try? data.write(
                to: file,
                options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
            )
        }
    }

    /// Removes every queue (account deletion). Runs on the write queue, after
    /// any pending save, so nothing is recreated afterwards.
    static func removeAll() {
        writeQueue.sync {
            guard let base = try? FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false
            ) else { return }
            try? FileManager.default.removeItem(at: base.appendingPathComponent("preworkout-outbox", isDirectory: true))
        }
    }
}

/// Offline writes, same idea as the web outbox: a write that fails because of the network is kept on disk
/// (per user), shown at once from the cache, and sent in order when the connection is back
/// (network path monitor, app foreground, retry with backoff).
@MainActor @Observable
final class Outbox {
    static let shared = Outbox()

    private(set) var items: [OutboxItem] = []
    private(set) var flushing = false
    /// Message about a change the server rejected (it was dropped from the queue).
    var rejectedMessage: String?

    var pending: Int { items.count }

    @ObservationIgnored private var userId: String?
    @ObservationIgnored private var inFlight: String?
    @ObservationIgnored private var monitor: NWPathMonitor?
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var failures = 0

    private init() {}

    /// Starts watching the network and sends what is waiting.
    func start() {
        if monitor == nil {
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { [weak self] path in
                guard path.status == .satisfied else { return }
                Task { @MainActor in self?.networkBack() }
            }
            monitor.start(queue: DispatchQueue(label: "preworkout.outbox.path"))
            self.monitor = monitor
        }
        flush()
    }

    private func networkBack() {
        failures = 0
        flush()
    }

    /// Loads the queue of the signed-in user (the queue is per user).
    private func attach() {
        let current = DiskCache.currentUserId()
        guard current != userId else { return }
        userId = current
        var loaded = current.map { OutboxStore.load(userId: $0) } ?? []
        // A queued write with an absurd number would be replayed (and fail) on every launch.
        let bad = loaded.filter { !OutboxRules.isSane($0.body) }
        if !bad.isEmpty, let current {
            loaded.removeAll { item in bad.contains { $0.id == item.id } }
            OutboxStore.save(loaded, userId: current)
            forgetOptimistic(bad, userId: current)
            rejectedMessage = OutboxRules.rejectedNumberMessage
        }
        items = loaded
    }

    func hasPending(kind: OutboxKind, person: String, key: String) -> Bool {
        attach()
        return items.contains { $0.kind == kind && $0.personId == person && $0.key == key }
    }

    func enqueue(kind: OutboxKind, person: String, key: String, method: String, path: String, body: Data?) {
        attach()
        guard let userId else { return }
        guard OutboxRules.isSane(body) else {
            rejectedMessage = OutboxRules.rejectedNumberMessage
            return
        }
        if let index = items.firstIndex(where: {
            $0.kind == kind && $0.personId == person && $0.key == key && $0.id != inFlight
        }) {
            switch OutboxRules.coalesce(existing: items[index], method: method, path: path, body: body) {
            case .cancelBoth:
                // Created and deleted before it ever reached the server.
                items.remove(at: index)
            case .merged(let merged):
                items[index] = merged
            }
        } else {
            items.append(OutboxItem(
                id: newId(), kind: kind, personId: person, key: key,
                method: method, path: path, body: body, createdAt: Date()
            ))
        }
        OutboxStore.save(items, userId: userId)
        scheduleRetry()
    }

    func flush() {
        attach()
        guard !flushing, !items.isEmpty, userId != nil else { return }
        retryTask?.cancel()
        flushing = true
        Task { await run() }
    }

    private func scheduleRetry() {
        retryTask?.cancel()
        guard !items.isEmpty else { return }
        let delay = min(60.0, pow(2.0, Double(min(failures, 6))))
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    private func run() async {
        defer { flushing = false }
        guard let userId else { return }
        var finished: [OutboxItem] = []
        var needsRetry = false
        var unauthorized = false
        var rejected: [String] = []

        for item in OutboxRules.replayOrder(items) {
            // Replaced or removed since the snapshot: use the current version.
            guard let current = items.first(where: { $0.id == item.id }) else { continue }
            inFlight = current.id
            let outcome: OutboxRules.Outcome
            var response: Data?
            if !OutboxRules.isSane(current.body) {
                outcome = .drop(OutboxRules.rejectedNumberMessage)
            } else {
                do {
                    response = try await APIClient.shared.replay(current.method, current.path, body: current.body)
                    outcome = .delivered
                } catch {
                    outcome = OutboxRules.classify(error, method: current.method)
                }
            }
            inFlight = nil

            var stop = false
            switch outcome {
            case .delivered:
                // A replayed create assigns the server id: the writes still
                // queued against its temp id must follow it there.
                if let tempId = OutboxRules.tempExerciseId(current),
                   let serverId = OutboxRules.createdId(in: response) {
                    items = OutboxRules.remap(items, tempId: tempId, serverId: serverId)
                }
                items.removeAll { $0.id == current.id }
                finished.append(current)
            case .drop(let message):
                items.removeAll { $0.id == current.id }
                finished.append(current)
                rejected.append(message)
            case .retry:
                needsRetry = true
                stop = true
            case .unauthorized:
                unauthorized = true
                stop = true
            }
            if stop { break }
        }

        OutboxStore.save(items, userId: userId)

        if !finished.isEmpty {
            forgetOptimistic(finished, userId: userId)
            NotificationCenter.default.post(name: .outboxFlushed, object: nil)
        }
        if let first = rejected.first {
            rejectedMessage = first
        }
        if needsRetry {
            failures += 1
            scheduleRetry()
        } else {
            failures = 0
            // Writes queued while sending wait for the next round (after sign-in when the session expired).
            if !unauthorized, !items.isEmpty { scheduleRetry() }
        }
    }

    /// The optimistic cache entries are replaced by the server's answer on the next read.
    private func forgetOptimistic(_ finished: [OutboxItem], userId: String) {
        for item in finished {
            let names: [String]
            switch item.kind {
            case .diary: names = ["diary"]
            case .profile: names = ["settings"]
            case .workout:
                let id = item.key.replacingOccurrences(of: "workout:", with: "")
                names = ["workouts", "workout-\(id)"]
            case .calendarNote: names = ["calendar-notes"]
            case .calendarEntry: names = ["calendar-entries"]
            case .goal: names = ["goals", "goals-history"]
            case .exercise: names = ["exercises"]
            }
            for name in names {
                DiskCache.remove(.init(userId: userId, personId: item.personId, name: name))
            }
        }
    }

    /// Account deletion: nothing may stay behind.
    func discardAll() {
        retryTask?.cancel()
        items = []
        userId = nil
        OutboxStore.removeAll()
    }
}
