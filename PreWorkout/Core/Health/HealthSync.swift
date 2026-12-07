import BackgroundTasks
import Foundation
import HealthKit
import UIKit

/// Two-way Apple Health sync of everything except the body-weight diary merge
/// (that stays in `HealthWeightSync`, which this class runs as one step):
/// - imports weight and nutrition samples, hourly steps and workouts recorded
///   by other apps to the server (every reading, keyed by HealthKit UUID),
/// - mirrors the diary nutrition and PreWorkout workouts (duration only) to Health,
/// - applies the "data source priority" setting to days where both sides differ.
///
/// Resumable: every type reads Health with an `HKAnchoredObjectQuery` whose anchor
/// is saved only after the server accepted that batch, so a sync cut off by the
/// system (app backgrounded, killed, out of background time) continues from the
/// last saved batch. Runs on open / foreground, keeps going after backgrounding
/// (`beginBackgroundTask`), on Health background delivery (`HKObserverQuery`) and
/// on a background app refresh.
@MainActor
@Observable
final class HealthSync {
    static let shared = HealthSync()
    static let isAvailable = HKHealthStore.isHealthDataAvailable()

    /// Sync identifiers of everything PreWorkout writes to Health start with this.
    static let ownPrefix = "preworkout.fit."
    nonisolated static var refreshTaskId: String {
        (Bundle.main.bundleIdentifier ?? "preworkout") + ".health-refresh"
    }

    private static let connectedKey = "preworkout.health.connected"
    private static let lastSyncKey = "preworkout.health.lastSync"
    private static let batchLimit = 500
    private static let nutritionWindowDays = 120
    private static let workoutWindowDays = 365
    private static let stepsBackfillDays = 365
    private static let retryDelays: [UInt64] = [400_000_000, 800_000_000, 1_600_000_000]

    private static let bodyMass = HKQuantityType(.bodyMass)
    private static let steps = HKQuantityType(.stepCount)
    private static let workoutType = HKObjectType.workoutType()

    private static var shareTypes: Set<HKSampleType> {
        var types: Set<HKSampleType> = [bodyMass, workoutType]
        for nutrient in HealthNutrient.allCases { types.insert(nutrient.type) }
        return types
    }

    private static var readTypes: Set<HKObjectType> {
        var types: Set<HKObjectType> = Set(shareTypes.map { $0 as HKObjectType })
        let extra: [HKQuantityTypeIdentifier] = [
            .stepCount, .activeEnergyBurned, .heartRate, .distanceWalkingRunning,
            .distanceCycling, .distanceSwimming, .distanceWheelchair, .distanceDownhillSnowSports,
            .swimmingStrokeCount,
        ]
        for id in extra { types.insert(HKQuantityType(id)) }
        return types
    }

    let store = HKHealthStore()
    private(set) var busy = false
    private(set) var lastSync: Date? = UserDefaults.standard.object(forKey: HealthSync.lastSyncKey) as? Date
    var lastError: String?

    private var running: Task<Void, Never>?
    private var rerun = false
    private var observersStarted = false
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    private var expired = false

    /// The user connected Health (new permission flow, or the older weight-only one).
    /// Body mass is the anchor share type: an explicit denial (e.g. revoked in iOS
    /// Settings) overrides the persisted flag, so a revoked connection is not
    /// reported as connected. `notDetermined` keeps the persisted flag, for users
    /// connected by the older weight-only flow. No write happens in this getter.
    var isConnected: Bool {
        guard Self.isAvailable else { return false }
        let status = store.authorizationStatus(for: Self.bodyMass)
        guard status != .sharingDenied else { return false }
        return UserDefaults.standard.bool(forKey: Self.connectedKey)
            || status == .sharingAuthorized
    }

    // MARK: Permissions

    func requestAccess() async -> Bool {
        guard Self.isAvailable else { return false }
        do {
            try await store.requestAuthorization(toShare: Self.shareTypes, read: Self.readTypes)
        } catch {
            lastError = error.localizedDescription
            return false
        }
        // Denying the permission sheet does not throw, so the outcome has to be
        // read back from the authorization status (body mass is the anchor share
        // type `isConnected` is based on): a denial must not persist a connected
        // state or start observers. A previously persisted flag is cleared too.
        guard store.authorizationStatus(for: Self.bodyMass) == .sharingAuthorized else {
            UserDefaults.standard.removeObject(forKey: Self.connectedKey)
            return false
        }
        UserDefaults.standard.set(true, forKey: Self.connectedKey)
        startObservers()
        return true
    }

