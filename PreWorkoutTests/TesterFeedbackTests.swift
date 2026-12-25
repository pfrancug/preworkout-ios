import XCTest

@testable import PreWorkout

/// Regressions reported from TestFlight: a new account without saved categories, an expired
/// birth date that blocked every profile save, and a daily goal of 2 kcal.
@MainActor
final class TesterFeedbackTests: XCTestCase {
    func testUnsavedCategoriesDecodeAsNil() throws {
        let missing: [ActivityCategory]? = try APIClient.shared.decode(Data("null".utf8))
        XCTAssertNil(missing)
        let empty: [ActivityCategory]? = try APIClient.shared.decode(Data("[]".utf8))
        XCTAssertEqual(empty, [])
        XCTAssertEqual(ActivityCategory.builtIn.map(\.id), ["run", "workout", "personal-training"])
    }

    func testDefaultCategoryIsTranslatedUntilRenamed() {
        func shown(_ id: String, _ name: String) -> String {
            ActivityCategory(id: id, icon: "dumbbell", name: name, color: "sky").displayName
        }
        XCTAssertEqual(shown("run", "Run"), String(localized: "Run"))
        XCTAssertEqual(shown("personal-training", "Personal Training"), String(localized: "Personal training"))
        XCTAssertEqual(shown("run", "Morning run"), "Morning run")
        XCTAssertEqual(shown("other", "Run"), "Run")
        XCTAssertEqual(ActivityCategory.builtIn.map(\.name), ["Run", "Workout", "Personal Training"])
    }

    func testDecoderDetailsAreNotShown() {
        XCTAssertThrowsError(try JSONDecoder().decode([Int].self, from: Data("null".utf8))) { error in
            XCTAssertEqual(UserMessage.text(for: error), UserMessage.unreadableData)
        }
        XCTAssertEqual(
            UserMessage.text(for: APIError.decoding("valueNotFound(Swift.Array<Any>)")), UserMessage.unreadableData
        )
    }

    func testServerValidationIsTranslated() {
        func shown(_ message: String) -> String {
            UserMessage.text(for: APIError.http(status: 400, message: message))
        }
        XCTAssertEqual(
            shown("Age must be between 10 and 100"), String(localized: "Age must be between 10 and 100 years.")
        )
        XCTAssertEqual(shown("Height must be between 50 and 300 cm"), Limits.heightCm.message)
        XCTAssertFalse(shown("Invalid goal").contains("Invalid goal"))
        XCTAssertEqual(shown(OutboxRules.rejectedNumberMessage), OutboxRules.rejectedNumberMessage)
    }

    private func profile(birthDate: String?) -> UserSettings {
        UserSettings(name: "Ann", age: "", birthDate: birthDate, height: "170", sex: "female")
    }

    private func birthDate(yearsAgo years: Int) throws -> String {
        let calendar = Calendar(identifier: .gregorian)
        // A month of slack keeps the age stable around midnight and leap days.
        let shifted = try XCTUnwrap(calendar.date(byAdding: .month, value: -(years * 12 + 1), to: Date()))
        return BirthDate.iso(from: shifted)
    }

    func testTypedAgeReplacesExpiredBirthDate() throws {
        var cache = CalculatorCache()
        cache.age = 96
        cache.markPending(.age)
        let merged = cache.merged(into: profile(birthDate: try birthDate(yearsAgo: 101)))
        XCTAssertNil(merged.birthDate)
        XCTAssertEqual(merged.age, "96")
    }

    func testValidBirthDateIsKept() throws {
        var cache = CalculatorCache()
        cache.age = 96
        cache.markPending(.age)
        let stored = profile(birthDate: try birthDate(yearsAgo: 30))
        XCTAssertEqual(cache.merged(into: stored), stored)
    }

    func testHalfTypedAgeIsNotSent() {
        var cache = CalculatorCache()
        cache.age = 9
        cache.markPending(.age)
        XCTAssertEqual(cache.merged(into: profile(birthDate: nil)).age, "")
    }

    func testEarliestPickerDateDoesNotExpireSoon() throws {
        let now = try XCTUnwrap(BirthDate.date(from: "2026-12-20"))
        let later = try XCTUnwrap(BirthDate.date(from: "2027-12-19"))
        let earliest = BirthDate.iso(from: BirthDate.pickerRange(now: now).lowerBound)
        XCTAssertEqual(BirthDate.validAge(from: earliest, now: now), 100)
        XCTAssertEqual(BirthDate.validAge(from: earliest, now: later), 100)
    }

    func testAbsurdGoalIsRejected() {
        XCTAssertEqual(
            CaloriesLogic.validationError(for: NutritionGoalInput(kcal: 2)), Limits.dailyGoalKcal.message
        )
        XCTAssertNotNil(CaloriesLogic.validationError(for: NutritionGoalInput(kcal: 499)))
        XCTAssertNil(CaloriesLogic.validationError(for: NutritionGoalInput(kcal: 500)))
        // Removing the goal sends no values.
        XCTAssertNil(CaloriesLogic.validationError(for: NutritionGoalInput()))
    }

    /// Polish numbers never had a separator the field reads as a decimal one.
    func testPolishGoalTextKeepsItsValue() {
        let style = FloatingPointFormatStyle<Double>(locale: Locale(identifier: "pl_PL"))
            .precision(.fractionLength(0...2))
        for value in [2500.0, 12_345.0] {
            let text = DecimalField.sanitize(value.formatted(style), limit: Limits.dailyGoalKcal)
            XCTAssertEqual(DecimalField.parse(text), value)
        }
    }
}
