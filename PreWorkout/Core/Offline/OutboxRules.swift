import Foundation

/// What to do with a queued write after the server (or the network) answered.
enum OutboxRules {
    enum Outcome {
        /// Applied (or already applied earlier): remove from the queue.
        case delivered
        /// Network or server trouble: keep, try again later.
        case retry
        /// Session expired: keep, wait for sign-in.
        case unauthorized
        /// Rejected by the server (4xx): move to the failed list and tell the user.
        case drop(String)
    }

    /// Numbers a queued body may hold, by JSON key. Anything else must still be finite and below 1e13.
    private static let numberLimits: [String: NumericLimit] = [
        "weight": Limits.bodyWeightKg, "healthWeight": Limits.bodyWeightKg,
        "weightKg": Limits.loadKg, "reps": Limits.reps, "distanceM": Limits.distanceM,
        "rpe": Limits.rpe, "rir": Limits.rir, "attempts": Limits.attempts,
        "durationMin": Limits.sessionMinutes, "durationSeconds": Limits.durationSeconds,
        "holdSeconds": Limits.durationSeconds, "restSeconds": Limits.restSeconds,
        "kcal": Limits.goalKcal, "protein": Limits.goalMacroGrams, "fat": Limits.goalMacroGrams,
        "carbs": Limits.goalMacroGrams,
    ]

    /// False when a queued write carries an absurd or non-finite number (such a
    /// write can never succeed and must not be replayed on every launch).
    static func isSane(_ body: Data?) -> Bool {
        guard let body else { return true }
        guard let object = try? JSONSerialization.jsonObject(with: body) else { return false }
        return isSane(object, key: nil)
    }

