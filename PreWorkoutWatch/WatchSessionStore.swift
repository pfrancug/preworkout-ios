import Foundation
import WatchConnectivity
import WatchKit

/// A sent watch command awaiting phone confirmation (milestones 4-5):
/// the command kind plus, for `completeSet`, the snapshot `currentSet`
/// (1-based) tapped and the tapped exercise identity (`exerciseId`,
/// falling back to `exerciseName` when no id is present — B-W5-2).
/// Confirmation is a snapshot flip past this target
/// (`isPaused` for pause/resume; for complete-set, the exercise
/// identity changed OR `currentSet` advanced past the tapped set);
/// it is also retained after a timeout/send failure so
/// a late confirming snapshot clears the failure indication (N-W4-D1,
/// extended to the B-W5-2 transition class by the same predicate).
struct PendingWatchCommand: Equatable, Sendable {
    var command: WatchCommand
    var setIndex: Int?
    /// Tapped exercise identity when the tapped snapshot carried one
    /// (nil on old payloads without `exerciseId`); confirmation then
    /// falls back to `exerciseName`.
    var exerciseId: String? = nil
    /// Tapped exercise name, retained for the id-less fallback.
    var exerciseName: String? = nil
}

/// WCSession store for the phone-mirrored live session (watchOS plan,
/// option A): activates the session, keeps the last snapshot received
/// via `updateApplicationContext` (reachability included), sends
/// pause/resume (milestone 4) and complete-set (milestone 5) commands
/// to the phone, and plays the
/// rest-end haptic exactly once per running rest. The phone remains
/// the only owner of session state: commands are intents, never
/// queued or fabricated locally, and the watch never starts a workout
/// on its own.
@MainActor
final class WatchSessionStore: NSObject, ObservableObject {
    @Published private(set) var snapshot: WatchSessionSnapshot?
    @Published private(set) var isActivated = false
    @Published private(set) var isReachable = false
    /// Last `restEnd` instant already hapticked (once-only guard:
    /// remote snapshot updates, polls and re-renders compare against
    /// this and do not retrigger for the same instant).
    @Published private(set) var lastHaptickedRestEnd: Date?
    /// Running rest end last observed in the future. Only a rest that
    /// was seen running fires when it ends — a snapshot first read
    /// after its end (opened late, stale context) never buzzes.
    private var observedRunningRestEnd: Date?
    /// Command sent and not yet confirmed by a flipped snapshot
    /// (milestone 4 feedback, designer B-W4-3; kind + setIndex since
    /// milestone 5): while set, repeat taps are suppressed and the
    /// buttons are disabled.
    @Published private(set) var pendingCommand: PendingWatchCommand?
    private var pendingSince: Date?
    /// Last command failed/timed out without phone confirmation; the
    /// view shows an inline indication instead of silent nothing.
    @Published private(set) var commandFailed = false
    /// The failed command's target, retained so a snapshot arriving
    /// after the 5 s timeout (or a send error) can still confirm it
    /// and clear `commandFailed` (N-W4-D1 late-confirmation fix).
    private var failedCommand: PendingWatchCommand?
    /// A previously running rest has fired its end haptic and the
    /// current snapshot still carries that same `restEnd` — the view's
    /// rest-over takeover state (B-W4-1). False again as soon as a new
    /// snapshot carries a different (or no) rest end.
    var isRestOver: Bool {
        guard let snapshot, !snapshot.isPaused,
              let lastHaptickedRestEnd, snapshot.restEnd == lastHaptickedRestEnd else { return false }
        return true
    }

    override init() {
        super.init()
        let session = WCSession.default
        session.delegate = self
        session.activate()
    }

