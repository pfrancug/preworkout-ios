import XCTest

@testable import PreWorkout

/// Sync dedupe/conflict client mirror (W10/S2): identical content for one
/// logical record deduplicates to a single row; divergent flagged records
/// are both preserved. Decoding must tolerate older servers that omit the
/// additive fields entirely. Runtime execution is macOS CI-gated.
final class SyncConflictTests: XCTestCase {
    private func diaryRow(
        _ id: Int, date: String = "2026-12-07", weight: Double? = 80,
        clientUuid: String? = nil, contentHash: String? = nil,
        syncConflictAt: String? = nil
    ) -> DiaryRow {
        DiaryRow(
            id: id, date: date, weight: weight,
            clientUuid: clientUuid, contentHash: contentHash,
            syncConflictAt: syncConflictAt
        )
    }

    func testNormalizedClientUuid() {
        XCTAssertEqual(SyncConflict.normalizedClientUuid(" abc "), "abc")
        XCTAssertNil(SyncConflict.normalizedClientUuid(nil))
        XCTAssertNil(SyncConflict.normalizedClientUuid("   "))
        XCTAssertEqual(
            SyncConflict.normalizedClientUuid(String(repeating: "x", count: 200))?.count, 128)
    }

    func testHasConflict() {
        XCTAssertFalse(SyncConflict.hasConflict(nil))
        XCTAssertFalse(SyncConflict.hasConflict(""))
        XCTAssertFalse(SyncConflict.hasConflict("  "))
        XCTAssertTrue(SyncConflict.hasConflict("2026-12-07T10:00:00Z"))
        XCTAssertTrue(diaryRow(1, syncConflictAt: "2026-12-07T10:00:00Z").hasSyncConflict)
        XCTAssertFalse(diaryRow(1).hasSyncConflict)
    }

    func testDedupeDiaryIdenticalHashKeepsOne() {
        let rows = [
            diaryRow(1, clientUuid: "u1", contentHash: "h1"),
            diaryRow(2, clientUuid: "u1", contentHash: "h1"),
        ]
        XCTAssertEqual(SyncConflict.dedupeDiaryRows(rows).map(\.id), [1])
    }

    func testDedupeDiaryDivergentBothKept() {
        let stamp = "2026-12-07T10:00:00Z"
        let rows = [
            diaryRow(1, weight: 80, clientUuid: "u1", contentHash: "h1", syncConflictAt: stamp),
            diaryRow(2, weight: 81, clientUuid: "u1", contentHash: "h2", syncConflictAt: stamp),
        ]
        let deduped = SyncConflict.dedupeDiaryRows(rows)
        XCTAssertEqual(deduped.map(\.id), [1, 2])
        XCTAssertTrue(deduped.allSatisfy(\.hasSyncConflict))
    }

    func testDedupeDiarySameServerIdKeepsFirst() {
        let rows = [diaryRow(7, weight: 80), diaryRow(7, weight: 80)]
        XCTAssertEqual(SyncConflict.dedupeDiaryRows(rows).map(\.id), [7])
    }

    func testDedupeDiaryWithoutHashFallsBackToFields() {
        let same = [
            diaryRow(1, weight: 80, clientUuid: "u1"),
            diaryRow(2, weight: 80, clientUuid: "u1"),
        ]
        XCTAssertEqual(SyncConflict.dedupeDiaryRows(same).map(\.id), [1])
        let divergent = [
            diaryRow(1, weight: 80, clientUuid: "u1"),
            diaryRow(2, weight: 81, clientUuid: "u1"),
        ]
        XCTAssertEqual(SyncConflict.dedupeDiaryRows(divergent).map(\.id), [1, 2])
    }

    func testDedupeDiaryDecodedWithoutSyncFields() {
        // Older server payload: no clientUuid/contentHash/syncConflictAt keys.
        let json = #"[{"id":1,"date":"2026-12-07","weight":80,"source":"app"}]"#
        let rows = try? JSONDecoder().decode([DiaryRow].self, from: Data(json.utf8))
        XCTAssertEqual(rows?.count, 1)
        XCTAssertNil(rows?.first?.clientUuid)
        XCTAssertNil(rows?.first?.contentHash)
        XCTAssertNil(rows?.first?.syncConflictAt)
        XCTAssertEqual(rows?.first?.hasSyncConflict, false)
    }

    func testDiaryDecodesSyncFields() {
        let json = #"{"id":3,"date":"2026-12-07","weight":81,"source":"app","clientUuid":"u1","contentHash":"h2","syncConflictAt":"2026-12-07T10:00:00Z"}"#
        let row = try? JSONDecoder().decode(DiaryRow.self, from: Data(json.utf8))
        XCTAssertEqual(row?.clientUuid, "u1")
        XCTAssertEqual(row?.contentHash, "h2")
        XCTAssertEqual(row?.hasSyncConflict, true)
    }

