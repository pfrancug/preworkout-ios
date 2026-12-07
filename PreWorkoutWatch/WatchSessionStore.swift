import Foundation
import WatchConnectivity
import WatchKit

/// WCSession store for the phone-mirrored live session (watchOS plan,
/// option A): activates the session, keeps the last snapshot received
/// via `updateApplicationContext` (reachability included), sends
/// pause/resume commands to the phone (milestone 4), and plays the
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
    /// (milestone 4 feedback, designer B-W4-3): while set, repeat taps
    /// are suppressed and the button is disabled.
    @Published private(set) var pendingCommand: WatchCommand?
    private var pendingSince: Date?
    /// Last command failed/timed out without phone confirmation; the
    /// view shows an inline indication instead of silent nothing.
    @Published private(set) var commandFailed = false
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
    /// the phone is not activated/reachable, or a previous command is
    /// still unconfirmed, this is a no-op — the button is disabled in
    /// those states, and nothing is queued or applied locally in its
    /// place. A sent command stays `pendingCommand` until a snapshot
    /// flips `isPaused` to the commanded state (confirmation, cleared
    /// in the application-context callback), the send errors, or
    /// `evaluatePendingTimeout` times it out — the view surfaces all
    /// three instead of letting silence read as success (B-W4-3).
    func sendPauseResumeCommand() {
        guard let snapshot, isActivated, isReachable, pendingCommand == nil else { return }
        let command: WatchCommand = snapshot.isPaused ? .resume : .pause
        pendingCommand = command
        pendingSince = Date()
        commandFailed = false
        WCSession.default.sendMessage(command.payload, replyHandler: nil, errorHandler: { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.pendingCommand == command else { return }
                self.pendingCommand = nil
                self.pendingSince = nil
                self.commandFailed = true
            }
        })
    }

    /// Timeout for an unconfirmed command (polled with the rest tick):
    /// after 5 s without a confirming snapshot the pending state is
    /// dropped and `commandFailed` is set for the inline indication.
    func evaluatePendingTimeout(now: Date = Date()) {
        guard pendingCommand != nil, let pendingSince,
              now.timeIntervalSince(pendingSince) >= 5 else { return }
        pendingCommand = nil
        self.pendingSince = nil
        commandFailed = true
    }

    /// Clears a pending command once a received snapshot shows the
    /// commanded state (`pause` confirmed by `isPaused`, `resume` by
    /// its absence). Called for every received snapshot.
    private func clearPendingIfConfirmed(by snapshot: WatchSessionSnapshot) {
        let confirmed: Bool
        switch pendingCommand {
        case .pause: confirmed = snapshot.isPaused
        case .resume: confirmed = !snapshot.isPaused
        case nil: confirmed = false
        }
        guard confirmed else { return }
        pendingCommand = nil
        pendingSince = nil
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
