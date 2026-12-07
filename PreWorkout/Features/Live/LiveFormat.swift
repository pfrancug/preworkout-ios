import Foundation

enum LiveFormat {
    /// "8 × +10 kg", "8 powt.", "0:30", "400 m · 2:10": a logged set in words.
    static func set(_ set: WorkoutSet) -> String {
        var parts: [String] = []
        let weight = set.weightKg.flatMap { $0 > 0 ? "+\($0.short(2)) kg" : nil }
        if let stepped = set.stepsSummary {
            parts.append(weight.map { "\(stepped) × \($0)" } ?? stepped)
        } else if let reps = set.reps {
            parts.append(weight.map { "\(reps) × \($0)" } ?? String(localized: "\(reps) reps"))
        } else if let weight {
            parts.append(weight)
        }
        if set.stepsSummary == nil, let hold = set.holdSeconds { parts.append(DurationText.format(hold)) }
        if let distance = set.distanceM { parts.append("\(distance.short()) m") }
        if set.stepsSummary == nil, let duration = set.durationSeconds { parts.append(DurationText.format(duration)) }
        return parts.isEmpty ? "•" : parts.joined(separator: " · ")
    }

    /// The prepared next set in words, nil when empty.
    static func pendingText(_ e: LiveExercise) -> String? {
        let text = set(e.pending)
        return text == "•" ? nil : text
    }

    /// Plan target in words, nil without a target.
    static func target(_ target: JSONValue?) -> String? {
        guard let target else { return nil }
        var parts: [String] = []
        let range = { (lo: Double?, hi: Double?) -> String? in
            switch (lo, hi) {
            case let (l?, h?) where l != h: return "\(l.short(0))–\(h.short(0))"
            case let (l?, _): return l.short(0)
            case let (nil, h?): return h.short(0)
            default: return nil
            }
        }
        if let repsText = range(target["targetRepsMin"], target["targetRepsMax"]) {
            parts.append(String(localized: "\(repsText) reps per set"))
        }
        let lo = target["targetHoldMin"], hi = target["targetHoldMax"]
        switch (lo, hi) {
        case let (l?, h?) where l != h: parts.append("\(DurationText.format(l))–\(DurationText.format(h))")
        case let (l?, _): parts.append(DurationText.format(l))
        case let (nil, h?): parts.append(DurationText.format(h))
        default: break
        }
        if let kg = target["targetWeightKg"], kg > 0 { parts.append("+\(kg.short(2)) kg") }
        if let rpe = target["targetRpe"] { parts.append("RPE \(rpe.short())") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
