import Foundation

/// Reconcile decisions without HealthKit or network, so they can be tested.
/// Rule for everything here: when it is not certain that something was deleted
/// on the other side, keep it.
enum HealthReconcile {
    /// More removed days than this in one sync (for example "Delete all data" of an app
    /// in Health) are not applied to the diary.
    static let maxRemovedDays = 7

    /// Exports are listed by diary day but dated by time; objects this close to the start
    /// of the window are left alone (time zones, workouts over midnight).
    static let windowMargin: TimeInterval = 2 * 86_400

    /// Exported workouts that may be deleted from Health: this account created them, the
    /// server no longer lists them, and they lie safely inside the listed window.
    static func staleWorkouts(
        exported: [String: Date], keep: Set<String>, ledger: Set<String>, since: Date
    ) -> Set<String> {
        let earliest = since.addingTimeInterval(windowMargin)
        return Set(exported.compactMap { id, start in
            !keep.contains(id) && ledger.contains(id) && start >= earliest ? id : nil
        })
    }

    /// Day of an own nutrition sample (`<prefix><person>.<day>.<nutrient>`), nil when the
    /// sample belongs to another person.
    static func nutritionDay(identifier: String, personPrefix: String) -> String? {
        guard identifier.hasPrefix(personPrefix) else { return nil }
        return identifier.dropFirst(personPrefix.count).split(separator: ".").first.map(String.init)
    }

    /// Own nutrition samples to delete: this person's, inside the window, on a day that was
    /// decided on (`frozen` days are left as they are).
    static func isStaleNutrition(
        identifier: String, personPrefix: String, wanted: Set<String>, frozen: Set<String>, from: String
    ) -> Bool {
        guard let day = nutritionDay(identifier: identifier, personPrefix: personPrefix) else { return false }
        return day >= from && !frozen.contains(day) && !wanted.contains(identifier)
    }
}

// MARK: - Nutrition

/// What one nutrition sync changes, per day.
enum HealthNutritionPlan {
    struct Input {
        /// First day of the window (YYYY-MM-DD).
        var from: String
        var rowsByDay: [String: [DiaryRow]]
        var healthByDay: [String: NutritionValues]
        /// Days filled from Health and the values used.
        var imported: [String: NutritionValues]
        /// Days whose values the user deleted; Health must not fill them again.
        var cleared: Set<String>
        var priority: HealthPriority
        /// Health reported deleted nutrition entries since the last finished sync.
        var deletionsSeen: Bool
    }

    struct Output {
        var patches: [DiaryNutritionPatch] = []
        /// Diary days to write to Health.
        var mirror: [String: NutritionValues] = [:]
        var imported: [String: NutritionValues] = [:]
        var cleared: Set<String> = []
        /// Undecided days: PreWorkout samples in Health are neither written nor deleted.
        var frozen: Set<String> = []
    }

