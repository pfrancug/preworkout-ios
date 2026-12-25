import XCTest

@testable import PreWorkout

/// Pure Calories derivations extracted from `CaloriesView` (N13 Calories slice):
/// calculator result/missing fields, calorie plans, goal input
/// cleaning/validation, weight text parsing/formatting, history sorting
/// and `GoalFormat`.
final class CaloriesLogicTests: XCTestCase {
    private func cache(
        male: Bool? = true, age: Int? = 30, height: Double? = 180,
        weight: Double? = 80, activity: Double? = 1.55
    ) -> CalculatorCache {
        var cache = CalculatorCache()
        cache.male = male
        cache.age = age
        cache.height = height
        cache.weight = weight
        cache.activity = activity
        return cache
    }

    private func goal(_ json: String) throws -> NutritionGoal {
        try JSONDecoder().decode(NutritionGoal.self, from: Data(json.utf8))
    }

    private func versions(_ dates: [String]) throws -> [NutritionGoalVersion] {
        let array = dates.map { "{\"validFrom\":\"\($0)\",\"kcal\":2000}" }
            .joined(separator: ",")
        return try JSONDecoder().decode(
            [NutritionGoalVersion].self, from: Data("[\(array)]".utf8))
    }

    func testResult() {
        // Male: BMR = 10*80 + 6.25*180 - 5*30 + 5 = 1780; TDEE = round(1780*1.55).
        XCTAssertEqual(
            CaloriesLogic.result(cache: cache()),
            Calculator.Result(bmr: 1780, maintain: 2759))
        // Female: BMR = 800 + 1125 - 150 - 161 = 1614; TDEE = round(1614*1.55).
        XCTAssertEqual(
            CaloriesLogic.result(cache: cache(male: false)),
            Calculator.Result(bmr: 1614, maintain: 2502))
        // Any missing input yields no result.
        XCTAssertNil(CaloriesLogic.result(cache: cache(male: nil)))
        XCTAssertNil(CaloriesLogic.result(cache: cache(age: nil)))
        XCTAssertNil(CaloriesLogic.result(cache: cache(height: nil)))
        XCTAssertNil(CaloriesLogic.result(cache: cache(weight: nil)))
        XCTAssertNil(CaloriesLogic.result(cache: cache(activity: nil)))
        // Range boundaries are inclusive; just outside yields no result.
        XCTAssertNotNil(CaloriesLogic.result(cache: cache(age: 10)))
        XCTAssertNotNil(CaloriesLogic.result(cache: cache(age: 100)))
        XCTAssertNil(CaloriesLogic.result(cache: cache(age: 9)))
        XCTAssertNil(CaloriesLogic.result(cache: cache(age: 101)))
        XCTAssertNotNil(CaloriesLogic.result(cache: cache(height: 50)))
        XCTAssertNotNil(CaloriesLogic.result(cache: cache(height: 300)))
        XCTAssertNil(CaloriesLogic.result(cache: cache(height: 49.9)))
        XCTAssertNil(CaloriesLogic.result(cache: cache(height: 300.1)))
        XCTAssertNotNil(CaloriesLogic.result(cache: cache(weight: 20)))
        XCTAssertNotNil(CaloriesLogic.result(cache: cache(weight: 500)))
        XCTAssertNil(CaloriesLogic.result(cache: cache(weight: 19.9)))
        XCTAssertNil(CaloriesLogic.result(cache: cache(weight: 500.1)))
    }

    func testMissingFields() {
        // Empty cache: every field, in form order.
        XCTAssertEqual(
            CaloriesLogic.missingFields(cache: CalculatorCache()),
            [String(localized: "sex"), String(localized: "age"), String(localized: "height"),
             String(localized: "weight"), String(localized: "activity level")])
        XCTAssertTrue(CaloriesLogic.missingFields(cache: cache()).isEmpty)
        // Set-but-out-of-range values also count as missing; order is the form order.
        XCTAssertEqual(
            CaloriesLogic.missingFields(cache: cache(age: 0, height: 49, weight: nil)),
            [String(localized: "age"), String(localized: "height"), String(localized: "weight")])
        XCTAssertEqual(
            CaloriesLogic.missingFields(cache: cache(male: nil, activity: nil)),
            [String(localized: "sex"), String(localized: "activity level")])
        // Boundary values are present, not missing.
        XCTAssertTrue(CaloriesLogic.missingFields(
            cache: cache(age: 10, height: 50, weight: 20)).isEmpty)
        XCTAssertTrue(CaloriesLogic.missingFields(
            cache: cache(age: 100, height: 300, weight: 500)).isEmpty)
    }

