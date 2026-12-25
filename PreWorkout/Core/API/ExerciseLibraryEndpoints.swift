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
        // The app chooses the id, so workouts saved offline can already use it and
        // a repeated create returns the stored exercise. Older servers ignore it
        // and answer with their own id (see `OutboxRules.settled`).
        let clientId = "custom-" + newId()
        var stamped = input
        stamped.clientId = clientId
        let body = try encodeBody(stamped)
        let sent = try await writeOrQueue(
            "POST", "/exercises", body: body,
            kind: .exercise, key: "exercise:" + clientId, person: ""
        )
        return try savedExercise(sent, id: clientId, body: body)
    }

    func updateExercise(_ exerciseId: String, _ input: ExerciseInput) async throws -> Exercise {
        let body = try encodeBody(input)
        let sent = try await writeOrQueue(
            "PUT", "/exercises/\(seg(exerciseId))", body: body,
            kind: .exercise, key: "exercise:" + exerciseId, person: ""
        )
        return try savedExercise(sent, id: exerciseId, body: body)
    }

    func saveAliases(_ aliases: [String], exercise exerciseId: String) async throws -> Exercise {
        let body = try encodeBody(["aliases": aliases])
        // Own key, not "exercise:<id>": a pending update must not be replaced
        // by (or replace) the aliases save — both replay in order.
        let sent = try await writeOrQueue(
            "PUT", "/exercises/\(seg(exerciseId))/aliases", body: body,
            kind: .exercise, key: "exercise-aliases:" + exerciseId, person: ""
        )
        return try savedExercise(sent, id: exerciseId, body: body)
    }

    /// Exercises this account hid from the live workout picker (with changes still waiting to sync).
    func hiddenExerciseIds() async throws -> [String] {
        let list: HiddenExercisesResponse = try await get("/exercises/hidden")
        var ids = list.ids
        for item in await Outbox.shared.pending(kind: .exercise) {
            guard item.path.hasSuffix("/hidden"),
                  let hidden = OutboxRules.object(item.body)?["hidden"] as? Bool else { continue }
            let id = item.path.split(separator: "/").dropFirst().first.map(String.init) ?? ""
            let exerciseId = id.removingPercentEncoding ?? id
            ids.removeAll { $0 == exerciseId }
            if hidden { ids.append(exerciseId) }
        }
        return ids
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
        // The server cannot know about workouts that did not reach it yet.
        let waiting = await Outbox.shared.pending(kind: .workout)
        if waiting.contains(where: { OutboxRules.mentions($0, id: exerciseId) }) {
            throw APIError.http(
                status: 409,
                message: String(localized: "This exercise is used in a workout that is waiting to sync.")
            )
        }
        _ = try await writeOrQueue(
            "DELETE", "/exercises/\(seg(exerciseId))", body: nil,
            kind: .exercise, key: "exercise:" + exerciseId, person: ""
        )
    }

    /// The server's record, or for a queued write the cached exercise it was patched into.
    private func savedExercise(_ sent: Data?, id: String, body: Data) throws -> Exercise {
        if let sent {
            let exercise: Exercise = try decode(sent)
            return exercise
        }
        let cached: [Exercise]? = DiskCache.read("exercises")
        if let exercise = cached?.first(where: { $0.id == id }) { return exercise }
        let object = OptimisticCache.newExercise(id)
            .merging(OutboxRules.object(body) ?? [:]) { _, new in new }
        let exercise: Exercise = try decode(try JSONSerialization.data(withJSONObject: object))
        return exercise
    }
}

private struct HiddenExercisesResponse: Decodable { let ids: [String] }