    private static func isSane(_ value: Any, key: String?) -> Bool {
        if let dictionary = value as? [String: Any] {
            return dictionary.allSatisfy { isSane($0.value, key: $0.key) }
        }
        if let array = value as? [Any] {
            return array.allSatisfy { isSane($0, key: key) }
        }
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            let x = number.doubleValue
            guard x.isFinite, abs(x) < 1e13 else { return false }
            if let key, let limit = numberLimits[key], x != 0 { return limit.contains(x) }
        }
        return true
    }

    static var rejectedNumberMessage: String {
        String(localized: "The change contained an invalid number and was not saved.")
    }

    static func isNetworkError(_ error: Error) -> Bool {
        if error is URLError { return true }
        return (error as NSError).domain == NSURLErrorDomain
    }

    /// Network failures and temporary HTTP errors (503, 5xx, 408, 429).
    static func isRetryable(_ error: Error) -> Bool {
        if isNetworkError(error) || error is KeychainError { return true }
        if case APIError.http(let status, let message) = error {
            return APIError.isTransientStatus(status) || APIError.looksLikeDriverMessage(message)
        }
        return false
    }

    static func classify(_ error: Error, method: String) -> Outcome {
        if isRetryable(error) { return .retry }
        switch error {
        case APIError.unauthorized:
            return .unauthorized
        case APIError.http(let status, let message):
            if status == 401 { return .unauthorized }
            if status >= 500 || status == 408 || status == 425 || status == 429 { return .retry }
            // Deleting something that is already gone is a success.
            if status == 404 && method == "DELETE" { return .delivered }
            return .drop(APIError.safeMessage(status: status, message: message))
        default:
            return .retry
        }
    }

    /// False only when the request certainly never left the phone.
    static func mayHaveReachedServer(_ error: Error) -> Bool {
        if error is KeychainError { return false }
        let ns = error as NSError
        guard ns.domain == NSURLErrorDomain else { return true }
        switch ns.code {
        case NSURLErrorNotConnectedToInternet, NSURLErrorCannotFindHost,
             NSURLErrorCannotConnectToHost, NSURLErrorDNSLookupFailed,
             NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff,
             NSURLErrorCallIsActive:
            return false
        default:
            return true
        }
    }

    /// What a retryable failure means for the rest of the queue.
    enum RetryScope: Equatable {
        /// No connection or rate limit: nothing else will get through now.
        case everything
        /// This write only. `counts`: the server itself failed on it; otherwise
        /// (503, timeout) it counts only if other writes went through.
        case item(counts: Bool)
    }

    /// Failures after which a write moves to the failed list.
    static let maxFailures = 12

    static func retryScope(_ error: Error) -> RetryScope {
        if error is KeychainError { return .everything }
        if case APIError.noServer = error { return .everything }
        if isNetworkError(error) {
            return (error as NSError).code == NSURLErrorTimedOut ? .item(counts: false) : .everything
        }
        if case APIError.http(let status, let message) = error {
            if status == 429 { return .everything }
            let temporary = [408, 425, 502, 503, 504].contains(status)
                || APIError.looksLikeDriverMessage(message)
            return .item(counts: !temporary)
        }
        return .item(counts: true)
    }

    /// How a new write coalesces with the pending write of the same logical entity.
    enum CoalesceResult {
        /// Pending create + delete: neither write reaches the server.
        case cancelBoth
        /// Single queued item to store in place of the pending one.
        case merged(OutboxItem)
        /// The pending write may already be on the server: send the new one after it.
        case follow
    }

    /// Coalescence rule: a pending create (POST) that was never sent absorbs a
    /// later PUT/PATCH for the same entity and stays a POST on the create path;
    /// PUT carries the full body, PATCH fields are merged into it. A create that
    /// was sent stays as it is, because the server answers a repeat with the
    /// stored record and would ignore the merged fields. Diary bodies are partial
    /// patches, so their fields are merged. Anything else replaces method/path/body.
    static func coalesce(existing: OutboxItem, method: String, path: String, body: Data?) -> CoalesceResult {
        var merged = existing
        if existing.method == "POST" {
            if existing.attempted { return .follow }
            if method == "DELETE" { return .cancelBoth }
            merged.body = mergedCreateBody(existing.body, incoming: body, method: method)
            return .merged(merged)
        }
        if existing.kind == .diary, existing.method == method, existing.path == path {
            // Same client UUID with other content would be flagged as a conflict.
            if existing.attempted, object(existing.body)?["clientUuid"] is String { return .follow }
            merged.body = mergedDiaryBody(existing.body, incoming: body)
            return .merged(merged)
        }
        merged.method = method
        merged.path = path
        // A later edit does not repeat the day an earlier one moved the activity to.
        merged.body = existing.kind == .calendarEntry && existing.method == "PATCH" && method == "PATCH"
            ? mergedPatchBody(existing.body, incoming: body)
            : body
        return .merged(merged)
    }

    /// The queue with `write` added: combined with the last pending write of the
    /// same entity, or appended. `inFlight` is being sent right now.
    static func enqueued(_ queue: [OutboxItem], _ write: OutboxItem, inFlight: String? = nil) -> [OutboxItem] {
        var queue = queue
        var write = write
        // A clock set back must not move the new write before the older ones.
        if let latest = queue.map(\.createdAt).max(), write.createdAt <= latest {
            write.createdAt = latest.addingTimeInterval(0.001)
        }
        guard let index = queue.lastIndex(where: { sameEntity($0, write) }) else {
            queue.append(write)
            return queue
        }
        let existing = queue[index]
        let result: CoalesceResult = existing.id == inFlight
            ? .follow
            : coalesce(existing: existing, method: write.method, path: write.path, body: write.body)
        switch result {
        case .cancelBoth:
            queue.remove(at: index)
            if let tempId = tempExerciseId(existing) {
                queue.removeAll { $0.kind == .exercise && $0.path.hasPrefix("/exercises/\(seg(tempId))/") }
            }
        case .merged(let merged):
            queue[index] = merged
            queue[index].failures = 0
        case .follow:
            queue.append(following(existing, write))
        }
        return queue
    }

    /// `write` as it must be sent after `existing` reached the server.
    private static func following(_ existing: OutboxItem, _ write: OutboxItem) -> OutboxItem {
        var write = write
        if write.kind == .diary, var body = object(write.body), body["clientUuid"] != nil {
            // Without an identity the server merges into the row of that day.
            body["clientUuid"] = nil
            write.body = data(body)
        }
        if existing.method == "POST", write.method == "POST", write.kind == .workout {
            // A repeated create returns the stored workout; the newer content needs an update.
            write.method = "PUT"
            write.path += "/" + seg(String(write.key.dropFirst("workout:".count)))
        }
        return write
    }

    static func sameEntity(_ a: OutboxItem, _ b: OutboxItem) -> Bool {
        a.kind == b.kind && a.personId == b.personId && a.key == b.key
    }

    /// True when `item` must wait for `other`: same entity, same diary day, or
    /// it uses an exercise that `other` creates.
    static func depends(_ item: OutboxItem, on other: OutboxItem) -> Bool {
        if sameEntity(item, other) { return true }
        if let tempId = tempExerciseId(other), mentions(item, id: tempId) { return true }
        if item.kind == .diary, other.kind == .diary, item.personId == other.personId {
            return !diaryDates(item).isDisjoint(with: diaryDates(other))
        }
        return false
    }

    static func mentions(_ item: OutboxItem, id: String) -> Bool {
        if item.path.contains(seg(id)) { return true }
        return item.body?.range(of: Data(id.utf8)) != nil
    }

    private static func diaryDates(_ item: OutboxItem) -> Set<String> {
        Set(diaryPatches(item).compactMap { ($0["date"] as? String).map { String($0.prefix(10)) } })
    }

    /// The day patches of a diary write (single or batch body).
    static func diaryPatches(_ item: OutboxItem) -> [[String: Any]] {
        guard let body = object(item.body) else { return [] }
        return (body["entries"] as? [[String: Any]]) ?? [body]
    }

    /// True when `write` makes the rejected `failed` write of the same entity pointless.
    static func supersedes(_ write: OutboxItem, _ failed: OutboxItem) -> Bool {
        guard sameEntity(write, failed), failed.method != "POST" else { return false }
        guard write.kind == .diary || write.method == "PATCH" else { return true }
        let identity: Set<String> = ["id", "date", "clientUuid"]
        let old = Set((object(failed.body) ?? [:]).keys).subtracting(identity)
        return old.isSubset(of: Set((object(write.body) ?? [:]).keys))
    }

    // MARK: JSON bodies

    static func object(_ body: Data?) -> [String: Any]? {
        body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
    }

    static func data(_ object: [String: Any]) -> Data? {
        try? JSONSerialization.data(withJSONObject: object)
    }

    /// A queued workout with texts over the server's limits (written by an older version)
    /// would be refused every time: the texts are cut, the rest stays as it is.
    static func repaired(_ item: OutboxItem) -> OutboxItem {
        guard item.kind == .workout, item.method != "DELETE", var body = object(item.body) else { return item }
        var changed = false
        func cut(_ object: inout [String: Any], _ key: String, _ limit: Int) {
            guard let text = object[key] as? String, text.utf16.count > limit else { return }
            object[key] = text.cappedForServer(limit)
            changed = true
        }
        cut(&body, "title", WorkoutTextLimits.title)
        cut(&body, "notes", WorkoutTextLimits.notes)
        if var exercises = body["exercises"] as? [[String: Any]] {
            for i in exercises.indices {
                cut(&exercises[i], "variant", WorkoutTextLimits.variant)
                cut(&exercises[i], "notes", WorkoutTextLimits.exerciseNotes)
                guard var sets = exercises[i]["sets"] as? [[String: Any]] else { continue }
                for j in sets.indices {
                    cut(&sets[j], "notes", WorkoutTextLimits.setNotes)
                    cut(&sets[j], "assistanceNote", WorkoutTextLimits.assistanceNote)
                }
                exercises[i]["sets"] = sets
            }
            body["exercises"] = exercises
        }
        guard changed, let shorter = data(body) else { return item }
        var repaired = item
        repaired.body = shorter
        return repaired
    }

    /// Fields of the newer patch win; the others stay.
    private static func mergedPatchBody(_ existing: Data?, incoming: Data?) -> Data? {
        guard let target = object(existing), let patch = object(incoming) else { return incoming ?? existing }
        return data(target.merging(patch) { _, new in new }) ?? incoming
    }

    /// Fields of the newer patch win; the record keeps its first client UUID.
    private static func mergedDiaryBody(_ existing: Data?, incoming: Data?) -> Data? {
        guard var target = object(existing), let patch = object(incoming) else { return incoming ?? existing }
        for (key, value) in patch where key != "clientUuid" || target[key] == nil { target[key] = value }
        return data(target) ?? incoming
    }

    /// Takes the body weight out of the unsent writes of a day the server does
    /// not know yet; a write with nothing else in it is removed. When a write may
    /// already be on the server, a clearing patch is queued behind it.
    static func cancellingDiaryWeight(
        _ queue: [OutboxItem], date: String, person: String, path: String, inFlight: String? = nil
    ) -> [OutboxItem] {
        let key = "diary:" + date
        var result: [OutboxItem] = []
        var mayBeStored = false
        for item in queue {
            guard item.kind == .diary, item.personId == person, item.key == key,
                  var body = object(item.body), body["weight"] != nil || body["healthWeight"] != nil
            else { result.append(item); continue }
            if item.attempted || item.id == inFlight {
                mayBeStored = true
                result.append(item)
                continue
            }
            for field in ["weight", "healthWeight", "source"] { body[field] = nil }
            guard !Set(body.keys).isSubset(of: ["id", "date", "clientUuid"]) else { continue }
            var kept = item
            kept.body = data(body)
            result.append(kept)
        }
        guard mayBeStored else { return result }
        let clear = OutboxItem(
            id: newId(), kind: .diary, personId: person, key: key, method: "PUT", path: path,
            body: data(["date": date, "weight": NSNull(), "healthWeight": NSNull(), "source": "app"]),
            createdAt: Date()
        )
        return enqueued(result, clear, inFlight: inFlight)
    }

    /// Body for a create absorbing a later update. Calendar creates wrap the
    /// entry (`{"date": ..., "entry": {...}}`, nil fields omitted), so a PATCH
    /// null removes the entry field rather than writing it into the create. The day
    /// stands next to the entry.
    private static func mergedCreateBody(_ existing: Data?, incoming: Data?, method: String) -> Data? {
        guard method == "PATCH" else {
            // The full update does not carry the id the create chose.
            guard let clientId = object(existing)?["clientId"], var full = object(incoming),
                  full["clientId"] == nil else { return incoming }
            full["clientId"] = clientId
            return data(full) ?? incoming
        }
        guard let existing, let incoming,
              var target = (try? JSONSerialization.jsonObject(with: existing)) as? [String: Any],
              let patch = (try? JSONSerialization.jsonObject(with: incoming)) as? [String: Any]
        else { return existing ?? incoming }
        if var entry = target["entry"] as? [String: Any] {
            for (key, value) in patch {
                if key == "date" {
                    target["date"] = value
                } else if value is NSNull {
                    entry.removeValue(forKey: key)
                } else {
                    entry[key] = value
                }
            }
            target["entry"] = entry
        } else {
            for (key, value) in patch { target[key] = value }
        }
        return (try? JSONSerialization.data(withJSONObject: target)) ?? existing
    }

    // MARK: Replay order and temp ids

    /// Temp id of a queued create (`exercise:<tempId>`): the placeholder id an
    /// offline-created exercise stands in with until its POST replays.
    static func tempExerciseId(_ item: OutboxItem) -> String? {
        guard item.kind == .exercise, item.method == "POST", item.key.hasPrefix("exercise:") else { return nil }
        return String(item.key.dropFirst("exercise:".count))
    }

    /// Id of the record a create answered with (additive decode: only needs `id`).
    static func createdId(in response: Data?) -> String? {
        guard let response,
              let object = try? JSONSerialization.jsonObject(with: response) as? [String: Any],
              let id = object["id"] as? String, !id.isEmpty
        else { return nil }
        return id
    }

    /// The order writes replay in: queue order, but a create (POST) goes before
    /// anything queued in the same instant, because a dependent write (aliases,
    /// hidden, update) needs the created record to exist on the server.
    static func replayOrder(_ items: [OutboxItem]) -> [OutboxItem] {
        items.sorted { a, b in
            if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
            return (a.method == "POST" ? 0 : 1) < (b.method == "POST" ? 0 : 1)
        }
    }

    /// Points every write that still uses a create's temp id at the id the
    /// server assigned: exercise paths, and ids inside workout and exercise bodies.
    static func remap(_ items: [OutboxItem], tempId: String, serverId: String) -> [OutboxItem] {
        guard !tempId.isEmpty, !serverId.isEmpty, tempId != serverId else { return items }
        let from = "/exercises/" + seg(tempId)
        let to = "/exercises/" + seg(serverId)
        return items.map { item in
            guard item.kind == .exercise || item.kind == .workout else { return item }
            var remapped = item
            if item.kind == .exercise, item.path == from || item.path.hasPrefix(from + "/") {
                remapped.path = to + item.path.dropFirst(from.count)
            }
            if item.body?.range(of: Data(tempId.utf8)) != nil, let body = object(item.body),
               let replaced = replacing(tempId, with: serverId, in: body) as? [String: Any] {
                remapped.body = data(replaced) ?? item.body
            }
            return remapped
        }
    }

    private static func replacing(_ from: String, with to: String, in value: Any) -> Any {
        if let text = value as? String { return text == from ? to : text }
        if let array = value as? [Any] { return array.map { replacing(from, with: to, in: $0) } }
        if let dictionary = value as? [String: Any] {
            return dictionary.mapValues { replacing(from, with: to, in: $0) }
        }
        return value
    }

    /// The queue after `item` reached the server, and the id change it caused.
    static func settled(
        _ queue: [OutboxItem], delivered item: OutboxItem, response: Data?
    ) -> (queue: [OutboxItem], remapped: (from: String, to: String)?) {
        let rest = queue.filter { $0.id != item.id }
        guard let tempId = tempExerciseId(item), let serverId = createdId(in: response), tempId != serverId else {
            return (rest, nil)
        }
        return (remap(rest, tempId: tempId, serverId: serverId), (from: tempId, to: serverId))
    }
}
