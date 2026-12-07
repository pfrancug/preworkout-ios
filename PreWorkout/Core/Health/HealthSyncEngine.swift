import Foundation
import HealthKit

/// Shared sync-engine core for `HealthSync` and `HealthWeightSync` (S2):
/// anchored-query draining, chunked batch pushes, the retry loop (attempts
/// and delays come from `HealthRetry`), and anchored-cursor persistence.
/// Engine-specific query/payload mapping, per-batch side effects (progress,
/// checkpoints, notifications), background-task handling, and each engine's
/// stop condition / retry error tail stay in the two engine files, which
/// delegate to this core.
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
        while true {
            try checkStop()
            let batch = try await fetchBatch(
                store: store,
                predicate: predicate,
                anchor: HealthAnchorStore.load(key, person: person)
            )
            try await upload(batch.added, batch.deletedUUIDs)
            HealthAnchorStore.save(batch.newAnchor, key, person: person)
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
}

/// Persisted HealthKit query anchors (and cursors), per signed-in user, person and type.
/// Moved verbatim from `HealthSync.swift` (S2 engine merge): keys, load and
/// save are unchanged, so existing anchors keep resolving.
enum HealthAnchorStore {
    static func key(_ name: String, person: String) -> String {
        "preworkout.health.anchor.\(DiskCache.currentUserId() ?? "-").\(person).\(name)"
    }

    static func load(_ name: String, person: String) -> HKQueryAnchor? {
        guard let data = UserDefaults.standard.data(forKey: key(name, person: person)) else { return nil }
        return try? NSKeyedUnarchiver.unarchivedObject(ofClass: HKQueryAnchor.self, from: data)
    }

    static func save(_ anchor: HKQueryAnchor, _ name: String, person: String) {
        guard let data = try? NSKeyedArchiver.archivedData(withRootObject: anchor, requiringSecureCoding: true) else { return }
        UserDefaults.standard.set(data, forKey: key(name, person: person))
    }
}
