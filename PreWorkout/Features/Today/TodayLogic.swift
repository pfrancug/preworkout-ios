import Foundation

/// Pure derivations for the Today screen: cached-data/loading state,
/// nutrition and steps totals, the weight trend window, last-workout
/// picks and the heatmap window/counts. No view state — every input
/// arrives as a parameter (bodies moved verbatim from `TodayView`).
enum TodayLogic {
    static let heatmapWeeks = 12
    static let stepsDays = 35

    /// Computed so it follows the phone's current time zone.
    static var mondayCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        return calendar
    }

    struct WeightPoint: Identifiable {
        let day: String
        let date: Date
        let kg: Double
        var id: String { day }
    }

    static func hasCachedData(
        diary: [DiaryRow], goal: NutritionGoal?, workouts: [WorkoutSummary],
        steps: [HealthStepsHour], healthWorkouts: [HealthWorkout]
    ) -> Bool {
        !diary.isEmpty || goal != nil || !workouts.isEmpty || !steps.isEmpty || !healthWorkouts.isEmpty
    }

    static func showsInitialLoading(hasLoaded: Bool, hasCachedData: Bool) -> Bool {
        !hasLoaded && !hasCachedData
    }

    static func showsInitialError(hasLoaded: Bool, hasCachedData: Bool, loadError: String?) -> Bool {
        hasLoaded && !hasCachedData && loadError != nil
    }

    static func todayNutrition(diary: [DiaryRow], today: String) -> NutritionValues? {
        let rows = diary.filter { String($0.date.prefix(10)) == today && $0.hasNutrition }
        return NutritionValues.diary(rows)
    }

    /// Today's intake, or that of the latest logged day, summed like `todayNutrition`.
    static func intake(diary: [DiaryRow], today: String) -> (day: String, values: NutritionValues)? {
        if let values = todayNutrition(diary: diary, today: today) { return (today, values) }
        let days = Set(diary.filter(\.hasNutrition).map { String($0.date.prefix(10)) })
        for day in days.sorted(by: >) {
            if let values = todayNutrition(diary: diary, today: day) { return (day, values) }
        }
        return nil
    }

    static func fraction(_ value: Double, _ target: Double?) -> Double {
        guard let target, target > 0 else { return 0 }
        return min(max(value / target, 0), 1)
    }

    static func stepsByHour(_ steps: [HealthStepsHour], today: String) -> [Int: Int] {
        Dictionary(steps.filter { $0.date == today }.map { ($0.hour, $0.steps) }, uniquingKeysWith: +)
    }

    static func stepsToday(_ steps: [HealthStepsHour], today: String) -> Int {
        stepsByHour(steps, today: today).values.reduce(0, +)
    }

    /// Mean of the last 7 days that have steps, today included.
    static func stepsAverage(
        _ steps: [HealthStepsHour], now: Date = Date(), calendar: Calendar = .current
    ) -> Int {
        guard let start = calendar.date(byAdding: .day, value: -6, to: now) else { return 0 }
        let from = DayString.string(from: start)
        var totals: [String: Int] = [:]
        for hour in steps where hour.date >= from { totals[hour.date, default: 0] += hour.steps }
        let values = totals.values.filter { $0 > 0 }
        return values.isEmpty ? 0 : values.reduce(0, +) / values.count
    }

    static func weightPoints(diary: [DiaryRow]) -> [WeightPoint] {
        let calendar = Calendar(identifier: .gregorian)
        return diary.compactMap { row -> WeightPoint? in
            guard let kg = row.displayWeight, kg > 0, row.hasAnyWeight else { return nil }
            let day = String(row.date.prefix(10))
            guard let date = dayStart(day, calendar: calendar) else { return nil }
            return WeightPoint(day: day, date: date, kg: kg)
        }
        .sorted { $0.day < $1.day }
    }

    /// Start of a "YYYY-MM-DD" day without a `DateFormatter`, which is too slow
    /// for a whole diary. Nil for anything that is not a real date.
    static func dayStart(_ day: String, calendar: Calendar) -> Date? {
        let bytes = Array(day.utf8)
        guard bytes.count == 10, bytes[4] == 45, bytes[7] == 45 else { return nil }
        func number(_ range: Range<Int>) -> Int? {
            var value = 0
            for byte in bytes[range] {
                guard (48...57).contains(byte) else { return nil }
                value = value * 10 + Int(byte - 48)
            }
            return value
        }
        guard let year = number(0..<4), let month = number(5..<7), let dayOfMonth = number(8..<10),
              year > 0, (1...12).contains(month) else { return nil }
        let isLeap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
        let lengths = [31, isLeap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard (1...lengths[month - 1]).contains(dayOfMonth) else { return nil }
        return calendar.date(from: DateComponents(year: year, month: month, day: dayOfMonth))
    }

    static func weightWindowStart(now: Date = Date(), calendar: Calendar = .current) -> String {
        calendar.date(byAdding: .day, value: -6, to: now).map(DayString.string(from:)) ?? ""
    }

    static func recentWeightPoints(_ points: [WeightPoint], windowStart: String) -> [WeightPoint] {
        points.filter { $0.day >= windowStart }
    }

    static func weightChange(_ delta: Double) -> (rounded: Double, icon: String, sign: String) {
        let rounded = (delta * 10).rounded() / 10
        let icon = rounded > 0 ? "arrow.up.right" : (rounded < 0 ? "arrow.down.right" : "arrow.right")
        let sign = rounded > 0 ? "+" : ""
        return (rounded, icon, sign)
    }

    static func lastWorkout(in workouts: [WorkoutSummary]) -> WorkoutSummary? {
        workouts.max { ($0.date, $0.id) < ($1.date, $1.id) }
    }

    /// A Health workout newer than the last PreWorkout one (PreWorkout stays primary).
    static func newerHealthWorkout(
        healthWorkouts: [HealthWorkout], lastWorkout: WorkoutSummary?
    ) -> HealthWorkout? {
        guard let latest = healthWorkouts.max(by: { ($0.date, $0.start) < ($1.date, $1.start) }) else { return nil }
        guard let last = lastWorkout else { return latest }
        return latest.date > String(last.date.prefix(10)) ? latest : nil
    }

    static func workoutTitle(_ workout: WorkoutSummary) -> String {
        if !workout.title.isEmpty { return workout.title }
        return workout.planDayName ?? String(localized: "Workout")
    }

    static func workoutDays(in workouts: [WorkoutSummary]) -> [String: Int] {
        var days: [String: Int] = [:]
        for workout in workouts { days[String(workout.date.prefix(10)), default: 0] += 1 }
        return days
    }

    static func healthDays(in healthWorkouts: [HealthWorkout]) -> [String: Int] {
        var days: [String: Int] = [:]
        for workout in healthWorkouts { days[workout.date, default: 0] += 1 }
        return days
    }

    static func heatmapWindow(
        weeks: Int, now: Date, calendar: Calendar
    ) -> (start: Date, thisWeek: Date) {
        let thisWeek = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? now
        let start = calendar.date(byAdding: .weekOfYear, value: -(weeks - 1), to: thisWeek) ?? now
        return (start, thisWeek)
    }

    static func workoutDaysThisWeek(
        mine: [String: Int], health: [String: Int], thisWeekKey: String, todayKey: String
    ) -> Int {
        Set(mine.keys).union(health.keys).filter { $0 >= thisWeekKey && $0 <= todayKey }.count
    }
}
