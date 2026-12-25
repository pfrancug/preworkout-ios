import Foundation

extension LiveSession {
    // MARK: Clocks

    var isPaused: Bool { pausedAt != nil }
    func elapsedMs(_ now: Double) -> Double { max(0, (pausedAt ?? now) - startedAt - pausedMs) }

    /// Idle time after the last activity that means the session was forgotten.
    static let idleLimitMs: Double = 30 * 60 * 1000

    /// Workout time without a long idle tail: a session left running overnight
    /// ends at its last set, not at the moment it was found.
    func trainedMs(_ now: Double) -> Double {
        let total = elapsedMs(now)
        guard let last = lastActivityMs, setTimer == nil, total - last > Self.idleLimitMs else { return total }
        return max(0, last)
    }

    func trainedMinutes(_ now: Double) -> Int {
        min(Limits.sessionMinutes.max.safeInt, max(1, (trainedMs(now) / 60000).safeInt))
    }

    mutating func markActivity(_ now: Double) { lastActivityMs = elapsedMs(now) }

    var currentExercise: LiveExercise? { exercises.indices.contains(current) ? exercises[current] : nil }

    /// True when `setTimer` belongs to this workout exercise.
    /// A draft without `itemId` is treated as belonging to the current exercise.
    func isSetTimer(for itemId: String) -> Bool {
        guard let t = setTimer else { return false }
        if let id = t.itemId { return id == itemId }
        return currentExercise?.item.id == itemId
    }

    func setTimer(ownedBy itemId: String) -> PhaseTimer? {
        isSetTimer(for: itemId) ? setTimer : nil
    }

    /// Index of the exercise that owns the running set/session timer.
    var setTimerOwnerIndex: Int? {
        guard let t = setTimer else { return nil }
        if let id = t.itemId {
            return exercises.firstIndex(where: { $0.item.id == id })
        }
        return exercises.indices.contains(current) ? current : nil
    }

    var setTimerExercise: LiveExercise? {
        guard let i = setTimerOwnerIndex, exercises.indices.contains(i) else { return nil }
        return exercises[i]
    }

    /// Elapsed session time for an exercise: parked pending plus a running clock, if it belongs here.
    func sessionElapsed(at index: Int, now: Double) -> Double {
        guard exercises.indices.contains(index) else { return 0 }
        let parked = Double(exercises[index].pending.durationSeconds ?? 0)
        return parked + (setTimer(ownedBy: exercises[index].item.id)?.elapsed(now) ?? 0)
    }

    mutating func clearSetTimer(ownedBy itemId: String) {
        if isSetTimer(for: itemId) { setTimer = nil }
    }

    mutating func pause(_ now: Double) {
        guard pausedAt == nil else { return }
        pausedAt = now
        if var r = rest { r.pausedRemaining = r.remaining(now); rest = r }
        if var t = setTimer { t.pausedElapsed = t.elapsed(now); setTimer = t }
    }

    mutating func resume(_ now: Double) {
        guard let p = pausedAt else { return }
        pausedAt = nil
        pausedMs += now - p
        if var r = rest {
            r.startedAt = now - (r.durationSec - (r.pausedRemaining ?? 0)) * 1000
            r.pausedRemaining = nil
            rest = r
        }
        if var t = setTimer {
            t.startedAt = now - (t.pausedElapsed ?? 0) * 1000
            t.pausedElapsed = nil
            setTimer = t
        }
    }
}
