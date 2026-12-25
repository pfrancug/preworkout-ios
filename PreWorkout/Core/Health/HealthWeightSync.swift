import Foundation
import HealthKit
import UIKit

/// Two-way body-weight sync with Apple Health. Diary remains the source of truth
/// in PreWorkout; Health samples we wrote are tagged so they are not imported twice.
/// Works for the account owner only (`HealthSync.syncs`), whoever is active in the app.
@MainActor
@Observable
final class HealthWeightSync {
    static let shared = HealthWeightSync()
    static let isAvailable = HKHealthStore.isHealthDataAvailable()

    static let prefix = "preworkout.fit.weight."
    static let kg = HKUnit.gramUnit(with: .kilo)
    static let type = HKQuantityType.quantityType(forIdentifier: .bodyMass)!
    private static let batchSize = 100

    /// How the last run ended.
    enum Outcome: Equatable {
        case finished
        case paused
        /// Offline diary edits have to reach the server first.
        case waitsForOutbox
        case failed(String)
    }

    private struct Run {
        let id = UUID()
        let account: String?
        let person: String
        let task: Task<[DiaryRow], Never>
    }

    private let store = HKHealthStore()
    private var inFlight: Run?
    /// Account of the current run; it stops when another one signs in.
    private var runAccount: String?
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    private var expireFlag = false

    private(set) var outcome = Outcome.finished
    var lastError: String?
    var busy = false
    var progress: HealthSyncProgress?

    /// Weights may be written to Health for the signed-in account.
    var canShare: Bool {
        guard Self.isAvailable, HealthSync.shared.isConnected else { return false }
        return store.authorizationStatus(for: Self.type) == .sharingAuthorized
    }

    static func syncIdentifier(person: String, day: String) -> String {
        prefix + person + "." + day
    }

    /// Import Health samples we did not write, then write app-entered weigh-ins back to Health.
    /// Returns `rows` unchanged when the sync could not run for this person.
    func synchronize(person: String, rows: [DiaryRow]) async -> [DiaryRow] {
        while let current = inFlight {
            let same = current.person == person && current.account == DiskCache.currentUserId()
            if !same { current.task.cancel() }
            let result = await current.task.value
            if inFlight?.id == current.id { inFlight = nil }
            if same { return outcome == .finished ? result : rows }
        }
        guard HealthSync.shared.syncs(person: person) else {
            outcome = .paused
            return rows
        }
        let run = Run(
            account: DiskCache.currentUserId(), person: person,
            task: Task { await self.performSynchronize(person: person, rows: rows) }
        )
        inFlight = run
        let result = await run.task.value
        if inFlight?.id == run.id { inFlight = nil }
        return result
    }

    func cancelRunning() {
        expireFlag = true
        inFlight?.task.cancel()
    }

    /// Another account signed in (or out): drop what the screens show about the old one.
    func reset() {
        lastError = nil
        progress = nil
    }

    // MARK: Private — run

