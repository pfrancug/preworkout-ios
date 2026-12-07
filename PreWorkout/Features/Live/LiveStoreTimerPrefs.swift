import Foundation
import UserNotifications

extension LiveStore {
    // MARK: Timer mode

    func timerMode(for exerciseId: String) -> TimedSetMode {
        if let raw = UserDefaults.standard.string(forKey: Keys.timerMode + exerciseId),
           let mode = TimedSetMode(rawValue: raw) {
            return mode
        }
        return defaultTimerMode
    }

    func setTimerMode(_ mode: TimedSetMode, for exerciseId: String) {
        UserDefaults.standard.set(mode.rawValue, forKey: Keys.timerMode + exerciseId)
        if mode == .countdown { prepareCountdownNotifications() }
    }

    func savedCountdownTarget(for exerciseId: String) -> Double? {
        guard UserDefaults.standard.object(forKey: Keys.countdownTarget + exerciseId) != nil else { return nil }
        let value = UserDefaults.standard.double(forKey: Keys.countdownTarget + exerciseId)
        guard Limits.durationSeconds.contains(value), value >= 1 else { return nil }
        return value
    }

    func setCountdownTarget(_ seconds: Double, for exerciseId: String) {
        UserDefaults.standard.set(Limits.durationSeconds.clamp(max(1, seconds)), forKey: Keys.countdownTarget + exerciseId)
    }

    /// Remembered goal first, then the previous set, plan hold target, pending value, seed.
    func countdownPrefill(for e: LiveExercise, field: LiveSession.TimerField) -> Double {
        LiveTimerLogic.countdownPrefill(saved: savedCountdownTarget(for: e.item.exerciseId), exercise: e, field: field)
    }

    /// Prompt once, the first time the user picks or starts a countdown.
    /// Denial is fine: in-app sound still plays in the foreground.
    func prepareCountdownNotifications() {
        guard UserDefaults.standard.object(forKey: Keys.askedNotifications) == nil else { return }
        UserDefaults.standard.set(true, forKey: Keys.askedNotifications)
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }
}
