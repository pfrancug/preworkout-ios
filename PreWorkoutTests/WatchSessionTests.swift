import XCTest

@testable import PreWorkout

/// Phone-side plumbing of the watch live-session mirror (watchOS plan
/// option A): snapshot mapping, application-context encode/decode with
/// the additive freshness/terminal fields, and the command contract.
/// The contract types (`SharedWatch/WatchContract.swift`) are compiled into
/// both apps, so the confirmation rule the watch uses is covered here too;
/// the watch-side store itself lives in the watchOS target, which an
/// iOS-hosted test bundle cannot link.
final class WatchSessionTests: XCTestCase {
    private let now: Double = 1_000_000

    // MARK: - Helpers

    private func makeExercise(
        exerciseId: String = "ex-1",
        loggedSets: Int = 0,
        reps: Int? = 8,
        weightKg: Double? = 60
    ) -> LiveExercise {
        let item = WorkoutExercise(exerciseId: exerciseId)
        var exercise = LiveExercise(item: item, defaultRest: 90)
        exercise.pending.reps = reps
        exercise.pending.weightKg = weightKg
        exercise.item.sets = (0..<loggedSets).map { _ in WorkoutSet() }
        return exercise
    }

    private func makeSession(with exercise: LiveExercise) -> LiveSession {
        var session = LiveSession(date: "2026-12-09", now: now)
        session.exercises = [exercise]
        session.current = 0
        return session
    }

    private func makeSnapshot() -> PhoneWatchSessionSnapshot {
        let exercise = makeExercise(loggedSets: 1)
        return PhoneWatchSessionSnapshot.make(
            from: makeSession(with: exercise),
            shown: exercise,
            exerciseName: "Bench press",
            nowMs: now
        )
    }

    // MARK: - Snapshot mapping

    func testMakeMapsShownExercisePendingTargetAndSetNumber() {
        let snapshot = makeSnapshot()

        XCTAssertEqual(snapshot.exerciseName, "Bench press")
        XCTAssertEqual(snapshot.exerciseId, "ex-1")
        XCTAssertEqual(snapshot.currentSet, 2)
        XCTAssertEqual(snapshot.plannedSets, 3)
        XCTAssertEqual(snapshot.reps, 8)
        XCTAssertEqual(snapshot.weightKg, 60)
        XCTAssertNil(snapshot.durationSeconds)
        XCTAssertEqual(snapshot.isSession, false)
        XCTAssertNil(snapshot.restEnd)
        XCTAssertNil(snapshot.restPausedRemaining)
        XCTAssertFalse(snapshot.isPaused)
        XCTAssertEqual(snapshot.updatedAt.timeIntervalSince1970, now / 1000, accuracy: 0.001)
        XCTAssertNil(snapshot.sentAt)
        XCTAssertNil(snapshot.isEnded)
    }

    func testMakeMapsRunningRestAsAbsoluteEnd() {
        let exercise = makeExercise()
        var session = makeSession(with: exercise)
        session.rest = LiveRest(startedAt: now, durationSec: 90, itemId: "ex-1", setIndex: 1)

        let snapshot = PhoneWatchSessionSnapshot.make(
            from: session, shown: exercise, exerciseName: "Bench press", nowMs: now
        )

        XCTAssertEqual(snapshot.restEnd?.timeIntervalSince1970, (now + 90_000) / 1000)
        XCTAssertNil(snapshot.restPausedRemaining)
    }

    func testMakeMapsPausedRestAsRemainingWholeSeconds() {
        let exercise = makeExercise()
        var session = makeSession(with: exercise)
        var rest = LiveRest(startedAt: now, durationSec: 90, itemId: "ex-1", setIndex: 1)
        rest.pausedRemaining = 42.4
        session.rest = rest
        session.pausedAt = now

        let snapshot = PhoneWatchSessionSnapshot.make(
            from: session, shown: exercise, exerciseName: "Bench press", nowMs: now
        )

        XCTAssertNil(snapshot.restEnd)
        XCTAssertEqual(snapshot.restPausedRemaining, 42)
        XCTAssertTrue(snapshot.isPaused)
    }

    // MARK: - Application context round-trip

    func testApplicationContextRoundTripsFreshnessStamp() throws {
        let stamp = Date(timeIntervalSince1970: 1_100_000)
        var snapshot = makeSnapshot()
        snapshot.sentAt = stamp

        let data = try JSONEncoder().encode(snapshot)
        let context: [String: Any] = [PhoneWatchSessionSnapshot.transportKey: data]
        let payload = try XCTUnwrap(context[PhoneWatchSessionSnapshot.transportKey] as? Data)

        // The watch decodes the same payload with a default JSONDecoder
        // and the same `transportKey` (WatchSessionSnapshot.decode).
        let decoded = try JSONDecoder().decode(PhoneWatchSessionSnapshot.self, from: payload)

        XCTAssertEqual(decoded.sentAt?.timeIntervalSinceReferenceDate ?? 0,
                       stamp.timeIntervalSinceReferenceDate, accuracy: 0.001)
        XCTAssertNil(decoded.isEnded)
        XCTAssertTrue(decoded.hasSameContent(as: snapshot))
    }

