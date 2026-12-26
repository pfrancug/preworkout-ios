import XCTest

@testable import PreWorkout

final class LastTimeTests: XCTestCase {
    private func set(_ reps: Int?, _ kg: Double?, warmup: Bool = false) -> WorkoutSet {
        var set = WorkoutSet()
        set.reps = reps
        set.weightKg = kg
        set.isWarmup = warmup
        return set
    }

    private func session(_ exercise: LiveExercise) -> LiveSession {
        var session = LiveSession(date: "2026-12-26", now: 0)
        session.exercises = [exercise]
        return session
    }

    func testPrefillFillsAnUntouchedExercise() {
        var live = session(LiveExercise(item: WorkoutExercise(exerciseId: "a"), defaultRest: 90))
        XCTAssertTrue(live.prefill(0, from: [set(8, 60), set(6, 60)]))
        XCTAssertEqual(live.exercises[0].pending.reps, 8)
        XCTAssertEqual(live.exercises[0].pending.weightKg, 60)
        XCTAssertFalse(live.prefill(0, from: [set(1, 1)]))
    }

    func testPrefillKeepsPlanRepsAndAddsWeight() {
        var exercise = LiveExercise(item: WorkoutExercise(exerciseId: "a"), defaultRest: 90)
        exercise.pending.reps = 12
        var live = session(exercise)
        XCTAssertTrue(live.prefill(0, from: [set(8, 60)]))
        XCTAssertEqual(live.exercises[0].pending.reps, 12)
        XCTAssertEqual(live.exercises[0].pending.weightKg, 60)
    }

    func testPrefillLeavesAStartedExercise() {
        var exercise = LiveExercise(item: WorkoutExercise(exerciseId: "a"), defaultRest: 90)
        exercise.item.sets = [set(5, 50)]
        var live = session(exercise)
        XCTAssertFalse(live.prefill(0, from: [set(8, 60)]))
    }

    func testRemovingUnfinishedKeepsLoggedSets() {
        var started = LiveExercise(item: WorkoutExercise(exerciseId: "a"), defaultRest: 90)
        started.item.sets = [set(5, 50)]
        started.status = .active
        var live = session(started)
        live.exercises.append(LiveExercise(item: WorkoutExercise(exerciseId: "b"), defaultRest: 90))
        live.removeIncomplete()
        XCTAssertEqual(live.exercises.map(\.item.exerciseId), ["a"])
        XCTAssertEqual(live.exercises[0].item.sets.count, 1)
        XCTAssertEqual(live.exercises[0].status, .skipped)
    }
}
