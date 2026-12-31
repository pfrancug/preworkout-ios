import Foundation

/// Shows writes in the cached lists before the server's answer is read: a write waiting in the
/// outbox is patched into the cache (and into every fresh server answer, see `APIClient.get`),
/// and a write the server accepted updates the offline copy instead of deleting it.
/// Patched entries have no ETag, so the next read online fetches the full answer.
enum OptimisticCache {
    typealias Object = [String: Any]

    /// Read-modify-write of cache files runs on several tasks.
    private static let lock = NSRecursiveLock()

    static func locked<T>(_ work: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try work()
    }

    /// Cached responses a write changes.
    static func names(_ item: OutboxItem) -> [String] {
        switch item.kind {
        case .diary: return ["diary"]
        case .profile: return ["settings"]
        case .workout: return ["workouts", "workout-" + workoutId(item)]
        case .calendarNote: return ["calendar-notes"]
        case .calendarEntry: return ["calendar-entries"]
        case .goal: return ["goals"]
        case .exercise: return item.path.hasSuffix("/hidden") ? [] : ["exercises"]
        }
    }

    // MARK: Cache files

    /// Patches a queued write into the cache.
    static func apply(_ item: OutboxItem, userId: String) {
        for name in names(item) {
            change(name, userId: userId, person: item.personId) { current in
                // One new activity must not pass for the whole calendar.
                if item.kind == .calendarEntry, current == nil { return nil }
                return patched(current, name: name, with: item)
            }
        }
    }

    /// The server accepted `item`: the cached copy gets the answered record.
    /// Lists that were never loaded stay absent, because one record is not the whole list.
    static func delivered(_ item: OutboxItem, response: Data?, userId: String) {
        for name in names(item) {
            change(name, userId: userId, person: item.personId) { current in
                guard current != nil || name.hasPrefix("workout-") else { return nil }
                return accepted(current, name: name, item: item, response: response)
            }
        }
    }

    /// Changes one cached response; `edit` returns nil to leave no cached copy.
    static func change(_ name: String, userId: String, person: String?, _ edit: (Any?) -> Any?) {
        guard DiskCache.currentUserId() == userId else { return }
        let key = DiskCache.Key(userId: userId, personId: person, name: name)
        locked {
            let current = DiskCache.readRaw(key).flatMap { json($0.data) }
            if let value = edit(current) {
                if let data = data(value) { DiskCache.writeRaw(key, etag: nil, data: data) }
            } else if current != nil {
                DiskCache.remove(key)
            }
        }
    }

    /// A server answer with the writes that still wait patched in.
    static func overlay(_ data: Data, name: String, items: [OutboxItem]) -> Data {
        guard !items.isEmpty else { return data }
        var value = json(data)
        for item in items { value = patched(value, name: name, with: item) }
        return value.flatMap(Self.data) ?? data
    }

    /// Stores a ranged calendar answer in the offline copy. Returns the merged copy,
    /// nil when there is nothing to store it in.
    static func storeCalendar(
        _ answer: Data, from: String, to: String, pending: [OutboxItem], key: DiskCache.Key
    ) -> Data? {
        var stored: Data?
        change(key.name, userId: key.userId, person: key.personId) { current in
            guard let merged = calendarWindow(answer, into: current, from: from, to: to, pending: pending) else {
                return current
            }
            stored = data(merged)
            return merged
        }
        return stored
    }

