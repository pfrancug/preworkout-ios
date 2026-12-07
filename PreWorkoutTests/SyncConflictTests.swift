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
}
