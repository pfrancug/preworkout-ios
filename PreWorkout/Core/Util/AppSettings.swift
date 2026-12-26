import Foundation

/// UserDefaults / AppStorage keys for Settings toggles.
enum AppSettings {
    /// Fade the live-workout ambient gradient to #000 while a session is running.
    static let batterySaverKey = "preworkout.batterySaver"
    /// Keep the screen awake while a workout is in progress and the app is active.
    static let keepScreenOnKey = "preworkout.keepScreenOn"
    /// Which side wins when PreWorkout and Apple Health differ (`HealthPriority`, default keep both).
    static let healthPriorityKey = "preworkout.healthPriority"
    /// Show and prefill what was done last time during a workout (default on).
    static let showLastTimeKey = "preworkout.showLastTime"

    static func bool(forKey key: String, default defaultValue: Bool) -> Bool {
        if let value = UserDefaults.standard.object(forKey: key) as? Bool {
            return value
        }
        return defaultValue
    }
}
