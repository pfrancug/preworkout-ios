import XCTest

@testable import PreWorkout

/// Offline queue rules that protect user data: writes after an uncertain create, partial diary
/// patches, exercises created offline, old and damaged queue files, and the offline copy.
final class OfflineQueueTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000)

    private func item(
        _ id: String, _ kind: OutboxKind, key: String, method: String = "PUT", path: String = "/x",
        body: String? = nil, person: String = "p1", attempted: Bool = false, after seconds: Double = 0
    ) -> OutboxItem {
        OutboxItem(
            id: id, kind: kind, personId: person, key: key, method: method, path: path,
            body: body.map { Data($0.utf8) }, createdAt: start.addingTimeInterval(seconds),
            attempted: attempted
        )
    }

    private func diary(_ id: String, _ body: String, attempted: Bool = false, after seconds: Double = 0) -> OutboxItem {
        item(id, .diary, key: "diary:2026-12-07", path: "/people/p1/diary/entries", body: body,
             attempted: attempted, after: seconds)
    }

    private func json(_ body: Data?) throws -> [String: Any] {
        try XCTUnwrap(OutboxRules.object(body))
    }

    private func number(_ value: Any?) -> Double? { (value as? NSNumber)?.doubleValue }

    // MARK: Coalescing

    func testEditAfterAttemptedCreateIsSentAfterIt() {
        let create = item("a", .workout, key: "workout:w1", method: "POST", path: "/people/p1/workouts",
                          body: #"{"id":"w1"}"#, attempted: true)
        let edit = item("b", .workout, key: "workout:w1", path: "/people/p1/workouts/w1", body: #"{"id":"w1","title":"New"}"#)
        let queue = OutboxRules.enqueued([create], edit)
        XCTAssertEqual(queue.map(\.method), ["POST", "PUT"])
        XCTAssertEqual(OutboxRules.replayOrder(queue).map(\.id), ["a", "b"])
        XCTAssertEqual(queue.first, create)
    }

    func testDeleteAfterAttemptedCreateIsKept() {
        let create = item("a", .workout, key: "workout:w1", method: "POST", attempted: true)
        let delete = item("b", .workout, key: "workout:w1", method: "DELETE", path: "/people/p1/workouts/w1")
        XCTAssertEqual(OutboxRules.enqueued([create], delete).map(\.method), ["POST", "DELETE"])
    }

    func testRepeatedCreateAfterAttemptedCreateBecomesAnUpdate() {
        let create = item("a", .workout, key: "workout:w1", method: "POST", path: "/people/p1/workouts", attempted: true)
        let again = item("b", .workout, key: "workout:w1", method: "POST", path: "/people/p1/workouts", after: 1)
        let queue = OutboxRules.enqueued([create], again)
        XCTAssertEqual(queue.last?.method, "PUT")
        XCTAssertEqual(queue.last?.path, "/people/p1/workouts/w1")
    }

    func testWriteBeingSentIsNeverChanged() {
        let sending = item("a", .goal, key: "goal", body: #"{"kcal":2000}"#)
        let newer = item("b", .goal, key: "goal", body: #"{"kcal":2100}"#, after: 1)
        XCTAssertEqual(OutboxRules.enqueued([sending], newer, inFlight: "a").count, 2)
        XCTAssertEqual(OutboxRules.enqueued([sending], newer).count, 1)
    }

    func testCreateKeepsItsClientIdWhenAnUpdateIsMerged() throws {
        let create = item("a", .exercise, key: "exercise:custom-1", method: "POST", path: "/exercises",
                          body: #"{"name":"Old","clientId":"custom-1"}"#, person: "")
        let edit = item("b", .exercise, key: "exercise:custom-1", path: "/exercises/custom-1",
                        body: #"{"name":"New"}"#, person: "")
        let body = try json(OutboxRules.enqueued([create], edit).first?.body)
        XCTAssertEqual(body["name"] as? String, "New")
        XCTAssertEqual(body["clientId"] as? String, "custom-1")
    }

    func testDiaryPatchesOfOneDayAreMerged() throws {
        let weight = diary("a", #"{"date":"2026-12-07","weight":80,"source":"app","clientUuid":"u1"}"#)
        let food = diary("b", #"{"date":"2026-12-07","kcal":2000,"clientUuid":"u2"}"#, after: 1)
        let queue = OutboxRules.enqueued([weight], food)
        XCTAssertEqual(queue.count, 1)
        let body = try json(queue.first?.body)
        XCTAssertEqual(number(body["weight"]), 80)
        XCTAssertEqual(number(body["kcal"]), 2000)
        XCTAssertEqual(body["clientUuid"] as? String, "u1")
    }

    func testDiaryPatchAfterAttemptedOneCarriesNoClientUuid() throws {
        let first = diary("a", #"{"date":"2026-12-07","weight":80,"clientUuid":"u1"}"#, attempted: true)
        let second = diary("b", #"{"date":"2026-12-07","weight":81,"clientUuid":"u1"}"#, after: 1)
        let queue = OutboxRules.enqueued([first], second)
        XCTAssertEqual(queue.count, 2)
        XCTAssertNil(try json(queue.last?.body)["clientUuid"])
    }

    func testCancellingWeightKeepsNutrition() throws {
        let path = "/people/p1/diary/entries"
        let both = diary("a", #"{"date":"2026-12-07","weight":80,"source":"app","kcal":2000,"clientUuid":"u1"}"#)
        let kept = OutboxRules.cancellingDiaryWeight([both], date: "2026-12-07", person: "p1", path: path)
        let body = try json(kept.first?.body)
        XCTAssertNil(body["weight"])
        XCTAssertEqual(number(body["kcal"]), 2000)

        let only = diary("a", #"{"date":"2026-12-07","weight":80,"source":"app","clientUuid":"u1"}"#)
        XCTAssertTrue(OutboxRules.cancellingDiaryWeight([only], date: "2026-12-07", person: "p1", path: path).isEmpty)
        XCTAssertEqual(OutboxRules.cancellingDiaryWeight([only], date: "2026-12-07", person: "p2", path: path).count, 1)

        var sent = only
        sent.attempted = true
        let cleared = OutboxRules.cancellingDiaryWeight([sent], date: "2026-12-07", person: "p1", path: path)
        XCTAssertEqual(cleared.count, 2)
        XCTAssertTrue(try json(cleared.last?.body)["weight"] is NSNull)
    }

    // MARK: Exercises created offline

    func testWorkoutUsingAnOfflineExerciseWaitsAndFollowsItsId() throws {
        let create = item("a", .exercise, key: "exercise:custom-1", method: "POST", path: "/exercises",
                          body: #"{"name":"Row"}"#, person: "")
        let workout = item(
            "b", .workout, key: "workout:w1", method: "POST", path: "/people/p1/workouts",
            body: #"{"id":"w1","exercises":[{"exerciseId":"custom-1","sequence":["custom-1","x"],"sets":[]}]}"#
        )
        XCTAssertTrue(OutboxRules.depends(workout, on: create))

        let result = OutboxRules.settled([create, workout], delivered: create, response: Data(#"{"id":"srv-9"}"#.utf8))
        XCTAssertEqual(result.remapped?.to, "srv-9")
        XCTAssertEqual(result.queue.map(\.id), ["b"])
        let exercises = try XCTUnwrap(try json(result.queue.first?.body)["exercises"] as? [[String: Any]])
        XCTAssertEqual(exercises.first?["exerciseId"] as? String, "srv-9")
        XCTAssertEqual(exercises.first?["sequence"] as? [String], ["srv-9", "x"])
    }

    func testKeptClientIdNeedsNoRemap() {
        let create = item("a", .exercise, key: "exercise:custom-1", method: "POST", path: "/exercises", person: "")
        let result = OutboxRules.settled([create], delivered: create, response: Data(#"{"id":"custom-1"}"#.utf8))
        XCTAssertNil(result.remapped)
        XCTAssertTrue(result.queue.isEmpty)
    }

    // MARK: Failures

    func testDeletingAnAccountKeepsOtherQueues() {
        let users = ["test-queue", "test-queue-2"]
        for user in users {
            OutboxStore.save([item("a", .goal, key: "goal")], userId: user)
            OutboxStore.save([item("b", .goal, key: "goal")], userId: user, list: .failed)
        }
        defer { users.forEach { OutboxStore.removeAll(userId: $0) } }
        func count(_ user: String, _ list: OutboxStore.List) -> Int? {
            guard case .loaded(let items, _) = OutboxStore.load(userId: user, list: list) else { return nil }
            return items.count
        }
        OutboxStore.removeAll(userId: users[0])
        XCTAssertEqual(count(users[0], .queue), 0)
        XCTAssertEqual(count(users[0], .failed), 0)
        XCTAssertEqual(count(users[1], .queue), 1)
        XCTAssertEqual(count(users[1], .failed), 1)
    }

    func testOnlyRequestsThatNeverLeftAreNotAttempted() {
        XCTAssertFalse(OutboxRules.mayHaveReachedServer(URLError(.notConnectedToInternet)))
        XCTAssertTrue(OutboxRules.mayHaveReachedServer(URLError(.timedOut)))
        XCTAssertTrue(OutboxRules.mayHaveReachedServer(URLError(.networkConnectionLost)))
        XCTAssertTrue(OutboxRules.mayHaveReachedServer(APIError.http(status: 503, message: "busy")))
    }

    func testServerErrorHoldsOnlyItsOwnWrite() {
        XCTAssertEqual(OutboxRules.retryScope(URLError(.notConnectedToInternet)), .everything)
        XCTAssertEqual(OutboxRules.retryScope(APIError.http(status: 429, message: "slow")), .everything)
        XCTAssertEqual(OutboxRules.retryScope(APIError.noServer), .everything)
        XCTAssertEqual(OutboxRules.retryScope(APIError.http(status: 500, message: "boom")), .item(counts: true))
        XCTAssertEqual(OutboxRules.retryScope(APIError.http(status: 503, message: "busy")), .item(counts: false))
        XCTAssertEqual(OutboxRules.retryScope(URLError(.timedOut)), .item(counts: false))
    }

    func testNewerSaveSupersedesRejectedOne() {
        let failed = diary("a", #"{"date":"2026-12-07","weight":80}"#)
        XCTAssertTrue(OutboxRules.supersedes(diary("b", #"{"date":"2026-12-07","weight":81}"#), failed))
        XCTAssertFalse(OutboxRules.supersedes(diary("b", #"{"date":"2026-12-07","kcal":1}"#), failed))
    }

    // MARK: Queue file

    func testOldQueueFileIsReadAsAttempted() {
        let old = #"[{"id":"a","kind":"goal","personId":"p1","key":"goal","method":"PUT","path":"/g","createdAt":1000}]"#
        let result = OutboxStore.decode(Data(old.utf8))
        XCTAssertFalse(result.damaged)
        XCTAssertEqual(result.items.map(\.id), ["a"])
        XCTAssertEqual(result.items.first?.attempted, true)
    }

    func testDamagedEntryDoesNotLoseTheQueue() throws {
        let good = try XCTUnwrap(String(data: try OutboxStore.encode([item("a", .goal, key: "goal")]), encoding: .utf8))
        let mixed = OutboxStore.decode(Data((String(good.dropLast()) + #",{"id":"b"}]"#).utf8))
        XCTAssertTrue(mixed.damaged)
        XCTAssertEqual(mixed.items.map(\.id), ["a"])
        XCTAssertTrue(OutboxStore.decode(Data("not json".utf8)).damaged)
    }

    // MARK: Offline copy

    func testServerAnswerKeepsPendingWrites() throws {
        let server = Data(#"[{"id":4,"date":"2026-12-07","weight":80,"source":"app","kcal":1500}]"#.utf8)
        let edit = item("a", .diary, key: "diary-id:4", body: #"{"id":4,"date":"2026-12-07","weight":82,"source":"app"}"#)
        let new = item("b", .diary, key: "diary:2026-12-08", body: #"{"date":"2026-12-08","weight":81,"clientUuid":"u1"}"#)
        let shown = OptimisticCache.overlay(server, name: "diary", items: [edit, new])
        let rows = try JSONDecoder().decode([DiaryRow].self, from: shown)
        XCTAssertEqual(rows.map(\.weight), [82, 81])
        XCTAssertEqual(rows.first?.kcal, 1500)
        XCTAssertEqual(rows.map(\.rowKey), ["id:4", "uuid:u1"])
    }

    func testDeliveredDiaryRowReplacesThePlaceholder() throws {
        let cached: [[String: Any]] = [["id": 0, "date": "2026-12-07", "weight": 80, "clientUuid": "u1"]]
        let write = diary("a", #"{"date":"2026-12-07","weight":80,"clientUuid":"u1"}"#)
        let answer = Data(#"{"id":9,"date":"2026-12-07","weight":80,"clientUuid":"u1"}"#.utf8)
        let rows = try XCTUnwrap(
            OptimisticCache.accepted(cached, name: "diary", item: write, response: answer) as? [[String: Any]]
        )
        XCTAssertEqual(rows.compactMap { $0["id"] as? Int }, [9])
    }

    func testRemovedGoalIsCachedAsNull() {
        let write = item("a", .goal, key: "goal", body: #"{"kcal":null,"protein":null,"fat":null,"carbs":null}"#)
        let shown = OptimisticCache.overlay(Data(#"{"kcal":2000}"#.utf8), name: "goals", items: [write])
        XCTAssertEqual(String(data: shown, encoding: .utf8), "null")
    }

    func testCalendarPatchClearsTimeInThePendingEntry() throws {
        let create = item("a", .calendarEntry, key: "entry:e1", method: "POST",
                          body: #"{"date":"2026-12-07","entry":{"type":"custom","name":"Run","time":"07:00"}}"#)
        let patch = item("b", .calendarEntry, key: "entry:e1", method: "PATCH",
                         body: #"{"note":"easy","time":null,"timeEnd":null}"#)
        let shown = OptimisticCache.overlay(Data("{}".utf8), name: "calendar-entries", items: [create, patch])
        let entries = try JSONDecoder().decode(CalendarEntries.self, from: shown)
        let entry = try XCTUnwrap(entries["2026-12-07"]?["e1"])
        XCTAssertNil(entry.time)
        XCTAssertEqual(entry.note, "easy")
    }

    func testWorkoutListShowsPendingCreateNewestFirst() throws {
        let write = item(
            "a", .workout, key: "workout:w2", method: "POST",
            body: #"{"id":"w2","date":"2026-12-08","title":"Push","exercises":[{"sets":[{},{}]}]}"#
        )
        let server = Data(
            #"[{"id":"w1","date":"2026-12-07","title":"","exerciseCount":0,"setCount":0,"exerciseNames":[]}]"#.utf8
        )
        let shown = OptimisticCache.overlay(server, name: "workouts", items: [write])
        let list = try JSONDecoder().decode([WorkoutSummary].self, from: shown)
        XCTAssertEqual(list.map(\.id), ["w2", "w1"])
        XCTAssertEqual(list.first?.setCount, 2)
    }
}
