import Combine
import Foundation
import UserNotifications
import WatchConnectivity
import WatchKit

/// WCSession store for the phone-mirrored live session (watchOS plan,
/// option A): activates the session, keeps the last snapshot received
/// via `updateApplicationContext` (reachability included), sends
/// pause/resume, complete-set and skip-rest commands to the phone, and
/// signals the end of a running rest once (haptic, or a local
/// notification when the app is not on screen). The phone remains
/// the only owner of session state: commands are intents, never
/// queued or fabricated locally, and the watch never starts a workout
/// on its own.
///
/// Sync-completeness pass: incoming contexts are ordered by the
/// phone's `sentAt` freshness stamp, so a stale replay can never
/// overwrite newer state (latest-wins) while the accepted snapshot is
/// still recent; a longer silence rebases that ordering baseline so a
/// backwards phone clock cannot wedge sync; a terminal snapshot
/// (`isEnded == true`) drops any outstanding command intent, since no
/// later snapshot will confirm it; and an activation failure is
/// surfaced through `activationFailed` instead of being swallowed.
@MainActor
final class WatchSessionStore: NSObject, ObservableObject {
    @Published private(set) var snapshot: WatchSessionSnapshot?
    @Published private(set) var isActivated = false
    @Published private(set) var isReachable = false
    /// The session activation ended with an error or reached
    /// `notActivated`: the view can show a connection problem instead
    /// of a live-looking (but frozen) snapshot. A merely `.inactive`
    /// session (e.g. the transient state while activating) is not a
    /// failure — the view keeps "Connecting to iPhone…". Cleared on a
    /// successful activation.
    @Published private(set) var activationFailed = false
    /// When the watch accepted the current snapshot (watch-local receipt
    /// time, independent of the phone clock). `nil` until a snapshot
    /// arrives; the view combines it with `snapshot.sentAt` for the
    /// fresh/stale treatment.
    @Published private(set) var lastSnapshotReceivedAt: Date?
    /// `sentAt` of the accepted snapshot — the ordering key for
    /// latest-wins (nil on legacy payloads without the stamp).
    private var acceptedSentAt: Date?
    /// Watch-local silence after which an older-stamped snapshot stops
    /// counting as a stale replay. The phone re-stamps `sentAt` on every
    /// delivery attempt, so a stamp inversion while nothing has been
    /// accepted for this long means the phone clock jumped backwards;
    /// rebasing `acceptedSentAt` there keeps a clock change from
    /// wedging sync forever. Within the window latest-wins still drops
    /// out-of-order replays (those arrive within seconds).
    private static let reorderingGrace: TimeInterval = 30
    /// Last `restEnd` instant already seen as over (once-only guard:
    /// remote snapshot updates, polls and re-renders compare against
    /// this and do not retrigger for the same instant).
    @Published private(set) var endedRestEnd: Date?
    /// Running rest end last observed in the future. Only a rest that
    /// was seen running fires when it ends — a snapshot first read
    /// after its end (opened late, stale context) never buzzes.
    private var observedRunningRestEnd: Date?
    /// Rest end the pending local notification is set for.
    private var scheduledRestEnd: Date?
    private let notificationSilencer = WatchNotificationSilencer()
    /// Command sent and not yet confirmed by a flipped snapshot
    /// (designer B-W4-3): while set, repeat taps are suppressed and the
    /// buttons are disabled.
    @Published private(set) var pendingCommand: WatchCommandRequest?
    /// The pending command is about the set, not pause/resume (B-W5-1).
    var isSetCommandPending: Bool {
        switch pendingCommand?.command {
        case .completeSet, .skipRest, .startTimer: true
        default: false
        }
    }
    /// The phone could not finish the workout (nothing logged, or saving failed).
    @Published private(set) var finishRefused = false
    private var pendingSince: Date?
    /// Last command failed/timed out without phone confirmation; the
    /// view shows an inline indication instead of silent nothing.
    @Published private(set) var commandFailed = false
    /// The failed command's target, retained so a snapshot arriving
    /// after the timeout (or a send error) can still confirm it
    /// and clear `commandFailed` (N-W4-D1 late-confirmation fix).
    private var failedCommand: WatchCommandRequest?
    /// The rest has ended and the
    /// current snapshot still carries that same `restEnd` — the view's
    /// rest-over takeover state (B-W4-1). False again as soon as a new
    /// snapshot carries a different (or no) rest end.
    var isRestOver: Bool {
        guard let snapshot, !snapshot.isPaused,
              let endedRestEnd, snapshot.restEnd == endedRestEnd else { return false }
        return true
    }

