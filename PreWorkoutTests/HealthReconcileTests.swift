import HealthKit
import XCTest

@testable import PreWorkout

/// Health reconcile decisions (`HealthReconcile`, `HealthNutritionPlan`, `HealthWeightPlan`),
/// per-account consent, workout times and the rejected-item splitting. No HealthKit store
/// and no network.
final class HealthReconcileTests: XCTestCase {
    private let day = "2026-12-10"
    private let from = "2026-12-01"

    private func row(
        _ id: Int, _ date: String? = nil, app: Double? = nil, health: Double? = nil,
        kcal: Double? = nil, protein: Double? = nil, conflict: Bool = false
    ) -> DiaryRow {
        DiaryRow(
            id: id, date: date ?? day, weight: app ?? health, source: app == nil && health != nil ? .health : .app,
            healthWeight: health, kcal: kcal, protein: protein,
            syncConflictAt: conflict ? "2026-12-11T00:00:00Z" : nil
        )
    }

    private func nutrition(
        rows: [DiaryRow] = [], health: NutritionValues? = nil, imported: NutritionValues? = nil,
        cleared: Set<String> = [], priority: HealthPriority = .keepBoth, deletionsSeen: Bool = false
    ) -> HealthNutritionPlan.Output {
        HealthNutritionPlan.make(.init(
            from: from,
            rowsByDay: rows.isEmpty ? [:] : [day: rows],
            healthByDay: health.map { [day: $0] } ?? [:],
            imported: imported.map { [day: $0] } ?? [:],
            cleared: cleared,
            priority: priority,
            deletionsSeen: deletionsSeen
        ))
    }

    private func json<T: Encodable>(_ value: T) throws -> [String: Any] {
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
        return try XCTUnwrap(object as? [String: Any])
    }

    // MARK: Nutrition

    func testEmptyDayIsFilledOnlyWithTheValuesHealthHas() throws {
        let plan = nutrition(rows: [row(4, app: 80)], health: NutritionValues(kcal: 2000))
        let body = try json(XCTUnwrap(plan.patches.first))
        XCTAssertEqual(body["id"] as? Int, 4)
        XCTAssertEqual(body["kcal"] as? Double, 2000)
        XCTAssertNil(body["protein"], "a macro Health lacks must not be sent as null")
        XCTAssertNil(body["fat"])
        XCTAssertEqual(plan.imported[day], NutritionValues(kcal: 2000))
    }

    func testHealthPriorityKeepsMacrosHealthLacks() throws {
        let rows = [row(4, kcal: 1500, protein: 120)]
        let plan = nutrition(rows: rows, health: NutritionValues(kcal: 2000), priority: .health)
        let body = try json(XCTUnwrap(plan.patches.first))
        XCTAssertEqual(body["kcal"] as? Double, 2000)
        XCTAssertNil(body["protein"])

        // Afterwards only the missing macro differs: nothing more to send.
        let next = nutrition(
            rows: [row(4, kcal: 2000, protein: 120)], health: NutritionValues(kcal: 2000), priority: .health
        )
        XCTAssertTrue(next.patches.isEmpty)
    }

    func testKeepBothDoesNotTouchDifferentValues() {
        let plan = nutrition(rows: [row(4, kcal: 1500)], health: NutritionValues(kcal: 2000))
        XCTAssertTrue(plan.patches.isEmpty)
        XCTAssertTrue(plan.mirror.isEmpty)
    }

    func testPatchGoesToTheRowThatHoldsTheNutrition() {
        let rows = [row(4, kcal: 1500), row(9, app: 80)]
        let plan = nutrition(rows: rows, health: NutritionValues(kcal: 2000), priority: .health)
        XCTAssertEqual(plan.patches.map(\.id), [4])
    }

    func testDeletedDayIsNotFilledAgain() {
        let health = NutritionValues(kcal: 2000)
        XCTAssertTrue(nutrition(health: health, cleared: [day]).patches.isEmpty)
        // Deleted elsewhere (web): the ledger says the day was filled before.
        let plan = nutrition(rows: [row(4)], health: health, imported: health)
        XCTAssertTrue(plan.patches.isEmpty)
        XCTAssertEqual(plan.cleared, [day])
        XCTAssertNil(plan.imported[day])
    }

    func testValuesDeletedInHealthAreClearedOnlyWithEvidence() throws {
        let values = NutritionValues(kcal: 2000, protein: 100)
        let rows = [row(4, kcal: 2000, protein: 100)]

        let unsure = nutrition(rows: rows, imported: values)
        XCTAssertTrue(unsure.patches.isEmpty)
        XCTAssertEqual(unsure.frozen, [day])

        let sure = nutrition(rows: rows, imported: values, deletionsSeen: true)
        let body = try json(XCTUnwrap(sure.patches.first))
        XCTAssertTrue(body["kcal"] is NSNull)
        XCTAssertTrue(body["protein"] is NSNull)
        XCTAssertNil(body["carbs"])

        let edited = nutrition(rows: [row(4, kcal: 1800)], imported: values, deletionsSeen: true)
        XCTAssertTrue(edited.patches.isEmpty)
        XCTAssertEqual(edited.mirror[day], NutritionValues(kcal: 1800))
    }

