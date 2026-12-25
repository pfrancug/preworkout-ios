import Foundation
import UIKit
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
        if mode == .countdown { requestNotificationsIfNeeded() }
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

    /// Prompt once, at the first rest or countdown: that is when an alert on
    /// the locked screen is needed. Not from the background (a watch command),
    /// where the prompt can't be answered. Denial is fine: in-app sound still
    /// plays in the foreground.
    func requestNotificationsIfNeeded() {
        guard UserDefaults.standard.object(forKey: Keys.askedNotifications) == nil,
              UIApplication.shared.applicationState == .active else { return }
        UserDefaults.standard.set(true, forKey: Keys.askedNotifications)
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [weak self] granted, _ in
            guard granted else { return }
            Task { @MainActor [weak self] in self?.rescheduleNotifications() }
        }
    }
}
