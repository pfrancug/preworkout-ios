import Foundation

/// Client side of `POST /people/:personId/sync-conflicts/:recordId/resolve`
/// (web `server/routes/syncConflicts.ts`, verified contract): `:recordId` is
/// the keeper, the body names the loser —
/// `{ table: "diary", dropId: <Int> }` or
/// `{ table: "calendar", dropId: <String> }` — and a 200 answer is exactly
/// the keeper record's fields plus `syncConflictResolved: true` (the
/// `syncConflictAt` marker is omitted). Errors keep the `{ "error": … }`
/// shape mapped by `APIError` (404 missing record, 400 not a conflict pair,
/// 503 transient database failure).
enum SyncConflictResolution {
    // MARK: Request

    /// Body of the resolve call; encodes exactly the server schema fields.
    enum ResolveRequest: Encodable {
        case diary(dropId: Int)
        case calendar(dropId: String)

        private enum CodingKeys: String, CodingKey { case table, dropId }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .diary(let dropId):
                try c.encode("diary", forKey: .table)
                try c.encode(dropId, forKey: .dropId)
            case .calendar(let dropId):
                try c.encode("calendar", forKey: .table)
                try c.encode(dropId, forKey: .dropId)
            }
        }
    }

    // MARK: Pairs

    /// The tapped diary record (`first`) and its divergent twin (`second`).
    struct DiaryPair: Identifiable {
        let first: DiaryRow
        let second: DiaryRow
        var id: String { "\(first.id)-\(second.id)" }
    }

    /// The tapped calendar entry (`first`, under `firstDate`) and its twin.
    struct CalendarPair: Identifiable {
        let firstDate: String
        let secondDate: String
        let first: CalendarEntry
        let second: CalendarEntry
        var id: String { "\(first.id)-\(second.id)" }
    }

    /// Finds the conflict twin of the diary row with `recordId`. Pairing
    /// mirrors the server identity (`sameDiaryIdentity`): the same day or
    /// the same non-empty client UUID. A flagged twin wins; list order
    /// breaks remaining ties so the choice is stable.
    static func diaryPair(in rows: [DiaryRow], recordId: Int) -> DiaryPair? {
        guard recordId > 0, let target = rows.first(where: { $0.id == recordId }) else { return nil }
        let targetUuid = SyncConflict.normalizedClientUuid(target.clientUuid)
        let targetDay = String(target.date.prefix(10))
        var best: DiaryRow?
        for row in rows where row.id > 0 && row.id != target.id {
            let sameUuid = targetUuid != nil
                && SyncConflict.normalizedClientUuid(row.clientUuid) == targetUuid
            guard sameUuid || String(row.date.prefix(10)) == targetDay else { continue }
            if best == nil || (row.hasSyncConflict && !best!.hasSyncConflict) {
                best = row
            }
        }
        guard let other = best else { return nil }
        return DiaryPair(first: target, second: other)
    }

    /// Finds the conflict twin of the calendar entry with `recordId`.
    /// Pairing mirrors the server identity (`sameCalendarIdentity`): the
    /// same non-empty client UUID, or one record's id equal to the other's
    /// client UUID.
    static func calendarPair(in entries: CalendarEntries, recordId: String) -> CalendarPair? {
        var target: (date: String, entry: CalendarEntry)?
        for date in entries.keys.sorted() {
            if let entry = entries[date]?[recordId] {
                target = (date, entry)
                break
            }
        }
        guard let target else { return nil }
        let targetUuid = SyncConflict.normalizedClientUuid(target.entry.clientUuid)
        var best: (date: String, entry: CalendarEntry)?
        for date in entries.keys.sorted() {
            for entry in entries[date]!.values.sorted(by: { $0.id < $1.id }) where entry.id != target.entry.id {
                let otherUuid = SyncConflict.normalizedClientUuid(entry.clientUuid)
                let sameIdentity = (targetUuid != nil && otherUuid == targetUuid)
                    || (targetUuid != nil && entry.id == targetUuid)
                    || (otherUuid != nil && target.entry.id == otherUuid)
                guard sameIdentity else { continue }
                if best == nil || (entry.hasSyncConflict && !best!.entry.hasSyncConflict) {
                    best = (date, entry)
                }
            }
        }
        guard let other = best else { return nil }
        return CalendarPair(
            firstDate: target.date, secondDate: other.date,
            first: target.entry, second: other.entry
        )
    }

    // MARK: Applying a server outcome

    /// Keeper-only diary rows after a successful resolve: the loser is
    /// gone, the keeper carries the server record with its conflict marker
    /// cleared. Reapplying the same outcome (idempotent replay) returns
    /// the same list, so local state converges to keeper-only.
    static func appliedDiaryRows(_ rows: [DiaryRow], keeper: DiaryRow, dropId: Int) -> [DiaryRow] {
        guard keeper.id != dropId else { return rows }
        var clean = keeper
        clean.syncConflictAt = nil
        clean.syncConflictResolved = nil
        var result = rows.filter { $0.id != dropId }
        if let index = result.firstIndex(where: { $0.id == keeper.id }) {
            result[index] = clean
        } else {
            result.append(clean)
        }
        return result
    }

    /// Keeper-only calendar entries after a successful resolve: the loser
    /// is removed wherever it sits, the keeper carries the server record
    /// with its conflict marker cleared. Idempotent like the diary path.
    static func appliedCalendarEntries(
        _ entries: CalendarEntries, keeper: CalendarEntry, dropId: String, fallbackDate: String
    ) -> CalendarEntries {
        guard keeper.id != dropId else { return entries }
        var clean = keeper
        clean.syncConflictAt = nil
        clean.syncConflictResolved = nil
        var result = entries
        for date in result.keys {
            result[date]?[dropId] = nil
            if result[date]?.isEmpty == true { result[date] = nil }
        }
        var keeperDate = fallbackDate
        for date in result.keys.sorted() where result[date]?[keeper.id] != nil {
            keeperDate = date
            break
        }
        result[keeperDate, default: [:]][keeper.id] = clean
        return result
    }

    // MARK: Resolve transitions (transport seam for tests and views)

    /// Pessimistic resolution: the transport runs first and only its
    /// success applies the keeper-only outcome. A transport failure throws
    /// before anything is applied, leaving the caller's rows untouched
    /// (callers assign the result only on success).
    static func resolveDiary(
        rows: [DiaryRow], dropId: Int, transport: @Sendable () async throws -> DiaryRow
    ) async throws -> [DiaryRow] {
        let keeper = try await transport()
        return appliedDiaryRows(rows, keeper: keeper, dropId: dropId)
    }

    /// Calendar twin of `resolveDiary(rows:dropId:transport:)`.
    static func resolveCalendar(
        entries: CalendarEntries, dropId: String, fallbackDate: String,
        transport: @Sendable () async throws -> CalendarEntry
    ) async throws -> CalendarEntries {
        let keeper = try await transport()
        return appliedCalendarEntries(entries, keeper: keeper, dropId: dropId, fallbackDate: fallbackDate)
    }
}
