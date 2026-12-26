import SwiftUI

/// Watch root: the last live-session snapshot mirrored from the phone (or
/// an empty state until the first snapshot arrives), the complete-set /
/// pause-resume command stack, the rest ring and the rest-end haptic poll
/// (milestones 4-5).
///
/// Pure value view — the store is adapted in `PreWorkoutWatchApp`, so
/// previews never activate a real WCSession and the default closures are
/// inert there. With no snapshot there is no button: starting a workout
/// from the watch is out of scope, and the empty state says so instead of
/// pretending a session could be started here.
///
/// Vertical layout, in reading order (design spec §b):
/// 1. session card (phase, exercise, set, target, rest ring),
/// 2. command stack (complete set above pause/resume),
/// 3. status line (data age + reachability).
/// No digital-crown-driven value editing: the crown scrolls the page like
/// the finger — nothing on this screen is adjustable in v1.
struct WatchRootView: View {
    var snapshot: WatchSessionSnapshot?
    var isReachable: Bool
    var isActivated: Bool
    /// Rest already fired its end haptic (store-plumbed takeover
    /// state, B-W4-1); defaults false in previews.
    var isRestOver: Bool = false
    /// A command is sent and awaiting phone confirmation (B-W4-3).
    var isCommandPending: Bool = false
    /// The pending command is a complete-set or skip-rest (B-W5-1):
    /// Pause stays enabled in that case (the store cancels the pending
    /// one on a Pause tap); defaults false in previews.
    var isSetCommandPending: Bool = false
    /// Last command failed/timed out without confirmation (B-W4-3).
    var commandFailed: Bool = false
    /// WCSession activation ended with an error / `notActivated`
    /// (store field); shown in the status line instead of a live-looking
    /// frozen screen.
    var activationFailed: Bool = false
    var heartRate: Int? = nil
    /// The phone could not finish the workout.
    var finishRefused: Bool = false
    /// Watch-local time the store accepted the current snapshot —
    /// the skew-proof freshness reference.
    var receivedAt: Date? = nil
    /// Primary command tap (pause unless paused, then resume), wired
    /// to `WatchSessionStore.sendPauseResumeCommand` in the app.
    var onPauseResume: () -> Void = {}
    /// Complete-set tap (milestone 5), wired to
    /// `WatchSessionStore.sendSetCommand` in the app.
    var onCompleteSet: () -> Void = {}
    /// Skip-rest (or start the next set) tap.
    var onSkipRest: () -> Void = {}
    var onStartTimer: () -> Void = {}
    var onFinishWorkout: () -> Void = {}
    /// Periodic rest-end check, wired to
    /// `WatchSessionStore.evaluateRestHaptic` in the app.
    var onRestTick: () -> Void = {}

    var body: some View {
        ZStack {
            // True black stage: on OLED only the content lights up.
            WV.bg.ignoresSafeArea()
            // Scrollable container (B-W4-2): at accessibility sizes the
            // content grows past the screen instead of clipping — the
            // primary button stays reachable by scrolling.
            ScrollView {
                VStack(spacing: WV.gap) {
                    if let snapshot {
                        if let heartRate, snapshot.isEnded != true {
                            Label("\(heartRate) bpm", systemImage: "heart.fill")
                                .font(.system(.title3, design: .rounded, weight: .bold))
                                .monospacedDigit()
                                .foregroundStyle(WV.ember)
                                .accessibilityIdentifier("watch.heartRate")
                        }
                        WatchSessionCard(snapshot: snapshot, isRestOver: isRestOver)
                        // A terminal snapshot offers nothing: the phone
                        // already ended the session, and commands sent now
                        // would be no-ops.
                        if snapshot.isEnded != true {
                            WatchCommandBar(
                                snapshot: snapshot,
                                isReachable: isReachable,
                                isActivated: isActivated,
                                isCommandPending: isCommandPending,
                                isSetCommandPending: isSetCommandPending,
                                isRestOver: isRestOver,
                                commandFailed: commandFailed,
                                onPauseResume: onPauseResume,
                                onCompleteSet: onCompleteSet,
                                onSkipRest: onSkipRest,
                                onStartTimer: onStartTimer
                            )
                            WatchFinishButton(
                                loggedSets: snapshot.loggedSets ?? 0,
                                isDisabled: !isReachable || !isActivated || isCommandPending,
                                isRefused: finishRefused,
                                onFinish: onFinishWorkout
                            )
                        }
                    } else {
                        emptyState
                    }
                    WatchStatusLine(
                        snapshot: snapshot,
                        isReachable: isReachable,
                        isActivated: isActivated,
                        activationFailed: activationFailed,
                        receivedAt: receivedAt
                    )
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity)
            }
        }
        // Rest-end haptic poll while visible (milestone 4): the store's
        // once-only guards make repeated ticks/re-renders harmless.
        .task {
            while !Task.isCancelled {
                onRestTick()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    /// No session yet, or the phone has none running. Says what to do on
    /// the phone rather than offering a watch-side start (plan non-goal).
    private var emptyState: some View {
        VStack(spacing: WV.innerGap) {
            Image(systemName: "iphone")
                .font(.system(.title2))
                .foregroundStyle(WV.faint)
            Text("No active session")
                .font(.headline)
                .foregroundStyle(WV.text)
                .multilineTextAlignment(.center)
            Text("Start a workout on your iPhone.")
                .font(.caption2)
                .foregroundStyle(WV.muted)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .padding(.horizontal, WV.pad)
        .wvGlass(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityIdentifier("watch.emptyState")
    }
}

#Preview("Live") {
    WatchRootView(snapshot: .placeholder, isReachable: true, isActivated: true)
}

#Preview("Paused") {
    WatchRootView(
        snapshot: WatchSessionSnapshot(
            exerciseName: "Wyciskanie leżąc", exerciseId: nil, currentSet: 2, plannedSets: 4,
            reps: 8, weightKg: 60, durationSeconds: nil, isSession: nil,
            restEnd: nil, restPausedRemaining: nil, isPaused: true, updatedAt: Date()
        ),
        isReachable: true, isActivated: true
    )
}

#Preview("Brak sesji") {
    WatchRootView(snapshot: nil, isReachable: false, isActivated: false)
}
