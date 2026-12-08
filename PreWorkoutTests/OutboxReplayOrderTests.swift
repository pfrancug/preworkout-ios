import XCTest

@testable import PreWorkout

/// Replay order for an exercise created offline and edited (aliases/hidden)
/// before its POST landed: the create replays first, the server id it answers
/// with replaces the temp id in the dependent write, so the edit lands instead
/// of hitting `/exercises/<tempId>/aliases` (404 → `.drop`, edit lost).
final class OutboxReplayOrderTests: XCTestCase {
    private let createdAt = Date(timeIntervalSince1970: 1_000)

    private func item(
        id: String, key: String, method: String, path: String, body: String?,
        kind: OutboxKind = .exercise, createdAt: Date? = nil
    ) -> OutboxItem {
        OutboxItem(
            id: id, kind: kind, personId: "", key: key, method: method, path: path,
            body: body.flatMap { $0.data(using: .utf8) }, createdAt: createdAt ?? self.createdAt
        )
    }

    private func create() -> OutboxItem {
        item(
            id: "create", key: "exercise:temp-1", method: "POST", path: "/exercises",
            body: #"{"name":"Row","measurement":"reps"}"#
        )
    }

    private func aliasEdit(at date: Date? = nil) -> OutboxItem {
        item(
            id: "alias", key: "exercise-aliases:temp-1", method: "PUT",
            path: "/exercises/temp-1/aliases", body: #"{"aliases":["row"]}"#, createdAt: date
        )
    }

    private func hiddenEdit() -> OutboxItem {
        item(
            id: "hidden", key: "exercise-hidden:temp-1", method: "PUT",
            path: "/exercises/temp-1/hidden", body: #"{"hidden":true}"#,
            createdAt: createdAt.addingTimeInterval(1)
        )
    }

    /// A create queued in the same instant as the edit it carries still replays
    /// first: otherwise the edit would address an id the server never had.
    func testCreateReplaysBeforeDependentWriteQueuedInTheSameInstant() {
        let ordered = OutboxRules.replayOrder([aliasEdit(), create()])
        XCTAssertEqual(ordered.map(\.id), ["create", "alias"])
    }

    /// The S-A scenario: create + alias/hidden edits queued offline. After the
    /// POST answers with the server record, the dependent writes point at the
    /// server id, so they land instead of being classified `.drop`.
    func testCreateThenAliasEditQueuedOfflineLandsAfterRemap() throws {
        var queue = OutboxRules.replayOrder([aliasEdit(), hiddenEdit(), create()])
        let create = try XCTUnwrap(queue.first)
        let tempId = try XCTUnwrap(OutboxRules.tempExerciseId(create))
        XCTAssertEqual(tempId, "temp-1")

        // The POST answers with the server record (only `id` is read).
        let response = try XCTUnwrap(#"{"id":"srv-9","name":"Row"}"#.data(using: .utf8))
        let serverId = try XCTUnwrap(OutboxRules.createdId(in: response))
        XCTAssertEqual(serverId, "srv-9")

        queue.removeAll { $0.id == create.id }  // .delivered
        queue = OutboxRules.remap(queue, tempId: tempId, serverId: serverId)

        XCTAssertEqual(queue.map(\.path), ["/exercises/srv-9/aliases", "/exercises/srv-9/hidden"])
        // Keys only group the queue; the create's key is what carries the temp id.
        XCTAssertEqual(queue.map(\.key), ["exercise-aliases:temp-1", "exercise-hidden:temp-1"])
        // Nothing left that would 404 on the temp id (which `.classify` drops).
        XCTAssertFalse(queue.contains { $0.path.contains(tempId) })
    }

    func testRemapLeavesUnrelatedWritesUntouched() throws {
        let other = item(id: "upd", key: "exercise:other-1", method: "PUT", path: "/exercises/other-1", body: nil)
        let create = self.create()
        let remapped = OutboxRules.remap([create, other, aliasEdit()], tempId: "temp-1", serverId: "srv-9")
        XCTAssertEqual(remapped.map(\.path), ["/exercises", "/exercises/other-1", "/exercises/srv-9/aliases"])
        XCTAssertEqual(remapped.map(\.id), ["create", "upd", "alias"])
    }

    func testCreatedIdWithoutUsableBodyReturnsNil() {
        XCTAssertNil(OutboxRules.createdId(in: nil))
        XCTAssertNil(OutboxRules.createdId(in: Data("{".utf8)))
        XCTAssertNil(OutboxRules.createdId(in: Data("{}".utf8)))
        XCTAssertNil(OutboxRules.createdId(in: Data(#"{"id":""}"#.utf8)))
    }

    func testOnlyAnExerciseCreateCarriesATempId() {
        XCTAssertNil(OutboxRules.tempExerciseId(aliasEdit()))
        let calendarCreate = item(
            id: "entry", key: "entry:temp-1", method: "POST", path: "/people/p/calendar/entries",
            body: nil, kind: .calendarEntry
        )
        XCTAssertNil(OutboxRules.tempExerciseId(calendarCreate))
    }
}