    private func performSynchronize(person: String, rows: [DiaryRow]) async -> [DiaryRow] {
        busy = true
        outcome = .paused
        lastError = nil
        expireFlag = false
        runAccount = DiskCache.currentUserId()
        let bg = startBackgroundTask()
        defer {
            busy = false
            endBackgroundTaskIfNeeded(bg)
        }

        let checkpoint = HealthSyncCheckpointStore.load(person: person)
        var uploaded = Set(checkpoint?.uploadedDates ?? [])
        var importFinished = false
        var result = rows
        var plannedTotal = max(checkpoint?.total ?? 0, uploaded.count)

        if checkpoint != nil {
            progress = HealthSyncProgress(phase: .resuming, done: uploaded.count, total: plannedTotal)
        } else {
            progress = HealthSyncProgress(phase: .reading, done: 0, total: 0)
            Analytics.send("HealthSync.started")
        }

        do {
            if await HealthSync.diaryWaitsForOutbox(person: person) {
                outcome = .waitsForOutbox
                progress = HealthSyncProgress(phase: .paused, done: 0, total: 0)
                return rows
            }
            try checkStop()
            // Anchored drain (N15): only samples added/deleted since the saved
            // anchor are read (the first sync with no anchor still reads all
            // history once, to seed the anchor and the known-samples cache).
            // The new anchor is saved only after the import below succeeded,
            // so an interrupted sync re-reads the same delta. What to send is
            // decided against the server's diary, so sending again changes nothing.
            let drained = try await loadAddedSamples(person: person)
            let samples = drained.added
            try checkStop()
            var knownById = KnownWeightStore.load(person: person)
            let deletedUUIDs = Set(drained.deletedUUIDs)
            if !deletedUUIDs.isEmpty {
                knownById = knownById.filter { !deletedUUIDs.contains($0.value.uuid) }
            }
            for sample in samples {
                if let identifier = sample.metadata?[HKMetadataKeySyncIdentifier] as? String,
                   identifier.hasPrefix(Self.prefix) {
                    knownById[identifier] = KnownWeightSample(
                        kg: sample.quantity.doubleValue(for: Self.kg),
                        version: (sample.metadata?[HKMetadataKeySyncVersion] as? NSNumber)?.intValue ?? 0,
                        uuid: sample.uuid.uuidString.lowercased()
                    )
                }
            }
            KnownWeightStore.save(knownById, person: person)

            var entries = try await storedEntries(person: person)
            let change = Self.apply(added: samples, deleted: deletedUUIDs, to: &entries)
            result = try await retrying { try await APIClient.shared.freshDiary(person: person) }
            let health = HealthWeightPlan.latestByDay(entries, days: change.days)
            let priority = HealthPriority.current
            var patches = HealthWeightPlan.importPatches(health: health, rows: result, priority: priority)
            patches += HealthWeightPlan.removalPatches(removed: change.removed, remaining: health, rows: result)
            patches += HealthWeightPlan.priorityPatches(
                rows: result, priority: priority, excluding: change.days
            )

            if !patches.isEmpty {
                plannedTotal = max(plannedTotal, patches.count + uploaded.count)
                persist(person: person, uploaded: uploaded, total: plannedTotal)
                try await upload(patches, person: person, uploaded: &uploaded, total: plannedTotal)
                result = try await retrying { try await APIClient.shared.freshDiary(person: person) }
            }
            try checkStop()

            // Import succeeded (or there was nothing to import): the anchor can
            // move, together with the readings it covers. Samples this run writes
            // below come back as added next time and are filtered out as our own.
            HealthWeightEntryStore.save(entries, person: person)
            if let newAnchor = drained.newAnchor {
                HealthAnchorStore.save(newAnchor, "weight-diary", person: person)
            }
            HealthSyncCheckpointStore.clear(person: person)
            importFinished = true

            if canShare {
                try await pushDiary(result, person: person, known: &knownById)
                try await deleteStaleOwn(result, person: person, known: &knownById)
            }

            let finishedTotal = max(plannedTotal, progress?.total ?? 0)
            progress = HealthSyncProgress(phase: .done, done: finishedTotal, total: finishedTotal)
            outcome = .finished
            Analytics.send("HealthSync.finished", ["count": Analytics.countBucket(finishedTotal)])
            notifyUpdated()
            return result
        } catch {
            // A run of the previous account leaves nothing behind for the next one.
            guard runAccount == DiskCache.currentUserId() else {
                progress = nil
                return rows
            }
            // Offline is a pause, not an error: the next sync continues.
            if expireFlag || !isInForeground || error is HealthSyncPausedError
                || HealthRetry.isCancellation(error) || OutboxRules.isNetworkError(error) {
                if !importFinished, !uploaded.isEmpty {
                    persist(person: person, uploaded: uploaded, total: plannedTotal)
                }
                progress = HealthSyncProgress(
                    phase: .paused, done: uploaded.count, total: max(plannedTotal, uploaded.count)
                )
                notifyUpdated()
                return result
            }
            let message = error.localizedDescription
            ErrorReporter.healthSyncFailed(error, step: "weight")
            outcome = .failed(message)
            report(message)
            progress = nil
            return result
        }
    }

    /// Shown on the Weight screen and in Settings (`HealthSync.lastError`).
    private func report(_ message: String) {
        lastError = message
        HealthSync.shared.lastError = message
    }

    /// Remembered readings of other apps; read from Health once when this phone already has
    /// an anchor from before they were stored.
    private func storedEntries(person: String) async throws -> [String: HealthWeightEntry] {
        if let stored = HealthWeightEntryStore.load(person: person) { return stored }
        guard HealthAnchorStore.load("weight-diary", person: person) != nil else { return [:] }
        let start = Date().addingTimeInterval(-Double(HealthWeightEntryStore.keepDays) * 86_400)
        let samples = try await loadSamples(
            predicate: HKQuery.predicateForSamples(withStart: start, end: nil, options: .strictStartDate)
        )
        var entries: [String: HealthWeightEntry] = [:]
        _ = Self.apply(added: samples, deleted: [], to: &entries)
        return entries
    }

    private func persist(person: String, uploaded: Set<String>, total: Int) {
        HealthSyncCheckpointStore.save(
            HealthSyncCheckpoint(
                person: person,
                uploadedDates: uploaded.sorted(),
                importFinished: false,
                total: total
            )
        )
    }