    private static func json(_ data: Data) -> Any? {
        try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    private static func data(_ value: Any) -> Data? {
        guard value is NSNull || JSONSerialization.isValidJSONObject(value) else { return nil }
        return try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
    }

    // MARK: Patches

    /// `current` cached value of `name` as it looks once the server has `item`.
    static func patched(_ current: Any?, name: String, with item: OutboxItem) -> Any? {
        let body = OutboxRules.object(item.body) ?? [:]
        switch item.kind {
        case .diary:
            var rows: [Object] = (current as? [Object]) ?? []
            for patch in OutboxRules.diaryPatches(item) { rows = diary(rows, patch: patch) }
            return rows
        case .profile:
            return ((current as? Object) ?? [:]).merging(body) { _, new in new }
        case .goal:
            let removed = ["kcal", "protein", "fat", "carbs"].allSatisfy { body[$0] == nil || body[$0] is NSNull }
            return removed ? (NSNull() as Any) : (body as Any)
        case .exercise:
            return exercises((current as? [Object]) ?? [], item: item, body: body)
        case .workout:
            let id = workoutId(item)
            if name == "workouts" { return workouts((current as? [Object]) ?? [], id: id, item: item, body: body) }
            return item.method == "DELETE" ? nil : body
        case .calendarNote:
            var notes = (current as? [String: String]) ?? [:]
            let note = (body["note"] as? String) ?? ""
            notes[lastSegment(item.path)] = note.isEmpty ? nil : note
            return notes
        case .calendarEntry:
            return calendar((current as? [String: [String: Object]]) ?? [:], item: item, body: body)
        }
    }

    /// Like `patched`, but with the record the server answered with.
    static func accepted(_ current: Any?, name: String, item: OutboxItem, response: Data?) -> Any? {
        let answer = response.flatMap(json)
        switch item.kind {
        case .diary:
            let rows: [Object] = (answer as? [Object]) ?? (answer as? Object).map { [$0] } ?? []
            guard !rows.isEmpty, rows.allSatisfy({ $0["date"] is String }) else { break }
            var list: [Object] = (current as? [Object]) ?? []
            for row in rows {
                if let index = diaryIndex(list, of: row) { list[index] = row } else { list.append(row) }
            }
            return list
        case .exercise where item.method != "DELETE":
            guard let record = answer as? Object, let id = record["id"] as? String else { break }
            var list = (current as? [Object]) ?? []
            // An older server ignores the id the app chose.
            if let tempId = OutboxRules.tempExerciseId(item), tempId != id {
                list.removeAll { ($0["id"] as? String) == tempId }
            }
            return upserted(list, record, id: id)
        case .workout where item.method != "DELETE" && name != "workouts":
            if let record = answer as? Object, record["id"] is String { return record }
        case .calendarEntry where item.method == "POST":
            guard let record = answer as? Object, let id = record["id"] as? String,
                  let date = OutboxRules.object(item.body)?["date"] as? String else { break }
            // An edit that still waits may have moved the placeholder to another day.
            var days = removing(entryId(item), from: (current as? [String: [String: Object]]) ?? [:])
            days[date, default: [:]][id] = record
            return days
        default:
            break
        }
        return patched(current, name: name, with: item)
    }

    // MARK: Diary

    /// The cached row a patch or server row belongs to: same id, same client UUID,
    /// or the latest row of the day (the one the server merges into).
    private static func diaryIndex(_ rows: [Object], of row: Object) -> Int? {
        let id = (row["id"] as? Int) ?? 0
        if id > 0, let index = rows.firstIndex(where: { ($0["id"] as? Int) == id }) { return index }
        if let uuid = SyncConflict.normalizedClientUuid(row["clientUuid"] as? String),
           let index = rows.firstIndex(where: {
               SyncConflict.normalizedClientUuid($0["clientUuid"] as? String) == uuid
                   && (id == 0 || (($0["id"] as? Int) ?? 0) == 0)
           }) { return index }
        let day = String(((row["date"] as? String) ?? "").prefix(10))
        return rows.lastIndex {
            // A record with its own server id never replaces another one.
            ($0["date"] as? String)?.hasPrefix(day) == true && (id == 0 || (($0["id"] as? Int) ?? 0) == 0)
        }
    }

    private static func diary(_ rows: [Object], patch: Object) -> [Object] {
        guard let date = patch["date"] as? String else { return rows }
        var rows = rows
        let index = diaryIndex(rows, of: patch)
        var row: Object = index.map { rows[$0] } ?? ["id": patch["id"] ?? 0]
        var patch = patch
        let hasAppWeight = row["weight"] is NSNumber && (row["source"] as? String) != "health"
        if (patch["source"] as? String) == "health", hasAppWeight {
            // An import never overwrites the weight entered in the app.
            let imported = patch["healthWeight"] ?? patch["weight"]
            patch["weight"] = nil
            patch["source"] = nil
            patch["healthWeight"] = imported
        }
        for (key, value) in patch where key != "id" && key != "clientUuid" { row[key] = value }
        row["date"] = date
        if row["clientUuid"] == nil || row["clientUuid"] is NSNull { row["clientUuid"] = patch["clientUuid"] }
        if patch["weight"] is NSNull, let imported = row["healthWeight"] as? NSNumber {
            // Without an app weight the day shows the imported one.
            row["weight"] = imported
            row["source"] = "health"
        }
        if let index { rows[index] = row } else { rows.append(row) }
        return rows
    }

    /// Takes the weight off a day that was never synced; an empty row disappears.
    static func removingUnsyncedWeight(_ rows: [Object], date: String) -> [Object] {
        rows.compactMap { row in
            guard ((row["id"] as? Int) ?? 0) == 0, (row["date"] as? String)?.hasPrefix(date) == true else { return row }
            var row = row
            for field in ["weight", "healthWeight", "source"] { row[field] = nil }
            let hasNutrition = ["kcal", "protein", "fat", "carbs"].contains { row[$0] is NSNumber }
            return hasNutrition ? row : nil
        }
    }

    // MARK: Exercises (shared library, cached without a person)

    /// What the app shows for an exercise the server has not answered with yet.
    static func newExercise(_ id: String) -> Object {
        [
            "id": id, "name": "", "aliases": [String](),
            "modality": "other", "category": "skill",
            "muscles": [String](), "musclesPrimary": [String](), "equipment": [String](),
            "measurement": "reps", "description": "", "variants": [String](), "links": [Object](),
            "isCustom": true, "archived": false,
        ]
    }

    private static func exercises(_ list: [Object], item: OutboxItem, body: Object) -> [Object] {
        let parts = item.path.split(separator: "/").map(String.init)
        let pathId = parts.count > 1 ? parts[1].removingPercentEncoding ?? parts[1] : nil
        guard let id = OutboxRules.tempExerciseId(item) ?? pathId else { return list }
        if item.method == "DELETE" { return list.filter { ($0["id"] as? String) != id } }
        var object = list.first { ($0["id"] as? String) == id } ?? newExercise(id)
        for (key, value) in body where key != "clientId" { object[key] = value }
        return upserted(list, object, id: id)
    }

    private static func upserted(_ list: [Object], _ object: Object, id: String) -> [Object] {
        var list = list
        if let index = list.firstIndex(where: { ($0["id"] as? String) == id }) {
            list[index] = object
        } else {
            list.append(object)
        }
        return list
    }

    // MARK: Workouts

    private static func workoutId(_ item: OutboxItem) -> String {
        String(item.key.dropFirst("workout:".count))
    }

    private static func workouts(_ list: [Object], id: String, item: OutboxItem, body: Object) -> [Object] {
        var list = list
        let index = list.firstIndex { ($0["id"] as? String) == id }
        if item.method == "DELETE" {
            if let index { list.remove(at: index) }
            return list
        }
        var summary: Object = index.map { list[$0] } ?? [
            "planDayName": NSNull(), "planName": NSNull(), "exerciseNames": [String](),
        ]
        let exercises = (body["exercises"] as? [Object]) ?? []
        summary["id"] = id
        summary["date"] = body["date"] ?? summary["date"] ?? ""
        summary["title"] = body["title"] ?? ""
        for field in ["categoryId", "calendarEntryId", "planDayId", "durationMin", "rpe"] {
            summary[field] = body[field] ?? NSNull()
        }
        summary["exerciseCount"] = exercises.count
        var setCount = 0
        for exercise in exercises { setCount += (exercise["sets"] as? [Any])?.count ?? 0 }
        summary["setCount"] = setCount
        if let index { list.remove(at: index) }
        // Newest day first, like the server.
        let date = (summary["date"] as? String) ?? ""
        let position = list.firstIndex { (($0["date"] as? String) ?? "") <= date } ?? list.count
        list.insert(summary, at: index.map { min($0, list.count) } ?? position)
        return list
    }

    // MARK: Calendar

    private static func entryId(_ item: OutboxItem) -> String {
        String(item.key.dropFirst("entry:".count))
    }

    private static func lastSegment(_ path: String) -> String {
        let last = path.split(separator: "/").last.map(String.init) ?? ""
        return last.removingPercentEncoding ?? last
    }

    /// The cached calendar with the answer for `from`...`to` in it: those days are replaced,
    /// the others stay, and the writes that still wait are shown on top.
    static func calendarWindow(
        _ answer: Data, into cached: Any?, from: String, to: String, pending: [OutboxItem]
    ) -> [String: [String: Object]]? {
        guard let server = json(answer) as? [String: [String: Object]] else { return nil }
        // A server that ignores the range answers with everything.
        let isFull = server.keys.contains { $0 < from || $0 > to }
        let known = Set(server.values.flatMap { Array($0.keys) })
        let edited = Set(pending.filter { $0.kind == .calendarEntry && $0.method == "PATCH" }.map(entryId))
        var days = server
        for (date, entries) in (cached as? [String: [String: Object]]) ?? [:] {
            let isAnswered = isFull || (date >= from && date <= to)
            // The server still has an activity that is waiting to move here on its old day.
            let kept = entries.filter { !known.contains($0.key) && (!isAnswered || edited.contains($0.key)) }
            if !kept.isEmpty { days[date, default: [:]].merge(kept) { answered, _ in answered } }
        }
        for item in pending where item.kind == .calendarEntry {
            days = calendar(days, item: item, body: OutboxRules.object(item.body) ?? [:])
        }
        return days
    }

    private static func removing(_ id: String, from days: [String: [String: Object]]) -> [String: [String: Object]] {
        days.mapValues { $0.filter { $0.key != id } }.filter { !$0.value.isEmpty }
    }

    private static func calendar(
        _ days: [String: [String: Object]], item: OutboxItem, body: Object
    ) -> [String: [String: Object]] {
        var days = days
        let id = entryId(item)
        if item.method == "POST" {
            guard let date = body["date"] as? String, var entry = body["entry"] as? Object else { return days }
            entry["id"] = id
            if entry["clientUuid"] == nil { entry["clientUuid"] = id }
            days = removing(id, from: days)
            days[date, default: [:]][id] = entry
            return days
        }
        let patch = item.method == "DELETE" ? nil : body
        for (date, entries) in days {
            guard var entry = entries[id] else { continue }
            guard let patch else {
                days[date]?[id] = nil
                if days[date]?.isEmpty == true { days[date] = nil }
                continue
            }
            for (key, value) in patch where key != "date" {
                let cleared = value is NSNull || (value as? String)?.isEmpty == true
                if cleared { entry.removeValue(forKey: key) } else { entry[key] = value }
            }
            days = removing(id, from: days)
            days[(patch["date"] as? String) ?? date, default: [:]][id] = entry
        }
        return days
    }
}
