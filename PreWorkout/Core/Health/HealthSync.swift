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

    private static let nutritionWindowDays = 120
    private static let workoutWindowDays = 365
    private static let stepsBackfillDays = 365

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
    private(set) var lastSync: Date?
    /// Last failure of any Health sync, weight included.
    var lastError: String?

    /// Signed-in account the sync works for (see `bind`).
    private var accountId: String?
    /// The account connected Health (`HealthConsent`).
    private var consented = false

    private var running: Task<Void, Never>?
    /// A sync asked for while one was running; it runs right after.
    private var nextReason: String?
    /// The diary part waited for queued offline edits; it runs when they are sent.
    private var waitsForOutbox = false
    private var observers: [HKObserverQuery] = []
    private var observersStartedAt = Date.distantPast
    /// Types whose observer has reported at least once.
    private var reportedTypes: Set<String> = []
    /// Latest change an observer reported that no sync was asked for yet.
    private var changedAt: Date?
    private var observerTask: Task<Void, Never>?
    private var passStartedAt: Date?
    private var lastPassSucceeded = false
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    private var expired = false
    /// Account of the current run; it stops when another one signs in.
    private var runAccount: String?

    private init() {
        let user = DiskCache.currentUserId()
        HealthConsent.migrateLegacy(
            signedInUser: user,
            weightAuthorized: Self.isAvailable
                && HKHealthStore().authorizationStatus(for: Self.bodyMass) == .sharingAuthorized
        )
        accountId = user
        consented = HealthConsent.isGranted(userId: user)
        lastSync = HealthConsent.lastSync(userId: user)
    }

    /// This account connected Health and at least one type may still be written. Denying a
    /// single type (for example weight) only turns off writing that type; read permission
    /// is not visible to apps.
    var isConnected: Bool {
        guard Self.isAvailable, consented else { return false }
        return Self.shareTypes.contains { store.authorizationStatus(for: $0) != .sharingDenied }
    }

    /// Health on this phone belongs to the account owner only, never to other people of the account.
    func syncs(person: String) -> Bool {
        isConnected && accountId == DiskCache.currentUserId() && Self.syncPersonId() == person
    }

    // MARK: Account

    /// Tells the sync which account is signed in (nil: signed out). Consent, last sync and
    /// anchors are per account; a running sync of the previous account is stopped.
    func bind(userId: String?) {
        HealthConsent.closeMigration()
        if userId != accountId {
            nextReason = nil
            waitsForOutbox = false
            passStartedAt = nil
            cancelRunning()
            HealthWeightSync.shared.reset()
            lastError = nil
        }
        accountId = userId
        consented = HealthConsent.isGranted(userId: userId)
        lastSync = HealthConsent.lastSync(userId: userId)
        if userId == nil { HealthSyncCheckpointStore.removeAll() }
        if isConnected { startObservers() } else { stopObservers() }
    }

    // MARK: Permissions

    func requestAccess() async -> Bool {
        guard Self.isAvailable, let account = accountId else { return false }
        do {
            try await store.requestAuthorization(toShare: Self.shareTypes, read: Self.readTypes)
        } catch {
            lastError = error.localizedDescription
            return false
        }
        guard account == accountId else { return false }
        // Denying the permission sheet does not throw, so the outcome has to be
        // read back: with nothing allowed the account must not count as connected.
        let granted = Self.shareTypes.contains { store.authorizationStatus(for: $0) == .sharingAuthorized }
        HealthConsent.set(granted, userId: account)
        consented = granted
        guard granted else {
            lastError = String(localized: "Access to Apple Health is off. Allow it in the Health app: profile picture › Apps › PreWorkout.")
            return false
        }
        lastError = nil
        startObservers()
        return true
    }

    /// After an update the system sheet asks once for the newly added types. True when it asked.
    func requestNewTypesIfNeeded() async -> Bool {
        guard isConnected, UIApplication.shared.applicationState == .active else { return false }
        let status = try? await store.statusForAuthorizationRequest(toShare: Self.shareTypes, read: Self.readTypes)
        guard status == .shouldRequest else { return false }
        _ = await requestAccess()
        return true
    }

    // MARK: Background delivery

    /// Observer queries must be registered at launch so Health can wake the app.
    func startObservers() {
        guard isConnected, observers.isEmpty else { return }
        var types: [(HKSampleType, HKUpdateFrequency)] = [
            (Self.bodyMass, .immediate),
            (Self.workoutType, .immediate),
            (Self.steps, .hourly),
        ]
        for nutrient in HealthNutrient.allCases {
            types.append((nutrient.type, .hourly))
        }
        observersStartedAt = Date()
        reportedTypes = []
        for (type, frequency) in types {
            let identifier = type.identifier
            let query = HKObserverQuery(sampleType: type, predicate: nil) { _, completion, error in
                // S8 promptness (completion before the sync starts) lives in
                // the shared core (`HealthSyncEngine.handleObserverWakeup`).
                HealthSyncEngine.handleObserverWakeup(error: error, completion: { completion() }) {
                    Task { @MainActor in
                        await HealthSync.shared.observerReported(identifier)
                    }
                }
            }
            observers.append(query)
            store.execute(query)
            store.enableBackgroundDelivery(for: type, frequency: frequency) { _, _ in }
        }
    }

    /// One sync for changes reported close together, and none for a change that a sync
    /// started later has read anyway.
    private func observerReported(_ type: String) async {
        let change = HealthSyncTrigger.changeDate(
            reportedAt: Date(), observingSince: observersStartedAt,
            isFirstReport: reportedTypes.insert(type).inserted
        )
        if isInBackground {
            // Little time before the app is suspended: no waiting.
            await sync(reason: "observer")
            return
        }
        changedAt = max(changedAt ?? change, change)
        guard observerTask == nil else { return }
        observerTask = Task {
            try? await Task.sleep(for: HealthSyncTrigger.observerDelay)
            guard !Task.isCancelled else { return }
            observerTask = nil
            guard let change = changedAt else { return }
            changedAt = nil
            guard !HealthSyncTrigger.isCovered(change, byPassStartedAt: passStartedAt) else { return }
            await sync(reason: "observer")
        }
    }

    private func stopObservers() {
        observerTask?.cancel()
        observerTask = nil
        changedAt = nil
        guard !observers.isEmpty else { return }
        for query in observers { store.stop(query) }
        observers = []
        store.disableAllBackgroundDelivery { _, _ in }
    }

    /// Ask iOS for a background app refresh in about an hour (server push / pull).
    nonisolated static func scheduleRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: refreshTaskId)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 60 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    /// iOS cancels the refresh when its time is up; the anchors let the next sync resume.
    func backgroundRefresh() async {
        Self.scheduleRefresh()
        await withTaskCancellationHandler {
            await sync(reason: "refresh")
        } onCancel: {
            Task { @MainActor in
                // A sync the user came back to in the meantime goes on.
                guard UIApplication.shared.applicationState == .background else { return }
                HealthSync.shared.cancelRunning()
            }
        }
    }

    private func cancelRunning() {
        running?.cancel()
        HealthWeightSync.shared.cancelRunning()
    }

    // MARK: Sync

    /// Person whose data Health belongs to: the account owner. Nil until the people of the
    /// account are known; the active person is no substitute, it can be somebody else.
    static func syncPersonId() -> String? {
        guard let user = DiskCache.currentUserId(),
              let people: [Person] = DiskCache.read(.init(userId: user, personId: nil, name: "people"))
        else { return nil }
        return people.first(where: \.isOwner)?.id ?? (people.count == 1 ? people[0].id : nil)
    }

    /// Owner of the bound account when a sync may run now.
    private var readyPerson: String? {
        guard isConnected, KeychainToken.get() != nil, ServerConfig.baseURL != nil,
              let person = Self.syncPersonId(), syncs(person: person) else { return nil }
        return person
    }

    /// Runs one full two-way sync; a call during a running sync makes it run once more.
    /// Opening the app calls this twice (launch and foreground): those share one sync.
    func sync(reason: String) async {
        guard readyPerson != nil else { return }
        let sharesPass = HealthSyncTrigger.sharesPass(reason: reason, passStartedAt: passStartedAt, now: Date())
        if let running {
            if !sharesPass || expired || running.isCancelled { nextReason = reason }
            await running.value
            return
        }
        if sharesPass, lastPassSucceeded { return }
        let task = Task { await run(reason: reason) }
        running = task
        await task.value
    }

    /// Queued offline diary edits reached the server: do the part that waited for them.
    func syncAfterOutbox() async {
        guard waitsForOutbox else { return }
        await sync(reason: "outbox")
    }

    private func run(reason first: String) async {
        var reason: String? = first
        while let current = reason, let person = readyPerson {
            nextReason = nil
            await perform(person: person, reason: current)
            // Out of background time: the next foreground sync continues.
            if Task.isCancelled || (expired && isInBackground) { break }
            reason = nextReason
        }
        // No suspension between the last check of `nextReason` and here, so a request can
        // not get lost in between.
        let missed = nextReason
        nextReason = nil
        running = nil
        if let missed, !isInBackground {
            Task { await sync(reason: missed) }
        }
    }

    private var isInBackground: Bool { UIApplication.shared.applicationState == .background }

    private enum Step: String, CaseIterable {
        case samples, workouts, steps, weight, nutrition, exportWorkouts
    }

    private var stopped: Bool {
        expired || Task.isCancelled || runAccount != DiskCache.currentUserId() || runAccount != accountId
    }

    private func perform(person: String, reason: String) async {
        busy = true
        lastError = nil
        expired = false
        waitsForOutbox = false
        passStartedAt = Date()
        lastPassSucceeded = false
        runAccount = accountId
        beginBackgroundTask()
        defer {
            busy = false
            endBackgroundTask()
        }
        var failures: [String] = []
        var incomplete = false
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
            } catch is HealthSyncPausedError {
                incomplete = true
            } catch {
                if stopped || HealthRetry.isCancellation(error) { break }
                // The weight sync reports its own failures, with the original error.
                if !(error is WeightSyncError) { ErrorReporter.healthSyncFailed(error, step: step.rawValue) }
                failures.append(error.localizedDescription)
            }
        }
        // Another account signed in meanwhile: nothing of this run belongs to it.
        guard runAccount == accountId else { return }
        if failures.isEmpty, !incomplete, !stopped, let account = runAccount {
            let now = Date()
            lastPassSucceeded = true
            lastSync = now
            HealthConsent.setLastSync(now, userId: account)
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
                        sourceName: Self.capped(sample.sourceRevision.source.name, 120),
                        sourceBundle: Self.capped(sample.sourceRevision.source.bundleIdentifier, 200)
                    )
                }
                guard !samples.isEmpty || !deleted.isEmpty else { return }
                try await HealthSyncEngine.sendIsolatingRejects(samples) { batch in
                    try await self.retrying {
                        try await APIClient.shared.putHealthSamples(batch, deleted: deleted, person: person)
                    }
                }
                try self.checkStop()
                if kind.name != "weight", !deleted.isEmpty {
                    HealthNutritionDeletions.set(true, person: person)
                }
            }
        }
    }

    private func importWorkouts(person: String) async throws {
        try await drainAnchored(key: "workouts", person: person, predicate: .workout()) { added, deleted in
            let workouts = added.filter { !Self.isOwn($0) }.map(Self.payload)
            guard !workouts.isEmpty || !deleted.isEmpty else { return }
            if workouts.isEmpty {
                // Deleted-only batch: one push carrying the deletions (the
                // former `stride(..., max(count, 1))` single empty chunk).
                try await self.retrying {
                    try await APIClient.shared.putHealthWorkouts([], deleted: deleted, person: person)
                }
            } else {
                // Deletions ride only the first batch, as before.
                try await HealthSyncEngine.forEachChunk(of: workouts, size: 200, checkStop: { try self.checkStop() }) { index, chunk in
                    try await HealthSyncEngine.sendIsolatingRejects(chunk) { batch in
                        try await self.retrying {
                            try await APIClient.shared.putHealthWorkouts(batch, deleted: index == 0 ? deleted : [], person: person)
                        }
                    }
                }
            }
        }
    }

    /// Reads Health in batches from the saved anchor; the anchor moves only after `upload` succeeded.
    /// The drain loop itself lives in the shared core (`HealthSyncEngine`, S2).
    private func drainAnchored<S: HKSample>(
        key: String,
        person: String,
        predicate: HKSamplePredicate<S>,
        upload: ([S], [String]) async throws -> Void
    ) async throws {
        try await HealthSyncEngine.drainAnchored(
            store: store,
            key: key,
            person: person,
            predicate: predicate,
            checkStop: { try self.checkStop() },
            upload: upload
        )
    }

    /// Hourly steps (de-duplicated across iPhone and Watch by HealthKit statistics).
    /// The last 7 days are re-sent every time (the Watch syncs late); older days are
    /// back-filled once, 30 days per batch, resuming from the saved cursor.
    ///
    /// HealthKit does not expose read permission: a denied step read looks exactly like no
    /// samples. So nothing is sent and the cursor stays while Health returns no steps at
    /// all. Once any are readable, an empty window is really empty and the backfill passes it.
    private func importSteps(person: String) async throws {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        guard let recent = calendar.date(byAdding: .day, value: -6, to: today),
              let oldest = calendar.date(byAdding: .day, value: -Self.stepsBackfillDays, to: today) else { return }
        guard try await hasReadableSteps(since: oldest) else { return }
        try await sendSteps(from: recent, to: today, person: person)

        let cursorKey = HealthAnchorStore.key("steps-backfill", person: person)
        let cursor = UserDefaults.standard.string(forKey: cursorKey).flatMap(DayString.date(from:)) ?? recent
        // Window driver + save-after-success cursor persistence live in the
        // shared core (`HealthSyncEngine.runCursorBackfill`); this adapter
        // only maps a cursor to its 30-day window and sends it.
        try await HealthSyncEngine.runCursorBackfill(
            initial: cursor,
            floor: oldest,
            checkStop: { try self.checkStop() },
            advance: { current in
                guard let end = calendar.date(byAdding: .day, value: -1, to: current),
                      let start = calendar.date(byAdding: .day, value: -30, to: current) else { return nil }
                let from = max(start, oldest)
                try await self.sendSteps(from: from, to: end, person: person)
                return from
            },
            saveCursor: { current in
                UserDefaults.standard.set(DayString.string(from: current), forKey: cursorKey)
            }
        )
    }

    private func hasReadableSteps(since: Date) async throws -> Bool {
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.quantitySample(
                type: Self.steps,
                predicate: HKQuery.predicateForSamples(withStart: since, end: nil)
            )],
            sortDescriptors: [],
            limit: 1
        )
        let samples = try await descriptor.result(for: store)
        return !samples.isEmpty
    }

    /// Sends the days of the window that have steps. Days without any are left out, because
    /// a sent day replaces the server's day.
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
        var days: [String: [Int]] = [:]
        for stats in collection.statistics() {
            let hour = calendar.component(.hour, from: stats.startDate)
            let value = stats.sumQuantity()?.doubleValue(for: .count()) ?? 0
            guard value.isFinite, value > 0, hour >= 0, hour < 24 else { continue }
            let key = DayString.string(from: stats.startDate)
            var hours = days[key] ?? Array(repeating: 0, count: 24)
            hours[hour] = min(200_000, hours[hour] + Int(min(value, 200_000).rounded()))
            days[key] = hours
        }
        guard !days.isEmpty else { return }
        let payload = days.keys.sorted().map { HealthStepsDayPayload(date: $0, hours: days[$0] ?? []) }
        try await retrying {
            try await APIClient.shared.putHealthSteps(payload, person: person)
        }
    }

    // MARK: Weight (diary merge, existing flow)

    private func mergeWeight(person: String) async throws {
        let weight = HealthWeightSync.shared
        _ = await weight.synchronize(person: person, rows: [])
        switch weight.outcome {
        case .finished: break
        case .waitsForOutbox:
            waitsForOutbox = true
            throw HealthSyncPausedError()
        case .paused: throw HealthSyncPausedError()
        case .failed(let message): throw WeightSyncError(message: message)
        }
    }

    private struct WeightSyncError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Sends queued offline edits first. True when diary edits still wait: the server's diary
    /// is then older than the one on the phone and must not be reconciled with Health.
    static func diaryWaitsForOutbox(person: String) async -> Bool {
        let outbox = Outbox.shared
        outbox.flush()
        for _ in 0..<10 where outbox.flushing {
            try? await Task.sleep(for: .milliseconds(500))
        }
        return outbox.flushing || outbox.items.contains { $0.kind == .diary && $0.personId == person }
    }

    // MARK: Nutrition (diary <-> Health)

    /// Per day: an empty diary day is filled from Health; a day only in the diary is
    /// mirrored to Health as PreWorkout samples; when both have different values the
    /// priority decides (Health replaces the diary, PreWorkout keeps it, Keep both flags it).
    /// PreWorkout samples are never written on a day that has entries from other apps,
    /// because Health would add both up. The decisions are in `HealthNutritionPlan`.
    private func reconcileNutrition(person: String) async throws {
        let calendar = Calendar.current
        guard let fromDate = calendar.date(byAdding: .day, value: -Self.nutritionWindowDays, to: calendar.startOfDay(for: Date())) else { return }
        if await Self.diaryWaitsForOutbox(person: person) {
            waitsForOutbox = true
            throw HealthSyncPausedError()
        }
        try checkStop()
        let from = DayString.string(from: fromDate)
        let deletionsSeen = HealthNutritionDeletions.seen(person: person)
        let rows = try await retrying { try await APIClient.shared.freshDiary(person: person) }
        let healthDays = try await retrying {
            try await APIClient.shared.freshHealthDays(person: person, from: from, to: DayString.today)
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
        try checkStop()
        let cleared = HealthClearedDays.load(person: person)
        let plan = HealthNutritionPlan.make(.init(
            from: from,
            rowsByDay: rowsByDay,
            healthByDay: healthByDay,
            imported: HealthImportLedger.load(person: person),
            cleared: cleared,
            priority: HealthPriority.current,
            deletionsSeen: deletionsSeen
        ))
        try await HealthSyncEngine.forEachChunk(of: plan.patches, size: 200, checkStop: { try self.checkStop() }) { _, chunk in
            try await self.retrying { try await APIClient.shared.upsertDiaryNutrition(chunk, person: person) }
        }
        try checkStop()
        HealthImportLedger.save(plan.imported, person: person)
        // Keep what the user deleted or entered while this ran.
        let clearedNow = HealthClearedDays.load(person: person)
        HealthClearedDays.save(
            plan.cleared.union(clearedNow.subtracting(cleared)).subtracting(cleared.subtracting(clearedNow)),
            person: person
        )
        try await mirrorNutrition(plan.mirror, frozen: plan.frozen, person: person, from: from, since: fromDate)
        try checkStop()
        if deletionsSeen { HealthNutritionDeletions.set(false, person: person) }
    }

    /// Makes this person's PreWorkout nutrition samples in Health equal `mirror` (one sample
    /// per day and type) from day `from` on, except on `frozen` days.
    private func mirrorNutrition(
        _ mirror: [String: NutritionValues], frozen: Set<String>, person: String, from: String, since: Date
    ) async throws {
        let personPrefix = Self.ownPrefix + "nutrition." + person + "."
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
                let id = personPrefix + day + "." + nutrient.rawValue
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
                guard let id = sample.metadata?[HKMetadataKeySyncIdentifier] as? String else { return false }
                return HealthReconcile.isStaleNutrition(
                    identifier: id, personPrefix: personPrefix, wanted: wanted, frozen: frozen, from: from
                )
            }
            try checkStop()
            if !stale.isEmpty { try await store.delete(stale) }
            try await HealthSyncEngine.forEachChunk(of: save, size: 100, checkStop: { try self.checkStop() }) { _, chunk in
                try await self.store.save(chunk)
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
        var foreign: [HealthWorkout] = []
        if priority == .health {
            foreign = try await retrying { try await APIClient.shared.freshHealthWorkouts(person: person) }
        }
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

        try checkStop()
        let prefix = Self.ownPrefix + "workout."
        let ledger = HealthExportLedger.load(person: person).union(list.map { prefix + $0.id })
        HealthExportLedger.save(ledger, person: person)
        HealthWorkoutTimes.capture(Outbox.shared.items, person: person)
        let savedAt = HealthWorkoutTimes.load(person: person)

        var keep = Set<String>()
        let fromWatch = WatchHealthMarks.load()
        for item in list {
            // The watch put this one into Health itself.
            if WatchHealthMarks.covers(item.id, in: fromWatch, now: Date().timeIntervalSince1970) { continue }
            guard let minutes = item.durationMin, minutes > 0,
                  let range = Self.interval(
                      item, minutes: minutes, savedAt: savedAt[item.id].map { Date(timeIntervalSince1970: $0) }
                  ) else { continue }
            let start = range.start
            let end = range.end
            if priority == .health, foreign.contains(where: { other in
                guard let s = other.startDate, let e = other.endDate else { return false }
                return s < end && start < e
            }) {
                continue
            }
            let id = prefix + item.id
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
        try checkStop()
        let stale = HealthReconcile.staleWorkouts(
            exported: known.filter { $0.key.hasPrefix(prefix) }.mapValues(\.startDate),
            keep: keep, ledger: ledger, since: since
        )
        let objects = stale.compactMap { known[$0] }
        if !objects.isEmpty { try await store.delete(objects) }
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

    // MARK: Helpers

    private func checkStop() throws {
        try HealthSyncEngine.throwIfStopped(stopped)
    }

    // Shared attempt/backoff loop from `HealthSyncEngine.retrying`; this
    // engine's tail stays: last error, or `CancellationError` when exhausted
    // without one (as before the S2 extraction).
    private func retrying<T>(_ op: () async throws -> T) async throws -> T {
        try await HealthSyncEngine.retrying(
            checkStop: { try self.checkStop() },
            exhausted: { error in error ?? CancellationError() },
            operation: op
        )
    }

    private func beginBackgroundTask() {
        if backgroundTask != .invalid { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "HealthSync") { [weak self] in
            // Called on the main thread; the anchors saved so far let the next sync resume.
            MainActor.assumeIsolated {
                guard let self else { return }
                self.expired = true
                self.cancelRunning()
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
