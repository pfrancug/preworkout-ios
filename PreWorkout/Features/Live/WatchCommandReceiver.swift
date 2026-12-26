import Foundation

extension LiveSession {
    /// Exercise mirrored to the watch and the Live Activity: the one with the
    /// running timer, otherwise the current one.
    var shownExerciseIndex: Int? {
        setTimerOwnerIndex ?? (exercises.indices.contains(current) ? current : nil)
    }

    /// Applies a watch command with the same mutations as the buttons on the
    /// phone. False when it no longer fits the state: a stale or repeated tap
    /// must never log a set on another exercise. Values always come from the
    /// pending set or the running timer, never from the watch.
    @discardableResult
    mutating func apply(_ request: WatchCommandRequest, _ now: Double) -> Bool {
        switch request.command {
        case .pause:
            guard !isPaused else { return false }
            pause(now)
        case .resume:
            guard isPaused else { return false }
            resume(now)
        case .completeSet:
            guard !isPaused, rest == nil, let index = shownIndex(matching: request),
                  !exercises[index].item.isSession, !exercises[index].isComplete else { return false }
            goTo(index)
            finishSet(now)
        case .startTimer, .finishWorkout:
            // Need the timer settings and the save: `LiveStore` handles them.
            return false
        case .skipRest:
            guard !isPaused, rest != nil, shownIndex(matching: request) != nil else { return false }
            closeRest(now)
        }
        return true
    }

    /// The shown exercise, only when the command was tapped for it and its shown set.
    func shownIndex(matching request: WatchCommandRequest) -> Int? {
        guard let index = shownExerciseIndex, exercises[index].item.id == request.itemId,
              exercises[index].shownSetNumber == request.setIndex else { return nil }
        return index
    }
}
