import Foundation
import HealthKit

/// Which side wins when PreWorkout and Apple Health disagree about the same day.
enum HealthPriority: String, CaseIterable, Identifiable {
    case health
    case preworkout
    case keepBoth

    var id: String { rawValue }

    var title: String {
        switch self {
        case .health: return "Health"
        case .preworkout: return "PreWorkout"
        case .keepBoth: return String(localized: "Keep both")
        }
    }

    static var current: HealthPriority {
        HealthPriority(rawValue: UserDefaults.standard.string(forKey: AppSettings.healthPriorityKey) ?? "") ?? .keepBoth
    }

    /// Conflicts are only shown when the user keeps both values.
    static var showsConflicts: Bool { current == .keepBoth }
}

/// Daily kcal and macros (diary or Health). Nil = not logged.
struct NutritionValues: Equatable, Codable {
    var kcal: Double?
    var protein: Double?
    var fat: Double?
    var carbs: Double?

    var isEmpty: Bool { [kcal, protein, fat, carbs].allSatisfy { ($0 ?? 0) <= 0 } }

    subscript(kind: HealthNutrient) -> Double? {
        switch kind {
        case .kcal: return kcal
        case .protein: return protein
        case .fat: return fat
        case .carbs: return carbs
        }
    }

    /// Same day totals within rounding (1 kcal, 0.5 g).
    func matches(_ other: NutritionValues) -> Bool {
        func close(_ a: Double?, _ b: Double?, _ tolerance: Double) -> Bool {
            abs((a ?? 0) - (b ?? 0)) < tolerance
        }
        return close(kcal, other.kcal, 1) && close(protein, other.protein, 0.5)
            && close(fat, other.fat, 0.5) && close(carbs, other.carbs, 0.5)
    }

    /// Every value Health has equals this one; values Health lacks are not a difference.
    func agrees(with health: NutritionValues) -> Bool {
        HealthNutrient.allCases.allSatisfy { kind in
            guard let theirs = health[kind] else { return true }
            return abs((self[kind] ?? 0) - theirs) < (kind == .kcal ? 1 : 0.5)
        }
    }

    /// False when the server would refuse these day totals.
    var isWithinLimits: Bool {
        HealthNutrient.allCases.allSatisfy { kind in
            guard let value = self[kind] else { return true }
            return (kind == .kcal ? Limits.goalKcal : Limits.goalMacroGrams).contains(value)
        }
    }

    init(kcal: Double? = nil, protein: Double? = nil, fat: Double? = nil, carbs: Double? = nil) {
        self.kcal = kcal
        self.protein = protein
        self.fat = fat
        self.carbs = carbs
    }

    init?(day: HealthDay) {
        let values = NutritionValues(kcal: day.kcal, protein: day.protein, fat: day.fat, carbs: day.carbs)
        if values.isEmpty { return nil }
        self = values
    }

    /// Sum of the diary rows of one day (several rows are added up, like the web diary).
    static func diary(_ rows: [DiaryRow]) -> NutritionValues? {
        var total = NutritionValues()
        func add(_ a: Double?, _ b: Double?) -> Double? {
            guard let b else { return a }
            return (a ?? 0) + b
        }
        for row in rows {
            total.kcal = add(total.kcal, row.kcal)
            total.protein = add(total.protein, row.protein)
            total.fat = add(total.fat, row.fat)
            total.carbs = add(total.carbs, row.carbs)
        }
        return total.isEmpty ? nil : total
    }
}

/// Nutrition types synced with Health.
enum HealthNutrient: String, CaseIterable {
    case kcal
    case protein
    case fat
    case carbs

    var type: HKQuantityType {
        switch self {
        case .kcal: return HKQuantityType(.dietaryEnergyConsumed)
        case .protein: return HKQuantityType(.dietaryProtein)
        case .fat: return HKQuantityType(.dietaryFatTotal)
        case .carbs: return HKQuantityType(.dietaryCarbohydrates)
        }
    }