    private func notifyUpdated() {
        // As a step of a full sync: that one posts once, at its end.
        guard !HealthSync.shared.busy else { return }
        NotificationCenter.default.post(name: .healthSyncDidUpdate, object: nil)
    }

    func write(_ row: DiaryRow, person: String) async {
        guard canShare, HealthSync.shared.syncs(person: person), row.source == .app,
              let kg = (row.appWeight ?? row.weight).within(Limits.bodyWeightKg) else { return }
        let day = String(row.date.prefix(10))
        let identifier = Self.syncIdentifier(person: person, day: day)
        do {
            // Bump the sync version past the sample already in Health (the same
            // forward-only pattern as in `pushDiary`), instead of re-saving
            // version 1, which HealthKit would reject as not newer.
            let versions = try await loadOwn([identifier]).map {
                ($0.metadata?[HKMetadataKeySyncVersion] as? NSNumber)?.intValue ?? 0
            }
            guard HealthSync.shared.syncs(person: person),
                  let sample = quantitySample(kg: kg, day: day, person: person, version: (versions.max() ?? 0) + 1)
            else { return }
            try await store.save(sample)
        } catch {
            report(error.localizedDescription)
        }
    }

    func delete(day: String, person: String) async {
        guard canShare, HealthSync.shared.syncs(person: person) else { return }
        do {
            let ours = try await loadOwn([Self.syncIdentifier(person: person, day: day)])
            guard !ours.isEmpty, HealthSync.shared.syncs(person: person) else { return }
            try await store.delete(ours)
        } catch {
            report(error.localizedDescription)
        }
    }

    // MARK: Private

    /// Our samples with exactly these sync identifiers. Found by identifier, not by day: a
    /// sample written in another time zone lies on a different local day. Only this build's
    /// own ones: Health refuses to delete samples of another app (a development build).
    private func loadOwn(_ identifiers: [String]) async throws -> [HKQuantitySample] {
        try await loadSamples(
            predicate: NSCompoundPredicate(andPredicateWithSubpredicates: [
                HKQuery.predicateForObjects(from: HKSource.default()),
                HKQuery.predicateForObjects(
                    withMetadataKey: HKMetadataKeySyncIdentifier, allowedValues: identifiers
                ),
            ])
        )
    }

    /// Removes our samples of days that no longer have an app weight in the diary
    /// (deleted or moved here or on the web, or replaced by the Health value).
    private func deleteStaleOwn(
        _ rows: [DiaryRow], person: String, known: inout [String: KnownWeightSample]
    ) async throws {
        let stale = HealthWeightPlan.staleOwn(
            known: Array(known.keys), personPrefix: Self.prefix + person + ".", rows: rows
        )
        for chunk in HealthSyncEngine.chunks(of: stale, size: Self.batchSize) {
            try checkStop()
            let ours = try await loadOwn(chunk)
            try checkStop()
            if !ours.isEmpty { try await store.delete(ours) }
            for identifier in chunk { known[identifier] = nil }
            try checkStop()
            KnownWeightStore.save(known, person: person)
        }
    }

