import Foundation

// Training plan shapes mirror `shared/training.ts` of the web app
// (`ITrainingPlanSummary`, `ITrainingPlan`, `planInputSchema`).
// Request bodies encode optionals as explicit `null` (the server's zod
// schemas require those keys), except the plan id, which is optional
// on create and must be omitted when absent.

/// One row of `GET /people/:personId/plans`.
struct TrainingPlanSummary: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let goal: String
    let startDate: String?
    let endDate: String?
    let weeks: Int?
    let isActive: Bool
    let dayCount: Int
    let updatedAt: String

    private enum CodingKeys: String, CodingKey {
        case id, name, goal, startDate, endDate, weeks, isActive, dayCount, updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        goal = try c.decodeIfPresent(String.self, forKey: .goal) ?? ""
        startDate = try c.decodeIfPresent(String.self, forKey: .startDate)
        endDate = try c.decodeIfPresent(String.self, forKey: .endDate)
        weeks = try c.decodeIfPresent(Int.self, forKey: .weeks)
        isActive = try c.decodeIfPresent(Bool.self, forKey: .isActive) ?? false
        dayCount = try c.decodeIfPresent(Int.self, forKey: .dayCount) ?? 0
        updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt) ?? ""
    }
}

/// `GET /people/:personId/plans/:planId` — the plan with all days.
struct TrainingPlan: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let goal: String
    let notes: String
    let startDate: String?
    let endDate: String?
    let weeks: Int?
    let isActive: Bool
    let createdAt: String
    let updatedAt: String
    let days: [PlanDay]

    private enum CodingKeys: String, CodingKey {
        case id, name, goal, notes, startDate, endDate, weeks, isActive, createdAt, updatedAt, days
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        goal = try c.decodeIfPresent(String.self, forKey: .goal) ?? ""
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        startDate = try c.decodeIfPresent(String.self, forKey: .startDate)
        endDate = try c.decodeIfPresent(String.self, forKey: .endDate)
        weeks = try c.decodeIfPresent(Int.self, forKey: .weeks)
        isActive = try c.decodeIfPresent(Bool.self, forKey: .isActive) ?? false
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt) ?? ""
        updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt) ?? ""
        days = try c.decodeIfPresent([PlanDay].self, forKey: .days) ?? []
    }

    /// The plan as a request body (for a future full-plan edit; ids preserved).
    var input: TrainingPlanInput {
        TrainingPlanInput(
            name: name, goal: goal, notes: notes, startDate: startDate, endDate: endDate,
            weeks: weeks, isActive: isActive, days: days.map(PlanDayInput.init)
        )
    }
}

struct PlanDay: Decodable, Identifiable, Hashable {
    let id: String
    let week: Int?
    let name: String
    let notes: String
    let exercises: [PlanExercise]

    private enum CodingKeys: String, CodingKey { case id, week, name, notes, exercises }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        week = try c.decodeIfPresent(Int.self, forKey: .week)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        exercises = try c.decodeIfPresent([PlanExercise].self, forKey: .exercises) ?? []
    }
}

struct PlanExercise: Decodable, Identifiable, Hashable {
    let id: String
    let exerciseId: String
    let variant: String?
    let targetSets: Int?
    let targetRepsMin: Int?
    let targetRepsMax: Int?
    let targetHoldMin: Double?
    let targetHoldMax: Double?
    let targetWeightKg: Double?
    let targetRpe: Double?
    let restSeconds: Int?
    let progressionTarget: String
    let notes: String

    private enum CodingKeys: String, CodingKey {
        case id, exerciseId, variant, targetSets, targetRepsMin, targetRepsMax
        case targetHoldMin, targetHoldMax, targetWeightKg, targetRpe, restSeconds
        case progressionTarget, notes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        exerciseId = try c.decode(String.self, forKey: .exerciseId)
        variant = try c.decodeIfPresent(String.self, forKey: .variant)
        targetSets = c.lenientInt(.targetSets, Limits.plannedSets)
        targetRepsMin = c.lenientInt(.targetRepsMin, Limits.reps)
        targetRepsMax = c.lenientInt(.targetRepsMax, Limits.reps)
        targetHoldMin = c.lenientDouble(.targetHoldMin, Limits.durationSeconds)
        targetHoldMax = c.lenientDouble(.targetHoldMax, Limits.durationSeconds)
        targetWeightKg = c.lenientDouble(.targetWeightKg, Limits.loadKg)
        targetRpe = c.lenientDouble(.targetRpe, Limits.rpe)
        restSeconds = c.lenientInt(.restSeconds, Limits.restSeconds)
        progressionTarget = try c.decodeIfPresent(String.self, forKey: .progressionTarget) ?? ""
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
    }

