import Foundation

/// Days whose diary nutrition was filled from Health (they keep following Health).
enum HealthImportLedger {
    private static func key(_ person: String) -> String {
        "preworkout.health.importedNutrition.\(DiskCache.currentUserId() ?? "-").\(person)"
    }

    static func load(person: String) -> [String: NutritionValues] {
        HealthDefaultsJSON.load([String: NutritionValues].self, key: key(person)) ?? [:]
    }

    static func save(_ value: [String: NutritionValues], person: String) {
        HealthDefaultsJSON.save(value, key: key(person))
    }
}
