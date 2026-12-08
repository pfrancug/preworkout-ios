import XCTest

@testable import PreWorkout

/// Pure Weight derivations extracted from `WeightView` (N13 Weight slice):
/// weigh-in filtering/sorting, the visible range, chart buckets/points/
/// domains, the chart summary and the Health sync progress label.
final class WeightLogicTests: XCTestCase {
    /// Monday-first Gregorian calendar in the local time zone, so bucket
    /// starts align with `DayString` (which uses the current time zone).
    private var gregorianMonday: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        calendar.timeZone = .current
        return calendar
    }

    private func day(_ string: String) -> Date { DayString.date(from: string)! }

    private func bucket(
        _ date: String, app: Double? = nil, health: Double? = nil,
        trend: Double, low: Double, high: Double
    ) -> WeightBucket {
        WeightBucket(date: day(date), app: app, health: health, trend: trend, low: low, high: high)
    }

    func testWeighInsFiltersAndSorts() {
        let rows = [
            DiaryRow(id: 3, date: "2026-12-03", weight: 82),
            DiaryRow(id: 1, date: "2026-12-01", weight: nil, healthWeight: 79.5),
            DiaryRow(id: 2, date: "2026-12-02", weight: 0),
            DiaryRow(id: 4, date: "2026-12-04", weight: nil, source: .health),
            DiaryRow(id: 5, date: "2026-12-05", weight: 81, healthWeight: 80),
        ]
        // Zero/nil weights have no app or Health weight; order is by date.
        XCTAssertEqual(WeightLogic.weighIns(in: rows).map(\.id), [1, 3, 5])
        XCTAssertTrue(WeightLogic.weighIns(in: []).isEmpty)
    }

    func testVisibleRangeWindow() {
        let now = day("2026-12-07")
        let rows = [
            DiaryRow(id: 1, date: "2026-11-29", weight: 80),
            DiaryRow(id: 2, date: "2026-11-30T08:00:00", weight: 80),
            DiaryRow(id: 3, date: "2026-12-07", weight: 80),
        ]
        // .week starts 2026-11-30; the boundary day itself is included.
        XCTAssertEqual(
            WeightLogic.visible(in: rows, range: .week, now: now, calendar: gregorianMonday).map(\.id),
            [2, 3])
        // .month starts 2026-11-07, so everything passes.
        XCTAssertEqual(
            WeightLogic.visible(in: rows, range: .month, now: now, calendar: gregorianMonday).map(\.id),
            [1, 2, 3])
        // .all has no start date and returns the input unchanged.
        XCTAssertEqual(
            WeightLogic.visible(in: rows, range: .all, now: now, calendar: gregorianMonday).map(\.id),
            [1, 2, 3])
        XCTAssertTrue(WeightLogic.visible(
            in: [], range: .week, now: now, calendar: gregorianMonday).isEmpty)
    }

    func testShowsPoints() {
        XCTAssertTrue(WeightLogic.showsPoints(dataCount: 0))
        XCTAssertTrue(WeightLogic.showsPoints(dataCount: 1))
        XCTAssertTrue(WeightLogic.showsPoints(dataCount: 2))
        XCTAssertTrue(WeightLogic.showsPoints(dataCount: 45))
        XCTAssertFalse(WeightLogic.showsPoints(dataCount: 46))
        XCTAssertFalse(WeightLogic.showsPoints(dataCount: 100))
    }

    func testProgressLabel() {
        func progress(_ phase: HealthSyncProgress.Phase, done: Int = 0, total: Int = 0) -> HealthSyncProgress {
            HealthSyncProgress(phase: phase, done: done, total: total)
        }
        XCTAssertEqual(WeightLogic.progressLabel(progress(.reading)),
                       String(localized: "Reading from Health…"))
        XCTAssertEqual(WeightLogic.progressLabel(progress(.resuming)),
                       String(localized: "Resumed sync…"))
        XCTAssertEqual(WeightLogic.progressLabel(progress(.importing, done: 3, total: 10)),
                       String(localized: "Importing \(3)/\(10)"))
        XCTAssertEqual(WeightLogic.progressLabel(progress(.writing, done: 2, total: 5)),
                       String(localized: "Saving to Health \(2)/\(5)"))
        XCTAssertEqual(WeightLogic.progressLabel(progress(.paused, done: 1, total: 4)),
                       String(localized: "Paused \(1)/\(4)"))
        XCTAssertEqual(WeightLogic.progressLabel(progress(.paused)),
                       String(localized: "Paused. It will resume when you return to the app"))
        XCTAssertEqual(WeightLogic.progressLabel(progress(.done, done: 4, total: 4)),
                       String(localized: "Synced"))
    }

    func testBucketsDayGranularity() {
        let rows = [
            DiaryRow(id: 1, date: "2026-12-01T08:00:00", weight: 80, healthWeight: 78),
            DiaryRow(id: 2, date: "2026-12-01T20:00:00", weight: 82),
            DiaryRow(id: 3, date: "2026-12-02", weight: nil, healthWeight: 79),
            DiaryRow(id: 4, date: "bad-date-x", weight: 90),
            DiaryRow(id: 5, date: "2026-12-04", weight: nil),
        ]
        let buckets = WeightLogic.buckets(
            visible: rows, granularity: .day, calendar: gregorianMonday)
        // The unparseable date is skipped and the weightless day yields no
        // trend, so only 2026-12-01 and 2026-12-02 remain.
        XCTAssertEqual(buckets.count, 2)

        XCTAssertEqual(buckets[0].date, day("2026-12-01"))
        XCTAssertEqual(buckets[0].id, buckets[0].date)
        XCTAssertEqual(buckets[0].app ?? -1, 81, accuracy: 1e-9)
        XCTAssertEqual(buckets[0].health ?? -1, 78, accuracy: 1e-9)
        XCTAssertEqual(buckets[0].trend, 81, accuracy: 1e-9)
        XCTAssertEqual(buckets[0].low, 78, accuracy: 1e-9)
        XCTAssertEqual(buckets[0].high, 82, accuracy: 1e-9)

        XCTAssertEqual(buckets[1].date, day("2026-12-02"))
        XCTAssertNil(buckets[1].app)
        XCTAssertEqual(buckets[1].health ?? -1, 79, accuracy: 1e-9)
        XCTAssertEqual(buckets[1].trend, 79, accuracy: 1e-9)
        XCTAssertEqual(buckets[1].low, 79, accuracy: 1e-9)
        XCTAssertEqual(buckets[1].high, 79, accuracy: 1e-9)

        XCTAssertTrue(WeightLogic.buckets(
            visible: [], granularity: .day, calendar: gregorianMonday).isEmpty)
    }

    func testBucketsWeekAndMonthGranularity() {
        // 2026-12-07 is a Monday (gregorianMonday), 2026-12-09 its Wednesday.
        let rows = [
            DiaryRow(id: 1, date: "2026-12-07", weight: 80),
            DiaryRow(id: 2, date: "2026-12-09", weight: 84),
            DiaryRow(id: 3, date: "2026-12-14", weight: 90),
        ]
        let weekly = WeightLogic.buckets(
            visible: rows, granularity: .week, calendar: gregorianMonday)
        XCTAssertEqual(weekly.map { DayString.string(from: $0.date) },
                       ["2026-12-07", "2026-12-14"])
        XCTAssertEqual(weekly[0].trend, 82, accuracy: 1e-9)
        XCTAssertEqual(weekly[0].low, 80, accuracy: 1e-9)
        XCTAssertEqual(weekly[0].high, 84, accuracy: 1e-9)
        XCTAssertEqual(weekly[1].trend, 90, accuracy: 1e-9)

        let monthly = WeightLogic.buckets(
            visible: rows, granularity: .month, calendar: gregorianMonday)
        XCTAssertEqual(monthly.count, 1)
        XCTAssertEqual(monthly[0].date, day("2026-12-01"))
        XCTAssertEqual(monthly[0].trend, (80 + 84 + 90) / 3, accuracy: 1e-9)
        XCTAssertEqual(monthly[0].low, 80, accuracy: 1e-9)
        XCTAssertEqual(monthly[0].high, 90, accuracy: 1e-9)
    }

    func testPlotPoints() {
        let data = [
            bucket("2026-12-01", app: 80, health: 79, trend: 80, low: 79, high: 80),
            bucket("2026-12-02", health: 81, trend: 81, low: 81, high: 81),
            bucket("2026-12-03", app: 82, trend: 82, low: 82, high: 82),
            bucket("2026-12-04", trend: 0, low: 0, high: 0),
        ]
        let points = WeightLogic.plotPoints(data)
        // App point before Health point per bucket; a bucket with neither
        // source contributes no points.
        XCTAssertEqual(points.map(\.kg), [80, 79, 81, 82])
        XCTAssertEqual(points.map(\.source), [.app, .health, .health, .app])
        // Two points on the first day because both sources exist there; the
        // last bucket has neither source and contributes nothing.
        XCTAssertEqual(
            points.map(\.date),
            [data[0].date, data[0].date, data[1].date, data[2].date])
        XCTAssertEqual(points[0].id, "\(data[0].date.timeIntervalSince1970)-app")
        XCTAssertEqual(points[1].id, "\(data[0].date.timeIntervalSince1970)-health")
        XCTAssertEqual(points[0].sourceTitle, String(localized: "App"))
        XCTAssertEqual(points[1].sourceTitle, String(localized: "Health"))
        XCTAssertTrue(WeightLogic.plotPoints([]).isEmpty)
    }

    func testYDomain() {
        XCTAssertEqual(WeightLogic.yDomain(for: []), 0...1)
        // Single value: pad is at least 1.
        XCTAssertEqual(
            WeightLogic.yDomain(for: [bucket("2026-12-01", trend: 80, low: 80, high: 80)]),
            79...81)
        // Range 70...90: pad is 10% of the spread.
        XCTAssertEqual(
            WeightLogic.yDomain(for: [
                bucket("2026-12-01", trend: 70, low: 70, high: 75),
                bucket("2026-12-02", trend: 90, low: 85, high: 90),
            ]),
            68...92)
        // Fractional edges floor/ceil outward; pad is at least 1.
        XCTAssertEqual(
            WeightLogic.yDomain(for: [bucket("2026-12-01", trend: 81, low: 80.2, high: 81.2)]),
            79...83)
        // Inverted or non-finite extents fall back to 0...1.
        XCTAssertEqual(
            WeightLogic.yDomain(for: [bucket("2026-12-01", trend: 80, low: 90, high: 70)]),
            0...1)
        XCTAssertEqual(
            WeightLogic.yDomain(for: [bucket(
                "2026-12-01", trend: 80, low: -Double.infinity, high: Double.infinity)]),
            0...1)
    }

    func testXDomain() {
        let now = day("2026-12-07")
        func keys(_ domain: ClosedRange<Date>) -> [String] {
            [DayString.string(from: domain.lowerBound), DayString.string(from: domain.upperBound)]
        }
        // .week: the selected window wins over points inside it.
        XCTAssertEqual(
            keys(WeightLogic.xDomain(
                range: .week,
                buckets: [
                    bucket("2026-12-01", trend: 80, low: 80, high: 80),
                    bucket("2026-12-03", trend: 82, low: 82, high: 82),
                ],
                now: now, calendar: gregorianMonday)),
            ["2026-11-30", "2026-12-07"])
        // .all with no buckets collapses to today.
        XCTAssertEqual(
            keys(WeightLogic.xDomain(
                range: .all, buckets: [], now: now, calendar: gregorianMonday)),
            ["2026-12-07", "2026-12-07"])
        // .all with buckets spans first bucket to today, extended by a
        // bucket after today.
        XCTAssertEqual(
            keys(WeightLogic.xDomain(
                range: .all,
                buckets: [
                    bucket("2026-12-01", trend: 80, low: 80, high: 80),
                    bucket("2026-12-10", trend: 82, low: 82, high: 82),
                ],
                now: now, calendar: gregorianMonday)),
            ["2026-12-01", "2026-12-10"])
        // A bucket before the window start pulls the start back.
        XCTAssertEqual(
            keys(WeightLogic.xDomain(
                range: .week,
                buckets: [bucket("2026-11-20", trend: 80, low: 80, high: 80)],
                now: now, calendar: gregorianMonday)),
            ["2026-11-20", "2026-12-07"])
    }

    func testChartSummary() {
        let averaged = [
            bucket("2026-12-01", trend: 80, low: 80, high: 80),
            bucket("2026-12-08", trend: 84, low: 84, high: 84),
        ]
        let visibleWithWeight = [
            DiaryRow(id: 1, date: "2026-12-06", weight: 75),
            DiaryRow(id: 2, date: "2026-12-07", weight: 81),
        ]
        // Non-day granularity with at least two buckets: average of trends.
        let average = WeightLogic.chartSummary(
            averaged, visible: visibleWithWeight, granularity: .week)
        XCTAssertEqual(average.label, String(localized: "weight.average"))
        XCTAssertEqual(average.kg, 82, accuracy: 1e-9)

        // Day granularity: the last visible weigh-in wins.
        let last = WeightLogic.chartSummary(
            averaged, visible: visibleWithWeight, granularity: .day)
        XCTAssertEqual(last.label, String(localized: "weight.bodyWeight"))
        XCTAssertEqual(last.kg, 81, accuracy: 1e-9)

        // A single bucket never averages, even for week granularity.
        let single = WeightLogic.chartSummary(
            [averaged[0]], visible: visibleWithWeight, granularity: .week)
        XCTAssertEqual(single.kg, 81, accuracy: 1e-9)

        // No display weight on the last visible row: fall back to the last
        // bucket's trend.
        let fallback = WeightLogic.chartSummary(
            averaged,
            visible: [DiaryRow(id: 3, date: "2026-12-07", weight: nil)],
            granularity: .day)
        XCTAssertEqual(fallback.label, String(localized: "weight.bodyWeight"))
        XCTAssertEqual(fallback.kg, 84, accuracy: 1e-9)
    }

    func testHasConflict() {
        XCTAssertTrue(WeightLogic.hasConflict(app: 80, health: 79.9, showsConflicts: true))
        XCTAssertFalse(WeightLogic.hasConflict(app: 80, health: 80.04, showsConflicts: true))
        // Exactly at the 0.05 threshold counts as a conflict.
        XCTAssertTrue(WeightLogic.hasConflict(app: 0, health: 0.05, showsConflicts: true))
        XCTAssertFalse(WeightLogic.hasConflict(app: 80, health: 79.9, showsConflicts: false))
        XCTAssertFalse(WeightLogic.hasConflict(app: nil, health: 79.9, showsConflicts: true))
        XCTAssertFalse(WeightLogic.hasConflict(app: 80, health: nil, showsConflicts: true))
    }

    func testRangeMappingAndStartDate() {
        XCTAssertEqual(WeightRange.allCases.map(\.id),
                       ["week", "month", "months6", "year", "all"])
        XCTAssertEqual(WeightRange.week.granularity, .day)
        XCTAssertEqual(WeightRange.month.granularity, .day)
        XCTAssertEqual(WeightRange.months6.granularity, .week)
        XCTAssertEqual(WeightRange.year.granularity, .month)
        XCTAssertEqual(WeightRange.all.granularity, .month)

        XCTAssertEqual(WeightRange.week.title, String(localized: "weight.rangeWeek"))
        XCTAssertEqual(WeightRange.month.title, String(localized: "weight.rangeMonth"))
        XCTAssertEqual(WeightRange.months6.title, String(localized: "6M"))
        XCTAssertEqual(WeightRange.year.title, String(localized: "Year"))
        XCTAssertEqual(WeightRange.all.title, String(localized: "All"))

        let now = day("2026-12-07")
        let calendar = gregorianMonday
        XCTAssertEqual(
            WeightRange.week.startDate(now: now, calendar: calendar).map(DayString.string(from:)),
            "2026-11-30")
        XCTAssertEqual(
            WeightRange.month.startDate(now: now, calendar: calendar).map(DayString.string(from:)),
            "2026-11-07")
        XCTAssertEqual(
            WeightRange.months6.startDate(now: now, calendar: calendar).map(DayString.string(from:)),
            "2026-06-07")
        XCTAssertEqual(
            WeightRange.year.startDate(now: now, calendar: calendar).map(DayString.string(from:)),
            "2025-12-07")
        XCTAssertNil(WeightRange.all.startDate(now: now, calendar: calendar))
    }

    func testBucketStart() {
        let calendar = gregorianMonday
        let afternoon = day("2026-12-09").addingTimeInterval(13 * 3600)
        XCTAssertEqual(
            DayString.string(from: WeightGranularity.day.bucketStart(for: afternoon, calendar: calendar)),
            "2026-12-09")
        XCTAssertEqual(
            DayString.string(from: WeightGranularity.week.bucketStart(for: afternoon, calendar: calendar)),
            "2026-12-07")
        XCTAssertEqual(
            DayString.string(from: WeightGranularity.month.bucketStart(for: afternoon, calendar: calendar)),
            "2026-12-01")
    }
}
