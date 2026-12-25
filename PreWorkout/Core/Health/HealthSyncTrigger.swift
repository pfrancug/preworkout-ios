import Foundation

/// Decides which of the many sync requests around a launch need a sync of their own.
enum HealthSyncTrigger {
    /// Changes reported within this time are read by one sync.
    static let observerDelay: Duration = .seconds(2)
    /// Launch and foreground come together; a sync this recent answers both.
    static let sharedPassAge: TimeInterval = 15
    /// Health calls every observer once right after it is registered.
    static let registrationWindow: TimeInterval = 5

    /// When the reported change happened at the latest. The report that only confirms the
    /// registration stands for what was in Health at that moment.
    static func changeDate(reportedAt: Date, observingSince: Date, isFirstReport: Bool) -> Date {
        let confirms = isFirstReport && reportedAt.timeIntervalSince(observingSince) < registrationWindow
        return confirms ? observingSince : reportedAt
    }

    /// A sync that started after the change has read it (or continues from its anchors).
    static func isCovered(_ change: Date, byPassStartedAt start: Date?) -> Bool {
        guard let start else { return false }
        return start >= change
    }

    /// Opening the app only needs a recent sync. Every other reason follows a change or a
    /// request of the user, so it needs one that starts afterwards.
    static func sharesPass(reason: String, passStartedAt: Date?, now: Date) -> Bool {
        guard reason == "launch" || reason == "foreground", let passStartedAt else { return false }
        return (0..<sharedPassAge).contains(now.timeIntervalSince(passStartedAt))
    }
}
