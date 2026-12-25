import Foundation

/// Pure formatting helpers shared by the watch views. Kept out of the view
/// bodies so they can be read (and later tested) without SwiftUI.
enum WatchFormat {
    /// `m:ss` countdown format — the same shape the Live Activity and the
    /// rest ring use. Negative input (an over-run rest) clamps to `0:00`.
    static func clock(_ seconds: Int) -> String {
        let clamped = max(0, seconds)
        return String(format: "%d:%02d", clamped / 60, clamped % 60)
    }

    /// Weight without trailing zeroes (`60`, `62.5`), matching the phone's
    /// `%g` usage so both surfaces print the same number.
    static func weight(_ kilograms: Double) -> String {
        String(format: "%g", kilograms)
    }

    /// Remaining whole seconds until `end`, clamped at zero. Rounds up, so a
    /// ring never shows `0:00` while the rest is still running sub-second.
    static func secondsRemaining(until end: Date, now: Date) -> Int {
        max(0, Int(end.timeIntervalSince(now).rounded(.up)))
    }
}