    /// Sends the primary pause/resume command for the current snapshot
    /// (`resume` while paused, otherwise `pause` — the root view shows
    /// the same derivation). Fire-and-forget `sendMessage` only: when
    /// the phone is not activated/reachable, or a previous pause/resume
    /// is still unconfirmed, this is a no-op — the button is disabled in
    /// those states, and nothing is queued or applied locally in its
    /// place. (Exception, B-W5-1: a pending complete-set is cancelled
    /// here instead of blocking Pause.) A sent command stays `pendingCommand` until a snapshot
    /// flips `isPaused` to the commanded state (confirmation, cleared
    /// in the application-context callback), the send errors, or
    /// `evaluatePendingTimeout` times it out — the view surfaces all
    /// three instead of letting silence read as success (B-W4-3).
    func sendPauseResumeCommand() {
        guard let snapshot, isActivated, isReachable else { return }
        // B-W5-1: a pending complete-set must not block Pause — tapping
        // Pause while one is pending cancels that pending state and
        // sends the pause/resume command normally. A pending
        // pause/resume still suppresses repeat taps.
        if pendingCommand?.command == .completeSet {
            pendingCommand = nil
            pendingSince = nil
        } else if pendingCommand != nil {
            return
        }
        let command: WatchCommand = snapshot.isPaused ? .resume : .pause
        sendCommand(
            PendingWatchCommand(
                command: command, setIndex: nil,
                exerciseId: nil, exerciseName: nil
            ),
            payload: command.payload
        )
    }

    /// Sends the milestone 5 complete-set command for the current
    /// snapshot. Fire-and-forget only, under the same lifecycle as
    /// pause/resume: no snapshot, not activated/reachable, a command
    /// already pending, a paused session, no known target
    /// (`hasKnownTarget` — reps/weight/durationSeconds), a
    /// session-type exercise (`snapshot.isSession != true`, B-W5-4 —
    /// the phone routes those away from Finish-set; the receiver
    /// guard stays the apply-side belt), or any rest in
    /// the snapshot (`restEnd != nil || restPausedRemaining != nil`,
    /// B-W5-1 — the phone stage is `.rest` then and ignores the command)
    /// is a no-op, mirroring the root view's button visibility/disabled
    /// state. The payload carries the snapshot `currentSet` at tap time
    /// as `setIndex` and the pending target retains the tapped exercise
    /// identity (`exerciseId`, `exerciseName` fallback — B-W5-2); the
    /// phone logs its pending set only if that is still the shown set.
    /// No numeric values are ever sent.
    func sendCompleteSetCommand() {
        guard let snapshot, isActivated, isReachable, pendingCommand == nil,
              !snapshot.isPaused, snapshot.hasKnownTarget, snapshot.isSession != true,
              snapshot.restEnd == nil, snapshot.restPausedRemaining == nil else { return }
        let target = PendingWatchCommand(
            command: .completeSet,
            setIndex: snapshot.currentSet,
            exerciseId: snapshot.exerciseId,
            exerciseName: snapshot.exerciseName
        )
        sendCommand(target, payload: WatchCommand.completeSet.payload(setIndex: snapshot.currentSet))
    }

