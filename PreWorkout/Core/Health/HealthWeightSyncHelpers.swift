import Foundation
import HealthKit

/// Mapping between Health samples and the plain values `HealthWeightPlan` decides on.
@MainActor
extension HealthWeightSync {
    /// Applies one anchored delta to the remembered readings of other apps. Returns the days
    /// to look at again and the deleted readings by day.
    static func apply(
        added: [HKQuantitySample], deleted: Set<String>, to entries: inout [String: HealthWeightEntry]
    ) -> (days: Set<String>, removed: [String: [Double]]) {
        var days = Set<String>()
        var removed: [String: [Double]] = [:]
        for sample in added where !HealthSync.isOwn(sample) {
            let kg = sample.quantity.doubleValue(for: Self.kg)
            guard Limits.bodyWeightKg.contains(kg) else { continue }
            let day = DayString.string(from: sample.startDate)
            entries[sample.uuid.uuidString.lowercased()] = HealthWeightEntry(
                day: day, kg: kg, at: sample.startDate.timeIntervalSince1970
            )
            days.insert(day)
        }
        for uuid in deleted {
            guard let entry = entries.removeValue(forKey: uuid) else { continue }
            days.insert(entry.day)
            removed[entry.day, default: []].append(entry.kg)
        }
        return (days, removed)
    }

    func quantitySample(kg: Double, day: String, person: String, version: Int) -> HKQuantitySample? {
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
}
