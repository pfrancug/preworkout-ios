import XCTest

@testable import PreWorkout

/// Offline coalescence of queued writes against a pending create (POST):
/// an offline-created placeholder edited before the POST replays must stay a
/// single POST carrying the merged body, never a PATCH/PUT on the temp id.
final class OutboxCoalesceTests: XCTestCase {
    private func item(method: String, path: String, body: String?, kind: OutboxKind = .calendarEntry) throws -> OutboxItem {
        OutboxItem(
            id: "queued-1", kind: kind, personId: "p1", key: "entry:temp-1",
            method: method, path: path,
            body: try body.map { try XCTUnwrap($0.data(using: .utf8)) },
            createdAt: Date(timeIntervalSince1970: 0)
        )
    }

    private func merged(
        existing: OutboxItem, method: String, path: String, body: String?
    ) throws -> OutboxItem {
        switch OutboxRules.coalesce(
            existing: existing, method: method, path: path,
            body: try body.map { try XCTUnwrap($0.data(using: .utf8)) }
        ) {
        case .merged(let item):
            return item
        case .cancelBoth:
            XCTFail("expected a merged item, got cancelBoth")
            throw NSError(domain: "OutboxCoalesceTests", code: 1)
        }
    }

    private func json(_ data: Data?) throws -> [String: Any] {
        let object = try JSONSerialization.jsonObject(with: try XCTUnwrap(data))
        return try XCTUnwrap(object as? [String: Any])
    }

    func testPostThenPatchMergesIntoCreateBody() throws {
        let create = try item(
            method: "POST", path: "/people/p1/calendar/entries",
            body: #"{"date":"2026-12-07","entry":{"type":"custom","name":"Run","note":"old","time":"07:00"}}"#
        )
        let merged = try self.merged(
            existing: create, method: "PATCH", path: "/people/p1/calendar/entries/temp-1",
            body: #"{"note":"new","time":null,"timeEnd":"08:00"}"#
        )

        XCTAssertEqual(merged.method, "POST")
        XCTAssertEqual(merged.path, "/people/p1/calendar/entries")
        XCTAssertEqual(merged.id, create.id)
        XCTAssertEqual(merged.createdAt, create.createdAt)
        let body = try json(merged.body)
        XCTAssertEqual(body["date"] as? String, "2026-12-07")
        let entry = try XCTUnwrap(body["entry"] as? [String: Any])
        XCTAssertEqual(entry["type"] as? String, "custom")
        XCTAssertEqual(entry["name"] as? String, "Run")
        XCTAssertEqual(entry["note"] as? String, "new")
        XCTAssertEqual(entry["timeEnd"] as? String, "08:00")
        XCTAssertNil(entry["time"])
    }

    func testPostThenPutKeepsCreateWithLatestFullBody() throws {
        let create = try item(
            method: "POST", path: "/exercises",
            body: #"{"name":"Old","measurement":"reps"}"#, kind: .exercise
        )
        let merged = try self.merged(
            existing: create, method: "PUT", path: "/exercises/temp-1",
            body: #"{"name":"New","measurement":"reps"}"#
        )

        XCTAssertEqual(merged.method, "POST")
        XCTAssertEqual(merged.path, "/exercises")
        XCTAssertEqual(try json(merged.body)["name"] as? String, "New")
    }

    func testPostThenDeleteCancelsBoth() throws {
        let create = try item(method: "POST", path: "/exercises", body: #"{"name":"Old"}"#, kind: .exercise)
        guard case .cancelBoth = OutboxRules.coalesce(
            existing: create, method: "DELETE", path: "/exercises/temp-1", body: nil
        ) else {
            XCTFail("expected cancelBoth")
            return
        }
    }

    func testUpdateAfterUpdateReplacesAsBefore() throws {
        let pending = try item(
            method: "PUT", path: "/people/p1/goals",
            body: #"{"kcal":2000}"#, kind: .goal
        )
        let merged = try self.merged(
            existing: pending, method: "PATCH", path: "/people/p1/goals/2026-12-07",
            body: #"{"kcal":2100}"#
        )

        XCTAssertEqual(merged.method, "PATCH")
        XCTAssertEqual(merged.path, "/people/p1/goals/2026-12-07")
        XCTAssertEqual((try json(merged.body)["kcal"] as? NSNumber)?.intValue, 2100)
    }
}
