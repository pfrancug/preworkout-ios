import XCTest

@testable import PreWorkout

/// Rules of the live session that the phone and the watch share, and the draft
/// file that keeps it.
final class LiveSessionTests: XCTestCase {
    private let now: Double = 1_000_000

    private func exercise(_ exerciseId: String, logged: Int = 0, group: String? = nil) -> LiveExercise {
        var item = WorkoutExercise(exerciseId: exerciseId)
        item.groupId = group
        var e = LiveExercise(item: item, defaultRest: 90)
        e.pending.reps = 8
        e.item.sets = (0..<logged).map { _ in WorkoutSet() }
        return e
    }

    private func session(_ exercises: [LiveExercise], current: Int = 0) -> LiveSession {
        var s = LiveSession(date: "2026-12-09", now: now)
        s.exercises = exercises
        s.current = current
        return s
    }

    private func request(_ command: WatchCommand, _ e: LiveExercise) -> WatchCommandRequest {
        WatchCommandRequest(command: command, id: "c", itemId: e.item.id, setIndex: e.shownSetNumber)
    }

    // MARK: Finishing a set

    func testFinishSetSavesTheRunningTimer() {
        var s = session([exercise("plank")])
        s.exercises[0].pending.holdSeconds = 60
        s.startSetTimer(now, target: nil, field: .hold)
        s.finishSet(now + 42_000)

        XCTAssertEqual(s.exercises[0].item.sets.first?.holdSeconds, 42)
        XCTAssertNil(s.setTimer)
        XCTAssertEqual(s.rest?.itemId, s.exercises[0].item.id)
    }

    func testTimerKeepsFieldAndStepThroughTheDraft() throws {
        let timer = PhaseTimer(startedAt: now, targetSec: 30, itemId: "a", field: .duration, stepIndex: 1)
        let decoded = try JSONDecoder().decode(PhaseTimer.self, from: JSONEncoder().encode(timer))
        XCTAssertEqual(decoded, timer)

        let old = try JSONDecoder().decode(PhaseTimer.self, from: Data(#"{"startedAt":1}"#.utf8))
        XCTAssertNil(old.field)
        XCTAssertNil(old.stepIndex)
    }

    func testShownSetNumberNeverPassesThePlan() {
        XCTAssertEqual(exercise("a", logged: 2).shownSetNumber, 3)
        let done = exercise("a", logged: 3)
        XCTAssertTrue(done.isComplete)
        XCTAssertEqual(done.shownSetNumber, 3)
        XCTAssertEqual(done.shownPlannedSets, 3)
    }

    // MARK: Watch commands

    func testWatchCompletesTheShownSetOnce() {
        var s = session([exercise("a")])
        let tap = request(.completeSet, s.exercises[0])

        XCTAssertTrue(s.apply(tap, now))
        XCTAssertEqual(s.exercises[0].item.sets.count, 1)
        s.closeRest(now)
        XCTAssertFalse(s.apply(tap, now), "the same tap must not log a second set")
        XCTAssertEqual(s.exercises[0].item.sets.count, 1)
    }

    func testWatchCommandForAnotherExerciseIsRefused() {
        // The same catalog exercise twice: only the workout item id tells them apart.
        var s = session([exercise("a"), exercise("a")])
        let tap = request(.completeSet, s.exercises[0])
        s.goTo(1)
        XCTAssertFalse(s.apply(tap, now))
        XCTAssertEqual(s.loggedSetCount, 0)
    }

    func testWatchSkipsOnlyARunningRest() {
        var s = session([exercise("a")])
        XCTAssertFalse(s.apply(request(.skipRest, s.exercises[0]), now))
        s.finishSet(now)
        XCTAssertNotNil(s.rest)
        XCTAssertFalse(s.apply(request(.completeSet, s.exercises[0]), now), "no set is finished during a rest")
        XCTAssertTrue(s.apply(request(.skipRest, s.exercises[0]), now + 20_000))
        XCTAssertNil(s.rest)
        XCTAssertEqual(s.exercises[0].item.sets.first?.restSeconds, 20)
    }

    func testCommandIsConfirmedByItsIdOrTheNewState() {
        let e = exercise("a")
        let s = session([e])
        var snapshot = PhoneWatchSessionSnapshot.make(from: s, shown: e, exerciseName: "A", nowMs: now)
        let tap = request(.completeSet, e)
        XCTAssertTrue(snapshot.canCompleteSet)
        XCTAssertFalse(tap.isConfirmed(by: snapshot))
        snapshot.lastCommandId = tap.id
        XCTAssertTrue(tap.isConfirmed(by: snapshot))
        snapshot.lastCommandId = nil
        snapshot.currentSet += 1
        XCTAssertTrue(tap.isConfirmed(by: snapshot))
    }

    // MARK: Saving

    func testSupersetWithOneTrainedMemberIsSavedAsAPlainExercise() {
        let s = session([exercise("a", logged: 1, group: "g"), exercise("b", group: "g")])
        let input = s.workoutInput(now)
        XCTAssertEqual(input.exercises.count, 1)
        XCTAssertNil(input.exercises.first?.groupId)
    }

    func testForgottenSessionEndsAtTheLastSet() {
        var s = session([exercise("a")])
        s.finishSet(now + 20 * 60_000)
        XCTAssertEqual(s.trainedMinutes(now + 40 * 60_000), 40)
        XCTAssertEqual(s.trainedMinutes(now + 600 * 60_000), 20)
        s.durationMin = 35
        XCTAssertEqual(s.workoutInput(now + 600 * 60_000).durationMin, 35)
    }

    // MARK: Repeating a workout

    func testRepeatProposesEachSetOfLastTime() {
        var previous = WorkoutExercise(exerciseId: "a")
        previous.sets = [10, 8].map { reps in
            var set = WorkoutSet()
            set.reps = reps
            set.restSeconds = 240
            return set
        }
        var s = session([LiveExercise(repeating: previous, defaultRest: 90)])
        XCTAssertNotEqual(s.exercises[0].item.id, previous.id)
        XCTAssertEqual(s.exercises[0].plannedSets, 2)
        XCTAssertEqual(s.exercises[0].restSeconds, 90)
        XCTAssertEqual(s.exercises[0].pending.reps, 10)
        s.finishSet(now)
        XCTAssertEqual(s.exercises[0].pending.reps, 8)
    }

    // MARK: Draft

    func testExerciseIdIsRemappedEverywhere() {
        var s = session([exercise("local", logged: 1), exercise("b")])
        s.remapExercise(from: "local", to: "server")
        XCTAssertEqual(s.exercises.map(\.item.exerciseId), ["server", "b"])
    }

    func testUnreadableDraftIsKeptAside() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("p.json")
        let broken = Data(#"{"version":2}"#.utf8)
        try broken.write(to: url)

        XCTAssertNil(LiveStoreStorage.read(at: url))
        XCTAssertEqual(try Data(contentsOf: LiveStoreStorage.backupURL(for: url)), broken)

        let s = session([exercise("a", logged: 1)])
        LiveStoreStorage.write(s, at: url)
        XCTAssertEqual(LiveStoreStorage.read(at: url), s)

        // A value JSON can't hold: the last good draft stays.
        var bad = s
        bad.rpe = .nan
        LiveStoreStorage.write(bad, at: url)
        XCTAssertEqual(LiveStoreStorage.read(at: url), s)

        LiveStoreStorage.write(nil, at: url)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }
}
