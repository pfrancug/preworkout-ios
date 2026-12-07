import Foundation
import HealthKit
import UIKit

extension Notification.Name {
    /// Posted when a Health weight sync finishes, pauses, or imports a batch (screens reload diary rows).
    static let healthSyncDidUpdate = Notification.Name("preworkout.healthSyncDidUpdate")
}

/// Visible steps of a two-way Health body-weight sync.
struct HealthSyncProgress: Equatable {
    enum Phase: Equatable {
        case reading
        case resuming
        case importing
        case writing
        case paused
        case done
    }

    var phase: Phase
    var done: Int
    var total: Int

    var fraction: Double {
        guard total > 0 else { return phase == .done ? 1 : 0 }
        return Double(done) / Double(total)
    }
}

/// Dates already sent in a Health import that was interrupted (app backgrounded or dropped connection).
private struct HealthSyncCheckpoint: Codable {
    var person: String
    var uploadedDates: [String]
    var importFinished: Bool
    var total: Int
}

private enum HealthSyncCheckpointStore {
    private static func file(person: String) -> URL? {
        guard let base = try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        ) else { return nil }
        let dir = base.appendingPathComponent("preworkout-healthsync", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let user = DiskCache.currentUserId() ?? "unknown"
        return dir.appendingPathComponent(safe(user) + "." + safe(person) + ".json")
    }

    private static func safe(_ value: String) -> String {
        value.unicodeScalars
            .map { CharacterSet.alphanumerics.contains($0) || $0 == "-" ? String($0) : "_" }
            .joined()
    }

    static func load(person: String) -> HealthSyncCheckpoint? {
        guard let file = file(person: person), let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(HealthSyncCheckpoint.self, from: data)
    }

    static func save(_ checkpoint: HealthSyncCheckpoint) {
        guard let file = file(person: checkpoint.person) else { return }
        // Same protection class as the live session: the background HealthKit
        // refresh must be able to resume from this checkpoint after first unlock.
        try? JSONEncoder().encode(checkpoint).write(
            to: file,
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
    }

    static func clear(person: String) {
        guard let file = file(person: person) else { return }
        try? FileManager.default.removeItem(at: file)
    }
}

/// One own Health sample as `pushDiary` needs to remember it: the anchored
/// query (N15) only returns new/changed samples, so the version and value of
/// every own sample is kept here (updated from each anchored drain and after
/// each batch we write) and consulted instead of re-scanning all of Health.
private struct KnownWeightSample: Codable {
    var kg: Double
    var version: Int
    var uuid: String
}

private enum KnownWeightStore {
    private static func key(_ person: String) -> String {
        "preworkout.health.knownWeight.\(DiskCache.currentUserId() ?? "-").\(person)"
    }

    static func load(person: String) -> [String: KnownWeightSample] {
        guard let data = UserDefaults.standard.data(forKey: key(person)),
              let value = try? JSONDecoder().decode([String: KnownWeightSample].self, from: data) else { return [:] }
        return value
    }

    static func save(_ value: [String: KnownWeightSample], person: String) {
        if let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: key(person))
        }
    }
}

/// Thrown when a sync is paused because the app left the foreground or background time ran out.
private struct SyncPausedError: Error {}

/// Two-way body-weight sync with Apple Health. Diary remains the source of truth
/// in PreWorkout; Health samples we wrote are tagged so they are not imported twice.
@MainActor
@Observable
final class HealthWeightSync {
    static let shared = HealthWeightSync()
    static let isAvailable = HKHealthStore.isHealthDataAvailable()

    private static let prefix = "preworkout.fit.weight."
    private static let kg = HKUnit.gramUnit(with: .kilo)
    private static let type = HKQuantityType.quantityType(forIdentifier: .bodyMass)!
    private static let batchSize = 100
    /// Page size of the anchored drain below (same as in `HealthSync`).
    private static let anchorBatchLimit = 500
    private static let retryDelays: [UInt64] = [400_000_000, 800_000_000, 1_600_000_000]

    private let store = HKHealthStore()
    private var inFlight: Task<[DiaryRow], Never>?
    /// Days whose app weight was replaced by Health in this run (their PreWorkout sample is removed).
    private var replacedDays = Set<String>()
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    private var expireFlag = false

