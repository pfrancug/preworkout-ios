import Foundation

enum LiveStatus: String, Codable { case pending, active, done, skipped }

enum AddMode: String, CaseIterable, Identifiable { case end, next, superset, combo; var id: String { rawValue } }

struct LiveExercise: Codable, Hashable, Identifiable {
    var item: WorkoutExercise
    var target: JSONValue?
    var plannedSets: Int
    var restSeconds: Int
    var status: LiveStatus = .pending
    var startedAt: Double?
    var finishedAt: Double?
    var pending: WorkoutSet
    /// Sets of the workout being repeated, in order; empty for a new exercise.
    var repeatedSets: [WorkoutSet] = []
    /// The default numbers `pending` started with; last time's values may still replace them.
    var seededPending: WorkoutSet?

    var id: String { item.id }
    var isOpen: Bool { status == .pending || status == .active }

    /// All planned sets are logged, or the exercise was closed.
    var isComplete: Bool {
        !isOpen || (plannedSets > 0 && item.sets.count >= plannedSets)
    }

    /// 1-based number of the set to show; the count of logged sets once the
    /// exercise is complete (never "4 of 3", 0 for a skipped one).
    var shownSetNumber: Int {
        isComplete ? item.sets.count : item.sets.count + 1
    }

    var shownPlannedSets: Int { max(plannedSets, shownSetNumber) }

    /// Measurement source: the last step of a combo.
    var countedExerciseId: String {
        item.sequence.count > 1 ? item.sequence[item.sequence.count - 1] : item.exerciseId
    }

    var hasIncompleteSets: Bool {
        isOpen && item.sets.count < max(1, plannedSets)
    }

    init(item: WorkoutExercise, target: JSONValue? = nil, defaultRest: Int) {
        var item = item
        item.sets = []
        self.item = item
        self.target = target
        if item.isSession {
            plannedSets = 1
            restSeconds = 0
        } else {
            plannedSets = Limits.plannedSets.clamp(target?["targetSets"] ?? 3).safeInt
            restSeconds = target?["restSeconds"].map { Limits.restSeconds.clamp($0).safeInt } ?? defaultRest
        }
        var pending = WorkoutSet()
        if let target {
            pending.reps = (target["targetRepsMax"] ?? target["targetRepsMin"]).map { Limits.reps.clamp($0).safeInt }
            pending.holdSeconds = target["targetHoldMax"] ?? target["targetHoldMin"]
            pending.weightKg = target["targetWeightKg"]
            pending.rpe = target["targetRpe"]
        }
        self.pending = pending
    }

    /// Starting point for doing `previous` again: same exercise, set count and
    /// values per set. The rest is the default one, because a saved set only
    /// has the rest actually taken, not the planned one.
    init(repeating previous: WorkoutExercise, defaultRest: Int) {
        var item = previous
        item.id = newId()
        self.init(item: item, defaultRest: defaultRest)
        guard !previous.isSession else { return }
        let working = previous.sets.filter { !$0.isWarmup }
        plannedSets = Limits.plannedSets.clamp(Double(working.count)).safeInt
        repeatedSets = (working.isEmpty ? Array(previous.sets.prefix(1)) : working).map { set in
            var set = set
            set.notes = ""
            set.restSeconds = nil
            set.isWarmup = false
            return set
        }
        if let first = repeatedSets.first { pending = first }
    }

    /// Values to propose after `logged`: the next set of the repeated workout
    /// while the user follows it, otherwise the values just logged.
    func proposedSet(after logged: WorkoutSet, at setIndex: Int) -> WorkoutSet {
        guard let planned = repeatedSets[safe: setIndex], let next = repeatedSets[safe: setIndex + 1],
              planned.reps == logged.reps, planned.weightKg == logged.weightKg,
              planned.distanceM == logged.distanceM else { return logged }
        return next
    }

    private enum CodingKeys: String, CodingKey {
        case item, target, plannedSets, restSeconds, status, startedAt, finishedAt, pending, repeatedSets
        case seededPending
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        item = try c.decode(WorkoutExercise.self, forKey: .item)
        target = try c.decodeIfPresent(JSONValue.self, forKey: .target)
        if target == .null { target = nil }
        plannedSets = try c.decodeIfPresent(Int.self, forKey: .plannedSets) ?? 3
        restSeconds = try c.decodeIfPresent(Int.self, forKey: .restSeconds) ?? LiveSession.defaultRestSeconds
        status = try c.decodeIfPresent(LiveStatus.self, forKey: .status) ?? .pending
        startedAt = try c.decodeIfPresent(Double.self, forKey: .startedAt)
        finishedAt = try c.decodeIfPresent(Double.self, forKey: .finishedAt)
        pending = try c.decodeIfPresent(WorkoutSet.self, forKey: .pending) ?? WorkoutSet()
        repeatedSets = try c.decodeIfPresent([WorkoutSet].self, forKey: .repeatedSets) ?? []
        seededPending = try c.decodeIfPresent(WorkoutSet.self, forKey: .seededPending)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(item, forKey: .item)
        try c.encode(target ?? .null, forKey: .target)
        try c.encode(plannedSets, forKey: .plannedSets)
        try c.encode(restSeconds, forKey: .restSeconds)
        try c.encode(status, forKey: .status)
        try c.encode(startedAt, forKey: .startedAt)
        try c.encode(finishedAt, forKey: .finishedAt)
        try c.encode(pending, forKey: .pending)
        try c.encode(repeatedSets, forKey: .repeatedSets)
        try c.encodeIfPresent(seededPending, forKey: .seededPending)
    }
}
