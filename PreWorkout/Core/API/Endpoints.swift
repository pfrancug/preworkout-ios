import Foundation

/// Typed endpoints. Paths mirror `server/routes/*.ts` of the web app.
extension APIClient {
    private func cacheKey(_ name: String, person: String? = nil) -> DiskCache.Key? {
        guard let userId = DiskCache.currentUserId() else { return nil }
        return DiskCache.Key(userId: userId, personId: person, name: name)
    }

    // MARK: Health + auth

    func authSession() async throws -> AuthSession { try await get("/auth/session", cache: cacheKey("session")) }

    func logout() async throws { try await sendNoContent("POST", "/auth/logout") }

    func appleNative(
        identityToken: String,
        authorizationCode: String?,
        nonce: String?,
        fullName: String?,
        link: Bool
    ) async throws -> AppleAuthResponse {
        struct Body: Encodable {
            let identityToken: String
            let authorizationCode: String?
            let nonce: String?
            let fullName: String?
            let link: Bool
        }
        return try await send(
            "POST",
            "/auth/apple/native",
            body: Body(
                identityToken: identityToken,
                authorizationCode: authorizationCode,
                nonce: nonce,
                fullName: fullName,
                link: link
            )
        )
    }

    func deleteAccount() async throws {
        try await sendNoContent("DELETE", "/auth/account", body: ["confirm": true])
    }

    // MARK: People + profile

    func people() async throws -> [Person] { try await get("/people", cache: cacheKey("people")) }

    func personPath(_ id: String) -> String { "/people/\(seg(id))" }

    func settings(person id: String) async throws -> UserSettings {
        try await get(personPath(id) + "/settings", cache: cacheKey("settings", person: id))
    }

    func saveSettings(_ settings: UserSettings, person id: String) async throws {
        let body = try encodeBody(settings)
        let sent = try await writeOrQueue(
            "PUT", personPath(id) + "/settings", body: body, kind: .profile, key: "settings", person: id
        )
        if sent != nil {
            invalidate(["settings"], person: id)
        } else {
            OptimisticCache.settings(body, person: id)
        }
    }

    func categories(person id: String) async throws -> [ActivityCategory] {
        try await get(personPath(id) + "/categories", cache: cacheKey("categories", person: id))
    }

    // MARK: Nutrition goal + body weight

    func goal(person id: String) async throws -> NutritionGoal? {
        try await get(personPath(id) + "/goals", cache: cacheKey("goals", person: id))
    }

    /// Versions oldest first (the server orders by `validFrom`).
    func goalHistory(person id: String) async throws -> [NutritionGoalVersion] {
        try await get(personPath(id) + "/goals/history", cache: cacheKey("goals-history", person: id))
    }

    /// The server answers `null` when the goal was removed (all values nil).
    func saveGoal(_ goal: NutritionGoalInput, person id: String) async throws -> NutritionGoal? {
        let body = try encodeBody(goal)
        let sent = try await writeOrQueue(
            "PUT", personPath(id) + "/goals", body: body, kind: .goal, key: "goal", person: id
        )
        guard let sent else {
            OptimisticCache.goal(goal, body: body, person: id)
            if goal.kcal == nil && goal.protein == nil && goal.fat == nil && goal.carbs == nil { return nil }
            let queuedGoal: NutritionGoal = try decode(body)
            return queuedGoal
        }
        let saved: NutritionGoal? = try decode(sent)
        invalidate(["goals", "goals-history"], person: id)
        return saved
    }

    func diary(person id: String) async throws -> [DiaryRow] {
        let rows: [DiaryRow] = try await get(personPath(id) + "/diary", cache: cacheKey("diary", person: id))
        // Shadow copies of one logical record collapse to one row; divergent
        // flagged twins stay side by side (never overwritten by order).
        return SyncConflict.dedupeDiaryRows(rows)
    }

    /// Latest logged body weight (kg) and its date, from the diary.
    func latestWeight(person id: String) async throws -> (date: String, kg: Double)? {
        let rows = try await diary(person: id)
        return rows
            .filter { $0.hasAnyWeight }
            .max { $0.date < $1.date }
            .map { (String($0.date.prefix(10)), $0.displayWeight ?? 0) }
    }