    static func make(_ input: Input) -> Output {
        var out = Output()
        out.imported = input.imported.filter { $0.key >= input.from }
        out.cleared = input.cleared.filter { $0 >= input.from }
        var removals: [DiaryNutritionPatch] = []

        for day in Set(input.rowsByDay.keys).union(input.healthByDay.keys).sorted() where day >= input.from {
            let rows = input.rowsByDay[day] ?? []
            // Two versions of one day wait for the user's choice.
            if rows.contains(where: \.hasSyncConflict) {
                out.frozen.insert(day)
                continue
            }
            let nutritionRows = rows.filter(\.hasNutrition)
            let single = nutritionRows.count <= 1
            let candidates = nutritionRows.isEmpty ? rows : nutritionRows
            let targetId = candidates.map(\.id).filter { $0 > 0 }.max()
            let last = out.imported[day]

            switch (NutritionValues.diary(rows), input.healthByDay[day]) {
            case (nil, nil):
                break

            case (nil, let health?):
                if out.cleared.contains(day) { break }
                if last != nil {
                    // It was filled before, so the values were deleted since (also on the web).
                    out.cleared.insert(day)
                    out.imported[day] = nil
                } else if health.isWithinLimits {
                    out.patches.append(patch(id: targetId, day: day, health))
                    out.imported[day] = health
                }

            case (let app?, nil):
                out.cleared.remove(day)
                guard let last else {
                    out.mirror[day] = app
                    break
                }
                if input.deletionsSeen, single, last.matches(app) {
                    // Deleted in Health and untouched in the diary.
                    var removal = DiaryNutritionPatch(id: targetId, date: day)
                    removal.clears = Set(HealthNutrient.allCases.filter { app[$0] != nil })
                    removals.append(removal)
                } else if input.deletionsSeen, !last.matches(app) {
                    out.imported[day] = nil
                    out.mirror[day] = app
                } else {
                    out.frozen.insert(day)
                }

            case (let app?, let health?):
                out.cleared.remove(day)
                if app.matches(health) {
                    out.imported[day] = health
                    break
                }
                guard single, health.isWithinLimits else { break }
                // A day filled from Health earlier keeps following Health.
                if let last, last.matches(app) {
                    var next = patch(id: targetId, day: day, health)
                    if input.deletionsSeen {
                        next.clears = Set(HealthNutrient.allCases.filter {
                            health[$0] == nil && (last[$0] ?? 0) > 0
                        })
                    }
                    if !app.agrees(with: health) || !next.clears.isEmpty { out.patches.append(next) }
                    out.imported[day] = health
                } else if input.priority == .health, !app.agrees(with: health) {
                    out.patches.append(patch(id: targetId, day: day, health))
                    out.imported[day] = health
                }
            }
        }

        if removals.count <= HealthReconcile.maxRemovedDays {
            out.patches += removals
            for removal in removals { out.imported[removal.date] = nil }
        } else {
            out.frozen.formUnion(removals.map(\.date))
        }
        return out
    }

    /// Only the values Health has; the others stay as they are in the diary.
    private static func patch(id: Int?, day: String, _ health: NutritionValues) -> DiaryNutritionPatch {
        DiaryNutritionPatch(
            id: id, date: day,
            kcal: health.kcal, protein: health.protein, fat: health.fat, carbs: health.carbs
        )
    }
}

// MARK: - Weight

/// One weight reading from another app, remembered by its Health UUID: Health reports
/// a deletion with the UUID only.
struct HealthWeightEntry: Codable, Equatable {
    var day: String
    var kg: Double
    /// Seconds since 1970; the latest reading of a day is the day's weight.
    var at: Double
}

enum HealthWeightPlan {
    static let tolerance = 0.05

    static func latestByDay(_ entries: [String: HealthWeightEntry], days: Set<String>) -> [String: Double] {
        var latest: [String: HealthWeightEntry] = [:]
        for entry in entries.values where days.contains(entry.day) {
            if let current = latest[entry.day], current.at >= entry.at { continue }
            latest[entry.day] = entry
        }
        return latest.mapValues(\.kg)
    }

    /// The diary row an import of `day` belongs to.
    private static func weightRow(_ rows: [DiaryRow], day: String) -> DiaryRow? {
        rows.filter { String($0.date.prefix(10)) == day && $0.hasAnyWeight }.max { $0.id < $1.id }
    }

    private static func differs(_ a: Double?, _ b: Double) -> Bool {
        guard let a else { return true }
        return abs(a - b) >= tolerance
    }

    /// Clearing the app value makes the server fall back to `healthWeight` (source = health).
    private static func replaceApp(id: Int, day: String, kg: Double) -> DiaryWeightPatch {
        DiaryWeightPatch(
            id: id > 0 ? id : nil, date: day, weight: nil, source: .app, healthWeight: kg,
            includeWeight: true, includeHealthWeight: true
        )
    }

