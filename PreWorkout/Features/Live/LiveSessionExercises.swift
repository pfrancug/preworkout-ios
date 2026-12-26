import Foundation

extension LiveSession {
    // MARK: Exercises

    private func clamp(_ i: Int) -> Int { max(0, min(i, exercises.count - 1)) }

    func nextOpenIndex(after from: Int) -> Int? {
        if from + 1 < exercises.count {
            for i in (from + 1)..<exercises.count where exercises[i].isOpen { return i }
        }
        for i in 0..<min(from, exercises.count) where exercises[i].isOpen { return i }
        return nil
    }

    mutating func goTo(_ index: Int) {
        guard index != current, !exercises.isEmpty else { return }
        current = clamp(index)
    }

    mutating func finishExercise(_ index: Int, _ now: Double) {
        guard exercises.indices.contains(index) else { return }
        clearSetTimer(ownedBy: exercises[index].item.id)
        exercises[index].status = exercises[index].item.sets.isEmpty ? .skipped : .done
        exercises[index].finishedAt = now
        if let target = nextOpenIndex(after: index) { goTo(target) }
    }

    mutating func skipExercise(_ index: Int) {
        guard exercises.indices.contains(index) else { return }
        clearSetTimer(ownedBy: exercises[index].item.id)
        exercises[index].status = .skipped
        if index == current, let target = nextOpenIndex(after: index) { goTo(target) }
    }

    mutating func reopenExercise(_ index: Int) {
        guard exercises.indices.contains(index) else { return }
        exercises[index].status = exercises[index].item.sets.isEmpty ? .pending : .active
        exercises[index].finishedAt = nil
    }

    /// Restores a skipped exercise and makes it current, on its first
    /// unfinished set (set 1 of the plan when nothing was logged). Does
    /// not add a set — "Jeszcze seria" is only for completed exercises.
    mutating func restoreExercise(_ index: Int) {
        guard exercises.indices.contains(index) else { return }
        reopenExercise(index)
        exercises[index].plannedSets = max(exercises[index].plannedSets, 1)
        current = index
    }

    /// "One more set": the next set becomes N+1 of N+1 and is current.
    mutating func addOneMoreSet(_ index: Int) {
        guard exercises.indices.contains(index) else { return }
        reopenExercise(index)
        exercises[index].plannedSets = exercises[index].item.sets.count + 1
        current = index
    }

    mutating func moveExercise(_ index: Int, by dir: Int) {
        let to = index + dir
        guard exercises.indices.contains(index), exercises.indices.contains(to) else { return }
        exercises.swapAt(index, to)
        current = current == index ? to : current == to ? index : current
        normalizeGroupContiguity()
    }

    mutating func removeExercise(_ index: Int) {
        guard exercises.indices.contains(index) else { return }
        let removed = exercises.remove(at: index)
        let next = index < current ? current - 1 : min(current, exercises.count - 1)
        if rest?.itemId == removed.item.id { rest = nil }
        clearSetTimer(ownedBy: removed.item.id)
        current = max(0, next)
        normalizeGroupContiguity()
    }

    /// Adds a library exercise at the end, right after the current one, in a
    /// superset with the current one, or as the next step of the current combo.
    mutating func addExercise(_ exerciseId: String, mode: AddMode, defaultRest: Int, asSession: Bool = false) {
        let cur = currentExercise
        if mode == .combo, let cur {
            let seq = cur.item.sequence.count > 1 ? cur.item.sequence + [exerciseId] : [cur.item.exerciseId, exerciseId]
            exercises[current].item.sequence = seq
            // A timer already running belongs to the movement that was there.
            if cur.item.sequence.count <= 1, isSetTimer(for: cur.item.id) { setTimer?.stepIndex = 0 }
            return
        }
        var fresh = LiveExercise(item: WorkoutExercise(exerciseId: exerciseId), defaultRest: cur?.restSeconds ?? defaultRest)
        if asSession {
            fresh.item.kind = "session"
            fresh.plannedSets = 1
            fresh.restSeconds = 0
        }
        if mode == .superset, let cur {
            let groupId = cur.item.groupId ?? newId()
            let members = groupIndices(groupId)
            let last = members.last ?? current
            let ref = exercises[members.first ?? current]
            fresh.plannedSets = ref.plannedSets
            fresh.restSeconds = ref.restSeconds
            fresh.item.groupId = groupId
            exercises.insert(fresh, at: last + 1)
            if cur.item.groupId == nil, let i = exercises.firstIndex(where: { $0.item.id == cur.item.id }) {
                exercises[i].item.groupId = groupId
            }
            return
        }
        if cur == nil || mode == .end {
            exercises.append(fresh)
        } else {
            exercises.insert(fresh, at: current + 1)
        }
    }