    func testPlans() {
        let plans = CaloriesLogic.plans(for: Calculator.Result(bmr: 1780, maintain: 2759))
        XCTAssertEqual(plans.map(\.id), ["maintain", "mild", "loss", "extreme"])
        XCTAssertEqual(plans.map(\.kcal), [2759, 2509, 2259, 1759])
        XCTAssertEqual(plans.map(\.deficit), [0, 250, 500, 1000])
        XCTAssertEqual(plans.map(\.icon), [
            "scalemass", "chart.line.downtrend.xyaxis", "arrow.down", "bolt.fill",
        ])
    }

    func testActiveKcalAndGoalInput() throws {
        XCTAssertNil(CaloriesLogic.activeKcal(savedGoal: nil))
        XCTAssertNil(CaloriesLogic.activeKcal(savedGoal: try goal("{}")))
        // jsRound: halves round up.
        XCTAssertEqual(CaloriesLogic.activeKcal(savedGoal: try goal(#"{"kcal":2300.4}"#)), 2300)
        XCTAssertEqual(CaloriesLogic.activeKcal(savedGoal: try goal(#"{"kcal":2300.5}"#)), 2301)

        XCTAssertEqual(CaloriesLogic.goalInput(nil), NutritionGoalInput())
        let input = CaloriesLogic.goalInput(
            try goal(#"{"kcal":2300.4,"protein":140.6,"fat":60,"carbs":290}"#))
        XCTAssertEqual(input.kcal ?? -1, 2300.4, accuracy: 1e-9)
        XCTAssertEqual(input.protein ?? -1, 140.6, accuracy: 1e-9)
        XCTAssertEqual(input.fat ?? -1, 60, accuracy: 1e-9)
        XCTAssertEqual(input.carbs ?? -1, 290, accuracy: 1e-9)
    }

    func testCurrentGoal() throws {
        XCTAssertNil(CaloriesLogic.currentGoal(fromSaved: nil))
        // All values nil is a removal, coalesced to nil.
        XCTAssertNil(CaloriesLogic.currentGoal(fromSaved: try goal("{}")))
        // Any single set value keeps the goal.
        let kcalOnly = try goal(#"{"kcal":2000}"#)
        XCTAssertEqual(CaloriesLogic.currentGoal(fromSaved: kcalOnly), kcalOnly)
        let proteinOnly = try goal(#"{"protein":100}"#)
        XCTAssertEqual(CaloriesLogic.currentGoal(fromSaved: proteinOnly), proteinOnly)
    }

    func testParseWeight() {
        XCTAssertEqual(CaloriesLogic.parseWeight("80") ?? -1, 80, accuracy: 1e-9)
        XCTAssertEqual(CaloriesLogic.parseWeight(" 80.5 ") ?? -1, 80.5, accuracy: 1e-9)
        // Comma decimal separator is normalized.
        XCTAssertEqual(CaloriesLogic.parseWeight("80,5") ?? -1, 80.5, accuracy: 1e-9)
        XCTAssertEqual(CaloriesLogic.parseWeight(" 82,25") ?? -1, 82.25, accuracy: 1e-9)
        // Range boundaries are inclusive; outside is nil.
        XCTAssertEqual(CaloriesLogic.parseWeight("20") ?? -1, 20, accuracy: 1e-9)
        XCTAssertEqual(CaloriesLogic.parseWeight("500") ?? -1, 500, accuracy: 1e-9)
        XCTAssertNil(CaloriesLogic.parseWeight("19.9"))
        XCTAssertNil(CaloriesLogic.parseWeight("500.1"))
        XCTAssertNil(CaloriesLogic.parseWeight(""))
        XCTAssertNil(CaloriesLogic.parseWeight("abc"))
        XCTAssertNil(CaloriesLogic.parseWeight("inf"))
    }

    func testWeightText() {
        XCTAssertEqual(CaloriesLogic.weightText(80), "80")
        XCTAssertEqual(CaloriesLogic.weightText(20), "20")
        XCTAssertEqual(CaloriesLogic.weightText(500), "500")
        XCTAssertEqual(CaloriesLogic.weightText(-80), "-80")
        // Fractional values use two decimals (normalize the locale separator).
        XCTAssertEqual(
            CaloriesLogic.weightText(80.5).replacingOccurrences(of: ",", with: "."),
            String(format: "%.2f", 80.5))
        XCTAssertEqual(
            CaloriesLogic.weightText(80.25).replacingOccurrences(of: ",", with: "."),
            "80.25")
    }

    func testSortedHistory() throws {
        XCTAssertTrue(CaloriesLogic.sortedHistory([]).isEmpty)
        // Newest first, whatever the input order.
        XCTAssertEqual(
            CaloriesLogic.sortedHistory(try versions(["2026-01-01", "2026-03-01", "2026-02-01"]))
                .map(\.validFrom),
            ["2026-03-01", "2026-02-01", "2026-01-01"])
        XCTAssertEqual(
            CaloriesLogic.sortedHistory(try versions(["2026-02-01"]))
                .map(\.validFrom),
            ["2026-02-01"])
    }

    func testCleanedGoalValueAndInput() {
        XCTAssertNil(CaloriesLogic.cleanedGoalValue(nil))
        XCTAssertNil(CaloriesLogic.cleanedGoalValue(0))
        XCTAssertNil(CaloriesLogic.cleanedGoalValue(-5))
        XCTAssertNil(CaloriesLogic.cleanedGoalValue(.nan))
        XCTAssertNil(CaloriesLogic.cleanedGoalValue(.infinity))
        // jsRound: halves round up; a small positive value can round to 0.
        XCTAssertEqual(CaloriesLogic.cleanedGoalValue(2300.4) ?? -1, 2300, accuracy: 1e-9)
        XCTAssertEqual(CaloriesLogic.cleanedGoalValue(2300.5) ?? -1, 2301, accuracy: 1e-9)
        XCTAssertEqual(CaloriesLogic.cleanedGoalValue(0.4) ?? -1, 0, accuracy: 1e-9)
        XCTAssertEqual(CaloriesLogic.cleanedGoalValue(0.5) ?? -1, 1, accuracy: 1e-9)

        XCTAssertEqual(
            CaloriesLogic.cleanedGoalInput(NutritionGoalInput(
                kcal: 2300.5, protein: 140.4, fat: 0, carbs: -1)),
            NutritionGoalInput(kcal: 2301, protein: 140, fat: nil, carbs: nil))
        XCTAssertEqual(
            CaloriesLogic.cleanedGoalInput(NutritionGoalInput()),
            NutritionGoalInput())
    }

    func testValidationError() {
        func body(
            kcal: Double? = 2000, protein: Double? = 100,
            fat: Double? = 50, carbs: Double? = 250
        ) -> NutritionGoalInput {
            NutritionGoalInput(kcal: kcal, protein: protein, fat: fat, carbs: carbs)
        }
        XCTAssertNil(CaloriesLogic.validationError(for: body()))
        // Boundaries are inclusive.
        XCTAssertNil(CaloriesLogic.validationError(for: body(kcal: 20_000)))
        XCTAssertNil(CaloriesLogic.validationError(for: body(protein: 2000, fat: 0, carbs: 2000)))
        // Nil macros pass: they read as 0 against the macro range (original semantics).
        XCTAssertNil(CaloriesLogic.validationError(
            for: body(protein: nil, fat: nil, carbs: nil)))
        // Nil kcal means "not set" and passes; the Save button needs a value.
        XCTAssertNil(CaloriesLogic.validationError(for: body(kcal: nil)))

        XCTAssertEqual(
            CaloriesLogic.validationError(for: body(kcal: 20_001)),
            Limits.dailyGoalKcal.message)
        XCTAssertEqual(
            CaloriesLogic.validationError(for: body(kcal: 2)),
            Limits.dailyGoalKcal.message)
        XCTAssertEqual(
            CaloriesLogic.validationError(for: body(protein: 2001)),
            Limits.goalMacroGrams.message)
        XCTAssertEqual(
            CaloriesLogic.validationError(for: body(fat: -1)),
            Limits.goalMacroGrams.message)
        XCTAssertEqual(
            CaloriesLogic.validationError(for: body(carbs: 2001)),
            Limits.goalMacroGrams.message)
        // Kcal is checked before the macros.
        XCTAssertEqual(
            CaloriesLogic.validationError(for: body(kcal: 20_001, protein: 2001)),
            Limits.dailyGoalKcal.message)
        // End to end: a zero kcal cleans to nil and then passes as "not set".
        XCTAssertNil(CaloriesLogic.validationError(
            for: CaloriesLogic.cleanedGoalInput(body(kcal: 0))))
    }

    func testGoalFormatSummary() {
        // Only kcal, unless all three macros are set and positive.
        XCTAssertEqual(
            GoalFormat.summary(2300, nil, nil, nil),
            String(localized: "\(2300.grouped) kcal"))
        XCTAssertEqual(
            GoalFormat.summary(nil, nil, nil, nil),
            String(localized: "– kcal"))
        // Values are jsRounded before grouping.
        XCTAssertEqual(
            GoalFormat.summary(2300.4, 140.6, 60.4, 290.5),
            String(localized: "\(2300.grouped) kcal · P \(141) g · F \(60) g · C \(291) g"))
        // Any macro missing or not positive falls back to kcal only.
        XCTAssertEqual(
            GoalFormat.summary(2300, 140, nil, 290),
            String(localized: "\(2300.grouped) kcal"))
        XCTAssertEqual(
            GoalFormat.summary(2300, 0, 60, 290),
            String(localized: "\(2300.grouped) kcal"))
        XCTAssertEqual(
            GoalFormat.summary(2300, 140, -1, 290),
            String(localized: "\(2300.grouped) kcal"))
    }
}