    var lastError: String?
    var busy = false
    var progress: HealthSyncProgress?

    var canShare: Bool {
        guard Self.isAvailable else { return false }
        return store.authorizationStatus(for: Self.type) == .sharingAuthorized
    }

    static func syncIdentifier(person: String, day: String) -> String {
        prefix + person + "." + day
    }

    /// Import Health samples we did not write, then write app-entered weigh-ins back to Health.
    func synchronize(person: String, rows: [DiaryRow]) async -> [DiaryRow] {
        if let current = inFlight {
            return await current.value
        }
        let task = Task { await self.performSynchronize(person: person, rows: rows) }
        inFlight = task
        let result = await task.value
        if inFlight != nil { inFlight = nil }
        return result
    }

    // MARK: Private — run

    private func performSynchronize(person: String, rows: [DiaryRow]) async -> [DiaryRow] {
        guard Self.isAvailable else { return rows }
        busy = true
        lastError = nil
        expireFlag = false
        let bg = startBackgroundTask()
        defer {
            busy = false
            endBackgroundTaskIfNeeded(bg)
        }

        let checkpoint = HealthSyncCheckpointStore.load(person: person)
        var uploaded = Set(checkpoint?.uploadedDates ?? [])
        var importFinished = checkpoint?.importFinished ?? false
        let resuming = checkpoint != nil
        var result = rows
        var plannedTotal = max(checkpoint?.total ?? 0, uploaded.count)

        if resuming {
            progress = HealthSyncProgress(
                phase: .resuming,
                done: uploaded.count,
                total: plannedTotal
            )
        } else {
            progress = HealthSyncProgress(phase: .reading, done: 0, total: 0)
            Analytics.send("HealthSync.started")
        }

        do {
            // Anchored drain (N15): only samples added/deleted since the saved
            // anchor are read (the first sync with no anchor still reads all
            // history once, to seed the anchor and the known-samples cache).
            // The new anchor is saved only after the import below succeeded,
            // so an interrupted sync re-reads the same delta and the existing
            // checkpoint filters out dates already uploaded.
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
            replacedDays = []
            var patches = importForeign(samples, into: &result)
            if !uploaded.isEmpty {
                patches.removeAll { uploaded.contains($0.date) }
            }
            plannedTotal = max(plannedTotal, patches.count + uploaded.count)

            if !importFinished && (!patches.isEmpty || !uploaded.isEmpty) {
                persist(person: person, uploaded: uploaded, importFinished: false, total: plannedTotal)
                if !patches.isEmpty {
                    try await upload(
                        patches,
                        person: person,
                        uploaded: &uploaded,
                        total: plannedTotal
                    )
                }
                result = try await retrying {
                    try await APIClient.shared.diary(person: person)
                }
                importFinished = true
                persist(person: person, uploaded: uploaded, importFinished: true, total: plannedTotal)
            } else if importFinished {
                result = try await retrying {
                    try await APIClient.shared.diary(person: person)
                }
            }

            // Import succeeded (or there was nothing to import): the anchor can
            // move. Samples this run writes below come back as added next time
            // and are filtered out as our own, like any own sample.
            if let newAnchor = drained.newAnchor {
                HealthAnchorStore.save(newAnchor, "weight-diary", person: person)
            }

            if canShare {
                try await pushDiary(result, person: person, known: &knownById)
                if !replacedDays.isEmpty {
                    let ids = Set(replacedDays.map { Self.syncIdentifier(person: person, day: $0) })
                    // Only the replaced days are queried (one day each), instead
                    // of scanning the whole history for our own samples.
                    var ours: [HKQuantitySample] = []
                    for day in replacedDays.sorted() {
                        ours += try await loadSamples(day: day).filter {
                            ids.contains(($0.metadata?[HKMetadataKeySyncIdentifier] as? String) ?? "")
                        }
                    }
                    if !ours.isEmpty {
                        try await store.delete(ours)
                        for sample in ours {
                            if let identifier = sample.metadata?[HKMetadataKeySyncIdentifier] as? String {
                                knownById[identifier] = nil
                            }
                        }
                        KnownWeightStore.save(knownById, person: person)
                    }
                    replacedDays = []
                }
            }

            HealthSyncCheckpointStore.clear(person: person)
            let finishedTotal = max(plannedTotal, progress?.total ?? 0)
            progress = HealthSyncProgress(phase: .done, done: finishedTotal, total: finishedTotal)
            Analytics.send("HealthSync.finished", ["count": Analytics.countBucket(finishedTotal)])
            notifyUpdated()
            return result
        } catch is CancellationError {
            pause(person: person, uploaded: uploaded, importFinished: importFinished, total: plannedTotal)
            return result
        } catch is SyncPausedError {
            pause(person: person, uploaded: uploaded, importFinished: importFinished, total: plannedTotal)
            return result
        } catch {
            if expireFlag || !isInForeground {
                pause(person: person, uploaded: uploaded, importFinished: importFinished, total: plannedTotal)
                return result
            }
            if !uploaded.isEmpty || checkpoint != nil {
                persist(person: person, uploaded: uploaded, importFinished: checkpoint?.importFinished ?? false, total: plannedTotal)
            }
            lastError = error.localizedDescription
            progress = nil
            return result
        }
    }