    func testApplicationContextRoundTripsTerminalFlag() throws {
        var snapshot = makeSnapshot()
        snapshot.isEnded = true
        snapshot.restEnd = nil

        let data = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(PhoneWatchSessionSnapshot.self, from: data)

        XCTAssertEqual(decoded.isEnded, true)
    }

    func testLegacyPayloadWithoutAdditiveFieldsStillDecodes() throws {
        // Shape sent before `sentAt`/`isEnded` existed: only the
        // non-optional fields. Dates use the default encoder strategy.
        let json = """
        {"exerciseName":"Bench press","currentSet":2,"plannedSets":4,
         "isPaused":true,"updatedAt":0}
        """
        let decoded = try JSONDecoder().decode(
            PhoneWatchSessionSnapshot.self, from: Data(json.utf8)
        )

        XCTAssertNil(decoded.sentAt)
        XCTAssertNil(decoded.isEnded)
        XCTAssertNil(decoded.reps)
        XCTAssertEqual(decoded.currentSet, 2)
        XCTAssertTrue(decoded.isPaused)
    }

    func testHasSameContentIgnoresTimestampsButTracksTerminalFlag() {
        var first = makeSnapshot()
        first.updatedAt = Date(timeIntervalSince1970: 1)
        first.sentAt = Date(timeIntervalSince1970: 2)

        var second = first
        second.updatedAt = Date(timeIntervalSince1970: 3)
        second.sentAt = Date(timeIntervalSince1970: 4)
        XCTAssertTrue(second.hasSameContent(as: first))

        second.isEnded = true
        XCTAssertFalse(second.hasSameContent(as: first))

        var third = first
        third.isPaused = true
        XCTAssertFalse(third.hasSameContent(as: first))
    }

    // MARK: - Command payloads and parsing

    func testCommandPayloadKeysStayOnTheWireContract() {
        let pause = WatchCommandRequest(command: .pause, id: "c-1").payload
        XCTAssertEqual(pause["watchCommand"] as? String, "pause")
        XCTAssertEqual(pause["commandId"] as? String, "c-1")
        XCTAssertEqual(pause.count, 2)
        XCTAssertEqual(WatchCommandRequest(command: .resume).payload["watchCommand"] as? String, "resume")

        let complete = WatchCommandRequest(command: .completeSet, id: "c-2", itemId: "item-1", setIndex: 3)
        XCTAssertEqual(complete.payload["watchCommand"] as? String, "completeSet")
        XCTAssertEqual(complete.payload["itemId"] as? String, "item-1")
        XCTAssertEqual(complete.payload["setIndex"] as? Int, 3)
        XCTAssertEqual(complete.payload.count, 4)
        XCTAssertEqual(WatchCommand.parse(complete.payload), complete)
    }

    func testParsePauseAndResume() {
        let pause = WatchCommand.parse(["watchCommand": "pause"])
        XCTAssertEqual(pause?.command, WatchCommand.pause)
        XCTAssertNil(pause?.setIndex)

        let resume = WatchCommand.parse(["watchCommand": "resume"])
        XCTAssertEqual(resume?.command, WatchCommand.resume)
        XCTAssertNil(resume?.setIndex)
    }

    func testParseSetCommandsCarryExerciseAndSet() {
        for command in ["completeSet", "skipRest"] {
            let request = WatchCommand.parse(["watchCommand": command, "itemId": "item-1", "setIndex": 3])
            XCTAssertEqual(request?.command.rawValue, command)
            XCTAssertEqual(request?.itemId, "item-1")
            XCTAssertEqual(request?.setIndex, 3)
        }
    }

    func testParseRejectsUnknownAndMalformedShapes() {
        XCTAssertNil(WatchCommand.parse([:]))
        XCTAssertNil(WatchCommand.parse(["watchCommand": "start"]))
        XCTAssertNil(WatchCommand.parse(["watchCommand": 7]))
        XCTAssertNil(WatchCommand.parse(["other": "pause"]))
        // completeSet without the exercise and an integer set number is never applied.
        XCTAssertNil(WatchCommand.parse(["watchCommand": "completeSet"]))
        XCTAssertNil(WatchCommand.parse(["watchCommand": "completeSet", "setIndex": 3]))
        XCTAssertNil(WatchCommand.parse(["watchCommand": "completeSet", "itemId": "a", "setIndex": "3"]))
        XCTAssertNil(WatchCommand.parse(["watchCommand": "completeSet", "itemId": "a", "setIndex": 3.5]))
    }

    func testParseToleratesExtraKeys() {
        let request = WatchCommand.parse(["watchCommand": "pause", "unknown": [1, 2]])
        XCTAssertEqual(request?.command, WatchCommand.pause)
    }
}