    var unit: HKUnit { self == .kcal ? .kilocalorie() : .gram() }
}

// MARK: API shapes (`shared/health.ts` of the web app)

struct HealthSamplePayload: Encodable {
    let uuid: String
    let type: String
    let date: String
    let start: String
    let end: String
    let value: Double
    let sourceName: String
    let sourceBundle: String
}

struct HealthStepsDayPayload: Encodable {
    let date: String
    let hours: [Int]
}

struct HealthWorkoutPayload: Encodable {
    let uuid: String
    let date: String
    let start: String
    let end: String
    let activityType: Int
    let activityName: String
    let durationSec: Double
    let kcal: Double?
    let distanceM: Double?
    let avgHr: Double?
    let maxHr: Double?
    let minHr: Double?
    let elevationM: Double?
    let stepCount: Double?
    let swimStrokes: Double?
    let indoor: Bool?
    let sourceName: String
    let sourceBundle: String
    let device: String
    let metadata: [String: String]
}

struct HealthWeightReading: Codable, Hashable {
    let value: Double
    let at: String
    let sourceName: String
}

/// Per-day Health totals (`GET /health/days`), only data from other apps.
struct HealthDay: Codable, Hashable, Identifiable {
    var id: String { date }
    let date: String
    let steps: Int?
    let kcal: Double?
    let protein: Double?
    let fat: Double?
    let carbs: Double?
    let weights: [HealthWeightReading]
    let workouts: Int
}

struct HealthStepsHour: Codable, Hashable {
    let date: String
    let hour: Int
    let steps: Int
}

/// A workout recorded by another app (Apple Watch, Strava...) and imported from Health.
struct HealthWorkout: Codable, Hashable, Identifiable {
    var id: String { uuid }
    let uuid: String
    let date: String
    let start: String
    let end: String
    let activityType: Int
    let activityName: String
    let durationSec: Double
    let kcal: Double?
    let distanceM: Double?
    let avgHr: Double?
    let maxHr: Double?
    let minHr: Double?
    let elevationM: Double?
    let stepCount: Double?
    let swimStrokes: Double?
    let indoor: Bool?
    let sourceName: String
    let device: String

    var startDate: Date? { ISOTime.date(start) }
    var endDate: Date? { ISOTime.date(end) }
    var title: String { HealthActivity.title(activityType) }
    var symbol: String { HealthActivity.symbol(activityType) }

    /// "18:02 – 18:44" in the phone's time zone.
    var timeText: String? {
        guard let startDate, let endDate else { return nil }
        return startDate.formatted(date: .omitted, time: .shortened) + " – "
            + endDate.formatted(date: .omitted, time: .shortened)
    }
}

/// A PreWorkout workout mirrored to Health (`GET /health/export-workouts`).
struct HealthExportWorkout: Decodable {
    let id: String
    let date: String
    let title: String
    let durationMin: Int?
    let createdAt: String
    let updatedAt: String
}

/// Body of `PUT /diary/entries/batch` when Health nutrition fills or replaces a day.
/// A nil value is left out, so the diary keeps its own; only `clears` are sent as null.
struct DiaryNutritionPatch: Encodable {
    var id: Int?
    var date: String
    var kcal: Double?
    var protein: Double?
    var fat: Double?
    var carbs: Double?
    var clears: Set<HealthNutrient> = []

    private enum CodingKeys: String, CodingKey { case id, date, kcal, protein, fat, carbs }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(id, forKey: .id)
        try c.encode(date, forKey: .date)
        func put(_ value: Double?, _ key: CodingKeys, _ kind: HealthNutrient) throws {
            if clears.contains(kind) {
                try c.encodeNil(forKey: key)
            } else {
                try c.encodeIfPresent(value, forKey: key)
            }
        }
        try put(kcal, .kcal, .kcal)
        try put(protein, .protein, .protein)
        try put(fat, .fat, .fat)
        try put(carbs, .carbs, .carbs)
    }
}

