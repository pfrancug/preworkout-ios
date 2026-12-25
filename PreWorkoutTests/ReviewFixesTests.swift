import XCTest

@testable import PreWorkout

final class ReviewFixesTests: XCTestCase {
    // MARK: Today weight points

    func testDayParserMatchesTheFormatter() {
        let calendar = Calendar(identifier: .gregorian)
        for day in ["2026-01-01", "2026-06-15", "2026-12-31", "2024-02-29", "2000-02-29"] {
            let date = TodayLogic.dayStart(day, calendar: calendar)
            XCTAssertNotNil(date, day)
            XCTAssertEqual(date, DayString.date(from: day), day)
        }
    }

    func testDayParserRefusesWhatIsNotADate() {
        let calendar = Calendar(identifier: .gregorian)
        for day in ["", "bad-date-x", "2026-13-01", "2026-00-10", "2026-04-31", "2026-02-29",
                    "1900-02-29", "2026-01-00", "2026/01/01", "2026-1-1", "2026-01-011"] {
            XCTAssertNil(TodayLogic.dayStart(day, calendar: calendar), day)
        }
    }

    // MARK: Finishing with parked session time

    private func sessionWithParkedTime(_ status: LiveStatus) -> LiveSession {
        var item = WorkoutExercise(exerciseId: "climb")
        item.kind = "session"
        var exercise = LiveExercise(item: item, defaultRest: 90)
        exercise.pending.durationSeconds = 600
        exercise.status = status
        var session = LiveSession(date: "2026-12-09", now: 1_000_000)
        session.exercises = [exercise]
        return session
    }

    func testSkippedSessionStaysSkippedOnFinish() {
        var session = sessionWithParkedTime(.skipped)
        session.commitInProgressForFinish(1_060_000)
        XCTAssertEqual(session.exercises[0].status, .skipped)
        XCTAssertTrue(session.exercises[0].item.sets.isEmpty)
    }

    func testPausedOpenSessionIsSavedOnFinish() {
        var session = sessionWithParkedTime(.active)
        session.commitInProgressForFinish(1_060_000)
        XCTAssertEqual(session.exercises[0].status, .done)
        XCTAssertEqual(session.exercises[0].item.sets.first?.durationSeconds, 600)
    }
}
