import Foundation

/// Pure session/set/timer derivations for the live workout screen, free
/// of views and stores: stage and mood come from the session alone, the rest
/// from a single exercise or its measurement string.
enum LiveWorkoutLogic {
    enum Stage: String { case empty, active, rest, complete }

    static func stage(_ session: LiveSession) -> Stage {
        guard let e = session.currentExercise else { return .empty }
        if session.rest != nil { return .rest }
        let closed = e.status == .done || e.status == .skipped
        if closed || (e.plannedSets > 0 && e.item.sets.count >= e.plannedSets) { return .complete }
        return .active
    }

    static func mood(_ session: LiveSession, _ stage: Stage) -> LiveMood {
        if session.isPaused { return .paused }
        switch stage {
        case .rest: return .rest
        case .complete: return .done
        default: return .active
        }
    }

    static func restChoices(including current: Int) -> [Int] {
        Array(Set([0, 30, 45, 60, 75, 90, 120, 150, 180, 240, 300, current])).sorted()
    }

    static func upNext(_ session: LiveSession) -> (LiveExercise, Int)? {
        if let e = session.currentExercise, e.isOpen, e.item.sets.count < max(e.plannedSets, 1) {
            return (e, e.item.sets.count + 1)
        }
        if let i = session.nextOpenIndex(after: session.current) {
            return (session.exercises[i], session.exercises[i].item.sets.count + 1)
        }
        return nil
    }

    static func stopKey(_ e: LiveExercise) -> String { "\(e.id)-\(e.item.sets.count)" }

    static func timerField(measurement: String) -> LiveSession.TimerField? {
        switch measurement {
        case "hold": return .hold
        case "distance_time": return .duration
        default: return nil
        }
    }

    static func holdTarget(_ e: LiveExercise) -> Double? {
        e.target?["targetHoldMax"] ?? e.target?["targetHoldMin"] ?? e.pending.holdSeconds
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
