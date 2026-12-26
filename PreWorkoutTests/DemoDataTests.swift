import XCTest
@testable import PreWorkout

/// The screenshot run shows nothing useful when a sample answer doesn't decode.
final class DemoDataTests: XCTestCase {
    private func check<T: Decodable>(_ type: T.Type, _ path: String) {
        do {
            let data = try JSONSerialization.data(withJSONObject: DemoServer.answer(path), options: .fragmentsAllowed)
            _ = try JSONDecoder().decode(T.self, from: data)
        } catch {
            XCTFail("\(path): \(error)")
        }
    }

    func testSampleAnswersDecode() {
        check(AuthSession.self, "/auth/session")
        check([Person].self, "/people")
        check([Exercise].self, "/exercises")
        check(UserSettings.self, "/people/p1/settings")
        check([DiaryRow].self, "/people/p1/diary")
        check(NutritionGoal?.self, "/people/p1/goals")
        check([WorkoutSummary].self, "/people/p1/workouts")
        check(Workout.self, "/people/p1/workouts/w1")
        check(CalendarEntries.self, "/people/p1/calendar/entries")
        check([String: String].self, "/people/p1/calendar/notes")
    }
}