/// ISO 8601 timestamps of the API (with or without fractional seconds).
enum ISOTime {
    private static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    private static let plain = Date.ISO8601FormatStyle()

    static func string(_ date: Date) -> String { fractional.format(date) }

    static func date(_ text: String) -> Date? {
        (try? fractional.parse(text)) ?? (try? plain.parse(text))
    }
}

extension APIClient {
    private func healthPath(_ person: String, _ rest: String) -> String {
        personPath(person) + "/health/" + rest
    }

    private func healthCache(_ name: String, person: String) -> DiskCache.Key? {
        guard let userId = DiskCache.currentUserId() else { return nil }
        return DiskCache.Key(userId: userId, personId: person, name: name)
    }

    /// Batch counts in the response are not read; decoding still validates the shape.
    private struct BatchResult: Decodable {}

    func putHealthSamples(_ samples: [HealthSamplePayload], deleted: [String], person: String) async throws {
        struct Body: Encodable {
            let samples: [HealthSamplePayload]
            let deleted: [String]
        }
        let _: BatchResult = try await send("PUT", healthPath(person, "samples"), body: Body(samples: samples, deleted: deleted))
    }

    func putHealthSteps(_ days: [HealthStepsDayPayload], person: String) async throws {
        struct Body: Encodable { let days: [HealthStepsDayPayload] }
        let _: BatchResult = try await send("PUT", healthPath(person, "steps"), body: Body(days: days))
    }

    func putHealthWorkouts(_ workouts: [HealthWorkoutPayload], deleted: [String], person: String) async throws {
        struct Body: Encodable {
            let workouts: [HealthWorkoutPayload]
            let deleted: [String]
        }
        let _: BatchResult = try await send("PUT", healthPath(person, "workouts"), body: Body(workouts: workouts, deleted: deleted))
    }

    func healthDays(person: String, from: String, to: String) async throws -> [HealthDay] {
        try await get(healthPath(person, "days?from=\(from)&to=\(to)"), cache: healthCache("health-days", person: person))
    }

    /// What the server holds now, never an unconfirmed offline copy: reconciling against
    /// old data could delete newer values. This one is not cached at all, because the ETag
    /// does not cover the range of days.
    func freshHealthDays(person: String, from: String, to: String) async throws -> [HealthDay] {
        try await get(healthPath(person, "days?from=\(from)&to=\(to)"))
    }

    func freshDiary(person: String) async throws -> [DiaryRow] {
        let rows: [DiaryRow] = try await get(personPath(person) + "/diary", cache: healthCache("diary", person: person), fresh: true)
        return SyncConflict.dedupeDiaryRows(rows)
    }

    func freshHealthWorkouts(person: String) async throws -> [HealthWorkout] {
        try await get(healthPath(person, "workouts"), cache: healthCache("health-workouts", person: person), fresh: true)
    }

    func healthSteps(person: String, from: String, to: String) async throws -> [HealthStepsHour] {
        try await get(healthPath(person, "steps?from=\(from)&to=\(to)"), cache: healthCache("health-steps", person: person))
    }

    func healthWorkouts(person: String) async throws -> [HealthWorkout] {
        try await get(healthPath(person, "workouts"), cache: healthCache("health-workouts", person: person))
    }

    func healthExportWorkouts(person: String, from: String) async throws -> [HealthExportWorkout] {
        try await get(healthPath(person, "export-workouts?from=\(from)"))
    }

    func upsertDiaryNutrition(_ patches: [DiaryNutritionPatch], person: String) async throws {
        struct Body: Encodable { let entries: [DiaryNutritionPatch] }
        let _: [DiaryRow] = try await send("PUT", personPath(person) + "/diary/entries/batch", body: Body(entries: patches))
        if let key = healthCache("diary", person: person) {
            DiskCache.markStale(key)
        }
    }
}