    /// Shared send path: marks the target pending (clearing any prior
    /// failure) before `sendMessage`; a send error fails it (retained
    /// in `failedCommand` for the N-W4-D1 late-confirmation clear).
    private func sendCommand(_ target: PendingWatchCommand, payload: [String: Any]) {
        pendingCommand = target
        pendingSince = Date()
        commandFailed = false
        failedCommand = nil
        WCSession.default.sendMessage(payload, replyHandler: nil, errorHandler: { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.pendingCommand == target else { return }
                self.pendingCommand = nil
                self.pendingSince = nil
                self.failedCommand = target
                self.commandFailed = true
            }
        })
    }

    /// Timeout for an unconfirmed command (polled with the rest tick):
    /// after 5 s without a confirming snapshot the pending state is
    /// dropped and `commandFailed` is set for the inline indication.
    /// The target is retained in `failedCommand` so a late confirming
    /// snapshot still clears the failure (N-W4-D1).
    func evaluatePendingTimeout(now: Date = Date()) {
        guard let pendingCommand, let pendingSince,
              now.timeIntervalSince(pendingSince) >= 5 else { return }
        self.pendingCommand = nil
        self.pendingSince = nil
        failedCommand = pendingCommand
        commandFailed = true
    }

    /// Whether a snapshot confirms a command target: `pause` by
    /// `isPaused`, `resume` by its absence, `completeSet` when the
    /// exercise identity changed (id differs when both present, else
    /// name differs — B-W5-2: a superset member move or last-set ->
    /// next-exercise transition) OR the same exercise's `currentSet`
    /// advanced past the tapped set number (covers same-exercise rest
    /// onset). The same predicate confirms a retained `failedCommand`
    /// after the 5 s timeout, so a late transition confirmation also
    /// clears `commandFailed` (N-W4-D1 extended to B-W5-2).
    private func isConfirmed(_ target: PendingWatchCommand, by snapshot: WatchSessionSnapshot) -> Bool {
        switch target.command {
        case .pause: return snapshot.isPaused
        case .resume: return !snapshot.isPaused
        case .completeSet:
            let exerciseChanged: Bool
            if let tappedExerciseId = target.exerciseId,
               let currentExerciseId = snapshot.exerciseId {
                exerciseChanged = tappedExerciseId != currentExerciseId
            } else if let tappedExerciseName = target.exerciseName {
                exerciseChanged = tappedExerciseName != snapshot.exerciseName
            } else {
                exerciseChanged = false
            }
            let setAdvanced = snapshot.currentSet > (target.setIndex ?? snapshot.currentSet)
            return exerciseChanged || setAdvanced
        }
    }

    /// Clears a pending command once a received snapshot confirms it,
    /// and — the N-W4-D1 fix — clears a stuck `commandFailed` when a
    /// snapshot confirms the retained failed target after the 5 s
    /// timeout (or a send error) already fired. Called for every
    /// received snapshot.
    private func clearPendingIfConfirmed(by snapshot: WatchSessionSnapshot) {
        if let pendingCommand, isConfirmed(pendingCommand, by: snapshot) {
            self.pendingCommand = nil
            pendingSince = nil
            failedCommand = nil
            commandFailed = false
            return
        }
        if let failedCommand, isConfirmed(failedCommand, by: snapshot) {
            self.failedCommand = nil
            commandFailed = false
        }
    }

    /// Rest-end haptic check, polled by the root view while visible.
    /// Plays `WKInterfaceDevice.play(.notification)` (WatchKit, the
    /// watchOS haptic API on the watchOS 10 deployment target) exactly
    /// once when a running rest reaches its `restEnd`: the rest must
    /// have been observed running (`observedRunningRestEnd`), must not
    /// already be in `lastHaptickedRestEnd`, and paused rests never
    /// fire. New polls/re-renders/snapshots with the same `restEnd`
    /// return at the guards without replaying.
    func evaluateRestHaptic(now: Date = Date()) {
        guard let snapshot, !snapshot.isPaused, let restEnd = snapshot.restEnd else { return }
        if restEnd > now {
            observedRunningRestEnd = restEnd
            return
        }
        guard observedRunningRestEnd == restEnd, lastHaptickedRestEnd != restEnd else { return }
        lastHaptickedRestEnd = restEnd
        WKInterfaceDevice.current().play(.notification)
    }
}

extension WatchSessionStore: WCSessionDelegate {
    // WCSessionDelegate is not main-actor isolated and callbacks arrive on a
    // background queue: decode there, then hop to the main actor with only
    // Sendable values (same pattern as LiveStore callbacks on the phone).

    nonisolated func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        let reachable = session.isReachable
        Task { @MainActor [weak self] in
            self?.isActivated = activationState == .activated
            self?.isReachable = reachable
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor [weak self] in
            self?.isReachable = reachable
        }
    }

    nonisolated func session(
        _ session: WCSession,
        didReceiveApplicationContext applicationContext: [String: Any]
    ) {
        guard let snapshot = WatchSessionSnapshot.decode(applicationContext: applicationContext) else { return }
        Task { @MainActor [weak self] in
            self?.snapshot = snapshot
            self?.clearPendingIfConfirmed(by: snapshot)
        }
    }
}
