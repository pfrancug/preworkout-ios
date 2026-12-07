import Foundation

enum Clock {
    /// "4:07", "1:05:03"; negative (over time) as "+0:12".
    static func text(_ seconds: Double) -> String {
        let over = seconds < 0
        let total = abs(over ? seconds.rounded(.down) : seconds.rounded(.up)).safeInt
        let body = DurationText.format(total)
        return over ? "+" + body : body
    }

    static func elapsed(_ ms: Double) -> String { text((max(0, ms) / 1000).rounded(.down)) }
}
