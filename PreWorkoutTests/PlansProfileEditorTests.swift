import XCTest

@testable import PreWorkout

/// Plan-from-workout conversion, profile edit merging and editor limits.
final class PlansProfileEditorTests: XCTestCase {
    private func set(_ configure: (inout WorkoutSet) -> Void) -> WorkoutSet {
        var set = WorkoutSet()
        configure(&set)
        return set
    }

    private func workout(_ exercises: [WorkoutExercise]) -> Workout {
        Workout(WorkoutInput(date: "2026-01-05", title: "Day A", exercises: exercises))
    }

    func testTimedAndDistanceSetsKeepTargets() {
        var run = WorkoutExercise(exerciseId: "run")
        run.sets = [set { $0.durationSeconds = 1500; $0.distanceM = 5000 }]

        let planned = workout([run]).asPlanDays(nameOf: { $0 })[0].exercises[0]

        XCTAssertEqual(planned.targetHoldMax, 1500)
        XCTAssertFalse(planned.progressionTarget.isEmpty)
    }

    func testComboKeepsEveryMovement() {
        var combo = WorkoutExercise(exerciseId: "a")
        combo.sequence = ["a", "b"]
        combo.sets = [set {
            $0.reps = 5
            $0.steps = [WorkoutSetStep(exerciseId: "a", reps: 1), WorkoutSetStep(exerciseId: "b", reps: 5)]
        }]

        let planned = workout([combo]).asPlanDays(nameOf: { $0 })[0].exercises

        XCTAssertEqual(planned.map(\.exerciseId), ["a", "b"])
        XCTAssertEqual(planned.map(\.targetRepsMax), [1, 5])
        XCTAssertTrue(planned[0].notes.contains("a → b"))
    }

    func testLargeWorkoutIsSplitIntoDaysWithinTheServerLimit() {
        let exercises = (0..<45).map { WorkoutExercise(exerciseId: "e\($0)") }

        let days = workout(exercises).asPlanDays(nameOf: { $0 })

        XCTAssertEqual(days.map(\.exercises.count), [40, 5])
    }

    func testSupersetLabelsSkipSingleMembers() {
        var first = WorkoutExercise(exerciseId: "a")
        first.groupId = "g1"
        var second = WorkoutExercise(exerciseId: "b")
        second.groupId = "g1"
        var alone = WorkoutExercise(exerciseId: "c")
        alone.groupId = "g2"

        XCTAssertEqual(SupersetLabels.labels(for: [first, second, alone]), ["g1": "A"])
    }

    func testProfileMergeAppliesOnlyEditedFields() {
        let base = UserSettings(name: "Ala", age: "30", height: "170", sex: "female", weight: "60")
        var form = base
        form.height = "172"
        var latest = base
        latest.weight = "58"
        latest.activity = 1.55
        latest.name = "Alicja"

        let merged = ProfileEdit.merged(base: base, form: form, onto: latest)

        XCTAssertEqual(merged.height, "172")
        XCTAssertEqual(merged.weight, "58")
        XCTAssertEqual(merged.activity, 1.55)
        XCTAssertEqual(merged.name, "Alicja")
    }

    func testSessionDraftKeepsSetsUntilSave() {
        var draft = DraftExercise(exerciseId: "a", sets: [WorkoutSet(), WorkoutSet()])
        draft.kind = "session"

        XCTAssertEqual(draft.output.sets.count, 1)
        XCTAssertEqual(draft.sets.count, 2)
    }

    func testWorkoutDatedInTheFutureIsRejected() {
        var draft = WorkoutDraft()
        XCTAssertNil(draft.validationError)

        draft.date = Date().addingTimeInterval(2 * 86_400)

        XCTAssertNotNil(draft.validationError)
    }

    func testWorkoutExerciseCountLimit() {
        var draft = WorkoutDraft()
        draft.exercises = (0...WorkoutDraft.maxExercises).map { DraftExercise(exerciseId: "e\($0)") }

        XCTAssertNotNil(draft.validationError)
    }

    func testExerciseInputLimits() {
        var input = ExerciseInput()
        input.name = "Row"
        XCTAssertNil(input.limitError)
        input.equipment = [String(repeating: "x", count: 61)]
        XCTAssertNotNil(input.limitError)
    }
}