    private func loadSamples(predicate: NSPredicate?) async throws -> [HKQuantitySample] {
        try await withCheckedThrowingContinuation { cont in
            let query = HKSampleQuery(
                sampleType: Self.type,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]
            ) { _, results, error in
                if let error {
                    cont.resume(throwing: error)
                    return
                }
                cont.resume(returning: (results as? [HKQuantitySample]) ?? [])
            }
            store.execute(query)
        }
    }

    /// Incremental body-mass read (N15), the same anchored pattern as the
    /// nutrition/sample import in `HealthSync`: drains batches from the saved
    /// per-account anchor and returns the new anchor WITHOUT saving it — the
    /// caller saves it only after the import succeeded, so a cut-off sync
    /// re-reads the same delta instead of losing it. Deleted samples come
    /// back as UUIDs only.
    private func loadAddedSamples(person: String) async throws -> (added: [HKQuantitySample], deletedUUIDs: [String], newAnchor: HKQueryAnchor?) {
        // Distinct anchor key ("weight-diary", not HealthSync's "weight"
        // sample-import anchor): the two engines drain the same sample type
        // independently and must not consume each other's deltas. The drain
        // itself lives in the shared core (`HealthSyncEngine.collectAdded`,
        // S2) and does not save the anchor — see the doc comment above.
        try await HealthSyncEngine.collectAdded(
            store: store,
            key: "weight-diary",
            person: person,
            predicate: .quantitySample(type: Self.type),
            checkStop: { try self.checkStop() }
        )
    }

    private func upload(
        _ patches: [DiaryWeightPatch],
        person: String,
        uploaded: inout Set<String>,
        total: Int
    ) async throws {
        progress = HealthSyncProgress(phase: .importing, done: uploaded.count, total: total)
        await Task.yield()
        for chunk in HealthSyncEngine.chunks(of: patches, size: Self.batchSize) {
            try checkStop()
            try await HealthSyncEngine.sendIsolatingRejects(chunk) { batch in
                try await self.retrying {
                    _ = try await APIClient.shared.upsertDiaryWeights(batch, person: person)
                }
            }
            try checkStop()
            for patch in chunk {
                uploaded.insert(patch.date)
            }
            persist(person: person, uploaded: uploaded, total: total)
            progress = HealthSyncProgress(phase: .importing, done: uploaded.count, total: total)
            notifyUpdated()
            await Task.yield()
        }
    }

    /// `known` is the remembered own-sample map (see `KnownWeightStore`),
    /// updated in place after every saved batch so a resumed sync continues
    /// versions forward instead of re-saving an already-written version.
    private func pushDiary(_ rows: [DiaryRow], person: String, known: inout [String: KnownWeightSample]) async throws {
        var pending: [HKQuantitySample] = []
        for (day, kg) in HealthWeightPlan.exports(rows: rows).weights.sorted(by: { $0.key < $1.key }) {
            let identifier = Self.syncIdentifier(person: person, day: day)
            if let already = known[identifier], abs(already.kg - kg) < 0.05 {
                continue
            }
            // Same pattern as nutrition mirroring in HealthSync: the next version
            // only moves forward from the sample already in Health, so samples
            // synced before this change (version 1) are rewritten as 2, etc.
            // The sync identifier is unchanged, so no duplicate sample is created.
            let version = (known[identifier]?.version ?? 0) + 1
            if let sample = quantitySample(kg: kg, day: day, person: person, version: version) {
                pending.append(sample)
            }
        }
        guard !pending.isEmpty else { return }
        let total = pending.count
        progress = HealthSyncProgress(phase: .writing, done: 0, total: total)
        await Task.yield()
        var done = 0
        for chunk in HealthSyncEngine.chunks(of: pending, size: Self.batchSize) {
            try checkStop()
            try await store.save(chunk.map { $0 as HKObject })
            for sample in chunk {
                if let identifier = sample.metadata?[HKMetadataKeySyncIdentifier] as? String {
                    known[identifier] = KnownWeightSample(
                        kg: sample.quantity.doubleValue(for: Self.kg),
                        version: (sample.metadata?[HKMetadataKeySyncVersion] as? NSNumber)?.intValue ?? 0,
                        uuid: sample.uuid.uuidString.lowercased()
                    )
                }
            }
            KnownWeightStore.save(known, person: person)
            done += chunk.count
            progress = HealthSyncProgress(phase: .writing, done: done, total: total)
            await Task.yield()
        }
    }

    // MARK: Background, retry, errors

    private var isInForeground: Bool {
        UIApplication.shared.applicationState == .active
    }

    private func checkStop() throws {
        try HealthSyncEngine.throwIfStopped(
            expireFlag || Task.isCancelled || runAccount != DiskCache.currentUserId()
        )
    }

    private func startBackgroundTask() -> UIBackgroundTaskIdentifier {
        expireFlag = false
        if backgroundTask != .invalid {
            endBackgroundTaskIfNeeded(backgroundTask)
        }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "HealthWeightSync") { [weak self] in
            guard let self else { return }
            self.expireFlag = true
            self.inFlight?.task.cancel()
            self.endBackgroundTaskIfNeeded(self.backgroundTask)
        }
        return backgroundTask
    }

    private func endBackgroundTaskIfNeeded(_ id: UIBackgroundTaskIdentifier) {
        if id != .invalid {
            UIApplication.shared.endBackgroundTask(id)
        }
        if backgroundTask == id {
            backgroundTask = .invalid
        }
    }

    // Shared attempt/backoff loop from `HealthSyncEngine.retrying`; this
    // engine's tail stays: paused error when expired/cancelled/backgrounded,
    // else the last error (as before the S2 extraction).
    private func retrying<T>(_ op: () async throws -> T) async throws -> T {
        try await HealthSyncEngine.retrying(
            checkStop: { try self.checkStop() },
            exhausted: { error in
                if self.expireFlag || Task.isCancelled || !self.isInForeground { return HealthSyncPausedError() }
                return error!
            },
            operation: op
        )
    }

}
