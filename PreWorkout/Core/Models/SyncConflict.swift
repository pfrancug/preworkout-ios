import Foundation

/// Client mirror of the server sync dedupe/conflict foundations
/// (`server/syncConflict.ts` in preworkout-web): a logical record
/// resubmitted with the same client UUID and an identical content hash
/// deduplicates to one record, while divergent content keeps BOTH records
/// (flagged by the server via `syncConflictAt`) — never overwritten by
/// arrival order. Pure logic only; tolerant decoding lives in the models
/// (older servers simply omit `clientUuid`/`contentHash`/`syncConflictAt`).
enum SyncConflict {
    /// Trimmed client UUID capped at 128 chars, like the server normalizer;
    /// nil when absent or blank.
    static func normalizedClientUuid(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(128))
    }

    /// True when the server flagged this record with a conflict timestamp.
    static func hasConflict(_ syncConflictAt: String?) -> Bool {
        guard let syncConflictAt else { return false }
        return !syncConflictAt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: Diary

    /// Drops shadow copies of one logical diary record (the same server id
    /// repeated, or the same day with an identical server content hash) and
    /// keeps divergent rows side by side. The order of first appearance is
    /// preserved, so a divergent twin is never hidden by arrival order.
    static func dedupeDiaryRows(_ rows: [DiaryRow]) -> [DiaryRow] {
        var seenIds: Set<Int> = []
        var seenMarkers: Set<String> = []
        var result: [DiaryRow] = []
        result.reserveCapacity(rows.count)
        for row in rows {
            if row.id > 0 {
                if seenIds.contains(row.id) { continue }
                seenIds.insert(row.id)
            }
            let marker = diaryMarker(row)
            if seenMarkers.contains(marker) { continue }
            seenMarkers.insert(marker)
            result.append(row)
        }
        return result
    }

    private static func diaryMarker(_ row: DiaryRow) -> String {
        let day = String(row.date.prefix(10))
        if let hash = row.contentHash, !hash.isEmpty {
            // The server's logical diary identity is person+date on top of
            // the client UUID: identical content for the day deduplicates.
            return "hash|" + day + "|" + hash
        }
        if let uuid = normalizedClientUuid(row.clientUuid) {
            return "uuid|" + uuid + "|" + diaryFields(row)
        }
        if row.id > 0 {
            return "id|" + String(row.id) + "|" + diaryFields(row)
        }
        return "day|" + day + "|" + diaryFields(row)
    }

    /// Content fingerprint for rows without a server hash (older servers or
    /// cache): only exact field equality counts as a shadow copy.
    private static func diaryFields(_ row: DiaryRow) -> String {
        [
            String(row.date.prefix(10)), opt(row.weight), row.source.rawValue,
            opt(row.healthWeight), opt(row.kcal), opt(row.protein),
            opt(row.fat), opt(row.carbs),
        ].joined(separator: "|")
    }

    // MARK: Calendar

    /// Drops shadow copies of one logical calendar record (same client UUID
    /// — or entry id — with an identical content hash) and keeps divergent
    /// entries side by side under their distinct server ids.
    static func dedupeCalendarEntries(_ entries: CalendarEntries) -> CalendarEntries {
        var result: CalendarEntries = [:]
        for (date, byId) in entries {
            var seen: Set<String> = []
            var kept: [String: CalendarEntry] = [:]
            for entry in byId.values.sorted(by: { $0.id < $1.id }) {
                let marker = calendarMarker(date: date, entry: entry)
                if seen.contains(marker) { continue }
                seen.insert(marker)
                kept[entry.id] = entry
            }
            result[date] = kept
        }
        return result
    }

    private static func calendarMarker(date: String, entry: CalendarEntry) -> String {
        let identity = normalizedClientUuid(entry.clientUuid) ?? entry.id
        if let hash = entry.contentHash, !hash.isEmpty {
            return identity + "|" + hash
        }
        return identity + "|" + calendarFields(date: date, entry: entry)
    }

    private static func calendarFields(date: String, entry: CalendarEntry) -> String {
        let note = entry.note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return [
            date, entry.type, entry.activityId ?? "", entry.name ?? "",
            entry.icon ?? "", entry.color ?? "", entry.time ?? "",
            entry.timeEnd ?? "", note,
        ].joined(separator: "|")
    }

    private static func opt(_ value: Double?) -> String {
        value.map { String($0) } ?? ""
    }
}
