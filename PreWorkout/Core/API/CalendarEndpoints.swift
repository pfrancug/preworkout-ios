import Foundation

extension APIClient {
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
}