    /// Diary changes for the days in `health` (weight by day).
    static func importPatches(
        health: [String: Double], rows: [DiaryRow], priority: HealthPriority
    ) -> [DiaryWeightPatch] {
        health.sorted { $0.key < $1.key }.compactMap { day, kg in
            guard Limits.bodyWeightKg.contains(kg) else { return nil }
            guard let existing = weightRow(rows, day: day) else {
                return DiaryWeightPatch(
                    id: nil, date: day, weight: kg, source: .health, healthWeight: kg,
                    includeWeight: true, includeHealthWeight: true
                )
            }
            let differsFromApp = existing.hasAppWeight && differs(existing.appWeight, kg)
            if differsFromApp, priority == .health, !existing.hasSyncConflict {
                return replaceApp(id: existing.id, day: day, kg: kg)
            }
            guard differs(existing.importedWeight, kg) else { return nil }
            return DiaryWeightPatch(
                id: existing.id > 0 ? existing.id : nil, date: day,
                weight: differsFromApp ? nil : kg, source: .health, healthWeight: kg,
                includeWeight: !differsFromApp, includeHealthWeight: true
            )
        }
    }

    /// Days stored with two different weights before "Health" became the priority.
    static func priorityPatches(
        rows: [DiaryRow], priority: HealthPriority, excluding days: Set<String>
    ) -> [DiaryWeightPatch] {
        guard priority == .health else { return [] }
        return rows.compactMap { row in
            let day = String(row.date.prefix(10))
            guard row.id > 0, !days.contains(day), !row.hasSyncConflict, row.hasAppWeight,
                  let imported = row.importedWeight, differs(row.appWeight, imported) else { return nil }
            return replaceApp(id: row.id, day: day, kg: imported)
        }
    }

    /// Clears the imported weight of days whose readings were deleted in Health, only when
    /// the diary still holds a deleted value. `removed`: deleted readings by day.
    static func removalPatches(
        removed: [String: [Double]], remaining: [String: Double], rows: [DiaryRow]
    ) -> [DiaryWeightPatch] {
        let patches: [DiaryWeightPatch] = removed.sorted { $0.key < $1.key }.compactMap { day, values in
            guard remaining[day] == nil, let row = weightRow(rows, day: day), row.id > 0,
                  !row.hasSyncConflict, let imported = row.importedWeight,
                  values.contains(where: { !differs(imported, $0) }) else { return nil }
            if row.hasAppWeight {
                return DiaryWeightPatch(
                    id: row.id, date: day, healthWeight: nil,
                    includeWeight: false, includeHealthWeight: true
                )
            }
            return DiaryWeightPatch(
                id: row.id, date: day, weight: nil, source: .app, healthWeight: nil,
                includeWeight: true, includeHealthWeight: true
            )
        }
        return patches.count <= HealthReconcile.maxRemovedDays ? patches : []
    }

    /// App weights to mirror to Health, one per day; days with a sync conflict wait.
    static func exports(rows: [DiaryRow]) -> (weights: [String: Double], undecided: Set<String>) {
        var weights: [String: Double] = [:]
        var undecided = Set<String>()
        for row in rows.sorted(by: { $0.id < $1.id }) {
            let day = String(row.date.prefix(10))
            if row.hasSyncConflict { undecided.insert(day) }
            if let kg = row.appWeight.within(Limits.bodyWeightKg) { weights[day] = kg }
        }
        for day in undecided { weights[day] = nil }
        return (weights, undecided)
    }

    /// Own samples of this person whose day no longer has an app weight. An empty diary
    /// proves nothing and deletes nothing.
    static func staleOwn(known: [String], personPrefix: String, rows: [DiaryRow]) -> [String] {
        guard !rows.isEmpty else { return [] }
        let plan = exports(rows: rows)
        return known.filter { identifier in
            guard identifier.hasPrefix(personPrefix) else { return false }
            let day = String(identifier.dropFirst(personPrefix.count))
            return plan.weights[day] == nil && !plan.undecided.contains(day)
        }.sorted()
    }
}
