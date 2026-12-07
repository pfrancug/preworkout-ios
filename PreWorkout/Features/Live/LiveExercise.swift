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

    var id: String { item.id }
    var isOpen: Bool { status == .pending || status == .active }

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

    private enum CodingKeys: String, CodingKey {
        case item, target, plannedSets, restSeconds, status, startedAt, finishedAt, pending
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
    }
}
