import SwiftUI

/// The command stack: complete-set or skip-rest above pause/resume, with the command-lifecycle indication (B-W4-3, B-W5-1).
///
/// Visibility comes from the shared snapshot rules (`canCompleteSet`,
/// `canSkipRest`), the same ones the store checks before sending:
/// * complete-set is offered only live, with a known target, not a
///   session-type exercise, sets left and no rest (B-W5-1, B-W5-4);
/// * skip-rest is offered during a running rest and after it ended;
/// * a pending set command does not disable Pause (the store cancels it),
///   a pending pause/resume disables both;
/// * both buttons are disabled while the phone is unreachable or the
///   watch-side session is not activated.
/// Reachability is *not* repeated here: the status line directly below the
/// stack is the single place that says why (no duplicated reason text).
struct WatchCommandBar: View {
    let snapshot: WatchSessionSnapshot
    var isReachable: Bool
    var isActivated: Bool
    /// A command is sent and awaiting phone confirmation (B-W4-3).
    var isCommandPending = false
    /// The pending command is a complete-set or skip-rest (B-W5-1).
    var isSetCommandPending = false
    /// The rest has ended; the phone still waits for the next set to start.
    var isRestOver = false
    /// Last command failed or timed out without confirmation.
    var commandFailed = false
    var onPauseResume: () -> Void = {}
    var onCompleteSet: () -> Void = {}
    var onSkipRest: () -> Void = {}
    var onStartTimer: () -> Void = {}

    /// Both buttons share this floor: reachability/activation gates the
    /// whole stack, so the reason is visible in one place.
    private var blocked: Bool { !isReachable || !isActivated }

    var body: some View {
        VStack(spacing: WV.innerGap) {
            if snapshot.canStartTimer {
                primaryButton("Start timer", icon: "play.fill", action: onStartTimer)
                    .accessibilityIdentifier("watch.startTimer")
                pauseButton
            } else if snapshot.canCompleteSet {
                if snapshot.isSetTimerRunning == true {
                    primaryButton("Stop & save", icon: "stop.fill", action: onCompleteSet)
                        .accessibilityIdentifier("watch.completeSet")
                } else {
                    primaryButton("Finish set \(snapshot.currentSet)", icon: "checkmark", action: onCompleteSet)
                        .accessibilityIdentifier("watch.completeSet")
                }
                pauseButton
            } else if snapshot.canSkipRest {
                primaryButton(restTitle, icon: "arrow.right", action: onSkipRest)
                    .accessibilityIdentifier("watch.skipRest")
                pauseButton
            } else {
                Button {
                    onPauseResume()
                } label: {
                    Label(pauseTitle, systemImage: snapshot.isPaused ? "play.fill" : "pause.fill")
                        .frame(maxWidth: .infinity, minHeight: WV.hit)
                }
                .buttonStyle(.borderedProminent)
                .tint(snapshot.isPaused ? WV.lime : WV.ember)
                .disabled(blocked || (isCommandPending && !isSetCommandPending))
                .accessibilityIdentifier("watch.pauseResume")
            }

            // Command lifecycle only; connection/freshness is the status
            // line's job. Nothing is shown on success (the snapshot flip
            // itself is the confirmation).
            if isCommandPending {
                Text("Waiting for iPhone…")
                    .font(.caption2)
                    .foregroundStyle(WV.muted)
                    .multilineTextAlignment(.center)
            } else if commandFailed {
                Label("No confirmation from iPhone", systemImage: "exclamationmark.triangle")
                    .font(.caption2)
                    .foregroundStyle(WV.gold)
                    .multilineTextAlignment(.center)
            }
        }
    }

    private func primaryButton(_ title: LocalizedStringKey, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .frame(maxWidth: .infinity, minHeight: WV.hit)
        }
        .buttonStyle(.borderedProminent)
        .tint(WV.ember)
        .disabled(blocked || isCommandPending)
    }

    private var pauseButton: some View {
        Button {
            onPauseResume()
        } label: {
            Label("Pause", systemImage: "pause.fill")
                .frame(maxWidth: .infinity, minHeight: WV.hit)
        }
        .buttonStyle(.bordered)
        .disabled(blocked || (isCommandPending && !isSetCommandPending))
        .accessibilityIdentifier("watch.pauseResume")
    }

    /// After the last set there is no next one to start here.
    private var restTitle: LocalizedStringKey {
        isRestOver && snapshot.isExerciseDone != true ? "Start set \(snapshot.currentSet)" : "Skip rest"
    }

    /// Explicit key conversion: a ternary of two literals would select the
    /// verbatim `String` initializer of `Label` and silently skip
    /// localization.
    private var pauseTitle: LocalizedStringKey {
        LocalizedStringKey(snapshot.isPaused ? "Resume" : "Pause")
    }
}

#Preview("Live, complete set offered") {
    WatchCommandBar(
        snapshot: WatchSessionSnapshot(
            exerciseName: "Bench press", exerciseId: nil, currentSet: 2, plannedSets: 4,
            reps: 8, weightKg: 60, durationSeconds: nil, isSession: nil,
            restEnd: nil, restPausedRemaining: nil, isPaused: false, updatedAt: Date(), itemId: "preview"
        ),
        isReachable: true, isActivated: true
    )
}

#Preview("Paused") {
    WatchCommandBar(
        snapshot: WatchSessionSnapshot(
            exerciseName: "Bench press", exerciseId: nil, currentSet: 2, plannedSets: 4,
            reps: 8, weightKg: 60, durationSeconds: nil, isSession: nil,
            restEnd: nil, restPausedRemaining: nil, isPaused: true, updatedAt: Date()
        ),
        isReachable: true, isActivated: true, commandFailed: true
    )
}
