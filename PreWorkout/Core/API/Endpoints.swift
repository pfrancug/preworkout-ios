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
        let saved: NutritionGoal? = try await send("PUT", personPath(id) + "/goals", body: goal)
        invalidate(["goals", "goals-history"], person: id)
        return saved
    }

    func diary(person id: String) async throws -> [DiaryRow] {
        try await get(personPath(id) + "/diary", cache: cacheKey("diary", person: id))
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
        let rows: [DiaryRow] = try await send(
            "PUT",
            personPath(person) + "/diary/entries/batch",
            body: Body(entries: patches)
        )
        invalidate(["diary"], person: person)
        return rows
    }

    func upsertDiaryPatch(_ patch: DiaryWeightPatch, person: String) async throws -> DiaryRow {
        let body = try encodeBody(patch)
        let sent = try await writeOrQueue(
            "PUT", personPath(person) + "/diary/entries", body: body,
            kind: .diary, key: "diary:" + patch.date, person: person
        )
        guard let sent else {
            OptimisticCache.diary(patch, person: person)
            return DiaryRow(
                id: patch.id ?? 0,
                date: patch.date,
                weight: patch.weight,
                source: patch.source ?? .app,
                healthWeight: patch.healthWeight
            )
        }
        let row: DiaryRow = try decode(sent)
        invalidate(["diary"], person: person)
        return row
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
            return try await get(path)
        }
        return try await get(path, cache: cacheKey("calendar-entries", person: id))
    }

    func calendarNotes(person id: String) async throws -> [String: String] {
        try await get(personPath(id) + "/calendar/notes", cache: cacheKey("calendar-notes", person: id))
    }

    func createCalendarEntry(date: String, entry: CalendarEntryInput, person id: String) async throws -> CalendarEntry {
        struct Body: Encodable {
            let date: String
            let entry: CalendarEntryInput
        }
        let created: CalendarEntry = try await send(
            "POST",
            personPath(id) + "/calendar/entries",
            body: Body(date: date, entry: entry)
        )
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

    /// Live workout left in the server drafts table (`workout` / `live-session`); nil when none or unreadable.
    func liveDraft(person id: String) async throws -> LiveDraft? {
        try await get(personPath(id) + "/drafts/workout/" + LiveSession.draftKey)
    }

    func deleteLiveDraft(person id: String) async throws {
        try await sendNoContent("DELETE", personPath(id) + "/drafts/workout/" + LiveSession.draftKey)
    }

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
        let exercise: Exercise = try await send("POST", "/exercises", body: input)
        invalidate(["exercises"])
        return exercise
    }

    func updateExercise(_ exerciseId: String, _ input: ExerciseInput) async throws -> Exercise {
        let exercise: Exercise = try await send("PUT", "/exercises/\(seg(exerciseId))", body: input)
        invalidate(["exercises"])
        return exercise
    }

    func saveAliases(_ aliases: [String], exercise exerciseId: String) async throws -> Exercise {
        let exercise: Exercise = try await send("PUT", "/exercises/\(seg(exerciseId))/aliases", body: ["aliases": aliases])
        invalidate(["exercises"])
        return exercise
    }

    /// Exercises this account hid from the live workout picker.
    func hiddenExerciseIds() async throws -> [String] {
        let list: HiddenExercisesResponse = try await get("/exercises/hidden")
        return list.ids
    }

    func setExerciseHidden(_ exerciseId: String, hidden: Bool) async throws {
        let _: HiddenExerciseState = try await send("PUT", "/exercises/\(seg(exerciseId))/hidden", body: ["hidden": hidden])
    }

    /// Only unused custom exercises can be deleted (409 otherwise: archive instead).
    func deleteExercise(_ exerciseId: String) async throws {
        try await sendNoContent("DELETE", "/exercises/\(seg(exerciseId))")
        invalidate(["exercises"])
    }
}

private struct HiddenExercisesResponse: Decodable { let ids: [String] }
private struct HiddenExerciseState: Decodable { let hidden: Bool }
