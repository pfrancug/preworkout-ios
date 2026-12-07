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
}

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
