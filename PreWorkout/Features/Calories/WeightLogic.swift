import Foundation

/// Pure derivations for the Weight screen: weigh-in filtering/sorting,
/// the visible range, chart buckets/points/domains and the Health sync
/// progress label. No view state — every input arrives as a parameter
/// (bodies moved verbatim from `WeightView`; `now`/`calendar` are
/// parameters defaulting to `Date()`/`.current`, matching the originals).
enum WeightLogic {
    static func weighIns(in rows: [DiaryRow]) -> [DiaryRow] {
        rows.filter(\.hasAnyWeight)
            .sorted { $0.date < $1.date }
    }

    static func visible(
        in weighIns: [DiaryRow], range: WeightRange,
        now: Date = Date(), calendar: Calendar = .current
    ) -> [DiaryRow] {
        guard let start = range.startDate(now: now, calendar: calendar) else { return weighIns }
        let key = DayString.string(from: start)
        return weighIns.filter { $0.date >= key }
    }

    static func showsPoints(dataCount: Int) -> Bool {
        dataCount < 2 || dataCount <= 45
    }

    static func progressLabel(_ progress: HealthSyncProgress) -> String {
        let done = progress.done
        let total = progress.total
        switch progress.phase {
        case .reading:
            return String(localized: "Reading from Health…")
        case .resuming:
            return String(localized: "Resumed sync…")
        case .importing:
            return String(localized: "Importing \(done)/\(total)")
        case .writing:
            return String(localized: "Saving to Health \(done)/\(total)")
        case .paused:
            if total > 0 {
                return String(localized: "Paused \(done)/\(total)")
            }
            return String(localized: "Paused. It will resume when you return to the app")
        case .done:
            return String(localized: "Synced")
        }
    }

    /// Daily values for short ranges, weekly averages for ~6 months, monthly averages beyond.
    static func buckets(
        visible: [DiaryRow], granularity: WeightGranularity, calendar: Calendar = .current
    ) -> [WeightBucket] {
        var groups: [Date: [DiaryRow]] = [:]
        for row in visible {
            guard let day = DayString.date(from: String(row.date.prefix(10))) else { continue }
            groups[granularity.bucketStart(for: day, calendar: calendar), default: []].append(row)
        }
        return groups.compactMap { start, rows -> WeightBucket? in
            let trends = rows.compactMap(\.displayWeight)
            guard !trends.isEmpty else { return nil }
            let all = rows.flatMap { [$0.appWeight, $0.importedWeight].compactMap { $0 } }
            let apps = rows.compactMap(\.appWeight)
            let healths = rows.compactMap(\.importedWeight)
            return WeightBucket(
                date: start,
                app: apps.isEmpty ? nil : apps.reduce(0, +) / Double(apps.count),
                health: healths.isEmpty ? nil : healths.reduce(0, +) / Double(healths.count),
                trend: trends.reduce(0, +) / Double(trends.count),
                low: all.min() ?? trends.min() ?? 0,
                high: all.max() ?? trends.max() ?? 0
            )
        }
        .sorted { $0.date < $1.date }
    }

    static func plotPoints(_ data: [WeightBucket]) -> [WeightChartPoint] {
        data.flatMap { bucket -> [WeightChartPoint] in
            var points: [WeightChartPoint] = []
            if let kg = bucket.app {
                points.append(WeightChartPoint(id: "\(bucket.date.timeIntervalSince1970)-app", date: bucket.date, kg: kg, source: .app))
            }
            if let kg = bucket.health {
                points.append(WeightChartPoint(id: "\(bucket.date.timeIntervalSince1970)-health", date: bucket.date, kg: kg, source: .health))
            }
            return points
        }
    }

    /// Fit the axis to the data (like Apple Health) instead of starting at zero.
    /// A single value still gets padding so the point is not glued to both edges.
    static func yDomain(for data: [WeightBucket]) -> ClosedRange<Double> {
        guard let low = data.map(\.low).min(), let high = data.map(\.high).max(),
              low.isFinite, high.isFinite, low <= high else { return 0...1 }
        let pad = max((high - low) * 0.1, 1)
        return floor(low - pad)...ceil(high + pad)
    }

