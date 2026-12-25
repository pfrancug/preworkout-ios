import Foundation

/// Small per-account records of the Health sync (keys follow `HealthImportLedger`).
private func healthStoreKey(_ name: String, person: String) -> String {
    "preworkout.health.\(name).\(DiskCache.currentUserId() ?? "-").\(person)"
}

/// Days whose nutrition the user deleted in PreWorkout: Health does not fill them again
/// until the user enters values.
enum HealthClearedDays {
    static func load(person: String) -> Set<String> {
        HealthDefaultsJSON.load(Set<String>.self, key: healthStoreKey("clearedNutrition", person: person)) ?? []
    }

    static func save(_ days: Set<String>, person: String) {
        HealthDefaultsJSON.save(days, key: healthStoreKey("clearedNutrition", person: person))
    }

    static func set(_ cleared: Bool, day: String, person: String) {
        var days = load(person: person)
        if cleared { days.insert(day) } else { days.remove(day) }
        save(days, person: person)
    }
}

/// Health reported deleted nutrition entries that the diary was not checked against yet.
enum HealthNutritionDeletions {
    static func seen(person: String) -> Bool {
        UserDefaults.standard.bool(forKey: healthStoreKey("nutritionDeletions", person: person))
    }

    static func set(_ seen: Bool, person: String) {
        UserDefaults.standard.set(seen, forKey: healthStoreKey("nutritionDeletions", person: person))
    }
}

/// Workouts the server listed for this account. Only these may be deleted from Health:
/// an exported workout does not say which account it came from.
enum HealthExportLedger {
    static func load(person: String) -> Set<String> {
        HealthDefaultsJSON.load(Set<String>.self, key: healthStoreKey("exportedWorkouts", person: person)) ?? []
    }

    static func save(_ ids: Set<String>, person: String) {
        HealthDefaultsJSON.save(ids, key: healthStoreKey("exportedWorkouts", person: person))
    }
}

/// Weight readings from other apps, by Health UUID (see `HealthWeightEntry`).
enum HealthWeightEntryStore {
    static let keepDays = 400

    /// nil: never saved on this phone.
    static func load(person: String) -> [String: HealthWeightEntry]? {
        HealthDefaultsJSON.load([String: HealthWeightEntry].self, key: healthStoreKey("weightEntries", person: person))
    }

    static func save(_ entries: [String: HealthWeightEntry], person: String, now: Date = Date()) {
        let oldest = DayString.string(from: now.addingTimeInterval(-Double(keepDays) * 86_400))
        HealthDefaultsJSON.save(
            entries.filter { $0.value.day >= oldest },
            key: healthStoreKey("weightEntries", person: person)
        )
    }
}

/// Real end time of workouts saved offline. The server only knows when the workout
/// reached it, which can be hours later.
enum HealthWorkoutTimes {
    private static let maxAge: TimeInterval = 400 * 86_400

    static func load(person: String) -> [String: Double] {
        HealthDefaultsJSON.load([String: Double].self, key: healthStoreKey("workoutEnds", person: person)) ?? [:]
    }

    /// Workouts created offline that wait in the outbox, by workout id.
    static func pendingEnds(_ items: [OutboxItem], person: String) -> [String: Double] {
        var ends: [String: Double] = [:]
        for item in items where item.kind == .workout && item.method == "POST" && item.personId == person {
            guard let id = OutboxRules.createdId(in: item.body) else { continue }
            ends[id] = item.createdAt.timeIntervalSince1970
        }
        return ends
    }

    static func capture(_ items: [OutboxItem], person: String, now: Date = Date()) {
        let pending = pendingEnds(items, person: person)
        guard !pending.isEmpty else { return }
        let stored = load(person: person)
        let oldest = now.addingTimeInterval(-maxAge).timeIntervalSince1970
        let next = stored.merging(pending) { min($0, $1) }.filter { $0.value >= oldest }
        if next != stored {
            HealthDefaultsJSON.save(next, key: healthStoreKey("workoutEnds", person: person))
        }
    }
}
