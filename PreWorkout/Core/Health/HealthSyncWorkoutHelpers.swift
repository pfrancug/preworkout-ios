import Foundation
import HealthKit

extension HealthSync {
    /// Live workouts are saved when they end, so `createdAt` is the end time; workouts
    /// logged on another day start at noon of their date.
    static func interval(_ item: HealthExportWorkout, minutes: Int) -> (start: Date, end: Date)? {
        let duration = TimeInterval(minutes * 60)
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
        if let bundle = Bundle.main.bundleIdentifier, object.sourceRevision.source.bundleIdentifier == bundle { return true }
        return false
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
}
