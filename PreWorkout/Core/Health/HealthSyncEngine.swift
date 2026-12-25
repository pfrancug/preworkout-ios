import Foundation
import HealthKit

/// Shared sync-engine core for `HealthSync` and `HealthWeightSync` (S2):
/// anchored-query draining, chunked batch pushes and their per-batch stop
/// check (`forEachChunk`), the retry loop (attempts and delays come from
/// `HealthRetry`), anchored-cursor persistence, the cursor-window backfill
/// driver (`runCursorBackfill`, saves only after a window succeeded), and
/// the observer-wakeup acknowledgement (`handleObserverWakeup`, S8).
/// Engine-specific query/payload mapping, per-batch side effects (progress,
/// checkpoints, notifications), background-task handling, and each engine's
/// stop condition / retry error tail stay in the two engine files, which
/// delegate to this core. The `inout` checkpoint/known-sample loops in
/// `HealthWeightSync` (`upload`/`pushDiary`) split batches with `chunks`
/// here but keep their per-chunk mutation loops adapter-side: moving them
/// behind a closure would change what a mid-loop throw leaves checkpointed.
enum HealthSyncEngine {
    /// Engine stop-condition probe, evaluated before every batch/attempt.
    typealias StopCheck = @MainActor () throws -> Void
    /// Engine-specific retry exhaustion tail (see `retrying`).
    typealias ExhaustedTail = @MainActor (Error?) -> Error
    /// Backoff wait between retry attempts; production default is `Task.sleep`.
    typealias Sleep = (UInt64) async throws -> Void

    /// Page size of every anchored drain (was `batchLimit` in `HealthSync`
    /// and `anchorBatchLimit` in `HealthWeightSync`, both 500).
    static let batchLimit = 500

    // MARK: - Anchored drain

    @MainActor
    private static func fetchBatch<S: HKSample>(
        store: HKHealthStore,
        predicate: HKSamplePredicate<S>,
        anchor: HKQueryAnchor?
    ) async throws -> (added: [S], deletedUUIDs: [String], newAnchor: HKQueryAnchor, total: Int) {
        let descriptor = HKAnchoredObjectQueryDescriptor(
            predicates: [predicate],
            anchor: anchor,
            limit: batchLimit
        )
        let result = try await descriptor.result(for: store)
        return (
            added: result.addedSamples,
            deletedUUIDs: result.deletedObjects.map { $0.uuid.uuidString.lowercased() },
            newAnchor: result.newAnchor,
            total: result.addedSamples.count + result.deletedObjects.count
        )
    }

    /// Reads Health in batches from the saved anchor; the anchor is saved only
    /// after `upload` succeeded for that batch, so an interrupted run resumes
    /// from the last accepted batch. (Was `HealthSync.drainAnchored`.)
    @MainActor
    static func drainAnchored<S: HKSample>(
        store: HKHealthStore,
        key: String,
        person: String,
        predicate: HKSamplePredicate<S>,
        checkStop: StopCheck,
        upload: ([S], [String]) async throws -> Void
    ) async throws {
        // The key holds the account this run started with, so a sign-out during an
        // upload cannot move the next account's anchor.
        let storageKey = HealthAnchorStore.key(key, person: person)
        while true {
            try checkStop()
            let batch = try await fetchBatch(
                store: store,
                predicate: predicate,
                anchor: HealthAnchorStore.load(storageKey: storageKey)
            )
            try await upload(batch.added, batch.deletedUUIDs)
            HealthAnchorStore.save(batch.newAnchor, storageKey: storageKey)
            if batch.total < batchLimit { break }
        }
    }

