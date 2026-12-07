import XCTest

@testable import PreWorkout

/// Pure Today derivations extracted from `TodayView` (N13 Today slice):
/// loading state, nutrition/steps totals, weight window, last-workout
/// picks and the heatmap window/counts.
final class TodayLogicTests: XCTestCase {
    private func day(_ string: String) -> Date { DayString.date(from: string)! }

    private func makeWorkout(
        id: String, date: String, title: String = "", planDayName: String? = nil
    ) -> WorkoutSummary {
        WorkoutSummary(
            id: id, date: date, title: title, categoryId: nil, calendarEntryId: nil,
            planDayId: nil, planDayName: planDayName, planName: nil, durationMin: nil,
            rpe: nil, exerciseCount: 0, setCount: 0, exerciseNames: []
        )
    }

    private func makeHealthWorkout(uuid: String = "h1", date: String, start: String) -> HealthWorkout {
        HealthWorkout(
            uuid: uuid, date: date, start: start, end: start, activityType: 37,
            activityName: "Run", durationSec: 1800, kcal: nil, distanceM: nil, avgHr: nil,
            maxHr: nil, minHr: nil, elevationM: nil, stepCount: nil, swimStrokes: nil,
            indoor: nil, sourceName: "Watch", device: ""
        )
    }

    func testConstants() {
        XCTAssertEqual(TodayLogic.heatmapWeeks, 12)
        XCTAssertEqual(TodayLogic.stepsDays, 35)
    }

    func testHasCachedData() throws {
        XCTAssertFalse(TodayLogic.hasCachedData(
            diary: [], goal: nil, workouts: [], steps: [], healthWorkouts: []
        ))
        // Any single source counts as cached data.
        XCTAssertTrue(TodayLogic.hasCachedData(
            diary: [DiaryRow(id: 1, date: "2026-12-07", weight: nil)],
            goal: nil, workouts: [], steps: [], healthWorkouts: []
        ))
        let goal = try JSONDecoder().decode(NutritionGoal.self, from: Data("{}".utf8))
        XCTAssertTrue(TodayLogic.hasCachedData(
            diary: [], goal: goal, workouts: [], steps: [], healthWorkouts: []
        ))
        XCTAssertTrue(TodayLogic.hasCachedData(
            diary: [], goal: nil,
            workouts: [makeWorkout(id: "w1", date: "2026-12-07")],
            steps: [], healthWorkouts: []
        ))
        XCTAssertTrue(TodayLogic.hasCachedData(
            diary: [], goal: nil, workouts: [],
            steps: [HealthStepsHour(date: "2026-12-07", hour: 8, steps: 10)],
            healthWorkouts: []
        ))
        XCTAssertTrue(TodayLogic.hasCachedData(
            diary: [], goal: nil, workouts: [], steps: [],
            healthWorkouts: [makeHealthWorkout(date: "2026-12-07", start: "2026-12-07T08:00:00")]
        ))
    }

    func testInitialLoadingAndError() {
        XCTAssertTrue(TodayLogic.showsInitialLoading(hasLoaded: false, hasCachedData: false))
        XCTAssertFalse(TodayLogic.showsInitialLoading(hasLoaded: true, hasCachedData: false))
        XCTAssertFalse(TodayLogic.showsInitialLoading(hasLoaded: false, hasCachedData: true))

        XCTAssertTrue(TodayLogic.showsInitialError(
            hasLoaded: true, hasCachedData: false, loadError: "boom"))
        XCTAssertFalse(TodayLogic.showsInitialError(
            hasLoaded: false, hasCachedData: false, loadError: "boom"))
        XCTAssertFalse(TodayLogic.showsInitialError(
            hasLoaded: true, hasCachedData: true, loadError: "boom"))
        XCTAssertFalse(TodayLogic.showsInitialError(
            hasLoaded: true, hasCachedData: false, loadError: nil))
    }

