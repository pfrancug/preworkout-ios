import Foundation
import HealthKit

/// Diary patch/sample construction moved verbatim from `HealthWeightSync` (N13 slice);
/// the engine's retry/drain/anchor logic stays in the parent file untouched.
@MainActor
extension HealthWeightSync {
    func importForeign(_ samples: [HKQuantitySample], into rows: inout [DiaryRow]) -> [DiaryWeightPatch] {
        var byDay: [String: Double] = [:]
        for sample in samples {
            if let identifier = sample.metadata?[HKMetadataKeySyncIdentifier] as? String,
               identifier.hasPrefix(Self.prefix) {
                continue
            }
            let day = DayString.string(from: sample.startDate)
            byDay[day] = sample.quantity.doubleValue(for: Self.kg)
        }

        var patches: [DiaryWeightPatch] = []
        for (day, kg) in byDay where Limits.bodyWeightKg.contains(kg) {
            if let existing = rows.filter({ String($0.date.prefix(10)) == day && $0.hasAnyWeight })
                .max(by: { $0.id < $1.id }) {
                let differsFromApp =
                    existing.hasAppWeight && abs((existing.appWeight ?? 0) - kg) >= 0.05
                // "Health" data source priority: the Health reading replaces the app value.
                let replaceApp = differsFromApp && HealthPriority.current == .health
                if !replaceApp, let imported = existing.importedWeight, abs(imported - kg) < 0.05 {
                    continue
                }
                if replaceApp {
                    var next = existing
                    next.healthWeight = kg
                    next.source = .health
                    next.weight = kg
                    if let index = rows.firstIndex(where: { $0.id == existing.id && $0.date == existing.date }) {
                        rows[index] = next
                    }
                    replacedDays.insert(day)
                    // Clearing the app value makes the server fall back to healthWeight (source = health).
                    patches.append(
                        DiaryWeightPatch(
                            id: existing.id > 0 ? existing.id : nil,
                            date: day,
                            weight: nil,
                            source: .app,
                            healthWeight: kg,
                            includeWeight: true,
                            includeHealthWeight: true
                        )
                    )
                    continue
                }
                let protectApp = differsFromApp
                var next = existing
                next.healthWeight = kg
                if !protectApp {
                    next.source = .health
                    if !existing.hasAppWeight {
                        next.weight = kg
                    }
                }
                if let index = rows.firstIndex(where: { $0.id == existing.id && $0.date == existing.date }) {
                    rows[index] = next
                }
                patches.append(
                    DiaryWeightPatch(
                        id: existing.id > 0 ? existing.id : nil,
                        date: day,
                        weight: protectApp ? nil : kg,
                        source: .health,
                        healthWeight: kg,
                        includeWeight: !protectApp,
                        includeHealthWeight: true
                    )
                )
            } else {
                let next = DiaryRow(id: 0, date: day, weight: kg, source: .health, healthWeight: kg)
                rows.append(next)
                patches.append(
                    DiaryWeightPatch(
                        id: nil,
                        date: day,
                        weight: kg,
                        source: .health,
                        healthWeight: kg,
                        includeWeight: true,
                        includeHealthWeight: true
                    )
                )
            }
        }
        return patches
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
