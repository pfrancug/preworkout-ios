import Foundation

extension APIClient {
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
        if await queueBehindCreate("PUT", "/exercises/\(seg(exerciseId))/aliases", body: body, key: "exercise-aliases:" + exerciseId, exercise: exerciseId) {
            return try optimisticallySavedAliases(aliases, exercise: exerciseId)
        }
        let sent = try await writeOrQueue(
            "PUT", "/exercises/\(seg(exerciseId))/aliases", body: body,
            kind: .exercise, key: "exercise-aliases:" + exerciseId, person: ""
        )
        guard let sent else {
            return try optimisticallySavedAliases(aliases, exercise: exerciseId)
        }
        let exercise: Exercise = try decode(sent)
        invalidate(["exercises"])
        return exercise
    }

    private func optimisticallySavedAliases(_ aliases: [String], exercise exerciseId: String) throws -> Exercise {
        var object = exerciseCacheObject(exerciseId)
        object["aliases"] = aliases
        OptimisticCache.upsertExercise(object, id: exerciseId)
        return try decodeExercise(object)
    }

    /// Exercises this account hid from the live workout picker.
    func hiddenExerciseIds() async throws -> [String] {
        let list: HiddenExercisesResponse = try await get("/exercises/hidden")
        return list.ids
    }

    func setExerciseHidden(_ exerciseId: String, hidden: Bool) async throws {
        let body = try encodeBody(["hidden": hidden])
        if await queueBehindCreate("PUT", "/exercises/\(seg(exerciseId))/hidden", body: body, key: "exercise-hidden:" + exerciseId, exercise: exerciseId) {
            return
        }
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

    /// True when the exercise is still an offline placeholder: its create is
    /// waiting in the outbox, so the server has no such id yet. The write is
    /// then queued behind that create instead of being sent (a PUT on the temp
    /// id would 404); the replay points it at the server id once it exists.
    private func queueBehindCreate(
        _ method: String, _ path: String, body: Data?, key: String, exercise exerciseId: String
    ) async -> Bool {
        guard await Outbox.shared.hasPending(kind: .exercise, person: "", key: "exercise:" + exerciseId) else {
            return false
        }
        await Outbox.shared.enqueue(
            kind: .exercise, person: "", key: key, method: method, path: path, body: body
        )
        return true
    }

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
