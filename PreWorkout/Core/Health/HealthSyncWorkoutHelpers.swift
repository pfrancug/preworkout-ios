import Foundation
import HealthKit

extension HealthSync {
    /// Live workouts are saved when they end, so `createdAt` is the end time; workouts
    /// logged on another day start at noon of their date. `savedAt` is the time an offline
    /// workout was really saved, before the server got it.
    static func interval(
        _ item: HealthExportWorkout, minutes: Int, savedAt: Date? = nil
    ) -> (start: Date, end: Date)? {
        let duration = TimeInterval(minutes * 60)
        if let savedAt, DayString.string(from: savedAt) == item.date,
           savedAt < ISOTime.date(item.createdAt) ?? .distantFuture {
            return (savedAt.addingTimeInterval(-duration), savedAt)
        }
        if let created = ISOTime.date(item.createdAt), DayString.string(from: created) == item.date {
            return (created.addingTimeInterval(-duration), created)
        }
        guard let day = DayString.date(from: item.date) else { return nil }
        let start = day.addingTimeInterval(12 * 3600)
        return (start, start.addingTimeInterval(duration))
    }

    /// Written by PreWorkout itself (never imported back).
    static func isOwn(_ object: HKObject) -> Bool {
        if let id = object.metadata?[HKMetadataKeySyncIdentifier] as? String, id.hasPrefix(ownPrefix) { return true }
        if let bundle = Bundle.main.bundleIdentifier {
            let source = object.sourceRevision.source.bundleIdentifier
            if source == bundle || source == bundle + ".watch" { return true }
        }
        return false
    }

    /// At most `count` UTF-16 units, the way the server counts text length.
    static func capped(_ text: String, _ count: Int) -> String {
        guard text.utf16.count > count else { return text }
        var result = String(text.prefix(count))
        while result.utf16.count > count { result.removeLast() }
        return result
    }

    static func payload(_ workout: HKWorkout) -> HealthWorkoutPayload {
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
            let name = capped(key, 80)
            switch value {
            case let text as String: extra[name] = capped(text, 200)
            case let quantity as HKQuantity: extra[name] = capped(quantity.description, 200)
            case let number as NSNumber: extra[name] = number.stringValue
            default: break
            }
        }
        let source = workout.sourceRevision.source
        let device = [workout.device?.name, workout.device?.model]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .first ?? ""
        // A value above the server's limit is left out instead of failing the whole batch.
        func clean(_ value: Double?, _ limit: Double) -> Double? {
            guard let value, value.isFinite, value >= 0, value <= limit else { return nil }
            return value
        }
        return HealthWorkoutPayload(
            uuid: workout.uuid.uuidString.lowercased(),
            date: DayString.string(from: workout.startDate),
            start: ISOTime.string(workout.startDate),
            end: ISOTime.string(workout.endDate),
            activityType: Int(workout.workoutActivityType.rawValue),
            activityName: HealthActivity.slug(workout.workoutActivityType),
            durationSec: min(14 * 86_400, max(0, workout.duration)),
            kcal: clean(sum(.activeEnergyBurned, .kilocalorie()), 100_000),
            distanceM: clean(distance, 5_000_000),
            avgHr: clean(heart?.averageQuantity()?.doubleValue(for: bpm), 300),
            maxHr: clean(heart?.maximumQuantity()?.doubleValue(for: bpm), 300),
            minHr: clean(heart?.minimumQuantity()?.doubleValue(for: bpm), 300),
            elevationM: clean((metadata[HKMetadataKeyElevationAscended] as? HKQuantity)?.doubleValue(for: .meter()), 100_000),
            stepCount: clean(sum(.stepCount, .count()), 1_000_000),
            swimStrokes: clean(sum(.swimmingStrokeCount, .count()), 1_000_000),
            indoor: (metadata[HKMetadataKeyIndoorWorkout] as? NSNumber)?.boolValue,
            sourceName: capped(source.name, 120),
            sourceBundle: capped(source.bundleIdentifier, 200),
            device: capped(device, 120),
            metadata: extra
        )
    }
}
