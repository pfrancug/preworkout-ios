import Foundation

extension LiveSession {
    // MARK: Sets and rest

    /// Ends the running rest; the set it followed gets the actual rest time.
    mutating func closeRest(_ now: Double) {
        guard let r = rest else { return }
        let taken = max(0, (r.durationSec - r.remaining(now)).safeInt)
        rest = nil
        if let i = exercises.firstIndex(where: { $0.item.id == r.itemId }), exercises[i].item.sets.indices.contains(r.setIndex) {
            exercises[i].item.sets[r.setIndex].restSeconds = taken
        }
    }

    /// Keep pending.steps aligned with the combo sequence.
    mutating func ensureComboPending(measurementOf: (String) -> String) {
        for i in exercises.indices {
            let seq = exercises[i].item.sequence
            if seq.count <= 1 {
                if !exercises[i].pending.steps.isEmpty { exercises[i].pending.steps = [] }
                continue
            }
            let pending = exercises[i].pending
            let aligned = pending.steps.count == seq.count && zip(pending.steps, seq).allSatisfy { $0.exerciseId == $1 }
            let steps = aligned
                ? pending.steps
                : WorkoutSet.defaultSteps(sequence: seq, measurementOf: measurementOf, hint: exercises[i].item.sets.last ?? pending)
            var next = pending
            next.steps = steps
            next.applySteps(sequence: seq)
            if next != pending { exercises[i].pending = next }
        }
    }

    /// Logs the pending set of the current exercise. Superset: moves to the next
    /// member of the round without rest; rest starts after the round unless
    /// `startRest` is false (finishing the workout mid-set).
    mutating func logSet(_ now: Double, startRest: Bool = true) {
        let index = current
        guard let e = currentExercise else { return }
        closeRest(now)
        var set = e.pending
        set.restSeconds = nil
        set.applySteps(sequence: e.item.sequence)
        let setIndex = e.item.sets.count
        exercises[index].status = .active
        if exercises[index].startedAt == nil { exercises[index].startedAt = now }
        exercises[index].item.sets.append(set)
        var nextPending = set
        nextPending.notes = ""
        exercises[index].pending = nextPending
        clearSetTimer(ownedBy: e.item.id)

        if let g = e.item.groupId {
            let members = exercises.indices.filter { exercises[$0].item.groupId == g && exercises[$0].isOpen }
            let done = setIndex + 1
            if let behind = members.first(where: { $0 > index && exercises[$0].item.sets.count < done }) {
                current = behind
                return
            }
            current = members.first(where: { exercises[$0].item.sets.count < exercises[$0].plannedSets }) ?? index
        }
        if startRest {
            rest = e.restSeconds > 0
                ? LiveRest(startedAt: now, durationSec: Double(e.restSeconds), itemId: e.item.id, setIndex: setIndex)
                : nil
        } else {
            rest = nil
        }
    }

    /// Stops the session clock on the current exercise and adds the elapsed seconds to the pending duration.
    mutating func pauseSessionClock(_ now: Double) {
        guard exercises.indices.contains(current),
              let timer = setTimer(ownedBy: exercises[current].item.id) else { return }
        let extra = timer.elapsed(now).safeSeconds
        exercises[current].pending.durationSeconds = (exercises[current].pending.durationSeconds ?? 0) + extra
        setTimer = nil
    }

    mutating func startSessionClock(_ now: Double) {
        guard exercises.indices.contains(current) else { return }
        let itemId = exercises[current].item.id
        if setTimer != nil, !isSetTimer(for: itemId) { return }
        if isSetTimer(for: itemId) { return }
        closeRest(now)
        if exercises[current].startedAt == nil { exercises[current].startedAt = now }
        setTimer = LiveSetTimer(startedAt: now, targetSec: nil, countsDown: false, itemId: itemId)
    }

