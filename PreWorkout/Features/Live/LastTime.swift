import Foundation

/// What was done for an exercise the last time it was trained, read from the
/// saved workouts (cached, so it also works offline).
enum LastTime {
    struct Entry: Equatable {
        let date: String
        let sets: [WorkoutSet]
    }

    /// Saved workouts looked into per exercise before giving up.
    static let searchDepth = 5

    /// Working sets of the exercise on its own (not as part of a combo).
    static func sets(of exerciseId: String, in workout: Workout) -> [WorkoutSet] {
        let match = workout.exercises.first {
            $0.exerciseId == exerciseId && $0.sequence.count <= 1 && !$0.isSession
                && $0.sets.contains { !$0.isWarmup }
        }
        return match?.sets.filter { !$0.isWarmup } ?? []
    }

    /// `wanted` maps exercise id to its name: the workout list only carries
    /// names, which narrows down the workouts worth opening.
    static func load(_ wanted: [String: String], person: String) async -> [String: Entry] {
        guard !wanted.isEmpty,
              let summaries = try? await APIClient.shared.workouts(person: person) else { return [:] }
        let newestFirst = summaries.sorted { $0.date > $1.date }
        var opened: [String: Workout] = [:]
        var found: [String: Entry] = [:]
        for (id, name) in wanted {
            for summary in newestFirst.filter({ $0.exerciseNames.contains(name) }).prefix(searchDepth) {
                if Task.isCancelled { return found }
                if opened[summary.id] == nil {
                    opened[summary.id] = try? await APIClient.shared.workout(summary.id, person: person)
                }
                guard let workout = opened[summary.id] else { continue }
                let sets = sets(of: id, in: workout)
                if sets.isEmpty { continue }
                found[id] = Entry(date: workout.date, sets: sets)
                break
            }
        }
        return found
    }
}

extension LiveSession {
    /// Fills the next set of a not yet started exercise from last time, so it
    /// is ready to confirm. Values from a plan, a repeated workout or the user stay.
    /// False when nothing changed.
    @discardableResult
    mutating func prefill(_ index: Int, from last: [WorkoutSet]) -> Bool {
        guard exercises.indices.contains(index), let first = last.first else { return false }
        let exercise = exercises[index]
        guard exercise.item.sets.isEmpty, exercise.repeatedSets.isEmpty, !exercise.item.isSession,
              exercise.item.sequence.count <= 1, setTimer(ownedBy: exercise.item.id) == nil else { return false }
        let values = last.map { set in
            var set = set
            set.notes = ""
            set.restSeconds = nil
            set.rpe = nil
            set.rir = nil
            return set
        }
        if exercise.pending == WorkoutSet() || exercise.pending == exercise.seededPending {
            exercises[index].repeatedSets = values
            exercises[index].pending = values[0]
            exercises[index].seededPending = nil
            return true
        }
        // A plan gave reps but no weight: take the weight only.
        guard exercise.pending.weightKg == nil, let weight = first.weightKg else { return false }
        exercises[index].pending.weightKg = weight
        return true
    }
}