    /// The targets as the untyped copy `LiveExercise` expects for seeding a
    /// live session from this plan exercise.
    var liveTarget: JSONValue {
        func number(_ value: Double?) -> JSONValue { value.map(JSONValue.number) ?? .null }
        func integer(_ value: Int?) -> JSONValue { value.map { JSONValue.number(Double($0)) } ?? .null }
        return .object([
            "targetSets": integer(targetSets),
            "targetRepsMin": integer(targetRepsMin),
            "targetRepsMax": integer(targetRepsMax),
            "targetHoldMin": number(targetHoldMin),
            "targetHoldMax": number(targetHoldMax),
            "targetWeightKg": number(targetWeightKg),
            "targetRpe": number(targetRpe),
            "restSeconds": integer(restSeconds),
        ])
    }

    /// Short localized summary of the targets, e.g. "3 serie · 8–12 powt. · 20 kg".
    var targetSummary: String {
        var parts: [String] = []
        if let targetSets {
            let count = targetSets
            parts.append(String(localized: "\(count) serii"))
        }
        if let targetRepsMin, let targetRepsMax, targetRepsMin != targetRepsMax {
            parts.append(String(localized: "\(targetRepsMin)–\(targetRepsMax) powt."))
        } else if let reps = targetRepsMax ?? targetRepsMin {
            let count = reps
            parts.append(String(localized: "\(count) powt."))
        }
        if let targetHoldMin, let targetHoldMax, targetHoldMin != targetHoldMax {
            parts.append(String(localized: "\(targetHoldMin.short())–\(targetHoldMax.short()) s"))
        } else if let hold = targetHoldMax ?? targetHoldMin {
            parts.append(String(localized: "\(hold.short()) s"))
        }
        if let targetWeightKg {
            parts.append(String(localized: "\(targetWeightKg.short()) kg"))
        }
        if let restSeconds {
            let rest = restSeconds
            parts.append(String(localized: "przerwa \(rest)"))
        }
        return parts.joined(separator: " · ")
    }
}

extension PlanDay {
    /// Live-session seed for this day: one `LiveExercise` per plan exercise,
    /// carrying the plan targets. Stays a local draft until the workout is
    /// explicitly finished and saved (through the outbox, like any workout).
    func liveExercises(defaultRest: Int) -> [LiveExercise] {
        exercises.map { planExercise in
            var item = WorkoutExercise(exerciseId: planExercise.exerciseId)
            item.planExerciseId = planExercise.id
            item.variant = planExercise.variant
            item.notes = planExercise.notes
            return LiveExercise(item: item, target: planExercise.liveTarget, defaultRest: defaultRest)
        }
    }
}

// MARK: Request bodies (`planInputSchema`)

/// Body of POST/PUT `/people/:personId/plans`. `id` is a client-generated
/// id so a retried create does not duplicate the plan; omitted when nil.
struct TrainingPlanInput: Encodable {
    var id: String?
    var name: String
    var goal = ""
    var notes = ""
    var startDate: String?
    var endDate: String?
    var weeks: Int?
    var isActive = false
    var days: [PlanDayInput] = []

    private enum CodingKeys: String, CodingKey {
        case id, name, goal, notes, startDate, endDate, weeks, isActive, days
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(goal, forKey: .goal)
        try c.encode(notes, forKey: .notes)
        try c.encode(startDate, forKey: .startDate)
        try c.encode(endDate, forKey: .endDate)
        try c.encode(weeks, forKey: .weeks)
        try c.encode(isActive, forKey: .isActive)
        try c.encode(days, forKey: .days)
    }
}