    override init() {
        super.init()
        UNUserNotificationCenter.current().delegate = notificationSilencer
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
    /// place. (Exception, B-W5-1: a pending set command is cancelled
    /// here instead of blocking Pause.) A sent command stays `pendingCommand` until a snapshot
    /// flips `isPaused` to the commanded state (confirmation, cleared
    /// in the application-context callback), the send errors, or
    /// `evaluatePendingTimeout` times it out — the view surfaces all
    /// three instead of letting silence read as success (B-W4-3).
    func sendPauseResumeCommand() {
        guard let snapshot, isActivated, isReachable else { return }
        // B-W5-1: a pending set command must not block Pause — tapping
        // Pause while one is pending cancels that pending state and
        // sends the pause/resume command normally. A pending
        // pause/resume still suppresses repeat taps.
        if isSetCommandPending {
            pendingCommand = nil
            pendingSince = nil
        } else if pendingCommand != nil {
            return
        }
        let command: WatchCommand = snapshot.isPaused ? .resume : .pause
        sendCommand(WatchCommandRequest(command: command, id: UUID().uuidString))
    }

    /// Sends a command about the shown set: complete it, or skip the rest.
    /// Same lifecycle as pause/resume, and a no-op unless the snapshot allows
    /// it (`canCompleteSet` / `canSkipRest`, the rules the buttons use). The
    /// payload names the workout exercise and set shown at tap time; the phone
    /// applies it only while they are still the shown ones. No numeric values
    /// are ever sent.
    func sendSetCommand(_ command: WatchCommand) {
        guard let snapshot, isActivated, isReachable, pendingCommand == nil else { return }
        let allowed: Bool
        switch command {
        case .completeSet: allowed = snapshot.canCompleteSet
        case .skipRest: allowed = snapshot.canSkipRest
        case .startTimer: allowed = snapshot.canStartTimer
        case .pause, .resume, .finishWorkout: allowed = false
        }
        guard allowed else { return }
        sendCommand(WatchCommandRequest(
            command: command, id: UUID().uuidString,
            itemId: snapshot.itemId, setIndex: snapshot.currentSet
        ))
    }

    /// Asks the phone to save the workout and end it.
    func sendFinishCommand() {
        guard let snapshot, snapshot.isEnded != true, isActivated, isReachable,
              pendingCommand?.command != .finishWorkout else { return }
        finishRefused = false
        sendCommand(WatchCommandRequest(command: .finishWorkout, id: UUID().uuidString))
    }

    /// Brings the Health recording in line with the last known state.
    func followPhone() {
        if let snapshot { WatchWorkoutRecorder.shared.follow(snapshot) }
    }

    /// Shared send path: marks the target pending (clearing any prior
    /// failure) before `sendMessage`; a send error fails it (retained
    /// in `failedCommand` for the N-W4-D1 late-confirmation clear).
    private func sendCommand(_ target: WatchCommandRequest) {
        pendingCommand = target
        pendingSince = Date()
        commandFailed = false
        failedCommand = nil
        WCSession.default.sendMessage(target.payload, replyHandler: nil, errorHandler: { [weak self] _ in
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
    /// after 10 s (the phone app may have to launch first) without a
    /// confirming snapshot the pending state is
    /// dropped and `commandFailed` is set for the inline indication.
    /// The target is retained in `failedCommand` so a late confirming
    /// snapshot still clears the failure (N-W4-D1).
    func evaluatePendingTimeout(now: Date = Date()) {
        // Saving a workout waits for the server.
        guard let pendingCommand, let pendingSince,
              now.timeIntervalSince(pendingSince) >= (pendingCommand.command == .finishWorkout ? 45 : 10)
        else { return }
        self.pendingCommand = nil
        self.pendingSince = nil
        failedCommand = pendingCommand
        commandFailed = true
    }

    /// Clears a pending command once a received snapshot confirms it,
    /// and — the N-W4-D1 fix — clears a stuck `commandFailed` when a
    /// snapshot confirms the retained failed target after the
    /// timeout (or a send error) already fired. Called for every
    /// received snapshot.
    private func clearPendingIfConfirmed(by snapshot: WatchSessionSnapshot) {
        if let pendingCommand, pendingCommand.isConfirmed(by: snapshot) {
            self.pendingCommand = nil
            pendingSince = nil
            failedCommand = nil
            commandFailed = false
            return
        }
        if let failedCommand, failedCommand.isConfirmed(by: snapshot) {
            self.failedCommand = nil
            commandFailed = false
        }
    }

    /// Rest-end haptic check, polled by the root view while visible.
    /// Plays `WKInterfaceDevice.play(.notification)` (WatchKit, the
    /// watchOS haptic API on the watchOS 10 deployment target) at most
    /// once when a running rest reaches its `restEnd`: the rest must
    /// have been observed running (`observedRunningRestEnd`) and must have
    /// ended just now. Seen later (wrist raised after the end), the local
    /// notification has already alerted, so only the rest-over state is set.
    func evaluateRestHaptic(now: Date = Date()) {
        guard let snapshot, !snapshot.isPaused, let restEnd = snapshot.restEnd else { return }
        if restEnd > now {
            observedRunningRestEnd = restEnd
            return
        }
        guard endedRestEnd != restEnd else { return }
        endedRestEnd = restEnd
        if observedRunningRestEnd == restEnd, now.timeIntervalSince(restEnd) < 2 {
            WKInterfaceDevice.current().play(.notification)
        }
    }

    // MARK: Rest-end notification

    /// Keeps one local notification at the end of the running rest: the haptic
    /// above needs the app on screen, this works with the wrist down. The id
    /// matches the phone's, so the system doesn't alert twice.
    private func syncRestNotification(now: Date = Date()) {
        let running = snapshot.flatMap { $0.isEnded != true && !$0.isPaused ? $0.restEnd : nil }
        guard let restEnd = running, restEnd.timeIntervalSince(now) > 1 else {
            scheduledRestEnd = nil
            let center = UNUserNotificationCenter.current()
            center.removePendingNotificationRequests(withIdentifiers: [WatchContract.restNotificationId])
            // Keep the alert of a rest that is over but not closed yet.
            if running == nil {
                center.removeDeliveredNotifications(withIdentifiers: [WatchContract.restNotificationId])
            }
            return
        }
        guard scheduledRestEnd != restEnd else { return }
        scheduledRestEnd = restEnd
        // Prompts only the first time, at the first rest.
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [weak self] granted, _ in
            guard granted else { return }
            Task { @MainActor [weak self] in self?.addRestNotification(at: restEnd) }
        }
    }

    private func addRestNotification(at restEnd: Date) {
        let left = restEnd.timeIntervalSinceNow
        guard scheduledRestEnd == restEnd, left > 1, let snapshot else { return }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Rest is over")
        if snapshot.isExerciseDone != true {
            content.body = String(localized: "Time for your set: \(snapshot.exerciseName)")
        }
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(
            identifier: WatchContract.restNotificationId,
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: left, repeats: false)
        ))
    }
}

/// No banner while the app is on screen: the store plays the haptic there.
final class WatchNotificationSilencer: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        []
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
        let activated = activationState == .activated
        // Surface a failed activation instead of leaving the store
        // looking freshly connected: an error is the failure signal,
        // and `notActivated` without one still means the session is
        // not usable and commands will be no-ops. `.inactive` alone
        // (transient while activating) is not a failure, so it keeps
        // rendering as "Connecting to iPhone…" (design §c).
        let failed = error != nil || activationState == .notActivated
        // The last state the phone sent, also while this app wasn't running.
        let stored = WatchSessionSnapshot.decode(applicationContext: session.receivedApplicationContext)
        Task { @MainActor [weak self] in
            self?.isActivated = activated
            self?.isReachable = reachable
            self?.activationFailed = failed
            if let stored { self?.restore(stored) }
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
            self?.apply(snapshot)
        }
    }

    /// Shows the stored context after a launch, unless a newer one is already
    /// in. Its age counts from when the phone sent it; an ended session from
    /// earlier is just "no session".
    private func restore(_ stored: WatchSessionSnapshot) {
        guard snapshot == nil else { return }
        if stored.isEnded == true {
            // Nothing to show, but a recording of it may still be running.
            WatchWorkoutRecorder.shared.follow(stored)
            return
        }
        apply(stored)
        lastSnapshotReceivedAt = min(Date(), stored.sentAt ?? stored.updatedAt)
    }

    /// Applies a received snapshot under latest-wins semantics: a
    /// payload whose `sentAt` is older than the accepted one is a stale
    /// replay (e.g. a context delivered late around a reachability gap)
    /// and is dropped without touching snapshot, pending command or
    /// haptic state — but only while the accepted snapshot is still
    /// watch-locally recent (`reorderingGrace`). After that much silence
    /// the stamp inversion can only be a backwards phone-clock jump, so
    /// the ordering baseline is rebased to the incoming stamp and the
    /// snapshot is accepted (a persistent rejection must never wedge
    /// sync). Payloads without the stamp (legacy) cannot be ordered and
    /// are accepted. A terminal snapshot also clears any outstanding
    /// command/failure state — the phone ended the session, so nothing
    /// will ever confirm that intent.
    private func apply(_ received: WatchSessionSnapshot) {
        if let incoming = received.sentAt {
            if let accepted = acceptedSentAt, incoming < accepted,
               let lastAcceptedAt = lastSnapshotReceivedAt,
               Date().timeIntervalSince(lastAcceptedAt) < Self.reorderingGrace {
                return
            }
            acceptedSentAt = incoming
        }
        snapshot = received
        lastSnapshotReceivedAt = Date()
        clearPendingIfConfirmed(by: received)
        if let id = pendingCommand?.id, received.failedCommandId == id {
            pendingCommand = nil
            pendingSince = nil
            finishRefused = true
        }
        WatchWorkoutRecorder.shared.follow(received)
        if received.isEnded == true {
            finishRefused = false
            pendingCommand = nil
            pendingSince = nil
            failedCommand = nil
            commandFailed = false
            observedRunningRestEnd = nil
        }
        syncRestNotification()
    }
}