    /// Keep the selected range on the X axis so one isolated point is not stretched
    /// to the full width (or clipped). Empty buckets are not inserted, so gaps
    /// stay empty and isolated points still plot.
    static func xDomain(
        range: WeightRange, buckets: [WeightBucket],
        now: Date = Date(), calendar: Calendar = .current
    ) -> ClosedRange<Date> {
        let today = calendar.startOfDay(for: now)
        var start = range.startDate(now: now, calendar: calendar).map { calendar.startOfDay(for: $0) }
            ?? buckets.first.map { calendar.startOfDay(for: $0.date) }
            ?? today
        var end = today
        if let first = buckets.first?.date, first < start { start = first }
        if let last = buckets.last?.date, last > end { end = last }
        return min(start, end)...max(start, end)
    }

    static func chartSummary(
        _ data: [WeightBucket], visible: [DiaryRow], granularity: WeightGranularity
    ) -> (label: String, kg: Double) {
        if granularity != .day, data.count >= 2 {
            let values = data.map(\.trend)
            return (String(localized: "weight.average"), values.reduce(0, +) / Double(values.count))
        }
        if let last = visible.last, let kg = last.displayWeight {
            return (String(localized: "weight.bodyWeight"), kg)
        }
        return (String(localized: "weight.bodyWeight"), data[data.count - 1].trend)
    }

    /// Where a saved weight goes. A row also holds the nutrition of its day, so changing the
    /// date never moves the row: the weight is written to the new day and then removed from
    /// the old one.
    struct SavePlan: Equatable {
        /// Existing row of the target day, nil for a day without one.
        var targetId: Int?
        /// Remove the app weight from the row that was opened.
        var clearsOpenedRow: Bool
    }

    static func savePlan(rows: [DiaryRow], day: String, opened: DiaryRow?) -> SavePlan {
        if let opened, String(opened.date.prefix(10)) == day {
            return SavePlan(targetId: opened.id > 0 ? opened.id : nil, clearsOpenedRow: false)
        }
        let target = rows.filter { $0.id > 0 && String($0.date.prefix(10)) == day }.map(\.id).max()
        return SavePlan(targetId: target, clearsOpenedRow: opened?.hasAppWeight ?? false)
    }

    /// A value that is only in Apple Health belongs to its day: on another day it would
    /// become a second, copied entry.
    static func allowsDateChange(opened: DiaryRow?) -> Bool {
        guard let opened else { return true }
        return opened.hasAppWeight || !opened.hasImportedWeight
    }

    static func hasConflict(app: Double?, health: Double?, showsConflicts: Bool) -> Bool {
        guard showsConflicts, let app, let health else { return false }
        return abs(app - health) >= 0.05
    }
}

enum WeightGranularity {
    case day, week, month

    func bucketStart(for day: Date, calendar: Calendar) -> Date {
        switch self {
        case .day:
            return calendar.startOfDay(for: day)
        case .week:
            return calendar.dateInterval(of: .weekOfYear, for: day)?.start ?? calendar.startOfDay(for: day)
        case .month:
            return calendar.dateInterval(of: .month, for: day)?.start ?? calendar.startOfDay(for: day)
        }
    }
}

struct WeightBucket: Identifiable {
    var id: Date { date }
    var date: Date
    var app: Double?
    var health: Double?
    /// Average of the preferred value (app, otherwise Health).
    var trend: Double
    var low: Double
    var high: Double
}

enum WeightRange: String, CaseIterable, Identifiable {
    case week, month, months6, year, all

    var id: String { rawValue }

    var title: String {
        switch self {
        case .week: String(localized: "weight.rangeWeek")
        case .month: String(localized: "weight.rangeMonth")
        case .months6: String(localized: "6M")
        case .year: String(localized: "Year")
        case .all: String(localized: "All")
        }
    }

    var granularity: WeightGranularity {
        switch self {
        case .week, .month: .day
        case .months6: .week
        case .year, .all: .month
        }
    }

    var startDate: Date? {
        startDate(now: Date(), calendar: .current)
    }

    func startDate(now: Date, calendar: Calendar) -> Date? {
        switch self {
        case .week: return calendar.date(byAdding: .day, value: -7, to: now)
        case .month: return calendar.date(byAdding: .month, value: -1, to: now)
        case .months6: return calendar.date(byAdding: .month, value: -6, to: now)
        case .year: return calendar.date(byAdding: .year, value: -1, to: now)
        case .all: return nil
        }
    }
}

struct WeightChartPoint: Identifiable {
    var id: String
    var date: Date
    var kg: Double
    var source: DiaryWeightSource

    var sourceTitle: String {
        switch source {
        case .app: String(localized: "App")
        case .health: String(localized: "Health")
        }
    }
}