    /// After an update the system sheet asks once for the newly added types.
    func requestNewTypesIfNeeded() async {
        guard isConnected, UIApplication.shared.applicationState == .active else { return }
        let status = try? await store.statusForAuthorizationRequest(toShare: Self.shareTypes, read: Self.readTypes)
        if status == .shouldRequest {
            _ = await requestAccess()
        }
    }

    // MARK: Background delivery

    /// Observer queries must be registered at launch so Health can wake the app.
    func startObservers() {
        guard Self.isAvailable, isConnected, !observersStarted else { return }
        observersStarted = true
        var types: [(HKSampleType, HKUpdateFrequency)] = [
            (Self.bodyMass, .immediate),
            (Self.workoutType, .immediate),
            (Self.steps, .hourly),
        ]
        for nutrient in HealthNutrient.allCases {
            types.append((nutrient.type, .hourly))
        }
        for (type, frequency) in types {
            let query = HKObserverQuery(sampleType: type, predicate: nil) { _, completion, error in
                guard error == nil else {
                    completion()
                    return
                }
                // Acknowledge the wakeup promptly (S8): the system gives only a
                // short execution budget after an observer fires, and the full
                // sync (network + retries) cannot fit in it. The sync still
                // runs right after, on the main actor, starting its own
                // background task; anchors make an interrupted run resumable.
                completion()
                Task { @MainActor in
                    await HealthSync.shared.sync(reason: "observer")
                }
            }
            store.execute(query)
            store.enableBackgroundDelivery(for: type, frequency: frequency) { _, _ in }
        }
    }