    func upsertDiaryWeight(
        date: String,
        weight: Double,
        id: Int? = nil,
        person: String
    ) async throws -> DiaryRow {
        try await upsertDiaryPatch(
            DiaryWeightPatch(
                id: (id ?? 0) > 0 ? id : nil,
                date: date,
                weight: weight,
                source: .app,
                includeWeight: true,
                includeHealthWeight: false
            ),
            person: person
        )
    }

    func upsertDiaryWeights(_ patches: [DiaryWeightPatch], person: String) async throws -> [DiaryRow] {
        struct Body: Encodable { let entries: [DiaryWeightPatch] }
        let body = try encodeBody(Body(entries: patches))
        // A fresh key per batch: batches must never coalesce into each other,
        // or dates from an earlier queued batch would be silently dropped.
        let sent = try await writeOrQueue(
            "PUT", personPath(person) + "/diary/entries/batch", body: body,
            kind: .diary, key: "diary-batch:" + newId(), person: person
        )
        guard let sent else {
            for patch in patches { OptimisticCache.diary(patch, person: person) }
            return patches.map { patch in
                DiaryRow(
                    id: patch.id ?? 0,
                    date: patch.date,
                    weight: patch.weight,
                    source: patch.source ?? .app,
                    healthWeight: patch.healthWeight
                )
            }
        }
        let rows: [DiaryRow] = try decode(sent)
        invalidate(["diary"], person: person)
        return rows
    }

    func upsertDiaryPatch(_ patch: DiaryWeightPatch, person: String) async throws -> DiaryRow {
        // A new record gets one stable client UUID before the body is sent or
        // queued: an outbox replay of the same body then deduplicates on the
        // server (same UUID + identical content hash) instead of duplicating
        // or re-flagging. Edits by server id keep the stored UUID server-side.
        var stamped = patch
        if (stamped.id ?? 0) == 0, SyncConflict.normalizedClientUuid(stamped.clientUuid) == nil {
            stamped.clientUuid = newId()
        }
        let body = try encodeBody(stamped)
        let sent = try await writeOrQueue(
            "PUT", personPath(person) + "/diary/entries", body: body,
            kind: .diary, key: "diary:" + stamped.date, person: person
        )
        guard let sent else {
            OptimisticCache.diary(stamped, person: person)
            return DiaryRow(
                id: stamped.id ?? 0,
                date: stamped.date,
                weight: stamped.weight,
                source: stamped.source ?? .app,
                healthWeight: stamped.healthWeight,
                clientUuid: stamped.clientUuid
            )
        }
        let row: DiaryRow = try decode(sent)
        invalidate(["diary"], person: person)
        return row
    }

    /// Manual day nutrition (kcal/protein/fat/carbs) as one `PUT /diary/entries`
    /// patch, sent or queued offline like the weight patch above. Unlike the
    /// Health import patch (`DiaryNutritionPatch`, batch, direct send) the
    /// four fields are always encoded, so an explicit null clears a macro the
    /// user emptied; omitted weight fields keep the day's weight untouched.
    func saveDiaryNutrition(
        id: Int?,
        date: String,
        kcal: Double?,
        protein: Double?,
        fat: Double?,
        carbs: Double?,
        person: String
    ) async throws {
        var patch = DiaryNutritionEntryPatch(
            id: (id ?? 0) > 0 ? id : nil,
            date: date,
            kcal: kcal,
            protein: protein,
            fat: fat,
            carbs: carbs
        )
        // Same stable-UUID rule as the weight patch: only a brand-new record
        // (no server id yet) is stamped, before the body is sent or queued.
        if patch.id == nil, SyncConflict.normalizedClientUuid(patch.clientUuid) == nil {
            patch.clientUuid = newId()
        }
        let body = try encodeBody(patch)
        // A distinct key from the weight patch ("diary:<date>"): the outbox
        // replaces the body of a pending write with the same key, and a weight
        // patch and a nutrition patch for one day must not replace each other.
        let entryKey: String
        if let id, id > 0 {
            entryKey = "diary-nutrition:\(id)"
        } else {
            entryKey = "diary-nutrition:" + date
        }
        let sent = try await writeOrQueue(
            "PUT", personPath(person) + "/diary/entries", body: body,
            kind: .diary, key: entryKey, person: person
        )
        if sent != nil {
            invalidate(["diary"], person: person)
        }
    }

