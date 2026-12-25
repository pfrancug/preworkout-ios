import ActivityKit
import Foundation

/// Pure Live Activity content derivations, free of the store: the shown
/// exercise name comes from the caller, everything else from the session.
enum LiveActivityContentBuilder {
    /// Name for the Live Activity: shortened only at exercise/word boundaries
    /// (never mid-word), with an ellipsis when whole steps no longer fit.
    static func shortened(_ full: String) -> String {
        let limit = 48
        guard full.count > limit else { return full }
        var result = ""
        for step in full.components(separatedBy: " → ") {
            let next = result.isEmpty ? step : result + " → " + step
            if next.count <= limit { result = next } else { break }
        }
        if result.isEmpty {
            for word in full.split(separator: " ", omittingEmptySubsequences: true) {
                let next = result.isEmpty ? String(word) : result + " " + word
                if next.count <= limit { result = next } else { break }
            }
        }
        guard !result.isEmpty, result.count < full.count else { return full }
        return result + "…"
    }

    static func content(_ s: LiveSession, activityName: (LiveExercise) -> String) -> WorkoutActivityAttributes.ContentState {
        let now = LiveSession.nowMs
        let date = { (ms: Double) in Date(timeIntervalSince1970: ms / 1000) }
        var restEnd: Date?
        var restPaused: Int?
        if let r = s.rest {
            if let p = r.pausedRemaining { restPaused = p.safeSeconds }
            else { restEnd = date(r.startedAt + r.durationSec * 1000) }
        }
        var exercise = String(localized: "No exercises")
        var detail = ""
        let shown = s.setTimerExercise ?? s.currentExercise
        if let e = shown {
            exercise = activityName(e)
            if e.item.isSession {
                detail = String(localized: "Session")
            } else {
                let n = e.shownSetNumber
                let total = e.shownPlannedSets
                detail = e.isComplete
                    ? String(localized: "Sets done: \(e.item.sets.count) of \(total)")
                    : String(localized: "Set \(n) of \(total)")
            }
        }
        var setStopwatchStart: Date?
        var setCountdownEnd: Date?
        var setOvertimeStart: Date?
        var setPausedSeconds: Int?
        if let t = s.setTimer {
            if s.isPaused || t.pausedElapsed != nil {
                setPausedSeconds = t.displaySeconds(now).safeInt
            } else if t.countsDown, let end = t.endDate() {
                if t.isOvertime(now) {
                    setOvertimeStart = end
                } else {
                    setCountdownEnd = end
                }
            } else {
                setStopwatchStart = date(t.startedAt)
            }
        }
        return .init(
            clockStart: date(s.startedAt + s.pausedMs),
            pausedElapsed: s.isPaused ? (s.elapsedMs(now) / 1000).safeInt : nil,
            restEnd: restEnd,
            restPausedRemaining: restPaused,
            exercise: exercise,
            detail: detail,
            setStopwatchStart: setStopwatchStart,
            setCountdownEnd: setCountdownEnd,
            setOvertimeStart: setOvertimeStart,
            setPausedSeconds: setPausedSeconds
        )
    }
}