struct PlanDayInput: Encodable {
    var id: String
    var week: Int?
    var name: String
    var notes = ""
    var exercises: [PlanExerciseInput] = []

    private enum CodingKeys: String, CodingKey { case id, week, name, notes, exercises }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(week, forKey: .week)
        try c.encode(name, forKey: .name)
        try c.encode(notes, forKey: .notes)
        try c.encode(exercises, forKey: .exercises)
    }
}

extension PlanDayInput {
    init(_ day: PlanDay) {
        id = day.id
        week = day.week
        name = day.name
        notes = day.notes
        exercises = day.exercises.map(PlanExerciseInput.init)
    }
}

struct PlanExerciseInput: Encodable {
    var id: String
    var exerciseId: String
    var variant: String?
    var targetSets: Int?
    var targetRepsMin: Int?
    var targetRepsMax: Int?
    var targetHoldMin: Double?
    var targetHoldMax: Double?
    var targetWeightKg: Double?
    var targetRpe: Double?
    var restSeconds: Int?
    var progressionTarget = ""
    var notes = ""

    private enum CodingKeys: String, CodingKey {
        case id, exerciseId, variant, targetSets, targetRepsMin, targetRepsMax
        case targetHoldMin, targetHoldMax, targetWeightKg, targetRpe, restSeconds
        case progressionTarget, notes
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(exerciseId, forKey: .exerciseId)
        try c.encode(variant, forKey: .variant)
        try c.encode(targetSets, forKey: .targetSets)
        try c.encode(targetRepsMin, forKey: .targetRepsMin)
        try c.encode(targetRepsMax, forKey: .targetRepsMax)
        try c.encode(targetHoldMin, forKey: .targetHoldMin)
        try c.encode(targetHoldMax, forKey: .targetHoldMax)
        try c.encode(targetWeightKg, forKey: .targetWeightKg)
        try c.encode(targetRpe, forKey: .targetRpe)
        try c.encode(restSeconds, forKey: .restSeconds)
        try c.encode(progressionTarget, forKey: .progressionTarget)
        try c.encode(notes, forKey: .notes)
    }
}

extension PlanExerciseInput {
    init(_ exercise: PlanExercise) {
        id = exercise.id
        exerciseId = exercise.exerciseId
        variant = exercise.variant
        targetSets = exercise.targetSets
        targetRepsMin = exercise.targetRepsMin
        targetRepsMax = exercise.targetRepsMax
        targetHoldMin = exercise.targetHoldMin
        targetHoldMax = exercise.targetHoldMax
        targetWeightKg = exercise.targetWeightKg
        targetRpe = exercise.targetRpe
        restSeconds = exercise.restSeconds
        progressionTarget = exercise.progressionTarget
        notes = exercise.notes
    }

    /// Plan exercise derived from a saved workout exercise: target sets are
    /// the working sets, rep / hold / weight targets span those sets.
    init(_ workoutExercise: WorkoutExercise) {
        id = newId()
        exerciseId = workoutExercise.exerciseId
        variant = workoutExercise.variant
        let working = workoutExercise.sets.filter { !$0.isWarmup }
        let source = working.isEmpty ? workoutExercise.sets : working
        targetSets = source.isEmpty ? nil : source.count
        let reps = source.compactMap(\.reps)
        targetRepsMin = reps.min()
        targetRepsMax = reps.max()
        let holds = source.compactMap(\.holdSeconds)
        targetHoldMin = holds.min()
        targetHoldMax = holds.max()
        targetWeightKg = source.compactMap(\.weightKg).max()
        targetRpe = source.compactMap(\.rpe).max()
        restSeconds = source.compactMap(\.restSeconds).first
        progressionTarget = ""
        notes = workoutExercise.notes
    }
}

extension Workout {
    /// This saved workout as a single plan day (create-plan-from-workout).
    func asPlanDay() -> PlanDayInput {
        PlanDayInput(
            id: newId(),
            week: nil,
            name: title.isEmpty ? String(localized: "Trening") : title,
            notes: "",
            exercises: exercises.map(PlanExerciseInput.init)
        )
    }
}