    // MARK: Calendar

    /// Calendar entries, optionally bounded to an inclusive `YYYY-MM-DD` range
    /// (`?from=&to=`, S17). A ranged answer is a subset, so it is not stored
    /// under the full-history DiskCache key; the caller merges it into the
    /// entries it already holds. With no range the full history is fetched
    /// and cached as before.
    func calendarEntries(person id: String, from: String? = nil, to: String? = nil) async throws -> CalendarEntries {
        var path = personPath(id) + "/calendar/entries"
        if let from, let to {
            path += "?from=\(seg(from))&to=\(seg(to))"
            let fetched: CalendarEntries = try await get(path)
            return SyncConflict.dedupeCalendarEntries(fetched)
        }
        let fetched: CalendarEntries = try await get(path, cache: cacheKey("calendar-entries", person: id))
        return SyncConflict.dedupeCalendarEntries(fetched)
    }

    func calendarNotes(person id: String) async throws -> [String: String] {
        try await get(personPath(id) + "/calendar/notes", cache: cacheKey("calendar-notes", person: id))
    }

    func createCalendarEntry(date: String, entry: CalendarEntryInput, person id: String) async throws -> CalendarEntry {
        struct Body: Encodable {
            let date: String
            let entry: CalendarEntryInput
        }
        // The server assigns the id; offline this is a placeholder that the
        // queued POST replaces on the next read (the cache is invalidated then).
        // The placeholder id doubles as the stable client UUID stamped into
        // the body, so replaying the queued POST deduplicates server-side
        // (same UUID + identical hash) instead of creating a second entry.
        let tempId = newId()
        var stampedEntry = entry
        if SyncConflict.normalizedClientUuid(stampedEntry.clientUuid) == nil {
            stampedEntry.clientUuid = tempId
        }
        let body = try encodeBody(Body(date: date, entry: stampedEntry))
        let sent = try await writeOrQueue(
            "POST", personPath(id) + "/calendar/entries", body: body,
            kind: .calendarEntry, key: "entry:" + tempId, person: id
        )
        guard let sent else {
            let created = CalendarEntry(
                id: tempId, type: stampedEntry.type, activityId: stampedEntry.activityId, name: stampedEntry.name,
                icon: stampedEntry.icon, color: stampedEntry.color, time: stampedEntry.time, timeEnd: stampedEntry.timeEnd,
                note: stampedEntry.note, clientUuid: stampedEntry.clientUuid
            )
            OptimisticCache.createCalendarEntry(created, date: date, person: id)
            return created
        }
        let created: CalendarEntry = try decode(sent)
        invalidate(["calendar-entries"], person: id)
        return created
    }

    func updateCalendarEntry(_ entryId: String, patch: CalendarEntryPatch, person id: String) async throws {
        let body = try encodeBody(patch)
        let sent = try await writeOrQueue(
            "PATCH", personPath(id) + "/calendar/entries/\(seg(entryId))", body: body,
            kind: .calendarEntry, key: "entry:" + entryId, person: id
        )
        if sent != nil {
            invalidate(["calendar-entries"], person: id)
        } else {
            OptimisticCache.calendarEntry(entryId, patch: patch, person: id)
        }
    }

    func deleteCalendarEntry(_ entryId: String, person id: String) async throws {
        let sent = try await writeOrQueue(
            "DELETE", personPath(id) + "/calendar/entries/\(seg(entryId))", body: nil,
            kind: .calendarEntry, key: "entry:" + entryId, person: id
        )
        if sent != nil {
            invalidate(["calendar-entries"], person: id)
        } else {
            OptimisticCache.removeCalendarEntry(entryId, person: id)
        }
    }