    func testDedupeCalendarIdenticalKeepsOneDivergentKeepsBoth() {
        func entry(_ id: String, hash: String?) -> CalendarEntry {
            CalendarEntry(
                id: id, type: "custom", activityId: nil, name: "Run",
                icon: nil, color: nil, time: nil, timeEnd: nil, note: nil,
                clientUuid: "u1", contentHash: hash
            )
        }
        let identical: CalendarEntries = ["2026-12-07": ["a": entry("a", hash: "h1"), "b": entry("b", hash: "h1")]]
        XCTAssertEqual(SyncConflict.dedupeCalendarEntries(identical)["2026-12-07"]?.count, 1)
        let divergent: CalendarEntries = ["2026-12-07": ["a": entry("a", hash: "h1"), "b": entry("b", hash: "h2")]]
        XCTAssertEqual(SyncConflict.dedupeCalendarEntries(divergent)["2026-12-07"]?.count, 2)
    }

    func testCalendarDecodesWithoutSyncFields() {
        // Older server payload: only the pre-sync entry keys.
        let json = #"{"id":"e1","type":"custom","name":"Run"}"#
        let entry = try? JSONDecoder().decode(CalendarEntry.self, from: Data(json.utf8))
        XCTAssertEqual(entry?.id, "e1")
        XCTAssertNil(entry?.clientUuid)
        XCTAssertNil(entry?.contentHash)
        XCTAssertNil(entry?.syncConflictAt)
        XCTAssertEqual(entry?.hasSyncConflict, false)
    }

    func testCalendarDecodesSyncFields() {
        let json = #"{"id":"e2","type":"custom","name":"Run","clientUuid":"u1","contentHash":"h2","syncConflictAt":"2026-12-07T10:00:00Z"}"#
        let entry = try? JSONDecoder().decode(CalendarEntry.self, from: Data(json.utf8))
        XCTAssertEqual(entry?.clientUuid, "u1")
        XCTAssertEqual(entry?.contentHash, "h2")
        XCTAssertEqual(entry?.hasSyncConflict, true)
    }

    // MARK: Resolution (W10 resolve endpoint contract)

    private func calendarEntry(
        _ id: String, note: String? = nil, clientUuid: String? = "u1",
        contentHash: String? = nil, syncConflictAt: String? = nil
    ) -> CalendarEntry {
        CalendarEntry(
            id: id, type: "custom", activityId: nil, name: "Run",
            icon: nil, color: nil, time: "07:00", timeEnd: nil, note: note,
            clientUuid: clientUuid, contentHash: contentHash, syncConflictAt: syncConflictAt
        )
    }