    func testMassDeletionInHealthKeepsTheDiary() {
        var rows: [String: [DiaryRow]] = [:]
        var imported: [String: NutritionValues] = [:]
        for index in 1...8 {
            let key = "2026-12-0\(index)"
            rows[key] = [row(index, key, kcal: 2000)]
            imported[key] = NutritionValues(kcal: 2000)
        }
        let plan = HealthNutritionPlan.make(.init(
            from: from, rowsByDay: rows, healthByDay: [:], imported: imported,
            cleared: [], priority: .health, deletionsSeen: true
        ))
        XCTAssertTrue(plan.patches.isEmpty)
        XCTAssertEqual(plan.frozen.count, 8)
        XCTAssertEqual(plan.imported.count, 8)
    }

    func testConflictDaysAndOutOfRangeTotalsAreLeftAlone() {
        let twins = [row(4, kcal: 1500, conflict: true), row(5, kcal: 1600, conflict: true)]
        let plan = nutrition(rows: twins, health: NutritionValues(kcal: 2000), priority: .health)
        XCTAssertTrue(plan.patches.isEmpty)
        XCTAssertEqual(plan.frozen, [day])
        XCTAssertTrue(nutrition(health: NutritionValues(kcal: 25_000)).patches.isEmpty)
    }

    // MARK: Exports

    func testStaleWorkoutsNeedLedgerAndSafeDate() {
        let since = Date(timeIntervalSince1970: 1_700_000_000)
        let inside = since.addingTimeInterval(30 * 86_400)
        let stale = HealthReconcile.staleWorkouts(
            exported: [
                "gone": inside, "kept": inside, "otherAccount": inside,
                "old": since.addingTimeInterval(-3600), "edge": since.addingTimeInterval(3600),
            ],
            keep: ["kept"], ledger: ["gone", "kept", "old", "edge"], since: since
        )
        XCTAssertEqual(stale, ["gone"])
    }

    func testStaleNutritionIsScopedToPersonWindowAndDecidedDays() {
        func stale(_ id: String, wanted: Set<String> = [], frozen: Set<String> = []) -> Bool {
            HealthReconcile.isStaleNutrition(
                identifier: id, personPrefix: "p.nutrition.me.", wanted: wanted, frozen: frozen, from: from
            )
        }
        let id = "p.nutrition.me.\(day).kcal"
        XCTAssertTrue(stale(id))
        XCTAssertFalse(stale(id, wanted: [id]))
        XCTAssertFalse(stale(id, frozen: [day]))
        XCTAssertFalse(stale("p.nutrition.other.\(day).kcal"))
        XCTAssertFalse(stale("p.nutrition.me.2026-11-30.kcal"))
    }

    @MainActor
    func testWorkoutIntervalUsesTheTimeItWasSavedOffline() throws {
        let start = try XCTUnwrap(DayString.date(from: day))
        let savedAt = start.addingTimeInterval(10 * 3600)
        func item(created: Date) -> HealthExportWorkout {
            HealthExportWorkout(
                id: "w", date: day, title: "", durationMin: 60,
                createdAt: ISOTime.string(created), updatedAt: ISOTime.string(created)
            )
        }
        let late = item(created: savedAt.addingTimeInterval(5 * 3600))
        XCTAssertEqual(HealthSync.interval(late, minutes: 60, savedAt: savedAt)?.end, savedAt)
        XCTAssertEqual(
            HealthSync.interval(late, minutes: 60)?.end.timeIntervalSince(savedAt) ?? 0, 5 * 3600, accuracy: 1
        )
        // A queued edit is newer than the server's record and says nothing about the workout.
        let early = item(created: savedAt.addingTimeInterval(-3600))
        XCTAssertEqual(
            HealthSync.interval(early, minutes: 60, savedAt: savedAt)?.end.timeIntervalSince(savedAt) ?? 0,
            -3600, accuracy: 1
        )
    }

    // MARK: Weight

    func testWeightImport() {
        let rows = [
            row(1, "2026-12-01", app: 80), row(2, "2026-12-02", app: 80), row(3, "2026-12-03", health: 81),
        ]
        let health = ["2026-12-01": 80.0, "2026-12-02": 82, "2026-12-03": 81, "2026-12-04": 83, "2026-12-05": 900]
        let patches = HealthWeightPlan.importPatches(health: health, rows: rows, priority: .keepBoth)
        XCTAssertEqual(patches.map(\.date), ["2026-12-01", "2026-12-02", "2026-12-04"])
        XCTAssertFalse(patches[1].includeWeight, "the app value is protected")
        XCTAssertEqual(patches[1].healthWeight, 82)

        let replaced = HealthWeightPlan.importPatches(health: ["2026-12-02": 82], rows: rows, priority: .health)
        XCTAssertEqual(replaced.first?.source, .app)
        XCTAssertTrue(replaced.first?.includeWeight ?? false)
        XCTAssertNil(replaced.first?.weight)
    }

