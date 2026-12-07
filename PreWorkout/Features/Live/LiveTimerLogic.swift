import Foundation

/// Pure countdown-target derivations for timed sets, free of stores and
/// UserDefaults: the remembered goal is passed in by the caller.
enum LiveTimerLogic {
    /// Remembered goal first, then the previous set, plan hold target, pending value, seed.
    static func countdownPrefill(saved: Double?, exercise e: LiveExercise, field: LiveSession.TimerField) -> Double {
        if let saved { return saved }
        if let last = e.item.sets.last {
            if field == .hold, let value = last.holdSeconds, value >= 1 {
                return Limits.durationSeconds.clamp(value)
            }
            if field == .duration, let value = last.durationSeconds, value >= 1 {
                return Limits.durationSeconds.clamp(Double(value))
            }
        }
        if field == .hold, let target = e.target?["targetHoldMax"] ?? e.target?["targetHoldMin"], target >= 1 {
            return Limits.durationSeconds.clamp(target)
        }
        if field == .hold, let pending = e.pending.holdSeconds, pending >= 1 {
            return Limits.durationSeconds.clamp(pending)
        }
        if field == .duration, let pending = e.pending.durationSeconds, pending >= 1 {
            return Limits.durationSeconds.clamp(Double(pending))
        }
        return field == .hold ? SetField.hold.seed : SetField.duration.seed
    }
}
