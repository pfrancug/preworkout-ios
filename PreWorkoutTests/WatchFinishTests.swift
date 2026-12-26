import XCTest
@testable import PreWorkout

final class WatchFinishTests: XCTestCase {
    private func snapshot(_ change: (inout WatchSessionSnapshot) -> Void = { _ in }) -> WatchSessionSnapshot {
        var snapshot = WatchSessionSnapshot(
            exerciseName: "Plank", exerciseId: "plank", currentSet: 1, plannedSets: 3,
            reps: nil, weightKg: nil, durationSeconds: 30, isSession: false,
            restEnd: nil, restPausedRemaining: nil, isPaused: false, updatedAt: Date(), itemId: "item"
        )
        change(&snapshot)
        return snapshot
    }

    func testTimedSetOffersStartBeforeFinish() {
        let waiting = snapshot { $0.needsTimerStart = true }
        XCTAssertTrue(waiting.canStartTimer)
        XCTAssertFalse(waiting.canCompleteSet)
        let running = snapshot { $0.isSetTimerRunning = true }
        XCTAssertFalse(running.canStartTimer)
        XCTAssertTrue(running.canCompleteSet)
    }

    func testNewCommandsParse() {
        let start = WatchCommandRequest(command: .startTimer, id: "a", itemId: "item", setIndex: 1)
        XCTAssertEqual(WatchCommand.parse(start.payload), start)
        let finish = WatchCommandRequest(command: .finishWorkout, id: "b")
        XCTAssertEqual(WatchCommand.parse(finish.payload), finish)
    }

    func testFinishIsConfirmedOnlyByTheEndedWorkout() {
        let finish = WatchCommandRequest(command: .finishWorkout, id: "b")
        XCTAssertFalse(finish.isConfirmed(by: snapshot { $0.lastCommandId = "b" }))
        XCTAssertTrue(finish.isConfirmed(by: snapshot { $0.isEnded = true }))
    }

    func testHealthReportRoundTrip() {
        let report = WatchHealthReport(sessionId: "w1", state: .saved)
        XCTAssertEqual(WatchHealthReport.parse(report.payload), report)
        XCTAssertNil(WatchHealthReport.parse([:]))
    }

    func testHealthExportSkipsWhatTheWatchRecords() {
        let start = WatchHealthMarks.updated([:], with: .init(sessionId: "w1", state: .recording), now: 1000)
        XCTAssertTrue(WatchHealthMarks.covers("w1", in: start, now: 2000))
        // The watch died before saving: the phone adds the workout after all.
        XCTAssertFalse(WatchHealthMarks.covers("w1", in: start, now: 1000 + WatchHealthMarks.recordingTimeout))
        let saved = WatchHealthMarks.updated(start, with: .init(sessionId: "w1", state: .saved), now: 3000)
        XCTAssertTrue(WatchHealthMarks.covers("w1", in: saved, now: 3000 + 10 * WatchHealthMarks.recordingTimeout))
        let dropped = WatchHealthMarks.updated(start, with: .init(sessionId: "w1", state: .none), now: 3000)
        XCTAssertFalse(WatchHealthMarks.covers("w1", in: dropped, now: 3000))
    }
}