    func testPriorityChangeAppliesToStoredWeights() {
        let rows = [row(1, app: 80, health: 82), row(2, "2026-12-11", app: 80, health: 80)]
        XCTAssertTrue(HealthWeightPlan.priorityPatches(rows: rows, priority: .keepBoth, excluding: []).isEmpty)
        let patches = HealthWeightPlan.priorityPatches(rows: rows, priority: .health, excluding: [])
        XCTAssertEqual(patches.map(\.id), [1])
        XCTAssertEqual(patches.first?.healthWeight, 82)
    }

    func testWeightRemovalNeedsTheDeletedValue() {
        func patches(_ row: DiaryRow, remaining: [String: Double] = [:]) -> [DiaryWeightPatch] {
            HealthWeightPlan.removalPatches(removed: [day: [82]], remaining: remaining, rows: [row])
        }
        XCTAssertEqual(patches(row(1, health: 82)).count, 1)
        XCTAssertTrue(patches(row(1, health: 82), remaining: [day: 81]).isEmpty)
        XCTAssertTrue(patches(row(1, health: 79)).isEmpty)
        let both = patches(row(1, app: 80, health: 82))
        XCTAssertEqual(both.count, 1)
        XCTAssertFalse(both[0].includeWeight, "the app weight stays")
    }

    func testStaleOwnWeights() {
        let known = ["w.me.2026-12-01", "w.me.2026-12-02", "w.me.2026-12-03", "w.other.2026-12-01"]
        let rows = [row(1, "2026-12-01", app: 80), row(3, "2026-12-03", app: 80, conflict: true)]
        XCTAssertEqual(
            HealthWeightPlan.staleOwn(known: known, personPrefix: "w.me.", rows: rows), ["w.me.2026-12-02"]
        )
        XCTAssertTrue(HealthWeightPlan.staleOwn(known: known, personPrefix: "w.me.", rows: []).isEmpty)
    }

    func testLatestReadingOfTheDayWins() {
        let entries = [
            "a": HealthWeightEntry(day: day, kg: 81, at: 200),
            "b": HealthWeightEntry(day: day, kg: 80, at: 100),
            "c": HealthWeightEntry(day: "2026-12-11", kg: 79, at: 300),
        ]
        XCTAssertEqual(HealthWeightPlan.latestByDay(entries, days: [day]), [day: 81])
    }

    func testMovingAWeighInKeepsTheRowOfTheOldDay() {
        let opened = row(1, app: 80, kcal: 2000)
        let other = row(7, "2026-12-11", kcal: 1800)
        XCTAssertEqual(
            WeightLogic.savePlan(rows: [opened, other], day: day, opened: opened),
            .init(targetId: 1, clearsOpenedRow: false)
        )
        XCTAssertEqual(
            WeightLogic.savePlan(rows: [opened, other], day: "2026-12-11", opened: opened),
            .init(targetId: 7, clearsOpenedRow: true)
        )
        XCTAssertEqual(
            WeightLogic.savePlan(rows: [opened, other], day: "2026-12-12", opened: nil),
            .init(targetId: nil, clearsOpenedRow: false)
        )
    }

    // MARK: Consent

    func testConsentBelongsToOneAccount() throws {
        let name = "HealthReconcileTests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        defer { defaults.removePersistentDomain(forName: name) }

        defaults.set(true, forKey: HealthConsent.legacyKey)
        HealthConsent.migrateLegacy(signedInUser: "a", weightAuthorized: false, defaults: defaults)
        XCTAssertTrue(HealthConsent.isGranted(userId: "a", defaults: defaults))
        XCTAssertFalse(HealthConsent.isGranted(userId: "b", defaults: defaults))
        XCTAssertFalse(HealthConsent.isGranted(userId: nil, defaults: defaults))

        // The migration runs once: a later account does not inherit the permission.
        HealthConsent.migrateLegacy(signedInUser: "b", weightAuthorized: true, defaults: defaults)
        XCTAssertFalse(HealthConsent.isGranted(userId: "b", defaults: defaults))
    }

    // MARK: Rejected items

    @MainActor
    func testOneBadItemDoesNotBlockTheBatch() async throws {
        var accepted: [Int] = []
        let rejected = try await HealthSyncEngine.sendIsolatingRejects(Array(1...10)) { batch in
            if batch.contains(7) { throw APIError.http(status: 400, message: "bad") }
            accepted += batch
        }
        XCTAssertEqual(rejected, [7])
        XCTAssertEqual(accepted.sorted(), [1, 2, 3, 4, 5, 6, 8, 9, 10])
    }

    @MainActor
    func testRefusedRequestIsNotTreatedAsBadItems() async {
        var requests = 0
        do {
            try await HealthSyncEngine.sendIsolatingRejects([1, 2, 3]) { _ in
                requests += 1
                throw APIError.http(status: 400, message: "bad")
            }
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue(HealthRetry.isRejection(error))
        }
        XCTAssertEqual(requests, 5)

        requests = 0
        do {
            try await HealthSyncEngine.sendIsolatingRejects([1, 2, 3]) { _ in
                requests += 1
                throw URLError(.timedOut)
            }
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .timedOut)
        }
        XCTAssertEqual(requests, 1)
    }
}