    /// An empty note removes the note of that day.
    func saveCalendarNote(date: String, note: String, person id: String) async throws {
        let body = try encodeBody(["note": note])
        let sent = try await writeOrQueue(
            "PUT", personPath(id) + "/calendar/notes/\(seg(date))", body: body,
            kind: .calendarNote, key: "note:" + date, person: id
        )
        if sent != nil {
            invalidate(["calendar-notes"], person: id)
        } else {
            OptimisticCache.calendarNote(date: date, note: note, person: id)
        }
    }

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

    private func invalidate(_ names: [String], person: String? = nil) {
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

    // MARK: Exercise library (shared by all people)

    func exercises() async throws -> [Exercise] { try await get("/exercises", cache: cacheKey("exercises")) }

    /// Full-text search (names, aliases, diacritics, typos), best match first.
    func searchExercises(_ query: String, limit: Int = 60) async throws -> [ExerciseRef] {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+?#")
        let q = query.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        return try await get("/exercises/search?q=\(q)&limit=\(limit)")
    }

    func exercise(_ exerciseId: String) async throws -> Exercise {
        try await get("/exercises/\(seg(exerciseId))")
    }

    func createExercise(_ input: ExerciseInput) async throws -> Exercise {
        // The server assigns the id; offline a placeholder id stands in (and
        // keys the queue entry, so a later offline edit/delete of the new
        // exercise coalesces with its pending POST like a workout does).
        let tempId = newId()
        let body = try encodeBody(input)
        let sent = try await writeOrQueue(
            "POST", "/exercises", body: body,
            kind: .exercise, key: "exercise:" + tempId, person: ""
        )
        guard let sent else {
            let object = exerciseObject(input, in: exerciseCacheObject(tempId))
            OptimisticCache.upsertExercise(object, id: tempId)
            return try decodeExercise(object)
        }
        let exercise: Exercise = try decode(sent)
        invalidate(["exercises"])
        return exercise
    }

    func updateExercise(_ exerciseId: String, _ input: ExerciseInput) async throws -> Exercise {
        let body = try encodeBody(input)
        let sent = try await writeOrQueue(
            "PUT", "/exercises/\(seg(exerciseId))", body: body,
            kind: .exercise, key: "exercise:" + exerciseId, person: ""
        )
        guard let sent else {
            let object = exerciseObject(input, in: exerciseCacheObject(exerciseId))
            OptimisticCache.upsertExercise(object, id: exerciseId)
            return try decodeExercise(object)
        }
        let exercise: Exercise = try decode(sent)
        invalidate(["exercises"])
        return exercise
    }

    func saveAliases(_ aliases: [String], exercise exerciseId: String) async throws -> Exercise {
        let body = try encodeBody(["aliases": aliases])
        // Own key, not "exercise:<id>": a pending update must not be replaced
        // by (or replace) the aliases save — both replay in order.
        let sent = try await writeOrQueue(
            "PUT", "/exercises/\(seg(exerciseId))/aliases", body: body,
            kind: .exercise, key: "exercise-aliases:" + exerciseId, person: ""
        )
        guard let sent else {
            var object = exerciseCacheObject(exerciseId)
            object["aliases"] = aliases
            OptimisticCache.upsertExercise(object, id: exerciseId)
            return try decodeExercise(object)
        }
        let exercise: Exercise = try decode(sent)
        invalidate(["exercises"])
        return exercise
    }

    /// Exercises this account hid from the live workout picker.
    func hiddenExerciseIds() async throws -> [String] {
        let list: HiddenExercisesResponse = try await get("/exercises/hidden")
        return list.ids
    }

    func setExerciseHidden(_ exerciseId: String, hidden: Bool) async throws {
        let body = try encodeBody(["hidden": hidden])
        _ = try await writeOrQueue(
            "PUT", "/exercises/\(seg(exerciseId))/hidden", body: body,
            kind: .exercise, key: "exercise-hidden:" + exerciseId, person: ""
        )
    }

    /// Only unused custom exercises can be deleted (409 otherwise: archive instead).
    func deleteExercise(_ exerciseId: String) async throws {
        let sent = try await writeOrQueue(
            "DELETE", "/exercises/\(seg(exerciseId))", body: nil,
            kind: .exercise, key: "exercise:" + exerciseId, person: ""
        )
        if sent != nil {
            invalidate(["exercises"])
        } else {
            OptimisticCache.removeExercise(exerciseId)
        }
    }

    // MARK: Queued exercise values

    /// The cached exercise as a JSON object (minimal defaults when uncached):
    /// the base an offline create/update/aliases save is applied onto, so
    /// fields the input does not carry (aliases, links, source) survive.
    private func exerciseCacheObject(_ exerciseId: String) -> [String: Any] {
        let cachedList: [Exercise]? = DiskCache.read("exercises")
        guard let cached = cachedList?.first(where: { $0.id == exerciseId }) else {
            return [
                "id": exerciseId, "name": "", "aliases": [String](),
                "modality": "other", "category": "skill",
                "muscles": [String](), "musclesPrimary": [String](), "equipment": [String](),
                "family": NSNull(), "difficulty": NSNull(), "measurement": "reps",
                "description": "", "variants": [String](),
                "prevExerciseId": NSNull(), "nextExerciseId": NSNull(),
                "source": NSNull(), "sourceLicense": NSNull(), "links": [Any](),
                "isCustom": true, "archived": false,
            ]
        }
        let links: [[String: Any]] = cached.links.map { link in
            [
                "source": link.source, "type": link.type, "url": link.url,
                "license": link.license ?? NSNull(),
            ]
        }
        return [
            "id": cached.id, "name": cached.name, "aliases": cached.aliases,
            "modality": cached.modality, "category": cached.category,
            "muscles": cached.muscles, "musclesPrimary": cached.musclesPrimary,
            "equipment": cached.equipment,
            "family": cached.family ?? NSNull(), "difficulty": cached.difficulty ?? NSNull(),
            "measurement": cached.measurement, "description": cached.description,
            "variants": cached.variants,
            "prevExerciseId": cached.prevExerciseId ?? NSNull(),
            "nextExerciseId": cached.nextExerciseId ?? NSNull(),
            "source": cached.source ?? NSNull(), "sourceLicense": cached.sourceLicense ?? NSNull(),
            "links": links, "isCustom": cached.isCustom, "archived": cached.archived,
        ]
    }

    /// The input fields applied onto a cached exercise object.
    private func exerciseObject(_ input: ExerciseInput, in object: [String: Any]) -> [String: Any] {
        var object = object
        object["name"] = input.name
        object["modality"] = input.modality
        object["category"] = input.category
        object["muscles"] = input.muscles
        object["musclesPrimary"] = input.musclesPrimary
        object["equipment"] = input.equipment
        object["family"] = input.family ?? NSNull()
        object["difficulty"] = input.difficulty ?? NSNull()
        object["measurement"] = input.measurement
        object["description"] = input.description
        object["variants"] = input.variants
        object["prevExerciseId"] = input.prevExerciseId ?? NSNull()
        object["nextExerciseId"] = input.nextExerciseId ?? NSNull()
        object["archived"] = input.archived
        return object
    }

    private func decodeExercise(_ object: [String: Any]) throws -> Exercise {
        let data = try JSONSerialization.data(withJSONObject: object)
        let exercise: Exercise = try decode(data)
        return exercise
    }
}

private struct HiddenExercisesResponse: Decodable { let ids: [String] }

/// Body of `PUT /diary/entries` for manual day nutrition: the macro fields are
/// always encoded (nil = null = clear), `id` only when the row is known,
/// `clientUuid` only when stamped for a new record (see `saveDiaryNutrition`).
private struct DiaryNutritionEntryPatch: Encodable {
    var id: Int?
    var date: String
    var kcal: Double?
    var protein: Double?
    var fat: Double?
    var carbs: Double?
    var clientUuid: String? = nil

    private enum CodingKeys: String, CodingKey { case id, date, kcal, protein, fat, carbs, clientUuid }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(id, forKey: .id)
        try c.encode(date, forKey: .date)
        try c.encode(kcal, forKey: .kcal)
        try c.encode(protein, forKey: .protein)
        try c.encode(fat, forKey: .fat)
        try c.encode(carbs, forKey: .carbs)
        try c.encodeIfPresent(clientUuid, forKey: .clientUuid)
    }
}