    private func pause(person: String, uploaded: Set<String>, importFinished: Bool, total: Int) {
        persist(person: person, uploaded: uploaded, importFinished: importFinished, total: total)
        progress = HealthSyncProgress(phase: .paused, done: uploaded.count, total: max(total, uploaded.count))
        lastError = nil
        notifyUpdated()
    }

    private func persist(person: String, uploaded: Set<String>, importFinished: Bool, total: Int) {
        HealthSyncCheckpointStore.save(
            HealthSyncCheckpoint(
                person: person,
                uploadedDates: uploaded.sorted(),
                importFinished: importFinished,
                total: total
            )
        )
    }

    private func notifyUpdated() {
        NotificationCenter.default.post(name: .healthSyncDidUpdate, object: nil)
    }

    func write(_ row: DiaryRow, person: String) async {
        guard canShare, row.source == .app, let kg = (row.appWeight ?? row.weight).within(Limits.bodyWeightKg) else { return }
        let day = String(row.date.prefix(10))
        let identifier = Self.syncIdentifier(person: person, day: day)
        do {
            // Bump the sync version past the sample already in Health (the same
            // forward-only pattern as in `pushDiary`), instead of re-saving
            // version 1, which HealthKit would reject as not newer.
            // Only this day's samples are read (N15), not the whole history.
            let existing = try await loadSamples(day: day).first {
                ($0.metadata?[HKMetadataKeySyncIdentifier] as? String) == identifier
            }
            let version = ((existing?.metadata?[HKMetadataKeySyncVersion] as? NSNumber)?.intValue ?? 0) + 1
            guard let sample = quantitySample(kg: kg, day: day, person: person, version: version) else { return }
            try await store.save(sample)
        } catch {
            lastError = error.localizedDescription
        }
    }