    func testTodayNutrition() {
        let diary = [
            DiaryRow(id: 1, date: "2026-12-07T08:00:00", weight: nil, kcal: 500, protein: 10),
            DiaryRow(id: 2, date: "2026-12-07", weight: nil, fat: 5),
            DiaryRow(id: 3, date: "2026-12-06", weight: nil, kcal: 999),
            DiaryRow(id: 4, date: "2026-12-07T20:00:00", weight: nil),
        ]
        let values = TodayLogic.todayNutrition(diary: diary, today: "2026-12-07")
        XCTAssertEqual(values?.kcal, 500)
        XCTAssertEqual(values?.protein, 10)
        XCTAssertEqual(values?.fat, 5)
        XCTAssertNil(values?.carbs)

        XCTAssertNil(TodayLogic.todayNutrition(diary: [], today: "2026-12-07"))
        XCTAssertNil(TodayLogic.todayNutrition(
            diary: [DiaryRow(id: 5, date: "2026-12-07", weight: nil, kcal: 0)],
            today: "2026-12-07"
        ))
    }

    func testFraction() {
        XCTAssertEqual(TodayLogic.fraction(50, 200), 0.25, accuracy: 1e-9)
        XCTAssertEqual(TodayLogic.fraction(200, 200), 1, accuracy: 1e-9)
        XCTAssertEqual(TodayLogic.fraction(300, 200), 1, accuracy: 1e-9)
        XCTAssertEqual(TodayLogic.fraction(-10, 200), 0, accuracy: 1e-9)
        XCTAssertEqual(TodayLogic.fraction(50, nil), 0, accuracy: 1e-9)
        XCTAssertEqual(TodayLogic.fraction(50, 0), 0, accuracy: 1e-9)
        XCTAssertEqual(TodayLogic.fraction(50, -5), 0, accuracy: 1e-9)
    }

    func testStepsByHourAndToday() {
        let steps = [
            HealthStepsHour(date: "2026-12-07", hour: 7, steps: 3),
            HealthStepsHour(date: "2026-12-07", hour: 7, steps: 4),
            HealthStepsHour(date: "2026-12-07", hour: 8, steps: 10),
            HealthStepsHour(date: "2026-12-06", hour: 8, steps: 999),
        ]
        XCTAssertEqual(TodayLogic.stepsByHour(steps, today: "2026-12-07"), [7: 7, 8: 10])
        XCTAssertEqual(TodayLogic.stepsToday(steps, today: "2026-12-07"), 17)
        XCTAssertEqual(TodayLogic.stepsToday(steps, today: "2026-12-05"), 0)
    }

    func testStepsAverage() {
        let now = day("2026-12-07")
        let steps = [
            HealthStepsHour(date: "2026-11-30", hour: 8, steps: 9999),
            HealthStepsHour(date: "2026-12-01", hour: 8, steps: 60),
            HealthStepsHour(date: "2026-12-01", hour: 9, steps: 40),
            HealthStepsHour(date: "2026-12-02", hour: 8, steps: 0),
            HealthStepsHour(date: "2026-12-03", hour: 8, steps: 201),
        ]
        // (100 + 201) / 2 days with steps, integer division; 2026-11-30 is
        // outside the -6 day window and the zero day is not counted.
        XCTAssertEqual(TodayLogic.stepsAverage(steps, now: now), 150)
        XCTAssertEqual(TodayLogic.stepsAverage([], now: now), 0)
        XCTAssertEqual(TodayLogic.stepsAverage(
            [HealthStepsHour(date: "2026-12-07", hour: 8, steps: 0)], now: now), 0)
    }

    func testWeightPoints() {
        let diary = [
            DiaryRow(id: 1, date: "2026-12-03T10:00:00", weight: 82),
            DiaryRow(id: 2, date: "2026-12-01", weight: nil, healthWeight: 79.5),
            DiaryRow(id: 3, date: "2026-12-02", weight: 0),
            DiaryRow(id: 4, date: "bad-date-x", weight: 80),
            DiaryRow(id: 5, date: "2026-12-04", weight: nil, source: .health),
        ]
        let points = TodayLogic.weightPoints(diary: diary)
        XCTAssertEqual(points.map(\.day), ["2026-12-01", "2026-12-03"])
        XCTAssertEqual(points.map(\.kg), [79.5, 82])
        XCTAssertEqual(points.map(\.id), ["2026-12-01", "2026-12-03"])
        XCTAssertTrue(TodayLogic.weightPoints(diary: []).isEmpty)
    }

