import Foundation
import Network
import Observation

/// Offline writes, same idea as the web outbox: a write that fails because of the network is kept on disk
/// (per user), shown at once from the cache, and sent in order when the connection is back
/// (network path monitor, app foreground, retry with backoff). Writes the server rejects move to
/// `failed`, where the user retries or discards them.
@MainActor @Observable
final class Outbox {
    static let shared = Outbox()

    private(set) var items: [OutboxItem] = []
    private(set) var failed: [OutboxItem] = []
    private(set) var flushing = false
    /// Message about a change the server rejected (it is in `failed`).
    var rejectedMessage: String?
    /// Shows the list of rejected changes.
    var reviewingFailed = false

    var pending: Int { items.count }

    @ObservationIgnored private var userId: String?
    @ObservationIgnored private var inFlight: String?
    @ObservationIgnored private var monitor: NWPathMonitor?
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var flushTask: Task<Void, Never>?
    @ObservationIgnored private var failures = 0
    /// Changes with the account: a flush of the previous account must not touch this queue.
    @ObservationIgnored private var generation = 0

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
        detach()
        guard let current,
              case .loaded(let queue, let damagedQueue) = OutboxStore.load(userId: current),
              case .loaded(let rejected, let damagedFailed) = OutboxStore.load(userId: current, list: .failed)
        else { return }
        userId = current
        items = queue.map(OutboxRules.repaired)
        failed = rejected.map(OutboxRules.repaired)
        if damagedQueue || damagedFailed {
            save()
            rejectedMessage = String(localized: "Some changes waiting to sync could not be read. A copy was kept on this phone.")
        }
    }

    /// Stops sending and forgets the queue in memory (sign-out, account switch). The files stay.
    func detach() {
        generation += 1
        retryTask?.cancel()
        flushTask?.cancel()
        flushing = false
        inFlight = nil
        failures = 0
        userId = nil
        items = []
        failed = []
        rejectedMessage = nil
        reviewingFailed = false
    }

    private func save() {
        guard let userId else { return }
        OutboxStore.save(items, userId: userId)
        OutboxStore.save(failed, userId: userId, list: .failed)
    }

    func hasPending(kind: OutboxKind, person: String, key: String) -> Bool {
        attach()
        return items.contains { $0.kind == kind && $0.personId == person && $0.key == key }
    }

    /// Queued writes that change this cached response.
    func pending(for key: DiskCache.Key) -> [OutboxItem] {
        attach()
        guard key.userId == userId else { return [] }
        return OutboxRules.replayOrder(items).filter {
            $0.personId == (key.personId ?? "") && OptimisticCache.names($0).contains(key.name)
        }
    }

    /// Queued writes of one kind, in the order they will be sent.
    func pending(kind: OutboxKind) -> [OutboxItem] {
        attach()
        return OutboxRules.replayOrder(items).filter { $0.kind == kind }
    }

    /// True when `write` must not overtake something that waits (or a rejected create it needs).
    func mustQueue(_ write: OutboxItem) -> Bool {
        attach()
        return items.contains { OutboxRules.depends(write, on: $0) }
            || failed.contains { $0.method == "POST" && OutboxRules.depends(write, on: $0) }
    }

    /// Queues a write made by `userId`. False when it could not be stored.
    func enqueue(_ write: OutboxItem, userId writer: String?) -> Bool {
        attach()
        guard let writer else { return false }
        guard writer == userId else {
            // The account changed while the request was failing: keep the write with its owner.
            guard userId != nil || DiskCache.currentUserId() != writer else { return false }
            OutboxStore.update(userId: writer) { OutboxRules.enqueued($0, write) }
            return true
        }
        reviveCreates(neededBy: write)
        items = OutboxRules.enqueued(items, write, inFlight: inFlight)
        dropSuperseded(by: write)
        save()
        scheduleRetry()
        return true
    }

    /// A rejected create that the user edits again goes back to the queue with the writes
    /// that need it, so the corrected version is sent.
    private func reviveCreates(neededBy write: OutboxItem) {
        guard let create = failed.first(where: { $0.method == "POST" && OutboxRules.sameEntity($0, write) }) else { return }
        restore(failed.filter { $0.id == create.id || OutboxRules.depends($0, on: create) })
    }

    /// A newer save of the same thing makes an older rejected one pointless.
    func dropSuperseded(by write: OutboxItem) {
        guard failed.contains(where: { OutboxRules.supersedes(write, $0) }) else { return }
        failed.removeAll { OutboxRules.supersedes(write, $0) }
        save()
    }

    /// Takes a body weight that was not synced yet out of the queue.
    func cancelDiaryWeight(date: String, person: String, path: String) {
        attach()
        items = OutboxRules.cancellingDiaryWeight(items, date: date, person: person, path: path, inFlight: inFlight)
        // A rejected write is not on the server; its nutrition stays for the user to retry.
        failed = OutboxRules.cancellingDiaryWeight(failed, date: date, person: person, path: path)
        save()
        scheduleRetry()
    }

    // MARK: Rejected changes

    private func restore(_ rejected: [OutboxItem]) {
        let ids = Set(rejected.map(\.id))
        failed.removeAll { ids.contains($0.id) }
        items = OutboxRules.replayOrder(items + rejected.map { item in
            var item = item
            item.failures = 0
            item.message = nil
            return item
        })
    }

    func retryFailed(_ id: String) {
        restore(failed.filter { $0.id == id })
        save()
        flush()
    }

    func retryAllFailed() {
        restore(failed)
        save()
        flush()
    }

    func discardFailed(_ id: String) {
        failed.removeAll { $0.id == id }
        save()
        // The screens still show the change from the cache: read the server's version.
        NotificationCenter.default.post(name: .outboxFlushed, object: nil)
        // Writes that waited for a rejected create can go now.
        flush()
    }

    // MARK: Sending

    func flush() {
        attach()
        guard !flushing, !items.isEmpty, let userId else { return }
        retryTask?.cancel()
        flushing = true
        let current = self.generation
        flushTask = Task { await self.run(userId: userId, generation: current) }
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

    private func run(userId: String, generation: Int) async {
        // Read once: the queue must be sent with the token of its own account.
        let token: String?
        do {
            token = try KeychainToken.read()
        } catch {
            flushing = false
            failures += 1
            scheduleRetry()
            return
        }
        var delivered = 0
        var rejections: [String] = []
        /// Writes left in the queue; what depends on them waits too.
        var held: [OutboxItem] = []
        /// Rejected creates: the server would refuse (and lose) what depends on them.
        var missing = failed.filter { $0.method == "POST" }
        var troubled: [String: Bool] = [:]
        var stop = false
        var unauthorized = false

        for id in OutboxRules.replayOrder(items).map(\.id) where !stop {
            // Replaced or removed since the snapshot: use the current version.
            guard let index = items.firstIndex(where: { $0.id == id }) else { continue }
            let item = items[index]
            if (held + missing).contains(where: { OutboxRules.depends(item, on: $0) }) {
                held.append(item)
                continue
            }
            guard OutboxRules.isSane(item.body) else {
                reject(item, OutboxRules.rejectedNumberMessage, reason: "invalid-number")
                if item.method == "POST" { missing.append(item) }
                rejections.append(OutboxRules.rejectedNumberMessage)
                continue
            }
            if !item.attempted {
                // Stored before sending: the app may be killed before the answer.
                items[index].attempted = true
                save()
            }
            inFlight = id
            var response: Data?
            var failure: Error?
            do {
                response = try await APIClient.shared.replay(item.method, item.path, body: item.body, token: token)
            } catch {
                failure = error
            }
            let outcome = failure.map { OutboxRules.classify($0, method: item.method) } ?? .delivered
            guard generation == self.generation else {
                // Another account is signed in: only the stored queue of this one changes.
                if case .delivered = outcome {
                    let answer = response
                    OutboxStore.update(userId: userId) {
                        OutboxRules.settled($0, delivered: item, response: answer).queue
                    }
                }
                return
            }
            inFlight = nil

            switch outcome {
            case .delivered:
                delivered += 1
                settle(item, response: response, userId: userId)
            case .drop(let message):
                let status = failure.flatMap { ErrorReporter.status(of: $0) }
                reject(item, message, reason: status.map { String($0) } ?? "unknown")
                if item.method == "POST" { missing.append(item) }
                rejections.append(message)
            case .unauthorized:
                unauthorized = true
                stop = true
            case .retry:
                held.append(item)
                guard let failure else { break }
                if !item.attempted, !OutboxRules.mayHaveReachedServer(failure),
                   let index = items.firstIndex(where: { $0.id == id }) {
                    items[index].attempted = false
                }
                switch OutboxRules.retryScope(failure) {
                case .everything: stop = true
                case .item(let counts):
                    troubled[id] = counts
                    // Several in a row: the server is down, not the write.
                    if troubled.count >= 3, delivered == 0 { stop = true }
                }
            }
            save()
        }

        for (id, counts) in troubled where counts || delivered > 0 {
            guard let index = items.firstIndex(where: { $0.id == id }) else { continue }
            items[index].failures += 1
            if items[index].failures >= OutboxRules.maxFailures {
                let message = String(localized: "The server could not save this change.")
                reject(items[index], message, reason: "server-errors")
                rejections.append(message)
            }
        }
        save()
        flushing = false

        if delivered > 0 || !rejections.isEmpty {
            NotificationCenter.default.post(name: .outboxFlushed, object: nil)
        }
        if let first = rejections.first { rejectedMessage = first }
        if held.isEmpty && !stop {
            failures = 0
        } else {
            failures += 1
        }
        // After an expired session the queue waits for sign-in.
        if !unauthorized { scheduleRetry() }
    }

    private func settle(_ item: OutboxItem, response: Data?, userId: String) {
        let result = OutboxRules.settled(items, delivered: item, response: response)
        items = result.queue
        OptimisticCache.delivered(item, response: response, userId: userId)
        guard let change = result.remapped else { return }
        failed = OutboxRules.remap(failed, tempId: change.from, serverId: change.to)
        for workout in items where workout.kind == .workout {
            OptimisticCache.apply(workout, userId: userId)
        }
        NotificationCenter.default.post(
            name: .exerciseIdRemapped, object: nil, userInfo: ["from": change.from, "to": change.to]
        )
    }

    /// `reason` goes to the error report, `message` to the user.
    private func reject(_ item: OutboxItem, _ message: String, reason: String) {
        ErrorReporter.writeRejected(item, reason: reason)
        // The current version: it may have changed while it was being sent.
        var rejected = items.first { $0.id == item.id } ?? item
        items.removeAll { $0.id == item.id }
        rejected.message = message
        rejected.failures = 0
        // A rejected create is not on the server, so later edits may be merged into it.
        rejected.attempted = false
        failed.append(rejected)
    }

    /// Account deletion: nothing of this account may stay behind.
    func discardAll(userId: String) {
        detach()
        OutboxStore.removeAll(userId: userId)
    }
}