    /// Drains every batch since the saved anchor into memory and returns the
    /// new anchor WITHOUT saving it — the caller saves it only after its
    /// import succeeded (N15), so a cut-off run re-reads the same delta and
    /// its checkpoint filters out dates already uploaded. Deleted samples
    /// come back as UUIDs only. (Was `HealthWeightSync.loadAddedSamples`.)
    @MainActor
    static func collectAdded<S: HKSample>(
        store: HKHealthStore,
        key: String,
        person: String,
        predicate: HKSamplePredicate<S>,
        checkStop: StopCheck
    ) async throws -> (added: [S], deletedUUIDs: [String], newAnchor: HKQueryAnchor?) {
        var added: [S] = []
        var deletedUUIDs: [String] = []
        var anchor = HealthAnchorStore.load(key, person: person)
        var newAnchor: HKQueryAnchor?
        while true {
            try checkStop()
            let batch = try await fetchBatch(store: store, predicate: predicate, anchor: anchor)
            added.append(contentsOf: batch.added)
            deletedUUIDs.append(contentsOf: batch.deletedUUIDs)
            newAnchor = batch.newAnchor
            anchor = batch.newAnchor
            if batch.total < batchLimit { break }
        }
        return (added, deletedUUIDs, newAnchor)
    }

    // MARK: - Retry

    /// Shared attempt/backoff loop (`HealthRetry` policy: 3 attempts).
    /// Each engine keeps its own stop condition (`checkStop`, checked before
    /// every attempt) and error tail (`exhausted`): `HealthSync` falls back
    /// to `CancellationError`, while `HealthWeightSync` throws its paused
    /// error when expired, cancelled or backgrounded, else the last error.
    /// `sleep` is the backoff wait between attempts (production default
    /// `Task.sleep`); tests inject a recording closure instead of waiting.
    @MainActor
    static func retrying<T>(
        checkStop: StopCheck,
        exhausted: ExhaustedTail,
        operation: () async throws -> T,
        sleep: Sleep = { nanoseconds in try await Task.sleep(nanoseconds: nanoseconds) }
    ) async throws -> T {
        var lastError: Error?
        for attempt in 1...HealthRetry.maxAttempts {
            try checkStop()
            do {
                return try await operation()
            } catch let error as CancellationError {
                throw error
            } catch {
                lastError = error
                if !HealthRetry.isTransient(error) { throw error }
                if let delay = HealthRetry.delayNanoseconds(afterFailedAttempt: attempt) {
                    try await sleep(delay)
                }
            }
        }
        throw exhausted(lastError)
    }

    // MARK: - Batch pushes

    /// Splits `items` into consecutive batches of at most `size` (the stride
    /// loops both engines used for chunked pushes, preserving batch order and
    /// count). Empty input or a non-positive size yields no batches.
    static func chunks<T>(of items: [T], size: Int) -> [[T]] {
        guard size > 0, !items.isEmpty else { return [] }
        return stride(from: 0, to: items.count, by: size).map { start in
            Array(items[start..<min(start + size, items.count)])
        }
    }

    // MARK: - Batch scheduling

    /// Runs `operation` once per chunk of `items` (`chunks` splitting),
    /// checking the engine stop condition before every batch, in batch
    /// order, with the 0-based batch index. Empty input runs nothing.
    /// (Was the inline chunk loops in `HealthSync`.)
    @MainActor
    static func forEachChunk<T>(
        of items: [T],
        size: Int,
        checkStop: StopCheck,
        operation: @MainActor (Int, [T]) async throws -> Void
    ) async throws {
        for (index, chunk) in chunks(of: items, size: size).enumerated() {
            try checkStop()
            try await operation(index, chunk)
        }
    }