    func groupIndices(_ groupId: String) -> [Int] {
        exercises.indices.filter { exercises[$0].item.groupId == groupId }
    }

    /// A group with one member left is not a superset any more.
    mutating func collapseSingletons() {
        var counts: [String: Int] = [:]
        for e in exercises { if let g = e.item.groupId { counts[g, default: 0] += 1 } }
        for i in exercises.indices {
            if let g = exercises[i].item.groupId, counts[g, default: 0] <= 1 { exercises[i].item.groupId = nil }
        }
    }

    /// Members no longer in one contiguous block leave the group (longest run stays).
    private mutating func normalizeGroupContiguity() {
        var seen: [String] = []
        for e in exercises { if let g = e.item.groupId, !seen.contains(g) { seen.append(g) } }
        for g in seen {
            let idx = groupIndices(g)
            guard idx.count > 1 else { continue }
            var bestStart = 0, bestLen = 1, runStart = 0
            for k in 1...idx.count {
                if k == idx.count || idx[k] != idx[k - 1] + 1 {
                    let len = k - runStart
                    if len > bestLen { bestLen = len; bestStart = runStart }
                    runStart = k
                }
            }
            let keep = Set(idx[bestStart..<(bestStart + bestLen)])
            for i in idx where !keep.contains(i) { exercises[i].item.groupId = nil }
        }
        collapseSingletons()
    }

    /// Leaves the superset (sets stay; a leftover single member dissolves).
    mutating func ungroup(_ index: Int) {
        guard exercises.indices.contains(index), exercises[index].item.groupId != nil else { return }
        exercises[index].item.groupId = nil
        collapseSingletons()
    }

    /// Turns a combo back into separate exercises; logged sets stay on the first step.
    mutating func splitCombo(_ index: Int) {
        guard exercises.indices.contains(index), exercises[index].item.sequence.count > 1 else { return }
        let e = exercises[index]
        let seq = e.item.sequence
        var head = e
        head.item.exerciseId = seq[0]
        head.item.sequence = []
        let extras = seq.dropFirst().map { id -> LiveExercise in
            var item = WorkoutExercise(exerciseId: id)
            item.groupId = e.item.groupId
            return LiveExercise(item: item, defaultRest: e.restSeconds)
        }
        if isSetTimer(for: e.item.id) {
            // Only the first movement keeps this exercise's id (and its timer).
            if (setTimer?.stepIndex ?? 0) > 0 { setTimer = nil } else { setTimer?.stepIndex = nil }
        }
        exercises.replaceSubrange(index...index, with: [head] + extras)
        if index < current { current += extras.count }
        collapseSingletons()
    }

    /// Replaces a library exercise id everywhere in the session.
    mutating func remapExercise(from old: String, to new: String) {
        func remap(_ set: inout WorkoutSet) {
            for i in set.steps.indices where set.steps[i].exerciseId == old { set.steps[i].exerciseId = new }
        }
        for i in exercises.indices {
            if exercises[i].item.exerciseId == old { exercises[i].item.exerciseId = new }
            exercises[i].item.sequence = exercises[i].item.sequence.map { $0 == old ? new : $0 }
            for k in exercises[i].item.sets.indices { remap(&exercises[i].item.sets[k]) }
            for k in exercises[i].repeatedSets.indices { remap(&exercises[i].repeatedSets[k]) }
            remap(&exercises[i].pending)
        }
    }

    var incomplete: [Int] { exercises.indices.filter { exercises[$0].hasIncompleteSets } }

    mutating func skipIncomplete() { for i in incomplete.reversed() { skipExercise(i) } }
    /// Removes what was never started. Logged sets are never deleted: an
    /// exercise that has some is skipped instead.
    mutating func removeIncomplete() {
        for i in incomplete.reversed() {
            if exercises[i].item.sets.isEmpty { removeExercise(i) } else { skipExercise(i) }
        }
    }

    /// Label per superset in order of appearance: A, B, C…
    var groupLabels: [String: String] {
        var labels: [String: String] = [:]
        for e in exercises {
            if let g = e.item.groupId, labels[g] == nil {
                labels[g] = String(Character(UnicodeScalar(UInt8(65 + labels.count % 26))))
            }
        }
        return labels
    }
}
