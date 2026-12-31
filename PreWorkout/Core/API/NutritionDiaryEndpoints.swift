import Foundation

extension APIClient {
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
            if goal.kcal == nil && goal.protein == nil && goal.fat == nil && goal.carbs == nil { return nil }
            let queuedGoal: NutritionGoal = try decode(body)
            return queuedGoal
        }
        let saved: NutritionGoal? = try decode(sent)
        invalidate(["goals-history"], person: id)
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
        return rows
    }

    func upsertDiaryPatch(_ patch: DiaryWeightPatch, person: String) async throws -> DiaryRow {
        let day = String(patch.date.prefix(10))
        let target = diaryTarget(id: patch.id, clientUuid: patch.clientUuid, day: day, person: person)
        var stamped = patch
        stamped.id = target.id
        stamped.clientUuid = target.clientUuid
        let body = try encodeBody(stamped)
        let sent = try await writeOrQueue(
            "PUT", personPath(person) + "/diary/entries", body: body,
            kind: .diary, key: target.key, person: person
        )
        guard let sent else {
            let cached: [DiaryRow] = DiskCache.read("diary", person: person) ?? []
            return cached.last { row in
                if let id = stamped.id { return row.id == id }
                return row.date.hasPrefix(day)
            } ?? DiaryRow(
                id: stamped.id ?? 0,
                date: stamped.date,
                weight: stamped.weight,
                source: stamped.source ?? .app,
                healthWeight: stamped.healthWeight,
                clientUuid: stamped.clientUuid
            )
        }
        let row: DiaryRow = try decode(sent)
        return row
    }

    /// The record a diary write belongs to, and its queue key. Weight and nutrition of a day
    /// share one record, so their queued patches are merged.
    ///
    /// A write without an id goes to the row the day already has: a new client UUID on a
    /// logged day would be kept as a second, conflicting record. Only a new day gets a new
    /// UUID; it stays the same when the outbox repeats the body, so the server deduplicates.
    private func diaryTarget(
        id: Int?, clientUuid: String?, day: String, person: String
    ) -> (id: Int?, clientUuid: String?, key: String) {
        if let id, id > 0 { return (id, clientUuid, "diary-id:\(id)") }
        let key = "diary:" + day
        if let uuid = SyncConflict.normalizedClientUuid(clientUuid) { return (nil, uuid, key) }
        let cached: [DiaryRow] = DiskCache.read("diary", person: person) ?? []
        let sameDay = cached.filter { $0.date.hasPrefix(day) }
        if let known = sameDay.map(\.id).max(), known > 0 { return (known, nil, "diary-id:\(known)") }
        let uuid = sameDay.compactMap { SyncConflict.normalizedClientUuid($0.clientUuid) }.last
        return (nil, uuid ?? newId(), key)
    }

    /// Takes back the body weight of a day that has no server row yet (`DiaryRow.id` 0).
    func cancelQueuedDiaryWrite(date: String, person: String) async {
        let day = String(date.prefix(10))
        await Outbox.shared.cancelDiaryWeight(date: day, person: person, path: personPath(person) + "/diary/entries")
        guard let userId = DiskCache.currentUserId() else { return }
        OptimisticCache.change("diary", userId: userId, person: person) { current in
            (current as? [[String: Any]]).map { OptimisticCache.removingUnsyncedWeight($0, date: day) }
        }
    }

    /// Manual day nutrition (kcal/protein/fat/carbs) as one `PUT /diary/entries`
    /// patch, sent or queued offline like the weight patch above. Unlike the
    /// Health import patch (`DiaryNutritionPatch`, batch, direct send) the
    /// four fields are always encoded, so an explicit null clears a macro the
    /// user emptied; omitted weight fields keep the day's weight untouched.
    /// `clearsEmpty` false leaves empty macros out: for a day whose values the
    /// app could not show, null might erase something the user never saw.
    func saveDiaryNutrition(
        id: Int?,
        date: String,
        kcal: Double?,
        protein: Double?,
        fat: Double?,
        carbs: Double?,
        clearsEmpty: Bool = true,
        person: String
    ) async throws {
        let day = String(date.prefix(10))
        let target = diaryTarget(id: id, clientUuid: nil, day: day, person: person)
        let body = try encodeBody(DiaryNutritionEntryPatch(
            id: target.id,
            date: day,
            kcal: kcal,
            protein: protein,
            fat: fat,
            carbs: carbs,
            clientUuid: target.clientUuid,
            clearsEmpty: clearsEmpty
        ))
        _ = try await writeOrQueue(
            "PUT", personPath(person) + "/diary/entries", body: body,
            kind: .diary, key: target.key, person: person
        )
    }
}

/// Body of `PUT /diary/entries` for manual day nutrition: the macro fields are
/// always encoded (nil = null = clear) unless `clearsEmpty` is off, `id` only
/// when the row is known,
/// `clientUuid` only when stamped for a new record (see `saveDiaryNutrition`).
private struct DiaryNutritionEntryPatch: Encodable {
    var id: Int?
    var date: String
    var kcal: Double?
    var protein: Double?
    var fat: Double?
    var carbs: Double?
    var clientUuid: String? = nil
    var clearsEmpty = true

    private enum CodingKeys: String, CodingKey { case id, date, kcal, protein, fat, carbs, clientUuid }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(id, forKey: .id)
        try c.encode(date, forKey: .date)
        let macros: [(CodingKeys, Double?)] = [(.kcal, kcal), (.protein, protein), (.fat, fat), (.carbs, carbs)]
        for (key, value) in macros where clearsEmpty || value != nil {
            try c.encode(value, forKey: key)
        }
        try c.encodeIfPresent(clientUuid, forKey: .clientUuid)
    }
}