    func testResolveRequestEncodesExactServerContract() throws {
        func fields(_ data: Data) throws -> [String: Any] {
            try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        let diary = try fields(APIClient().encodeBody(SyncConflictResolution.ResolveRequest.diary(dropId: 2)))
        XCTAssertEqual(diary["table"] as? String, "diary")
        XCTAssertEqual((diary["dropId"] as? NSNumber)?.intValue, 2)
        XCTAssertEqual(Set(diary.keys), ["table", "dropId"])

        let calendar = try fields(APIClient().encodeBody(SyncConflictResolution.ResolveRequest.calendar(dropId: "e2")))
        XCTAssertEqual(calendar["table"] as? String, "calendar")
        XCTAssertEqual(calendar["dropId"] as? String, "e2")
        XCTAssertEqual(Set(calendar.keys), ["table", "dropId"])
    }

    func testResolutionResponsesDecodeKeeperWithResolvedFlag() {
        // 200 shape: keeper fields plus syncConflictResolved, no marker key.
        let diaryJson = #"{"id":1,"date":"2026-12-07","weight":80,"source":"app","clientUuid":"u1","contentHash":"h1","syncConflictResolved":true}"#
        let row = try? JSONDecoder().decode(DiaryRow.self, from: Data(diaryJson.utf8))
        XCTAssertEqual(row?.id, 1)
        XCTAssertEqual(row?.syncConflictResolved, true)
        XCTAssertEqual(row?.hasSyncConflict, false)

        let calendarJson = #"{"id":"e1","type":"custom","name":"Run","clientUuid":"u1","contentHash":"h1","syncConflictResolved":true}"#
        let entry = try? JSONDecoder().decode(CalendarEntry.self, from: Data(calendarJson.utf8))
        XCTAssertEqual(entry?.id, "e1")
        XCTAssertEqual(entry?.syncConflictResolved, true)
        XCTAssertEqual(entry?.hasSyncConflict, false)
    }

    func testDiaryPairFindsDivergentTwin() {
        let stamp = "2026-12-07T10:00:00Z"
        let rows = [
            diaryRow(1, weight: 80, clientUuid: "u1", contentHash: "h1", syncConflictAt: stamp),
            diaryRow(2, weight: 81, clientUuid: "u1", contentHash: "h2", syncConflictAt: stamp),
            diaryRow(3, date: "2026-12-08", weight: 82, clientUuid: "u2", syncConflictAt: stamp),
        ]
        let pair = SyncConflictResolution.diaryPair(in: rows, recordId: 1)
        XCTAssertEqual(pair?.first.id, 1)
        XCTAssertEqual(pair?.second.id, 2)
        XCTAssertNil(SyncConflictResolution.diaryPair(in: rows, recordId: 3))
        XCTAssertNil(SyncConflictResolution.diaryPair(in: rows, recordId: 99))
    }

    func testCalendarPairFindsDivergentTwin() {
        let stamp = "2026-12-07T10:00:00Z"
        let entries: CalendarEntries = ["2026-12-07": [
            "e1": calendarEntry("e1", contentHash: "h1", syncConflictAt: stamp),
            "e2": calendarEntry("e2", note: "other", contentHash: "h2", syncConflictAt: stamp),
            "e3": calendarEntry("e3", clientUuid: "u2", contentHash: "h3", syncConflictAt: stamp),
        ]]
        let pair = SyncConflictResolution.calendarPair(in: entries, recordId: "e1")
        XCTAssertEqual(pair?.first.id, "e1")
        XCTAssertEqual(pair?.second.id, "e2")
        XCTAssertEqual(pair?.firstDate, "2026-12-07")
        XCTAssertNil(SyncConflictResolution.calendarPair(in: entries, recordId: "e3"))
    }

    func testResolveDiarySuccessAppliesKeeperOnly() async throws {
        let stamp = "2026-12-07T10:00:00Z"
        let rows = [
            diaryRow(1, weight: 80, clientUuid: "u1", contentHash: "h1", syncConflictAt: stamp),
            diaryRow(2, weight: 81, clientUuid: "u1", contentHash: "h2", syncConflictAt: stamp),
        ]
        // Fake transport: the server answer for keeping row 1.
        let keeper = diaryRow(1, weight: 80, clientUuid: "u1", contentHash: "h1")
        let resolved = try await SyncConflictResolution.resolveDiary(rows: rows, dropId: 2) {
            keeper
        }
        XCTAssertEqual(resolved.map(\.id), [1])
        XCTAssertEqual(resolved.first?.hasSyncConflict, false)
        XCTAssertEqual(resolved.first?.weight, 80)
    }

    func testResolveDiaryFailureLeavesRowsUntouched() async {
        let stamp = "2026-12-07T10:00:00Z"
        let rows = [
            diaryRow(1, weight: 80, clientUuid: "u1", contentHash: "h1", syncConflictAt: stamp),
            diaryRow(2, weight: 81, clientUuid: "u1", contentHash: "h2", syncConflictAt: stamp),
        ]
        do {
            _ = try await SyncConflictResolution.resolveDiary(rows: rows, dropId: 2) {
                throw APIError.http(status: 503, message: "busy")
            }
            XCTFail("transport failure must throw")
        } catch {
            XCTAssertEqual(rows.map(\.id), [1, 2])
            XCTAssertTrue(rows.allSatisfy(\.hasSyncConflict))
        }
    }

    func testResolveDiaryReplayConvergesToKeeperOnly() async throws {
        let stamp = "2026-12-07T10:00:00Z"
        let rows = [
            diaryRow(1, weight: 80, clientUuid: "u1", contentHash: "h1", syncConflictAt: stamp),
            diaryRow(2, weight: 81, clientUuid: "u1", contentHash: "h2", syncConflictAt: stamp),
        ]
        let keeper = diaryRow(1, weight: 80, clientUuid: "u1", contentHash: "h1")
        let once = try await SyncConflictResolution.resolveDiary(rows: rows, dropId: 2) { keeper }
        // Idempotent replay: resolving the already-resolved pair again
        // (server accepts it as a no-op) converges to the same list.
        let twice = try await SyncConflictResolution.resolveDiary(rows: once, dropId: 2) { keeper }
        XCTAssertEqual(twice, once)
        XCTAssertEqual(twice.map(\.id), [1])
    }

    func testResolveCalendarSuccessFailureAndReplay() async throws {
        let stamp = "2026-12-07T10:00:00Z"
        let entries: CalendarEntries = ["2026-12-07": [
            "e1": calendarEntry("e1", contentHash: "h1", syncConflictAt: stamp),
            "e2": calendarEntry("e2", note: "other", contentHash: "h2", syncConflictAt: stamp),
        ]]
        let keeper = calendarEntry("e1", contentHash: "h1")

        let resolved = try await SyncConflictResolution.resolveCalendar(
            entries: entries, dropId: "e2", fallbackDate: "2026-12-07"
        ) { keeper }
        XCTAssertEqual(resolved["2026-12-07"]?.keys.sorted(), ["e1"])
        XCTAssertEqual(resolved["2026-12-07"]?["e1"]?.hasSyncConflict, false)

        do {
            _ = try await SyncConflictResolution.resolveCalendar(
                entries: entries, dropId: "e2", fallbackDate: "2026-12-07"
            ) {
                throw APIError.http(status: 503, message: "busy")
            }
            XCTFail("transport failure must throw")
        } catch {
            XCTAssertEqual(entries["2026-12-07"]?.count, 2)
        }

        let replayed = try await SyncConflictResolution.resolveCalendar(
            entries: resolved, dropId: "e2", fallbackDate: "2026-12-07"
        ) { keeper }
        XCTAssertEqual(replayed, resolved)
    }
}
