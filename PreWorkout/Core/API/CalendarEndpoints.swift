import Foundation

extension APIClient {
    // MARK: Calendar

    /// Calendar entries, optionally bounded to an inclusive `YYYY-MM-DD` range
    /// (`?from=&to=`, S17). A ranged answer replaces only its own days in the
    /// offline copy; the caller does the same with the entries it already
    /// holds. With no range the full history is fetched and cached.
    func calendarEntries(person id: String, from: String? = nil, to: String? = nil) async throws -> CalendarEntries {
        var path = personPath(id) + "/calendar/entries"
        if let from, let to {
            path += "?from=\(seg(from))&to=\(seg(to))"
            let fetched = try await calendarRange(path, from: from, to: to, person: id)
            return SyncConflict.dedupeCalendarEntries(fetched)
        }
        let fetched: CalendarEntries = try await get(path, cache: cacheKey("calendar-entries", person: id))
        return SyncConflict.dedupeCalendarEntries(fetched)
    }

    /// The offline copy, or without one the activities that still wait to be sent.
    func cachedCalendarEntries(person id: String) async -> CalendarEntries? {
        guard let key = cacheKey("calendar-entries", person: id) else { return nil }
        if let cached: CalendarEntries = DiskCache.read(key) { return cached }
        let pending = await Outbox.shared.pending(for: key)
        guard !pending.isEmpty,
              let waiting: CalendarEntries = try? decode(
                  OptimisticCache.overlay(Data("{}".utf8), name: key.name, items: pending)
              ) else { return nil }
        return waiting
    }

    /// The range as the user sees it: entries still waiting to sync are included. Without a
    /// connection it comes from the offline copy.
    private func calendarRange(_ path: String, from: String, to: String, person id: String) async throws -> CalendarEntries {
        let key = cacheKey("calendar-entries", person: id)
        do {
            // A write sent while this request runs may be missing from the answer.
            var pending: [OutboxItem] = []
            if let key { pending = await Outbox.shared.pending(for: key) }
            let fetched: CalendarEntries = try await get(path)
            guard let key else { return fetched }
            let answer = try encodeBody(fetched)
            while true {
                // Also a write queued while the copy was being stored.
                let known = pending
                let added = await Outbox.shared.pending(for: key).filter { item in
                    !known.contains { $0.id == item.id && $0.body == item.body }
                }
                pending += added
                guard let stored = OptimisticCache.storeCalendar(
                    answer, from: from, to: to, pending: pending, key: key
                ) else { return fetched }
                let shown = pending
                let isComplete = await Outbox.shared.pending(for: key).allSatisfy { item in
                    shown.contains { $0.id == item.id && $0.body == item.body }
                }
                guard isComplete else { continue }
                let merged: CalendarEntries = try decode(stored)
                return merged.filter { $0.key >= from && $0.key <= to }
            }
        } catch {
            guard OutboxRules.isRetryable(error), !Task.isCancelled, let key,
                  let cached: CalendarEntries = DiskCache.read(key) else { throw error }
            return cached.filter { $0.key >= from && $0.key <= to }
        }
    }

    func calendarNotes(person id: String) async throws -> [String: String] {
        try await get(personPath(id) + "/calendar/notes", cache: cacheKey("calendar-notes", person: id))
    }

    func createCalendarEntry(date: String, entry: CalendarEntryInput, person id: String) async throws -> CalendarEntry {
        struct Body: Encodable {
            let date: String
            let entry: CalendarEntryInput
        }
        // The client UUID stamped into the body becomes the id of the new entry,
        // so an entry added offline keeps its id, and replaying the queued POST
        // deduplicates server-side (same UUID + identical hash).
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
            return created
        }
        let created: CalendarEntry = try decode(sent)
        return created
    }

    func updateCalendarEntry(_ entryId: String, patch: CalendarEntryPatch, person id: String) async throws {
        let body = try encodeBody(patch)
        _ = try await writeOrQueue(
            "PATCH", personPath(id) + "/calendar/entries/\(seg(entryId))", body: body,
            kind: .calendarEntry, key: "entry:" + entryId, person: id
        )
    }

    func deleteCalendarEntry(_ entryId: String, person id: String) async throws {
        _ = try await writeOrQueue(
            "DELETE", personPath(id) + "/calendar/entries/\(seg(entryId))", body: nil,
            kind: .calendarEntry, key: "entry:" + entryId, person: id
        )
    }

    /// An empty note removes the note of that day.
    func saveCalendarNote(date: String, note: String, person id: String) async throws {
        let body = try encodeBody(["note": note])
        _ = try await writeOrQueue(
            "PUT", personPath(id) + "/calendar/notes/\(seg(date))", body: body,
            kind: .calendarNote, key: "note:" + date, person: id
        )
    }
}