    /// Saves the session as one duration set (no rest) and moves on.
    mutating func finishSession(_ index: Int, _ now: Double) {
        guard exercises.indices.contains(index) else { return }
        closeRest(now)
        var seconds = exercises[index].pending.durationSeconds ?? 0
        if let timer = setTimer(ownedBy: exercises[index].item.id) { seconds += timer.elapsed(now).safeSeconds }
        seconds = max(1, seconds)
        clearSetTimer(ownedBy: exercises[index].item.id)
        var set = exercises[index].pending
        set.durationSeconds = seconds
        set.reps = nil
        set.holdSeconds = nil
        set.restSeconds = nil
        exercises[index].item.kind = "session"
        exercises[index].item.sets = [set]
        if exercises[index].item.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            exercises[index].item.notes = set.notes
        }
        exercises[index].status = .done
        exercises[index].finishedAt = now
        if exercises[index].startedAt == nil { exercises[index].startedAt = now }
        exercises[index].pending = WorkoutSet()
        rest = nil
        if let target = nextOpenIndex(after: index) { goTo(target) }
    }

    mutating func updateSet(_ index: Int, _ setIndex: Int, _ set: WorkoutSet) {
        guard exercises.indices.contains(index), exercises[index].item.sets.indices.contains(setIndex) else { return }
        exercises[index].item.sets[setIndex] = set
    }

    mutating func deleteSet(_ index: Int, _ setIndex: Int) {
        guard exercises.indices.contains(index), exercises[index].item.sets.indices.contains(setIndex) else { return }
        let itemId = exercises[index].item.id
        exercises[index].item.sets.remove(at: setIndex)
        guard var r = rest, r.itemId == itemId else { return }
        if r.setIndex == setIndex { rest = nil }
        else if r.setIndex > setIndex { r.setIndex -= 1; rest = r }
    }

    mutating func adjustRest(by delta: Int, _ now: Double) {
        guard var r = rest else { return }
        let remaining = r.remaining(now)
        if remaining + Double(delta) <= 0 { closeRest(now); return }
        r.durationSec += Double(delta)
        if let p = r.pausedRemaining { r.pausedRemaining = p + Double(delta) }
        r.alerted = false
        rest = r
    }

    mutating func startSetTimer(_ now: Double, target: Double?, countsDown: Bool = false) {
        guard let itemId = currentExercise?.item.id else { return }
        if setTimer != nil, !isSetTimer(for: itemId) { return }
        closeRest(now)
        setTimer = LiveSetTimer(startedAt: now, targetSec: target, countsDown: countsDown, itemId: itemId)
    }

    /// Stops the set timer and puts the actual elapsed time into the pending set of its owner.
    mutating func stopSetTimer(_ now: Double, field: TimerField) {
        guard let t = setTimer else { return }
        let seconds = t.recordedSeconds(now)
        let index = setTimerOwnerIndex ?? current
        setTimer = nil
        guard exercises.indices.contains(index) else { return }
        switch field {
        case .hold: exercises[index].pending.holdSeconds = Double(seconds)
        case .duration: exercises[index].pending.durationSeconds = seconds
        }
    }

    enum TimerField { case hold, duration }

    /// Stops a running hold, duration, or session timer as if the user tapped
    /// stop, records that set, marks the exercise done, and ends rest. Used
    /// when finishing the workout mid-timer.
    mutating func commitInProgressForFinish(
        _ now: Double,
        timerField: TimerField? = nil,
        comboStep: (index: Int, field: SetField)? = nil
    ) {
        if let owner = setTimerOwnerIndex, exercises.indices.contains(owner), owner != current {
            current = owner
        }
        guard exercises.indices.contains(current) else {
            rest = nil
            setTimer = nil
            return
        }
        let index = current
        if exercises[index].item.isSession {
            let elapsed = sessionElapsed(at: index, now: now)
            if elapsed >= 1 {
                finishSession(index, now)
            } else {
                setTimer = nil
                closeRest(now)
            }
            return
        }
        if setTimer != nil {
            if exercises[index].item.sequence.count > 1, let combo = comboStep,
               exercises[index].pending.steps.indices.contains(combo.index) {
                let seconds = Double((setTimer?.recordedSeconds(now) ?? 1))
                var steps = exercises[index].pending.steps
                combo.field.putStep(seconds, into: &steps[combo.index])
                exercises[index].pending.steps = steps
                exercises[index].pending.applySteps(sequence: exercises[index].item.sequence)
                setTimer = nil
            } else if let timerField {
                stopSetTimer(now, field: timerField)
            } else if exercises[index].pending.holdSeconds != nil {
                stopSetTimer(now, field: .hold)
            } else {
                stopSetTimer(now, field: .duration)
            }
            logSet(now, startRest: false)
            if exercises.indices.contains(index), !exercises[index].item.sets.isEmpty, exercises[index].isOpen {
                finishExercise(index, now)
            }
            return
        }
        closeRest(now)
    }
}