    func testWeightWindow() {
        let now = day("2026-12-07")
        XCTAssertEqual(TodayLogic.weightWindowStart(now: now), "2026-12-01")

        func point(_ key: String) -> TodayLogic.WeightPoint {
            TodayLogic.WeightPoint(day: key, date: DayString.date(from: key)!, kg: 80)
        }
        let points = [point("2026-11-30"), point("2026-12-01"), point("2026-12-07")]
        XCTAssertEqual(
            TodayLogic.recentWeightPoints(points, windowStart: "2026-12-01").map(\.day),
            ["2026-12-01", "2026-12-07"]
        )
        XCTAssertEqual(
            TodayLogic.recentWeightPoints(points, windowStart: "").map(\.day),
            ["2026-11-30", "2026-12-01", "2026-12-07"]
        )
    }

    func testWeightChange() {
        let up = TodayLogic.weightChange(2.34)
        XCTAssertEqual(up.rounded, 2.3, accuracy: 1e-9)
        XCTAssertEqual(up.icon, "arrow.up.right")
        XCTAssertEqual(up.sign, "+")

        let down = TodayLogic.weightChange(-1.24)
        XCTAssertEqual(down.rounded, -1.2, accuracy: 1e-9)
        XCTAssertEqual(down.icon, "arrow.down.right")
        XCTAssertEqual(down.sign, "")

        let flat = TodayLogic.weightChange(0.04)
        XCTAssertEqual(flat.rounded, 0, accuracy: 1e-9)
        XCTAssertEqual(flat.icon, "arrow.right")
        XCTAssertEqual(flat.sign, "")

        let tinyDown = TodayLogic.weightChange(-0.04)
        XCTAssertEqual(tinyDown.rounded, 0, accuracy: 1e-9)
        XCTAssertEqual(tinyDown.icon, "arrow.right")
        XCTAssertEqual(tinyDown.sign, "")
    }

    func testLastWorkout() {
        XCTAssertNil(TodayLogic.lastWorkout(in: []))
        let workouts = [
            makeWorkout(id: "a", date: "2026-12-05T09:00:00"),
            makeWorkout(id: "b", date: "2026-12-05T09:00:00"),
            makeWorkout(id: "c", date: "2026-12-04T09:00:00"),
        ]
        XCTAssertEqual(TodayLogic.lastWorkout(in: workouts)?.id, "b")
        XCTAssertEqual(TodayLogic.lastWorkout(in: [
            makeWorkout(id: "z", date: "2026-12-04T09:00:00"),
            makeWorkout(id: "a", date: "2026-12-06T09:00:00"),
        ])?.id, "a")
    }

    func testNewerHealthWorkout() {
        let last = makeWorkout(id: "w1", date: "2026-12-05T20:00:00")
        XCTAssertNil(TodayLogic.newerHealthWorkout(healthWorkouts: [], lastWorkout: last))
        XCTAssertNil(TodayLogic.newerHealthWorkout(healthWorkouts: [], lastWorkout: nil))

        let tied = [
            makeHealthWorkout(uuid: "early", date: "2026-12-05", start: "2026-12-05T08:00:00"),
            makeHealthWorkout(uuid: "late", date: "2026-12-05", start: "2026-12-05T18:00:00"),
            makeHealthWorkout(uuid: "old", date: "2026-12-04", start: "2026-12-04T23:00:00"),
        ]
        // No PreWorkout workout: the latest Health one (date, then start) wins.
        XCTAssertEqual(
            TodayLogic.newerHealthWorkout(healthWorkouts: tied, lastWorkout: nil)?.uuid, "late")
        // Same day as the last PreWorkout workout is not newer.
        XCTAssertNil(TodayLogic.newerHealthWorkout(healthWorkouts: tied, lastWorkout: last))
        // Strictly newer day wins; strictly older loses.
        let newer = tied + [makeHealthWorkout(
            uuid: "new", date: "2026-12-06", start: "2026-12-06T07:00:00")]
        XCTAssertEqual(
            TodayLogic.newerHealthWorkout(healthWorkouts: newer, lastWorkout: last)?.uuid, "new")
        XCTAssertNil(TodayLogic.newerHealthWorkout(
            healthWorkouts: [tied[2]], lastWorkout: last))
    }