    /// Ask iOS for a background app refresh in about an hour (server push / pull).
    nonisolated static func scheduleRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: refreshTaskId)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 60 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    func backgroundRefresh() async {
        Self.scheduleRefresh()
        await sync(reason: "refresh")
    }

    // MARK: Sync

    /// Person whose data Health belongs to: the account owner (falls back to the active person).
    static func syncPersonId() -> String? {
        if let user = DiskCache.currentUserId(),
           let people: [Person] = DiskCache.read(.init(userId: user, personId: nil, name: "people")),
           let owner = people.first(where: \.isOwner) ?? people.first {
            return owner.id
        }
        let active = UserDefaults.standard.string(forKey: "preworkout.activePersonId") ?? ""
        return active.isEmpty ? nil : active
    }

    /// Runs one full two-way sync; a call during a running sync makes it run once more.
    func sync(reason: String) async {
        guard Self.isAvailable, isConnected, KeychainToken.get() != nil, ServerConfig.baseURL != nil,
              let person = Self.syncPersonId() else { return }
        if let running {
            rerun = true
            await running.value
            return
        }
        let task = Task {
            repeat {
                rerun = false
                await perform(person: person, reason: reason)
            } while rerun && !stopped
        }
        running = task
        await task.value
        running = nil
    }

    private enum Step: String, CaseIterable {
        case samples, workouts, steps, weight, nutrition, exportWorkouts
    }

    private var stopped: Bool { expired || Task.isCancelled }

    private func perform(person: String, reason: String) async {
        busy = true
        lastError = nil
        expired = false
        beginBackgroundTask()
        defer {
            busy = false
            endBackgroundTask()
        }
        var failures: [String] = []
        for step in Step.allCases {
            if stopped { break }
            do {
                switch step {
                case .samples: try await importSamples(person: person)
                case .workouts: try await importWorkouts(person: person)
                case .steps: try await importSteps(person: person)
                case .weight: try await mergeWeight(person: person)
                case .nutrition: try await reconcileNutrition(person: person)
                case .exportWorkouts: try await exportWorkouts(person: person)
                }
            } catch is CancellationError {
                break
            } catch {
                failures.append(error.localizedDescription)
            }
        }
        if failures.isEmpty && !stopped {
            let now = Date()
            lastSync = now
            UserDefaults.standard.set(now, forKey: Self.lastSyncKey)
        }
        lastError = failures.first
        NotificationCenter.default.post(name: .healthSyncDidUpdate, object: nil)
        Analytics.send("HealthSync.all", [
            "reason": reason,
            "ok": failures.isEmpty ? "true" : "false",
            "stopped": stopped ? "true" : "false",
        ])
    }

    // MARK: Import (Health -> server)

    private func importSamples(person: String) async throws {
        var kinds: [(name: String, type: HKQuantityType, unit: HKUnit)] = [
            ("weight", Self.bodyMass, .gramUnit(with: .kilo)),
        ]
        for nutrient in HealthNutrient.allCases {
            kinds.append((nutrient.rawValue, nutrient.type, nutrient.unit))
        }
        for kind in kinds {
            try await drainAnchored(key: kind.name, person: person, predicate: .quantitySample(type: kind.type)) { added, deleted in
                let samples = added.filter { !Self.isOwn($0) }.compactMap { sample -> HealthSamplePayload? in
                    let value = sample.quantity.doubleValue(for: kind.unit)
                    guard value.isFinite, value >= 0 else { return nil }
                    if kind.name == "weight" {
                        guard Limits.bodyWeightKg.contains(value) else { return nil }
                    } else if value > 20_000 {
                        return nil
                    }
                    return HealthSamplePayload(
                        uuid: sample.uuid.uuidString.lowercased(),
                        type: kind.name,
                        date: DayString.string(from: sample.startDate),
                        start: ISOTime.string(sample.startDate),
                        end: ISOTime.string(sample.endDate),
                        value: value,
                        sourceName: String(sample.sourceRevision.source.name.prefix(120)),
                        sourceBundle: String(sample.sourceRevision.source.bundleIdentifier.prefix(200))
                    )
                }
                guard !samples.isEmpty || !deleted.isEmpty else { return }
                try await self.retrying {
                    try await APIClient.shared.putHealthSamples(samples, deleted: deleted, person: person)
                }
            }
        }
    }

    private func importWorkouts(person: String) async throws {
        try await drainAnchored(key: "workouts", person: person, predicate: .workout()) { added, deleted in
            let workouts = added.filter { !Self.isOwn($0) }.map(Self.payload)
            guard !workouts.isEmpty || !deleted.isEmpty else { return }
            for start in stride(from: 0, to: max(workouts.count, 1), by: 200) {
                let chunk = workouts.isEmpty ? [] : Array(workouts[start..<min(start + 200, workouts.count)])
                try await self.retrying {
                    try await APIClient.shared.putHealthWorkouts(chunk, deleted: start == 0 ? deleted : [], person: person)
                }
            }
        }
    }

    /// Reads Health in batches from the saved anchor; the anchor moves only after `upload` succeeded.
    private func drainAnchored<S: HKSample>(
        key: String,
        person: String,
        predicate: HKSamplePredicate<S>,
        upload: ([S], [String]) async throws -> Void
    ) async throws {
        while true {
            try checkStop()
            let descriptor = HKAnchoredObjectQueryDescriptor(
                predicates: [predicate],
                anchor: HealthAnchorStore.load(key, person: person),
                limit: Self.batchLimit
            )
            let result = try await descriptor.result(for: store)
            let deleted = result.deletedObjects.map { $0.uuid.uuidString.lowercased() }
            try await upload(result.addedSamples, deleted)
            HealthAnchorStore.save(result.newAnchor, key, person: person)
            if result.addedSamples.count + result.deletedObjects.count < Self.batchLimit { break }
        }
    }

    private enum StepsImportError: LocalizedError {
        case noReadableSamples

        var errorDescription: String? {
            String(localized: "Brak dostępnych danych kroków z Apple Health.")
        }
    }

    /// Hourly steps (de-duplicated across iPhone and Watch by HealthKit statistics).
    /// The last 7 days are re-sent every time (the Watch syncs late); older days are
    /// back-filled once, 30 days per batch, resuming from the saved cursor.
    private func importSteps(person: String) async throws {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        guard let recent = calendar.date(byAdding: .day, value: -6, to: today),
              let oldest = calendar.date(byAdding: .day, value: -Self.stepsBackfillDays, to: today) else { return }
        try await sendSteps(from: recent, to: today, person: person)

        let cursorKey = HealthAnchorStore.key("steps-backfill", person: person)
        var cursor = UserDefaults.standard.string(forKey: cursorKey).flatMap(DayString.date(from:)) ?? recent
        while cursor > oldest {
            try checkStop()
            guard let end = calendar.date(byAdding: .day, value: -1, to: cursor),
                  let start = calendar.date(byAdding: .day, value: -30, to: cursor) else { break }
            let from = max(start, oldest)
            try await sendSteps(from: from, to: end, person: person)
            cursor = from
            UserDefaults.standard.set(DayString.string(from: cursor), forKey: cursorKey)
        }
    }

    private func sendSteps(from: Date, to: Date, person: String) async throws {
        let calendar = Calendar.current
        guard let endExclusive = calendar.date(byAdding: .day, value: 1, to: to) else { return }
        let descriptor = HKStatisticsCollectionQueryDescriptor(
            predicate: .quantitySample(
                type: Self.steps,
                predicate: HKQuery.predicateForSamples(withStart: from, end: endExclusive)
            ),
            options: .cumulativeSum,
            anchorDate: from,
            intervalComponents: DateComponents(hour: 1)
        )
        let collection = try await descriptor.result(for: store)
        let statistics = collection.statistics()
        // HealthKit does not expose read permission: a denied step read looks
        // exactly like no samples in the range. An empty result therefore means
        // "unavailable", not "genuinely zero steps" — sending 24 zeros per day
        // would overwrite server history, and the backfill cursor advancing past
        // the range would lose the real data once access is granted again.
        // Throwing leaves server data and the cursor untouched; ranges that do
        // return statistics still zero-fill their empty hours/days as genuine.
        guard !statistics.isEmpty else { throw StepsImportError.noReadableSamples }
        var days: [String: [Int]] = [:]
        var day = from
        while day <= to {
            days[DayString.string(from: day)] = Array(repeating: 0, count: 24)
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        for stats in statistics {
            let key = DayString.string(from: stats.startDate)
            let hour = calendar.component(.hour, from: stats.startDate)
            let value = stats.sumQuantity()?.doubleValue(for: .count()) ?? 0
            guard value.isFinite, value > 0, hour >= 0, hour < 24 else { continue }
            days[key]?[hour] += Int(value.rounded())
        }
        let payload = days.keys.sorted().map { HealthStepsDayPayload(date: $0, hours: days[$0] ?? []) }
        try await retrying {
            try await APIClient.shared.putHealthSteps(payload, person: person)
        }
    }

    // MARK: Weight (diary merge, existing flow)

    private func mergeWeight(person: String) async throws {
        let rows = try await retrying { try await APIClient.shared.diary(person: person) }
        _ = await HealthWeightSync.shared.synchronize(person: person, rows: rows)
    }

    // MARK: Nutrition (diary <-> Health)

    /// Per day: an empty diary day is filled from Health; a day only in the diary is
    /// mirrored to Health as PreWorkout samples; when both have different values the
    /// priority decides (Health replaces the diary, PreWorkout keeps it, Keep both flags it).
    /// PreWorkout samples are never written on a day that has entries from other apps,
    /// because Health would add both up.
    private func reconcileNutrition(person: String) async throws {
        let calendar = Calendar.current
        guard let fromDate = calendar.date(byAdding: .day, value: -Self.nutritionWindowDays, to: calendar.startOfDay(for: Date())) else { return }
        let from = DayString.string(from: fromDate)
        let priority = HealthPriority.current
        let rows = try await retrying { try await APIClient.shared.diary(person: person) }
        let healthDays = try await retrying {
            try await APIClient.shared.healthDays(person: person, from: from, to: DayString.today)
        }
        var rowsByDay: [String: [DiaryRow]] = [:]
        for row in rows {
            let day = String(row.date.prefix(10))
            if day >= from { rowsByDay[day, default: []].append(row) }
        }
        var healthByDay: [String: NutritionValues] = [:]
        for day in healthDays {
            if let values = NutritionValues(day: day) { healthByDay[day.date] = values }
        }
        var imported = HealthImportLedger.load(person: person)

        var patches: [DiaryNutritionPatch] = []
        var mirror: [String: NutritionValues] = [:]
        for day in Set(rowsByDay.keys).union(healthByDay.keys) {
            let dayRows = rowsByDay[day] ?? []
            let app = NutritionValues.diary(dayRows)
            let health = healthByDay[day]
            let latestId = dayRows.filter { $0.id > 0 }.max { $0.id < $1.id }?.id
            switch (app, health) {
            case (nil, let health?):
                patches.append(DiaryNutritionPatch(id: latestId, date: day, kcal: health.kcal, protein: health.protein, fat: health.fat, carbs: health.carbs))
                imported[day] = health
            case (let app?, nil):
                if imported[day] == nil { mirror[day] = app }
            case (let app?, let health?):
                guard !app.matches(health) else {
                    imported[day] = health
                    continue
                }
                // A day filled from Health earlier keeps following Health.
                let fromHealth = imported[day].map { $0.matches(app) } ?? false
                if (fromHealth || priority == .health), dayRows.filter(\.hasNutrition).count <= 1 {
                    patches.append(DiaryNutritionPatch(id: latestId, date: day, kcal: health.kcal, protein: health.protein, fat: health.fat, carbs: health.carbs))
                    imported[day] = health
                }
            case (nil, nil):
                break
            }
        }
        for start in stride(from: 0, to: patches.count, by: 200) {
            try checkStop()
            let chunk = Array(patches[start..<min(start + 200, patches.count)])
            try await retrying { try await APIClient.shared.upsertDiaryNutrition(chunk, person: person) }
        }
        imported = imported.filter { $0.key >= from }
        HealthImportLedger.save(imported, person: person)
        try await mirrorNutrition(mirror, person: person, since: fromDate)
    }

    /// Makes PreWorkout's own nutrition samples in Health equal `mirror` (one sample per day and type).
    private func mirrorNutrition(_ mirror: [String: NutritionValues], person: String, since: Date) async throws {
        for nutrient in HealthNutrient.allCases {
            try checkStop()
            guard store.authorizationStatus(for: nutrient.type) == .sharingAuthorized else { continue }
            let own = try await ownSamples(nutrient.type, since: since)
            var known: [String: HKQuantitySample] = [:]
            for sample in own {
                if let id = sample.metadata?[HKMetadataKeySyncIdentifier] as? String { known[id] = sample }
            }
            var save: [HKQuantitySample] = []
            var wanted = Set<String>()
            for (day, values) in mirror {
                guard let value = values[nutrient], value > 0, let date = DayString.date(from: day) else { continue }
                let id = Self.ownPrefix + "nutrition." + person + "." + day + "." + nutrient.rawValue
                wanted.insert(id)
                let existing = known[id]
                if let existing, abs(existing.quantity.doubleValue(for: nutrient.unit) - value) < 0.5 { continue }
                let version = ((existing?.metadata?[HKMetadataKeySyncVersion] as? NSNumber)?.intValue ?? 0) + 1
                let at = date.addingTimeInterval(12 * 3600)
                save.append(HKQuantitySample(
                    type: nutrient.type,
                    quantity: HKQuantity(unit: nutrient.unit, doubleValue: value),
                    start: at,
                    end: at,
                    metadata: [
                        HKMetadataKeySyncIdentifier: id,
                        HKMetadataKeySyncVersion: NSNumber(value: version),
                    ]
                ))
            }
            let stale = own.filter { sample in
                guard let id = sample.metadata?[HKMetadataKeySyncIdentifier] as? String,
                      id.hasPrefix(Self.ownPrefix + "nutrition.") else { return false }
                return !wanted.contains(id)
            }
            if !stale.isEmpty { try await store.delete(stale) }
            for start in stride(from: 0, to: save.count, by: 100) {
                try checkStop()
                try await store.save(Array(save[start..<min(start + 100, save.count)]))
            }
        }
    }

    private func ownSamples(_ type: HKQuantityType, since: Date) async throws -> [HKQuantitySample] {
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            HKQuery.predicateForObjects(from: HKSource.default()),
            HKQuery.predicateForSamples(withStart: since.addingTimeInterval(-86_400), end: nil),
        ])
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: type, predicate: predicate)],
            sortDescriptors: []
        )
        return try await descriptor.result(for: store)
    }

    // MARK: Workouts (PreWorkout -> Health, duration only)

    private func exportWorkouts(person: String) async throws {
        guard store.authorizationStatus(for: Self.workoutType) == .sharingAuthorized else { return }
        let calendar = Calendar.current
        guard let since = calendar.date(byAdding: .day, value: -Self.workoutWindowDays, to: calendar.startOfDay(for: Date())) else { return }
        let list = try await retrying {
            try await APIClient.shared.healthExportWorkouts(person: person, from: DayString.string(from: since))
        }
        let priority = HealthPriority.current
        let foreign: [HealthWorkout] = priority == .health
            ? (try? await APIClient.shared.healthWorkouts(person: person)) ?? []
            : []
        let ownPredicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            HKQuery.predicateForObjects(from: HKSource.default()),
            HKQuery.predicateForSamples(withStart: since.addingTimeInterval(-86_400), end: nil),
        ])
        let own = try await HKSampleQueryDescriptor(
            predicates: [.workout(ownPredicate)],
            sortDescriptors: []
        ).result(for: store)
        var known: [String: HKWorkout] = [:]
        for workout in own {
            if let id = workout.metadata?[HKMetadataKeySyncIdentifier] as? String { known[id] = workout }
        }

        var keep = Set<String>()
        for item in list {
            guard let minutes = item.durationMin, minutes > 0,
                  let range = Self.interval(item, minutes: minutes) else { continue }
            let start = range.start
            let end = range.end
            if priority == .health, foreign.contains(where: { other in
                guard let s = other.startDate, let e = other.endDate else { return false }
                return s < end && start < e
            }) {
                continue
            }
            let id = Self.ownPrefix + "workout." + item.id
            keep.insert(id)
            let version = Int(ISOTime.date(item.updatedAt)?.timeIntervalSince1970 ?? 1)
            if let existing = known[id],
               (existing.metadata?[HKMetadataKeySyncVersion] as? NSNumber)?.intValue ?? 0 >= version {
                continue
            }
            try checkStop()
            if let existing = known[id] { try await store.delete(existing) }
            try await saveWorkout(id: id, version: version, title: item.title, start: start, end: end)
        }
        let stale = known.filter { $0.key.hasPrefix(Self.ownPrefix + "workout.") && !keep.contains($0.key) }.map(\.value)
        if !stale.isEmpty { try await store.delete(stale) }
    }

    private func saveWorkout(id: String, version: Int, title: String, start: Date, end: Date) async throws {
        let configuration = HKWorkoutConfiguration()
        configuration.activityType = .traditionalStrengthTraining
        configuration.locationType = .indoor
        let builder = HKWorkoutBuilder(healthStore: store, configuration: configuration, device: .local())
        try await builder.beginCollection(at: start)
        var metadata: [String: Any] = [
            HKMetadataKeySyncIdentifier: id,
            HKMetadataKeySyncVersion: NSNumber(value: version),
            HKMetadataKeyIndoorWorkout: true,
            HKMetadataKeyWorkoutBrandName: "PreWorkout",
        ]
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { metadata["PreWorkoutTitle"] = String(trimmed.prefix(200)) }
        try await builder.addMetadata(metadata)
        try await builder.endCollection(at: end)
        _ = try await builder.finishWorkout()
    }

    /// Live workouts are saved when they end, so `createdAt` is the end time; workouts
    /// logged on another day start at noon of their date.
    private static func interval(_ item: HealthExportWorkout, minutes: Int) -> (start: Date, end: Date)? {
        let duration = TimeInterval(minutes * 60)
        if let created = ISOTime.date(item.createdAt), DayString.string(from: created) == item.date {
            return (created.addingTimeInterval(-duration), created)
        }
        guard let day = DayString.date(from: item.date) else { return nil }
        let start = day.addingTimeInterval(12 * 3600)
        return (start, start.addingTimeInterval(duration))
    }

    // MARK: Helpers

    /// Written by PreWorkout itself (never imported back).
    static func isOwn(_ object: HKObject) -> Bool {
        if let id = object.metadata?[HKMetadataKeySyncIdentifier] as? String, id.hasPrefix(ownPrefix) { return true }
        if let bundle = Bundle.main.bundleIdentifier, object.sourceRevision.source.bundleIdentifier == bundle { return true }
        return false
    }

    private static func payload(_ workout: HKWorkout) -> HealthWorkoutPayload {
        func stats(_ id: HKQuantityTypeIdentifier) -> HKStatistics? {
            workout.statistics(for: HKQuantityType(id))
        }
        func sum(_ id: HKQuantityTypeIdentifier, _ unit: HKUnit) -> Double? {
            stats(id)?.sumQuantity()?.doubleValue(for: unit)
        }
        let bpm = HKUnit.count().unitDivided(by: .minute())
        let heart = stats(.heartRate)
        let distanceTypes: [HKQuantityTypeIdentifier] = [
            .distanceWalkingRunning, .distanceCycling, .distanceSwimming,
            .distanceWheelchair, .distanceDownhillSnowSports,
        ]
        let distance = distanceTypes.lazy.compactMap { sum($0, .meter()) }.first { $0 > 0 }
        let metadata = workout.metadata ?? [:]
        var extra: [String: String] = [:]
        for (key, value) in metadata.sorted(by: { $0.key < $1.key }) where extra.count < 20 {
            let name = String(key.prefix(80))
            switch value {
            case let text as String: extra[name] = String(text.prefix(200))
            case let quantity as HKQuantity: extra[name] = String(quantity.description.prefix(200))
            case let number as NSNumber: extra[name] = number.stringValue
            default: break
            }
        }
        let source = workout.sourceRevision.source
        let device = [workout.device?.name, workout.device?.model]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .first ?? ""
        func clean(_ value: Double?) -> Double? {
            guard let value, value.isFinite, value >= 0 else { return nil }
            return value
        }
        return HealthWorkoutPayload(
            uuid: workout.uuid.uuidString.lowercased(),
            date: DayString.string(from: workout.startDate),
            start: ISOTime.string(workout.startDate),
            end: ISOTime.string(workout.endDate),
            activityType: Int(workout.workoutActivityType.rawValue),
            activityName: HealthActivity.slug(workout.workoutActivityType),
            durationSec: max(0, workout.duration),
            kcal: clean(sum(.activeEnergyBurned, .kilocalorie())),
            distanceM: clean(distance),
            avgHr: clean(heart?.averageQuantity()?.doubleValue(for: bpm)),
            maxHr: clean(heart?.maximumQuantity()?.doubleValue(for: bpm)),
            minHr: clean(heart?.minimumQuantity()?.doubleValue(for: bpm)),
            elevationM: clean((metadata[HKMetadataKeyElevationAscended] as? HKQuantity)?.doubleValue(for: .meter())),
            stepCount: clean(sum(.stepCount, .count())),
            swimStrokes: clean(sum(.swimmingStrokeCount, .count())),
            indoor: (metadata[HKMetadataKeyIndoorWorkout] as? NSNumber)?.boolValue,
            sourceName: String(source.name.prefix(120)),
            sourceBundle: String(source.bundleIdentifier.prefix(200)),
            device: String(device.prefix(120)),
            metadata: extra
        )
    }

    private func checkStop() throws {
        if stopped { throw CancellationError() }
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
                if !HealthWeightSync.isTransient(error) { throw error }
                if attempt < 3 { try await Task.sleep(nanoseconds: Self.retryDelays[attempt - 1]) }
            }
        }
        throw lastError ?? CancellationError()
    }

    private func beginBackgroundTask() {
        if backgroundTask != .invalid { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "HealthSync") { [weak self] in
            // Called on the main thread; the anchors saved so far let the next sync resume.
            MainActor.assumeIsolated {
                guard let self else { return }
                self.expired = true
                self.endBackgroundTask()
            }
        }
    }

    private func endBackgroundTask() {
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }
}

/// Persisted HealthKit query anchors (and cursors), per signed-in user, person and type.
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

/// Days whose diary nutrition was filled from Health (they keep following Health).
enum HealthImportLedger {
    private static func key(_ person: String) -> String {
        "preworkout.health.importedNutrition.\(DiskCache.currentUserId() ?? "-").\(person)"
    }

    static func load(person: String) -> [String: NutritionValues] {
        guard let data = UserDefaults.standard.data(forKey: key(person)),
              let value = try? JSONDecoder().decode([String: NutritionValues].self, from: data) else { return [:] }
        return value
    }

    static func save(_ value: [String: NutritionValues], person: String) {
        if let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: key(person))
        }
    }
}