    /// Sends a batch and, when the server refuses its content, splits it to find the bad
    /// items, so one odd value does not block everything after it. Returns the refused
    /// items. Throws the refusal when nothing at all was accepted (then the request
    /// itself is wrong, not an item) or after `maxRequests`.
    @MainActor
    @discardableResult
    static func sendIsolatingRejects<T>(
        _ items: [T],
        maxRequests: Int = 64,
        send: @MainActor ([T]) async throws -> Void
    ) async throws -> [T] {
        var pending = [items]
        var rejected: [T] = []
        var accepted = false
        var firstRejection: Error?
        var requests = 0
        while let batch = pending.popLast() {
            requests += 1
            do {
                try await send(batch)
                accepted = true
            } catch {
                guard HealthRetry.isRejection(error), !batch.isEmpty else { throw error }
                let first = firstRejection ?? error
                firstRejection = first
                if requests >= maxRequests { throw first }
                if batch.count == 1 {
                    rejected += batch
                } else {
                    let middle = batch.count / 2
                    pending.append(Array(batch[middle...]))
                    pending.append(Array(batch[..<middle]))
                }
            }
        }
        if !accepted, let firstRejection { throw firstRejection }
        return rejected
    }

    /// Drives a cursor-window backfill: while `cursor` is above `floor`,
    /// `advance` sends one window ending at the cursor and returns the next
    /// cursor (nil stops the run, as the adapters' calendar guards did);
    /// `saveCursor` persists that next cursor only after `advance`
    /// succeeded, so a failed window is re-sent next run and the cursor
    /// never passes data that was not accepted. `advance` must move the
    /// cursor toward `floor`. (Was the steps-backfill loop in `HealthSync`.)
    @MainActor
    static func runCursorBackfill<Cursor: Comparable & Sendable>(
        initial: Cursor,
        floor: Cursor,
        checkStop: StopCheck,
        advance: (Cursor) async throws -> Cursor?,
        saveCursor: (Cursor) -> Void
    ) async throws {
        var cursor = initial
        while cursor > floor {
            try checkStop()
            guard let next = try await advance(cursor) else { break }
            cursor = next
            saveCursor(cursor)
        }
    }

    // MARK: - Stop condition & observer wakeup

    /// Shared stop-condition body: both engines' `checkStop` throw
    /// `CancellationError` when their stopped flag is set.
    static func throwIfStopped(_ stopped: Bool) throws {
        if stopped { throw CancellationError() }
    }

    /// Acknowledges a HealthKit observer wakeup (S8): `completion` runs
    /// first, promptly, on every wakeup; `wake` (the full sync) runs right
    /// after, only when the wakeup carried no error. The system gives only
    /// a short execution budget after an observer fires, and the full sync
    /// (network + retries) cannot fit in it; anchors make an interrupted
    /// run resumable. (Was the `HKObserverQuery` handler in `HealthSync`.)
    static func handleObserverWakeup(
        error: Error?,
        completion: () -> Void,
        wake: () -> Void
    ) {
        completion()
        guard error == nil else { return }
        wake()
    }
}

/// Thrown when a sync is paused because the app left the foreground or
/// background time ran out. Produced by `HealthWeightSync`'s retry tail
/// and classified by its run loop (S2: the type lives in the shared core).
struct HealthSyncPausedError: Error {}

/// Persisted HealthKit query anchors (and cursors), per signed-in user, person and type.
/// Moved verbatim from `HealthSync.swift` (S2 engine merge): keys, load and
/// save are unchanged, so existing anchors keep resolving.
enum HealthAnchorStore {
    static func key(_ name: String, person: String) -> String {
        "preworkout.health.anchor.\(DiskCache.currentUserId() ?? "-").\(person).\(name)"
    }

    static func load(_ name: String, person: String) -> HKQueryAnchor? {
        load(storageKey: key(name, person: person))
    }

    static func save(_ anchor: HKQueryAnchor, _ name: String, person: String) {
        save(anchor, storageKey: key(name, person: person))
    }

    static func load(storageKey: String) -> HKQueryAnchor? {
        guard let data = UserDefaults.standard.data(forKey: storageKey) else { return nil }
        return try? NSKeyedUnarchiver.unarchivedObject(ofClass: HKQueryAnchor.self, from: data)
    }

    static func save(_ anchor: HKQueryAnchor, storageKey: String) {
        guard let data = try? NSKeyedArchiver.archivedData(withRootObject: anchor, requiringSecureCoding: true) else { return }
        UserDefaults.standard.set(data, forKey: storageKey)
    }
}