    func testWorkoutTitle() {
        XCTAssertEqual(TodayLogic.workoutTitle(
            makeWorkout(id: "w", date: "2026-12-07", title: "Legs", planDayName: "Day A")), "Legs")
        XCTAssertEqual(TodayLogic.workoutTitle(
            makeWorkout(id: "w", date: "2026-12-07", planDayName: "Day A")), "Day A")
        XCTAssertEqual(TodayLogic.workoutTitle(
            makeWorkout(id: "w", date: "2026-12-07")), String(localized: "Workout"))
    }

    func testWorkoutAndHealthDays() {
        let workouts = [
            makeWorkout(id: "1", date: "2026-12-01T09:00:00"),
            makeWorkout(id: "2", date: "2026-12-01T18:00:00"),
            makeWorkout(id: "3", date: "2026-12-02"),
        ]
        XCTAssertEqual(TodayLogic.workoutDays(in: workouts),
                       ["2026-12-01": 2, "2026-12-02": 1])
        XCTAssertEqual(TodayLogic.workoutDays(in: []), [:])

        let health = [
            makeHealthWorkout(uuid: "h1", date: "2026-12-01", start: "2026-12-01T08:00:00"),
            makeHealthWorkout(uuid: "h2", date: "2026-12-01", start: "2026-12-01T09:00:00"),
            makeHealthWorkout(uuid: "h3", date: "2026-12-03", start: "2026-12-03T08:00:00"),
        ]
        XCTAssertEqual(TodayLogic.healthDays(in: health),
                       ["2026-12-01": 2, "2026-12-03": 1])
        XCTAssertEqual(TodayLogic.healthDays(in: []), [:])
    }

    func testHeatmapWindow() {
        let calendar = TodayLogic.mondayCalendar
        // 2026-12-07 is a Monday; Wednesday and Sunday belong to its week.
        for nowString in ["2026-12-07", "2026-12-09", "2026-12-13"] {
            let window = TodayLogic.heatmapWindow(weeks: 12, now: day(nowString), calendar: calendar)
            XCTAssertEqual(DayString.string(from: window.thisWeek), "2026-12-07")
            XCTAssertEqual(DayString.string(from: window.start), "2026-09-21")
        }
        let single = TodayLogic.heatmapWindow(weeks: 1, now: day("2026-12-09"), calendar: calendar)
        XCTAssertEqual(single.start, single.thisWeek)
    }

    func testWorkoutDaysThisWeek() {
        let mine = ["2026-12-07": 1, "2026-11-30": 2]
        let health = ["2026-12-08": 1, "2026-12-10": 1]
        XCTAssertEqual(TodayLogic.workoutDaysThisWeek(
            mine: mine, health: health, thisWeekKey: "2026-12-07", todayKey: "2026-12-09"), 2)
        XCTAssertEqual(TodayLogic.workoutDaysThisWeek(
            mine: [:], health: [:], thisWeekKey: "2026-12-07", todayKey: "2026-12-09"), 0)
        // Same day in both sources is one workout day, not two.
        XCTAssertEqual(TodayLogic.workoutDaysThisWeek(
            mine: ["2026-12-07": 3], health: ["2026-12-07": 1],
            thisWeekKey: "2026-12-07", todayKey: "2026-12-09"), 1)
    }
}
