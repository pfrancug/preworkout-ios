import Foundation

/// Workouts the watch records into Health itself, so the Health export of the
/// phone leaves them out.
enum WatchHealthMarks {
    private static let key = "preworkout.health.watchRecorded"
    /// A recording without an end is given up after this long (the watch died):
    /// the phone then adds the workout itself.
    static let recordingTimeout: TimeInterval = 86_400
    private static let limit = 200

    /// Value per workout id: when the recording started, or its negative once
    /// the watch saved it.
    static func updated(_ marks: [String: Double], with report: WatchHealthReport, now: Double) -> [String: Double] {
        var marks = marks
        switch report.state {
        case .recording: if (marks[report.sessionId] ?? 0) >= 0 { marks[report.sessionId] = now }
        case .saved: marks[report.sessionId] = -now
        case .none: marks[report.sessionId] = nil
        }
        if marks.count > limit {
            let oldest = marks.min { abs($0.value) < abs($1.value) }?.key
            if let oldest { marks[oldest] = nil }
        }
        return marks
    }

    static func covers(_ workoutId: String, in marks: [String: Double], now: Double) -> Bool {
        guard let mark = marks[workoutId] else { return false }
        return mark < 0 || now - mark < recordingTimeout
    }

    static func load() -> [String: Double] {
        UserDefaults.standard.dictionary(forKey: key) as? [String: Double] ?? [:]
    }

    static func record(_ report: WatchHealthReport) {
        let marks = updated(load(), with: report, now: Date().timeIntervalSince1970)
        UserDefaults.standard.set(marks, forKey: key)
    }
}
