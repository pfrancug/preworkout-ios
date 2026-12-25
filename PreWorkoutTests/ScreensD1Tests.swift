import XCTest

@testable import PreWorkout

/// Number-field text, calculator profile merging, calorie minimum, calendar
/// time order and the shared intake pick.
@MainActor
final class ScreensD1Tests: XCTestCase {
    func testDecimalTextRoundTrips() {
        for identifier in ["en_US", "pl_PL"] {
            let locale = Locale(identifier: identifier)
            for value in [0.0, 2.5, 80.25, 999.0, 1000.0, 2500.0, 12345.67, 500_000.0] {
                let text = DecimalField.format(value, locale: locale)
                let cleaned = DecimalField.sanitize(text, limit: Limits.generic)
                XCTAssertEqual(cleaned, text, identifier)
                XCTAssertEqual(DecimalField.parse(cleaned), value, identifier)
            }
        }
        XCTAssertEqual(DecimalField.format(2500, locale: Locale(identifier: "en_US")), "2500")
        XCTAssertEqual(DecimalField.format(2500.5, locale: Locale(identifier: "pl_PL")), "2500,5")
        XCTAssertEqual(DecimalField.format(nil), "")
    }

    private func profile() -> UserSettings {
        UserSettings(name: "Ann", age: "30", height: "170", sex: "female", activity: 1.2, weight: "60")
    }

    func testCalculatorWritesOnlyEditedFields() {
        var cache = CalculatorCache()
        cache.male = true
        cache.height = 180
        cache.weight = 90
        cache.markPending(.weight)
        let merged = cache.merged(into: profile())
        XCTAssertEqual(merged.weight, "90")
        XCTAssertEqual(merged.name, "Ann")
        XCTAssertEqual(merged.sex, "female")
        XCTAssertEqual(merged.height, "170")
        XCTAssertEqual(merged.activity, 1.2)
    }

    func testServerDoesNotOverwritePendingEdit() {
        var cache = CalculatorCache()
        cache.weight = 90
        cache.markPending(.weight)
        cache.apply(profile())
        XCTAssertEqual(cache.weight, 90)
        XCTAssertEqual(cache.height, 170)

        let sent = cache
        cache.weight = 91
        cache.didSave(sent.merged(into: profile()), sent: sent)
        XCTAssertEqual(cache.pendingFields, [.weight])
        cache.didSave(cache.merged(into: profile()), sent: cache)
        XCTAssertTrue(cache.pendingFields.isEmpty)
    }

    func testCalorieMinimum() {
        XCTAssertEqual(CaloriesLogic.minimumKcal(male: true), 1500)
        XCTAssertEqual(CaloriesLogic.minimumKcal(male: false), 1200)
        XCTAssertEqual(CaloriesLogic.minimumKcal(male: nil), 1200)
        XCTAssertTrue(CaloriesLogic.isBelowMinimum(440, male: false))
        XCTAssertFalse(CaloriesLogic.isBelowMinimum(1200, male: false))
        XCTAssertFalse(CaloriesLogic.isBelowMinimum(nil, male: true))
    }

    func testCalendarTimeOrder() {
        XCTAssertTrue(CalendarLogic.endsBeforeStart(start: "18:00", end: "17:59"))
        XCTAssertFalse(CalendarLogic.endsBeforeStart(start: "18:00", end: "18:00"))
        XCTAssertFalse(CalendarLogic.endsBeforeStart(start: "18:00", end: nil))
    }

    func testIntakeUsesTodayElseLatestDay() {
        let diary = [
            DiaryRow(id: 1, date: "2026-12-06", weight: nil, kcal: 900),
            DiaryRow(id: 2, date: "2026-12-07", weight: nil, kcal: 500),
            DiaryRow(id: 3, date: "2026-12-07T20:00:00", weight: nil, kcal: 250),
        ]
        let today = TodayLogic.intake(diary: diary, today: "2026-12-07")
        XCTAssertEqual(today?.day, "2026-12-07")
        XCTAssertEqual(today?.values.kcal, 750)
        let later = TodayLogic.intake(diary: diary, today: "2026-12-09")
        XCTAssertEqual(later?.day, "2026-12-07")
        XCTAssertEqual(later?.values.kcal, 750)
        XCTAssertNil(TodayLogic.intake(diary: [], today: "2026-12-07"))
    }
}
