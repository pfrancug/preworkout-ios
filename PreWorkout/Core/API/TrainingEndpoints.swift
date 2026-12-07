import Foundation

extension APIClient {
    // MARK: Workouts

    func workouts(person id: String) async throws -> [WorkoutSummary] {
        try await get(personPath(id) + "/workouts", cache: cacheKey("workouts", person: id))
    }

    func workout(_ workoutId: String, person id: String) async throws -> Workout {
        try await get(personPath(id) + "/workouts/\(seg(workoutId))", cache: cacheKey("workout-\(workoutId)", person: id))
    }

    func createWorkout(_ input: WorkoutInput, person id: String) async throws -> Workout {
        let body = try encodeBody(input)
        let sent = try await writeOrQueue(
            "POST", personPath(id) + "/workouts", body: body,
            kind: .workout, key: "workout:" + input.id, person: id
        )
        guard let sent else {
            OptimisticCache.workout(input, body: body, person: id)
            return Workout(input)
        }
        let workout: Workout = try decode(sent)
        invalidate(["workouts"], person: id)
        return workout
    }

    func invalidate(_ names: [String], person: String? = nil) {
        for name in names {
            if let key = cacheKey(name, person: person) { DiskCache.remove(key) }
        }
    }

    func updateWorkout(_ workoutId: String, _ input: WorkoutInput, person id: String) async throws -> Workout {
        let body = try encodeBody(input)
        let sent = try await writeOrQueue(
            "PUT", personPath(id) + "/workouts/\(seg(workoutId))", body: body,
            kind: .workout, key: "workout:" + workoutId, person: id
        )
        guard let sent else {
            OptimisticCache.workout(input, body: body, person: id)
            return Workout(input)
        }
        let workout: Workout = try decode(sent)
        invalidate(["workouts", "workout-\(workoutId)"], person: id)
        return workout
    }

    func deleteWorkout(_ workoutId: String, person id: String) async throws {
        let sent = try await writeOrQueue(
            "DELETE", personPath(id) + "/workouts/\(seg(workoutId))", body: nil,
            kind: .workout, key: "workout:" + workoutId, person: id
        )
        if sent != nil {
            invalidate(["workouts", "workout-\(workoutId)"], person: id)
        } else {
            OptimisticCache.removeWorkout(workoutId, person: id)
        }
    }

    // MARK: Training plans

    func plans(person id: String) async throws -> [TrainingPlanSummary] {
        try await get(personPath(id) + "/plans", cache: cacheKey("plans", person: id))
    }

    func plan(_ planId: String, person id: String) async throws -> TrainingPlan {
        try await get(personPath(id) + "/plans/\(seg(planId))", cache: cacheKey("plan-\(planId)", person: id))
    }

    /// The body carries a client-generated id, so a retried create does not
    /// duplicate the plan. Plain send (no outbox kind for plans yet): a
    /// failed save is reported to the user and the editor stays open.
    func createPlan(_ input: TrainingPlanInput, person id: String) async throws -> TrainingPlan {
        let plan: TrainingPlan = try await send("POST", personPath(id) + "/plans", body: input)
        invalidate(["plans"], person: id)
        return plan
    }

    func updatePlan(_ planId: String, _ input: TrainingPlanInput, person id: String) async throws -> TrainingPlan {
        let plan: TrainingPlan = try await send("PUT", personPath(id) + "/plans/\(seg(planId))", body: input)
        invalidate(["plans", "plan-\(planId)"], person: id)
        return plan
    }

    func setPlanActive(_ planId: String, active: Bool, person id: String) async throws {
        try await sendNoContent("POST", personPath(id) + "/plans/\(seg(planId))/activate", body: ["active": active])
        invalidate(["plans", "plan-\(planId)"], person: id)
    }

    func deletePlan(_ planId: String, person id: String) async throws {
        try await sendNoContent("DELETE", personPath(id) + "/plans/\(seg(planId))")
        invalidate(["plans", "plan-\(planId)"], person: id)
    }
}