    func delete(day: String, person: String) async {
        guard canShare, DayString.date(from: day) != nil else { return }
        do {
            // Only this day's samples are read (N15), not the whole history.
            let samples = try await loadSamples(day: day)
            let id = Self.syncIdentifier(person: person, day: day)
            let ours = samples.filter {
                ($0.metadata?[HKMetadataKeySyncIdentifier] as? String) == id
            }
            if !ours.isEmpty {
                try await store.delete(ours)
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: Private

    /// Targeted one-day read (single-row write/delete and replaced-day cleanup):
    /// a date-bounded sample query instead of the whole body-mass history.
    private func loadSamples(day: String) async throws -> [HKQuantitySample] {
        guard let start = DayString.date(from: day),
              let end = Calendar.current.date(byAdding: .day, value: 1, to: start) else { return [] }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        return try await loadSamples(predicate: predicate)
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
        var added: [HKQuantitySample] = []
        var deletedUUIDs: [String] = []
        // Distinct anchor key ("weight-diary", not HealthSync's "weight"
        // sample-import anchor): the two engines drain the same sample type
        // independently and must not consume each other's deltas.
        var anchor = HealthAnchorStore.load("weight-diary", person: person)
        var newAnchor: HKQueryAnchor?
        while true {
            try checkStop()
            let descriptor = HKAnchoredObjectQueryDescriptor(
                predicates: [.quantitySample(type: Self.type)],
                anchor: anchor,
                limit: Self.anchorBatchLimit
            )
            let result = try await descriptor.result(for: store)
            added.append(contentsOf: result.addedSamples)
            deletedUUIDs.append(contentsOf: result.deletedObjects.map { $0.uuid.uuidString.lowercased() })
            newAnchor = result.newAnchor
            anchor = result.newAnchor
            if result.addedSamples.count + result.deletedObjects.count < Self.anchorBatchLimit { break }
        }
        return (added, deletedUUIDs, newAnchor)
    }

    private func importForeign(_ samples: [HKQuantitySample], into rows: inout [DiaryRow]) -> [DiaryWeightPatch] {
        var byDay: [String: Double] = [:]
        for sample in samples {
            if let identifier = sample.metadata?[HKMetadataKeySyncIdentifier] as? String,
               identifier.hasPrefix(Self.prefix) {
                continue
            }
            let day = DayString.string(from: sample.startDate)
            byDay[day] = sample.quantity.doubleValue(for: Self.kg)
        }

        var patches: [DiaryWeightPatch] = []
        for (day, kg) in byDay where Limits.bodyWeightKg.contains(kg) {
            if let existing = rows.filter({ String($0.date.prefix(10)) == day && $0.hasAnyWeight })
                .max(by: { $0.id < $1.id }) {
                let differsFromApp =
                    existing.hasAppWeight && abs((existing.appWeight ?? 0) - kg) >= 0.05
                // "Health" data source priority: the Health reading replaces the app value.
                let replaceApp = differsFromApp && HealthPriority.current == .health
                if !replaceApp, let imported = existing.importedWeight, abs(imported - kg) < 0.05 {
                    continue
                }
                if replaceApp {
                    var next = existing
                    next.healthWeight = kg
                    next.source = .health
                    next.weight = kg
                    if let index = rows.firstIndex(where: { $0.id == existing.id && $0.date == existing.date }) {
                        rows[index] = next
                    }
                    replacedDays.insert(day)
                    // Clearing the app value makes the server fall back to healthWeight (source = health).
                    patches.append(
                        DiaryWeightPatch(
                            id: existing.id > 0 ? existing.id : nil,
                            date: day,
                            weight: nil,
                            source: .app,
                            healthWeight: kg,
                            includeWeight: true,
                            includeHealthWeight: true
                        )
                    )
                    continue
                }
                let protectApp = differsFromApp
                var next = existing
                next.healthWeight = kg
                if !protectApp {
                    next.source = .health
                    if !existing.hasAppWeight {
                        next.weight = kg
                    }
                }
                if let index = rows.firstIndex(where: { $0.id == existing.id && $0.date == existing.date }) {
                    rows[index] = next
                }
                patches.append(
                    DiaryWeightPatch(
                        id: existing.id > 0 ? existing.id : nil,
                        date: day,
                        weight: protectApp ? nil : kg,
                        source: .health,
                        healthWeight: kg,
                        includeWeight: !protectApp,
                        includeHealthWeight: true
                    )
                )
            } else {
                let next = DiaryRow(id: 0, date: day, weight: kg, source: .health, healthWeight: kg)
                rows.append(next)
                patches.append(
                    DiaryWeightPatch(
                        id: nil,
                        date: day,
                        weight: kg,
                        source: .health,
                        healthWeight: kg,
                        includeWeight: true,
                        includeHealthWeight: true
                    )
                )
            }
        }
        return patches
    }

    private func upload(
        _ patches: [DiaryWeightPatch],
        person: String,
        uploaded: inout Set<String>,
        total: Int
    ) async throws {
        progress = HealthSyncProgress(phase: .importing, done: uploaded.count, total: total)
        await Task.yield()
        var index = 0
        while index < patches.count {
            try checkStop()
            let end = min(index + Self.batchSize, patches.count)
            let chunk = Array(patches[index..<end])
            try await retrying {
                _ = try await APIClient.shared.upsertDiaryWeights(chunk, person: person)
            }
            for patch in chunk {
                uploaded.insert(patch.date)
            }
            persist(person: person, uploaded: uploaded, importFinished: false, total: total)
            progress = HealthSyncProgress(phase: .importing, done: uploaded.count, total: total)
            notifyUpdated()
            await Task.yield()
            index = end
        }
    }

    /// `known` is the remembered own-sample map (see `KnownWeightStore`),
    /// updated in place after every saved batch so a resumed sync continues
    /// versions forward instead of re-saving an already-written version.
    private func pushDiary(_ rows: [DiaryRow], person: String, known: inout [String: KnownWeightSample]) async throws {
        var pending: [HKQuantitySample] = []
        for row in rows where row.source == .app {
            guard let kg = (row.appWeight ?? row.weight).within(Limits.bodyWeightKg) else { continue }
            let day = String(row.date.prefix(10))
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
        var index = 0
        while index < pending.count {
            try checkStop()
            let end = min(index + Self.batchSize, pending.count)
            let chunk = Array(pending[index..<end])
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
            progress = HealthSyncProgress(phase: .writing, done: end, total: total)
            await Task.yield()
            index = end
        }
    }

    private func quantitySample(kg: Double, day: String, person: String, version: Int) -> HKQuantitySample? {
        guard let date = DayString.date(from: day) else { return nil }
        let quantity = HKQuantity(unit: Self.kg, doubleValue: kg)
        return HKQuantitySample(
            type: Self.type,
            quantity: quantity,
            start: date,
            end: date,
            metadata: [
                HKMetadataKeySyncIdentifier: Self.syncIdentifier(person: person, day: day),
                HKMetadataKeySyncVersion: NSNumber(value: version),
            ]
        )
    }

    // MARK: Background, retry, errors

    private var isInForeground: Bool {
        UIApplication.shared.applicationState == .active
    }

    private func checkStop() throws {
        if expireFlag || Task.isCancelled { throw CancellationError() }
    }

    private func startBackgroundTask() -> UIBackgroundTaskIdentifier {
        expireFlag = false
        if backgroundTask != .invalid {
            endBackgroundTaskIfNeeded(backgroundTask)
        }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "HealthWeightSync") { [weak self] in
            guard let self else { return }
            self.expireFlag = true
            self.inFlight?.cancel()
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

    private func retrying<T>(_ op: () async throws -> T) async throws -> T {
        var lastError: Error?
        for attempt in 1...3 {
            try checkStop()
            do {
                return try await op()
            } catch let error as CancellationError {
                throw error
            } catch {
                lastError = error
                if !Self.isTransient(error) { throw error }
                if attempt < 3 {
                    try await Task.sleep(nanoseconds: Self.retryDelays[attempt - 1])
                }
            }
        }
        if expireFlag || Task.isCancelled || !isInForeground {
            throw SyncPausedError()
        }
        throw lastError!
    }

    /// Network drops from backgrounding, timeouts, and a locked Turso write (503 / SQLITE_BUSY).
    static func isTransient(_ error: Error) -> Bool {
        if let url = error as? URLError {
            switch url.code {
            case .networkConnectionLost, .timedOut, .notConnectedToInternet,
                 .dataNotAllowed, .internationalRoamingOff, .callIsActive,
                 .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return true
            default:
                break
            }
        }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorNetworkConnectionLost,
                 NSURLErrorTimedOut,
                 NSURLErrorNotConnectedToInternet,
                 NSURLErrorDataNotAllowed,
                 NSURLErrorInternationalRoamingOff,
                 NSURLErrorCallIsActive,
                 NSURLErrorCannotFindHost,
                 NSURLErrorCannotConnectToHost,
                 NSURLErrorDNSLookupFailed:
                return true
            default:
                break
            }
        }
        if case APIError.http(let status, let message) = error {
            if status == 503 || status == 429 || status == 408 || status == 425 {
                return true
            }
            if status >= 500 {
                let lower = message.lowercased()
                if lower.contains("sqlite_busy")
                    || lower.contains("database is locked")
                    || lower.contains("hrana stream") {
                    return true
                }
            }
        }
        return false
    }
}
