import Foundation

/// Sync-conflict resolution endpoint (W10 client resolution UX):
/// `POST /people/:personId/sync-conflicts/:recordId/resolve` under the
/// `/api/v1` prefix `APIClient.url` already adds (the server mounts the
/// same routes under `/api` and `/api/v1`). `:recordId` is the keeper;
/// the body (see `SyncConflictResolution.ResolveRequest`) names the loser
/// to soft-delete. A 200 answer is the keeper record plus
/// `syncConflictResolved: true`.
///
/// Plain `send`, never the outbox: resolution is an explicit interactive
/// choice, so a transport failure throws (mapped by `APIError` like every
/// other `{ "error": … }` answer) and the caller leaves local state
/// untouched with the resolution sheet still open. The server is
/// idempotent here, so retrying after a failure — or after a success the
/// client failed to read — converges to the same keeper-only outcome.
extension APIClient {
    /// Keeps diary row `keepId`, drops `dropId`. Returns the keeper row
    /// exactly as the server answered it (marker already cleared).
    func resolveDiarySyncConflict(person id: String, keepId: Int, dropId: Int) async throws -> DiaryRow {
        let path = personPath(id) + "/sync-conflicts/\(keepId)/resolve"
        let keeper: DiaryRow = try await send(
            "POST", path, body: SyncConflictResolution.ResolveRequest.diary(dropId: dropId)
        )
        guard keeper.syncConflictResolved == true else {
            throw APIError.decoding("syncConflictResolved")
        }
        dropFromCache("diary", person: id) { current in
            (current as? [[String: Any]])?.filter { ($0["id"] as? Int) != dropId }
        }
        return keeper
    }

    /// Keeps calendar entry `keepId`, drops `dropId`. Returns the keeper
    /// entry exactly as the server answered it (marker already cleared).
    func resolveCalendarSyncConflict(person id: String, keepId: String, dropId: String) async throws -> CalendarEntry {
        let path = personPath(id) + "/sync-conflicts/\(seg(keepId))/resolve"
        let keeper: CalendarEntry = try await send(
            "POST", path, body: SyncConflictResolution.ResolveRequest.calendar(dropId: dropId)
        )
        guard keeper.syncConflictResolved == true else {
            throw APIError.decoding("syncConflictResolved")
        }
        dropFromCache("calendar-entries", person: id) { current in
            (current as? [String: [String: [String: Any]]])?
                .mapValues { $0.filter { $0.key != dropId } }
                .filter { !$0.value.isEmpty }
        }
        return keeper
    }

    /// The deleted record leaves the offline copy; the next read fetches the full answer.
    private func dropFromCache(_ name: String, person: String, _ edit: (Any?) -> Any?) {
        guard let userId = DiskCache.currentUserId() else { return }
        OptimisticCache.change(name, userId: userId, person: person, edit)
    }
}
