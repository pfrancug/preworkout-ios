import SwiftUI

/// Watch root: the last live-session snapshot mirrored from the phone
/// (or an empty state until the first snapshot arrives), plus the one
/// primary pause/resume command and the rest-end haptic poll
/// (milestone 4). Pure value view — the store is adapted in
/// `PreWorkoutWatchApp`, so previews never activate a real WCSession
/// and the default closures are inert there. With no snapshot there is
/// no button: starting a workout from the watch is out of scope.
struct WatchRootView: View {
    var snapshot: WatchSessionSnapshot?
    var isReachable: Bool
    var isActivated: Bool
    /// Rest already fired its end haptic (store-plumbed takeover
    /// state, B-W4-1); defaults false in previews.
    var isRestOver: Bool = false
    /// A command is sent and awaiting phone confirmation (B-W4-3).
    var isCommandPending: Bool = false
    /// Last command failed/timed out without confirmation (B-W4-3).
    var commandFailed: Bool = false
    /// Primary command tap (pause unless paused, then resume), wired
    /// to `WatchSessionStore.sendPauseResumeCommand` in the app.
    var onPauseResume: () -> Void = {}
    /// Periodic rest-end check, wired to
    /// `WatchSessionStore.evaluateRestHaptic` in the app.
    var onRestTick: () -> Void = {}

    var body: some View {
        // Scrollable container (B-W4-2): at accessibility sizes the
        // content grows past the screen instead of clipping — the
        // primary button stays reachable by scrolling.
        ScrollView {
            VStack(spacing: 6) {
                if let snapshot {
                    sessionView(snapshot)
                } else {
                    Text("Brak aktywnej sesji")
                        .font(.headline)
                    Text("Sesja pojawi się z telefonu.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                Text(connectionText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 4)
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

    private func sessionView(_ snapshot: WatchSessionSnapshot) -> some View {
        VStack(spacing: 4) {
            Text(snapshot.exerciseName)
                .font(.headline)
                .multilineTextAlignment(.center)
                .lineLimit(2)
            // Paused is a session-level state and outranks set/target
            // (B-W4-1): headline icon+text, mirroring the phone's
            // pause-wins glyph — never color alone.
            if snapshot.isPaused {
                Label("Pauza", systemImage: "pause.fill")
                    .font(.headline.weight(.semibold))
                    .multilineTextAlignment(.center)
            }
            Text("Seria \(snapshot.currentSet) z \(snapshot.plannedSets)")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let target = targetText(snapshot) {
                Text(target)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            // Rest display from snapshot fields only, one mm:ss format
            // for both branches (B-W4-1): static remaining while
            // paused, live countdown to the absolute `restEnd` while
            // running (`.timer` style ticks itself), and an explicit
            // takeover state once a running rest has ended (store
            // fired state plumbed via `isRestOver`).
            if isRestOver && !snapshot.isPaused {
                Label("Przerwa zakończona", systemImage: "timer")
                    .font(.headline.weight(.semibold))
                    .multilineTextAlignment(.center)
            } else if let remaining = snapshot.restPausedRemaining {
                Text("Przerwa: \(Self.formatRest(seconds: remaining))")
                    .font(.caption)
            } else if let restEnd = snapshot.restEnd, !snapshot.isPaused {
                Text(restEnd, style: .timer)
                    .font(.caption)
            }
            // One primary command, derived from the snapshot only:
            // Resume while paused, Pause while a session runs. Icon+
            // text with a guaranteed 44 pt minimum height (B-W4-2),
            // disabled exactly when the store would no-op (B-W4-3:
            // unreachable, not activated, or confirmation pending);
            // the tap sends an intent, never local state.
            Button {
                onPauseResume()
            } label: {
                Label(snapshot.isPaused ? "Wznów" : "Pauza",
                      systemImage: snapshot.isPaused ? "play.fill" : "pause.fill")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!isReachable || !isActivated || isCommandPending)
            // Inline command status adjacent to the button (B-W4-2/3):
            // why it is disabled, or that the phone has not confirmed.
            if isCommandPending {
                Text("Czekanie na telefon…")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            } else if commandFailed {
                Text("Brak potwierdzenia z telefonu")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            } else if !isReachable {
                Text(connectionText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            (Text("Stan z ") + Text(snapshot.updatedAt, style: .relative))
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    /// mm:ss rest format shared by the paused branch (running rest
    /// uses the timer style's own mm:ss), like the Live Activity.
    static func formatRest(seconds: Int) -> String {
        let clamped = max(0, seconds)
        return String(format: "%d:%02d", clamped / 60, clamped % 60)
    }

    private func targetText(_ snapshot: WatchSessionSnapshot) -> String? {
        var parts: [String] = []
        if let reps = snapshot.reps { parts.append("\(reps) powt.") }
        if let weightKg = snapshot.weightKg { parts.append("\(String(format: "%g", weightKg)) kg") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var connectionText: String {
        if isReachable { return "Połączono z telefonem" }
        return isActivated ? "Telefon nieosiągalny" : "Łączenie z telefonem…"
    }
}

#Preview {
    WatchRootView(snapshot: .placeholder, isReachable: true, isActivated: true)
}

#Preview("Brak sesji") {
    WatchRootView(snapshot: nil, isReachable: false, isActivated: false)
}
