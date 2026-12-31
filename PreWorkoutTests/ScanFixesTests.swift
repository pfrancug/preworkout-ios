import XCTest

@testable import PreWorkout

/// Rules behind the 0.4.0 fixes: moving calendar activities, the offline calendar,
/// nutrition prefill, text limits, last time's values and the watch recording.
final class ScanFixesTests: XCTestCase {
    private func entryItem(_ method: String, _ body: String, id: String = "e1") -> OutboxItem {
        OutboxItem(
            id: "q-" + method, kind: .calendarEntry, personId: "p1", key: "entry:" + id, method: method, path: "/x",
            body: Data(body.utf8), createdAt: Date(timeIntervalSince1970: 1_000)
        )
    }

    private func object(_ text: String) throws -> Any {
        try JSONSerialization.jsonObject(with: Data(text.utf8))
    }

    private func entry(_ id: String) -> CalendarEntry {
        CalendarEntry(id: id, type: "custom", name: id)
    }

    // MARK: Moving an activity

    func testPatchSendsTheDateOnlyWhenItMoves() throws {
        let encoder = JSONEncoder()
        let same = try XCTUnwrap(OutboxRules.object(encoder.encode(CalendarEntryPatch(note: "a", time: nil, timeEnd: nil))))
        XCTAssertNil(same["date"])
        XCTAssertTrue(same["time"] is NSNull)
        let moved = CalendarEntryPatch(note: "a", time: nil, timeEnd: nil, date: "2026-12-09")
        XCTAssertEqual(OutboxRules.object(try encoder.encode(moved))?["date"] as? String, "2026-12-09")
    }

