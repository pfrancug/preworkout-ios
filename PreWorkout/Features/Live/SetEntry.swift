import SwiftUI

/// One number of a set, entered with − / + (same steps and seeds as the web dial).
enum SetField: String, CaseIterable, Identifiable {
    case reps, hold, duration, weight, distance, rpe, rir

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .reps: return "Reps"
        case .hold: return "Hold"
        case .duration: return "common.time"
        case .weight: return "Load (+kg)"
        case .distance: return "Distance (m)"
        case .rpe: return "RPE"
        case .rir: return "RIR"
        }
    }

    var step: Double {
        switch self {
        case .reps, .hold, .rir: return 1
        case .duration: return 5
        case .weight: return 1.25
        case .distance: return 10
        case .rpe: return 0.5
        }
    }

    var range: ClosedRange<Double> {
        switch self {
        case .reps: return 0...300
        case .hold: return 0...3600
        case .duration: return 0...36000
        case .weight: return 0...400
        case .distance: return 0...100000
        case .rpe: return 1...10
        case .rir: return 0...10
        }
    }

    /// First value when the field is still empty.
    var seed: Double {
        switch self {
        case .reps: return 8
        case .hold: return 30
        case .duration: return 60
        case .weight: return 0
        case .distance: return 100
        case .rpe: return 8
        case .rir: return 2
        }
    }

    func get(_ set: WorkoutSet) -> Double? {
        switch self {
        case .reps: return set.reps.map(Double.init)
        case .hold: return set.holdSeconds
        case .duration: return set.durationSeconds.map(Double.init)
        case .weight: return set.weightKg
        case .distance: return set.distanceM
        case .rpe: return set.rpe
        case .rir: return set.rir.map(Double.init)
        }
    }

    func put(_ value: Double?, into set: inout WorkoutSet) {
        switch self {
        case .reps: set.reps = value.map { $0.safeInt }
        case .hold: set.holdSeconds = value
        case .duration: set.durationSeconds = value.map { $0.safeInt }
        // 0 kg = no extra load
        case .weight: set.weightKg = (value ?? 0) == 0 ? nil : value
        case .distance: set.distanceM = value
        case .rpe: set.rpe = value
        case .rir: set.rir = value.map { $0.safeInt }
        }
    }

    func format(_ value: Double?) -> String {
        guard let value else { return "–" }
        switch self {
        case .hold, .duration: return DurationText.format(value)
        case .weight: return value.short(2)
        default: return value.short(1)
        }
    }

    /// Main numbers per exercise measurement; the rest go under "More".
    static func primary(_ measurement: String) -> [SetField] {
        switch measurement {
        case "hold": return [.hold]
        case "reps_weight": return [.reps, .weight]
        case "distance_time": return [.distance, .duration]
        default: return [.reps]
        }
    }

    static func extra(_ measurement: String) -> [SetField] {
        switch measurement {
        case "hold": return [.weight, .rpe]
        case "reps_weight": return [.rpe, .rir]
        case "distance_time": return [.rpe]
        default: return [.weight, .rpe, .rir]
        }
    }
}

extension SetField {
    /// One step up or down; an empty field starts from its seed.
    static func forMeasurement(_ measurement: String) -> SetField {
        switch measurement {
        case "hold": return .hold
        case "distance_time": return .duration
        default: return .reps
        }
    }

    func stepValue(_ step: WorkoutSetStep) -> Double? {
        switch self {
        case .reps: return step.reps.map(Double.init)
        case .hold: return step.holdSeconds
        case .duration: return step.durationSeconds.map(Double.init)
        default: return nil
        }
    }

    func putStep(_ value: Double?, into step: inout WorkoutSetStep) {
        switch self {
        case .reps: step.reps = value.map { $0.safeInt }
        case .hold: step.holdSeconds = value
        case .duration: step.durationSeconds = value.map { $0.safeInt }
        default: break
        }
    }

    func bumpStep(_ step: inout WorkoutSetStep, up: Bool) {
        let delta = up ? self.step : -self.step
        let current = stepValue(step)
        let next: Double
        if let current {
            next = min(range.upperBound, max(range.lowerBound, current + delta))
        } else {
            next = up ? 1 : range.lowerBound
        }
        putStep(next, into: &step)
    }

    func bump(_ set: inout WorkoutSet, up: Bool) {
        let delta = up ? self.step : -self.step
        let next: Double
        if let current = get(set) {
            next = min(range.upperBound, max(range.lowerBound, current + delta))
        } else {
            next = up ? max(seed, range.lowerBound + (seed == 0 ? step : 0)) : range.lowerBound
        }
        put(next, into: &set)
    }

    var unit: LocalizedStringKey? {
        switch self {
        case .reps: return "reps"
        case .hold: return "time"
        case .duration: return "time"
        case .weight: return "kg"
        case .distance: return "meters"
        case .rpe, .rir: return nil
        }
    }

    /// Value shown big (weight with a "+").
    func display(_ value: Double?) -> String {
        guard let value else { return "–" }
        return self == .weight && value > 0 ? "+" + format(value) : format(value)
    }
}