    func testMoveOfAWaitingCreateChangesItsDay() throws {
        let create = entryItem("POST", #"{"date":"2026-12-07","entry":{"type":"custom","name":"Run"}}"#)
        let move = entryItem("PATCH", #"{"note":"x","date":"2026-12-09"}"#)
        let queue = OutboxRules.enqueued([create], move)
        XCTAssertEqual(queue.count, 1)
        let body = try XCTUnwrap(OutboxRules.object(queue[0].body))
        XCTAssertEqual(body["date"] as? String, "2026-12-09")
        let entry = try XCTUnwrap(body["entry"] as? [String: Any])
        XCTAssertNil(entry["date"])
        XCTAssertEqual(entry["note"] as? String, "x")
    }

    func testLaterEditKeepsAWaitingMove() throws {
        let move = entryItem("PATCH", #"{"note":"a","time":"07:00","date":"2026-12-09"}"#)
        let edit = entryItem("PATCH", #"{"note":"b","time":null}"#)
        let queue = OutboxRules.enqueued([move], edit)
        let body = try XCTUnwrap(OutboxRules.object(queue.first?.body))
        XCTAssertEqual(queue.count, 1)
        XCTAssertEqual(body["date"] as? String, "2026-12-09")
        XCTAssertEqual(body["note"] as? String, "b")
        XCTAssertTrue(body["time"] is NSNull)
    }

    func testCachedActivityMovesToTheNewDay() throws {
        let server = #"{"2026-12-07":{"e1":{"id":"e1","type":"custom","name":"Run"}}}"#
        let shown = OptimisticCache.overlay(
            Data(server.utf8), name: "calendar-entries", items: [entryItem("PATCH", #"{"date":"2026-12-09"}"#)]
        )
        let days = try JSONDecoder().decode(CalendarEntries.self, from: shown)
        XCTAssertEqual(Array(days.keys), ["2026-12-09"])
        XCTAssertEqual(days["2026-12-09"]?["e1"]?.name, "Run")
    }

    func testPlacingAndMergingLeaveNoCopyOnTheOldDay() {
        let days: CalendarEntries = ["2026-01-05": ["a": entry("a")], "2026-12-07": ["b": entry("b")]]
        XCTAssertEqual(Array(CalendarLogic.placing(entry("a"), on: "2026-12-08", in: days).keys).sorted(), ["2026-12-07", "2026-12-08"])
        let merged = CalendarLogic.mergedEntries(
            current: days, fetched: ["2026-12-08": ["a": entry("a")]], from: "2026-12-01", to: "2026-12-31"
        )
        XCTAssertNil(merged.entries["2026-01-05"]?["a"])
        XCTAssertNotNil(merged.entries["2026-12-08"]?["a"])
        XCTAssertNil(merged.entries["2026-12-07"])
    }

    // MARK: Offline calendar

    func testRangedAnswerReplacesOnlyItsDays() throws {
        let cached = try object(#"{"2026-01-05":{"old":{"id":"old"}},"2026-12-07":{"gone":{"id":"gone"}}}"#)
        let days = try XCTUnwrap(OptimisticCache.calendarWindow(
            Data(#"{"2026-12-08":{"new":{"id":"new"}}}"#.utf8), into: cached,
            from: "2026-12-01", to: "2026-12-31", pending: []
        ))
        XCTAssertEqual(days.keys.sorted(), ["2026-01-05", "2026-12-08"])
    }

    func testRangedAnswerKeepsAnActivityWaitingToMoveIn() throws {
        // Moved from January, which the answer does not cover.
        let cached = try object(#"{"2026-12-10":{"e1":{"id":"e1","name":"Run"}}}"#)
        let days = try XCTUnwrap(OptimisticCache.calendarWindow(
            Data("{}".utf8), into: cached, from: "2026-12-01", to: "2026-12-31",
            pending: [entryItem("PATCH", #"{"date":"2026-12-10"}"#)]
        ))
        XCTAssertEqual(days["2026-12-10"]?["e1"]?["name"] as? String, "Run")
    }

    // MARK: Nutrition

    func testNutritionFormFollowsThePickedDay() {
        var form = NutritionEditor(date: Date(), logged: nil, allowsDateChange: true)
        XCTAssertTrue(form.isNewDay)
        form.protein = 40
        form.showDay(NutritionValues(kcal: 2000, protein: 120, fat: 60, carbs: nil))
        XCTAssertFalse(form.isNewDay)
        XCTAssertEqual(form.values, NutritionValues(kcal: 2000, protein: 40, fat: 60, carbs: nil))
        form.showDay(nil)
        XCTAssertEqual(form.values, NutritionValues(kcal: nil, protein: 40, fat: nil, carbs: nil))
    }

    func testNutritionSaveKeepsValuesTheFormDidNotKnow() {
        let day = NutritionValues(kcal: 2000, protein: 120, fat: 60, carbs: 200)
        var blind = NutritionEditor(date: Date(), logged: nil, allowsDateChange: true)
        blind.protein = 40
        XCTAssertEqual(blind.totals(over: day), NutritionValues(kcal: 2000, protein: 40, fat: 60, carbs: 200))
        var edited = NutritionEditor(date: Date(), logged: day, allowsDateChange: false)
        edited.fat = nil
        XCTAssertNil(edited.totals(over: day).fat)
        edited.deletesAll = true
        XCTAssertEqual(edited.totals(over: day), NutritionValues())
    }

    // MARK: Weight and datasets

    func testWeightFromHealthKeepsItsDate() {
        let health = DiaryRow(id: 1, date: "2026-12-07", weight: 80, source: .health, healthWeight: 80)
        let app = DiaryRow(id: 2, date: "2026-12-07", weight: 80, source: .app, healthWeight: 81)
        XCTAssertFalse(WeightLogic.allowsDateChange(opened: health))
        XCTAssertTrue(WeightLogic.allowsDateChange(opened: app))
        XCTAssertTrue(WeightLogic.allowsDateChange(opened: nil))
    }

    func testLastDatasetStaysOn() {
        XCTAssertTrue(ExerciseCollections.canHide("gym", hiddenDatasets: ["custom"]))
        XCTAssertFalse(ExerciseCollections.canHide("gym", hiddenDatasets: ["custom", "calisthenics"]))
        XCTAssertTrue(ExerciseCollections.canHide("other", hiddenDatasets: ["custom", "calisthenics"]))
    }

    // MARK: Text limits

    func testServerCapCountsUTF16AndKeepsWholeCharacters() {
        XCTAssertEqual("abc".cappedForServer(3), "abc")
        XCTAssertEqual("abcd".cappedForServer(3), "abc")
        XCTAssertEqual("ab😀".cappedForServer(3), "ab")
    }

    func testLongSessionNoteIsCutWhenSaving() {
        var exercise = LiveExercise(item: WorkoutExercise(exerciseId: "a"), defaultRest: 90)
        var set = WorkoutSet()
        set.notes = String(repeating: "x", count: 700)
        exercise.item.sets = [set]
        var session = LiveSession(date: "2026-12-26", now: 0)
        session.exercises = [exercise]
        XCTAssertEqual(session.workoutInput(60_000).exercises[0].sets[0].notes.count, 500)
    }

    func testQueuedWorkoutWithALongNoteIsRepaired() throws {
        let long = String(repeating: "x", count: 700)
        let body = "{\"title\":\"A\",\"exercises\":[{\"id\":\"1\",\"sets\":[{\"reps\":5,\"notes\":\"\(long)\"}]}]}"
        let item = OutboxItem(
            id: "a", kind: .workout, personId: "p1", key: "workout:w1", method: "POST", path: "/x",
            body: Data(body.utf8), createdAt: Date(timeIntervalSince1970: 1_000)
        )
        let fixed = try XCTUnwrap(OutboxRules.object(OutboxRules.repaired(item).body))
        let exercises = try XCTUnwrap(fixed["exercises"] as? [[String: Any]])
        let sets = try XCTUnwrap(exercises[0]["sets"] as? [[String: Any]])
        XCTAssertEqual((sets[0]["notes"] as? String)?.count, 500)
        XCTAssertEqual(sets[0]["reps"] as? Int, 5)
        XCTAssertEqual(fixed["title"] as? String, "A")
    }

    // MARK: Last time

    func testLastTimeReplacesDefaultNumbersButNotTypedOnes() throws {
        var exercise = LiveExercise(item: WorkoutExercise(exerciseId: "a"), defaultRest: 90)
        exercise.pending.reps = 10
        exercise.seededPending = exercise.pending
        let stored = try JSONDecoder().decode(LiveExercise.self, from: JSONEncoder().encode(exercise))
        XCTAssertEqual(stored.seededPending, exercise.pending)
        var last = WorkoutSet()
        last.reps = 6
        last.weightKg = 60
        var session = LiveSession(date: "2026-12-26", now: 0)
        session.exercises = [stored]
        XCTAssertTrue(session.prefill(0, from: [last]))
        XCTAssertEqual(session.exercises[0].pending.reps, 6)

        exercise.pending.reps = 12
        session.exercises = [exercise]
        session.prefill(0, from: [last])
        XCTAssertEqual(session.exercises[0].pending.reps, 12)
    }

    // MARK: Watch

    func testWorkoutWithoutExercisesIsSentToTheWatch() {
        let session = LiveSession(date: "2026-12-26", now: 0)
        let snapshot = PhoneWatchSessionSnapshot.empty(from: session, name: "Workout", nowMs: 1_000)
        XCTAssertEqual(snapshot.sessionId, session.id)
        XCTAssertFalse(snapshot.canCompleteSet)
        XCTAssertFalse(snapshot.canStartTimer)
        XCTAssertFalse(snapshot.canSkipRest)
    }

    func testWhichEndStopsTheRecording() {
        let asked = Date(timeIntervalSince1970: 1_000)
        var snapshot = PhoneWatchSessionSnapshot.empty(
            from: LiveSession(date: "2026-12-26", now: 0), name: "Workout", nowMs: 900_000
        )
        let id = snapshot.sessionId
        XCTAssertFalse(WatchRecordingRule.ends(snapshot, recordingId: id, since: asked))
        snapshot.isEnded = true
        XCTAssertTrue(WatchRecordingRule.ends(snapshot, recordingId: id, since: asked))
        XCTAssertFalse(WatchRecordingRule.ends(snapshot, recordingId: "other", since: asked))
        // Not named yet: only an end sent after the start counts.
        XCTAssertFalse(WatchRecordingRule.ends(snapshot, recordingId: nil, since: asked))
        snapshot.sentAt = asked.addingTimeInterval(5)
        XCTAssertTrue(WatchRecordingRule.ends(snapshot, recordingId: nil, since: asked))
    }
}
