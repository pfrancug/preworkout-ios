import Foundation
import WatchConnectivity

/// The shared snapshot under its phone-side name.
typealias PhoneWatchSessionSnapshot = WatchSessionSnapshot

extension WatchSessionSnapshot {
    /// Builds the snapshot from the phone session state, mirroring the
    /// Live Activity `ContentState` mapping in `LiveStore` (shown exercise,
    /// 1-based set count, planned total floored at the current set, rest
    /// end vs. paused remaining, pending set as the proposed target).
    static func make(
        from session: LiveSession,
        shown exercise: LiveExercise,
        exerciseName: String,
        nowMs: Double
    ) -> PhoneWatchSessionSnapshot {
        var restEnd: Date?
        var restPausedRemaining: Int?
        if let rest = session.rest {
            if let paused = rest.pausedRemaining {
                restPausedRemaining = paused.safeSeconds
            } else {
                restEnd = Date(timeIntervalSince1970: (rest.startedAt + rest.durationSec * 1000) / 1000)
            }
        }
        return WatchSessionSnapshot(
            exerciseName: exerciseName,
            exerciseId: exercise.item.exerciseId,
            currentSet: exercise.shownSetNumber,
            plannedSets: exercise.shownPlannedSets,
            reps: exercise.pending.reps,
            weightKg: exercise.pending.weightKg,
            durationSeconds: exercise.pending.durationSeconds ?? exercise.pending.holdSeconds?.safeSeconds,
            isSession: exercise.item.isSession,
            restEnd: restEnd,
            restPausedRemaining: restPausedRemaining,
            isPaused: session.isPaused,
            updatedAt: Date(timeIntervalSince1970: nowMs / 1000),
            itemId: exercise.item.id,
            isExerciseDone: exercise.isComplete,
            isSetTimerRunning: session.setTimer(ownedBy: exercise.item.id) != nil,
            sessionId: session.id,
            loggedSets: session.loggedSetCount
        )
    }

    /// A workout with no exercise to show yet. The watch still has to know it,
    /// or its Health recording would never hear that the workout ended.
    static func empty(from session: LiveSession, name: String, nowMs: Double) -> PhoneWatchSessionSnapshot {
        WatchSessionSnapshot(
            exerciseName: name,
            exerciseId: nil,
            currentSet: 0,
            plannedSets: 0,
            reps: nil,
            weightKg: nil,
            durationSeconds: nil,
            isSession: nil,
            restEnd: nil,
            restPausedRemaining: nil,
            isPaused: session.isPaused,
            updatedAt: Date(timeIntervalSince1970: nowMs / 1000),
            isExerciseDone: true,
            sessionId: session.id,
            loggedSets: session.loggedSetCount
        )
    }
}

/// Sends live-session snapshots to the paired watch via
/// `WCSession.updateApplicationContext` (latest context wins; the watch
/// keeps the last received snapshot). Called only on live-session state
/// changes (`LiveStore.afterChange`): every phase change — start,
/// exercise/set, rest, pause/resume, and session end — reaches
/// `send`, which suppresses only content-identical repeats. Session end
/// sends one terminal `isEnded` snapshot, and the latest snapshot is
/// re-offered after a delivery gap (activation, pairing/watch change,
/// reachability regained) with a fresh `sentAt`. Activation is guarded:
/// no session in previews/tests, no-op when WCSession is unsupported or
/// no watch is paired (the latest snapshot stays pending and is flushed
/// on activation/pairing change). Nothing about the session is ever
/// logged.
///
/// Watch commands (milestone 4) arrive on this same object: a
/// `WCSession` has a single delegate, so a separate receiver activating
/// the session would overwrite the sender's delegate and break snapshot
/// delivery. The sender is therefore also the command receiver — its
/// guarded activation (supported/preview-test inert) covers receiving,
/// and parsed commands are forwarded to `LiveStore` via `onWatchCommand`.
@MainActor
final class WatchSessionSender: NSObject {
    private let session: WCSession?
    private var isActivated = false
    /// Latest snapshot not yet delivered (not activated or not paired).
    private var pending: PhoneWatchSessionSnapshot?
    /// Last snapshot handed to `updateApplicationContext` successfully.
    private var lastSent: PhoneWatchSessionSnapshot?
    /// The session ended before activation, with nothing sent in this process.
    private var endRequested = false
    /// How the ended session ended.
    private var endSaved = false
    /// Receives parsed watch commands. Wired by `LiveStore` to its
    /// `update`-based apply path; the default is inert so receiving never
    /// mutates state until wired.
    var onWatchCommand: @MainActor (WatchCommandRequest) -> Void = { _ in }
    /// True while the workout with this id is kept on the phone (another person is
    /// selected): it is not over, so the watch must not be told that it ended.
    var keepsDraft: @MainActor (String) -> Bool = { _ in false }

    override init() {
        // `session` is an immutable stored property: it must be
        // initialised exactly once, before `super.init()`. Preview/test
        // inertness is therefore resolved first, into a local, and only
        // then assigned. `WCSession.default` is touched only on the
        // supported path, so previews/tests still never activate (or
        // even reference) a real session.
        let session: WCSession?
        if WatchSessionSender.isPreviewOrTest || !WCSession.isSupported() {
            session = nil
        } else {
            session = WCSession.default
        }
        self.session = session
        super.init()
        guard let session else { return }
        session.delegate = self
        session.activate()
    }

    /// Previews and unit tests must never activate a real WCSession:
    /// SwiftUI previews set `XCODE_RUNNING_FOR_PREVIEWS`, hosted tests
    /// load XCTest (bundle-path env var / `XCTestCase` class present).
    private static var isPreviewOrTest: Bool {
        let environment = ProcessInfo.processInfo.environment
        return environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
            || environment["XCTestBundlePath"] != nil
            || NSClassFromString("XCTestCase") != nil
    }

    /// Queues the latest snapshot for delivery. `nil` (finished/discarded)
    /// sends the one terminal `isEnded` snapshot derived from the last
    /// delivered content instead of leaving the watch on a live-looking
    /// session until it reads as stale (gap closed from the earlier
    /// `send(nil)`-sends-nothing behaviour, designer N-W4-D5).
    func send(_ snapshot: PhoneWatchSessionSnapshot?, saved: Bool = false) {
        guard let snapshot else {
            endSaved = saved
            sendEnded()
            return
        }
        endRequested = false
        // Undelivered state always wins: a newer snapshot replaces a
        // pending older one even if it happens to match `lastSent`
        // again (pause -> resume while unpaired must not replay the
        // stale pause later).
        if let pending, pending.hasSameContent(as: snapshot) { return }
        if pending == nil, let lastSent, lastSent.hasSameContent(as: snapshot) { return }
        pending = snapshot
        flushPending()
    }

    /// Session ended (finished or discarded): hands the watch one
    /// terminal snapshot built from the last delivered content, with
    /// `isEnded = true`, no rest and not paused, so the watch can stop
    /// offering a live session. Sent exactly once — a repeated end
    /// (another `clear`/`unload` while the last delivery was already
    /// terminal) is a no-op. When nothing was ever delivered the watch
    /// has no live session to end: the pending snapshot is dropped
    /// (previous behaviour) and no terminal payload is sent. Before
    /// activation that is not known yet: `didActivate` settles it.
    private func sendEnded() {
        // An end that still waits for delivery must not get lost.
        if pending?.isEnded == true { return }
        if let id = (pending ?? lastSent)?.sessionId, keepsDraft(id) { return }
        guard var ended = pending ?? lastSent, ended.isEnded != true else {
            pending = nil
            endRequested = lastSent == nil && !isActivated
            return
        }
        ended.isEnded = true
        ended.isSaved = endSaved
        ended.isPaused = false
        ended.restEnd = nil
        ended.restPausedRemaining = nil
        pending = ended
        flushPending()
    }

    /// `previous` is the context sent by an earlier launch: the state the
    /// watch still shows, so a session that ended since then can be closed.
    private func didActivate(previous: PhoneWatchSessionSnapshot?) {
        if lastSent == nil { lastSent = previous }
        if endRequested {
            endRequested = false
            sendEnded()
        } else {
            reofferLatest()
        }
    }

    private func flushPending() {
        guard let session, isActivated, session.isPaired,
              var snapshot = pending else { return }
        // Freshness stamp: the watch renders when the phone last handed
        // this snapshot over. Stamped per delivery attempt (including a
        // content-identical re-send), never compared by the phone.
        snapshot.sentAt = Date()
        // Default JSON strategies on purpose: the watch decodes with a
        // default `JSONDecoder()` (`WatchSessionSnapshot.decode`), so the
        // phone must encode with a default `JSONEncoder()` — setting
        // `.iso8601` on one side only would break the Date fields.
        guard let data = try? JSONEncoder().encode(snapshot) else {
            self.pending = nil
            return
        }
        do {
            try session.updateApplicationContext([PhoneWatchSessionSnapshot.transportKey: data])
            lastSent = snapshot
            self.pending = nil
        } catch {
            // Not delivered (e.g. paired state just changed): keep it
            // pending for the next activation/pairing callback. Nothing
            // about the session is logged here.
        }
    }

    /// Recovery after a delivery gap (reachability regained, watch
    /// paired/changed, session (re)activated): whatever is still
    /// undelivered wins over the last delivered snapshot — application
    /// context is latest-wins, so an unreachable-period snapshot is
    /// re-offered rather than skipped. Re-offering unchanged content is
    /// what refreshes the watch-side `sentAt`; if nothing exists yet
    /// this is a no-op. An already delivered end is not repeated.
    private func reofferLatest() {
        if pending == nil, lastSent?.isEnded == true { return }
        pending = pending ?? lastSent
        flushPending()
    }
}

extension WatchSessionSender: WCSessionDelegate {
    // WCSessionDelegate is not main-actor isolated and callbacks arrive on a
    // background queue: hop to the main actor with only Sendable values
    // (same pattern as `WatchSessionStore` on the watch).

    nonisolated func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        let activated = activationState == .activated
        let previous = PhoneWatchSessionSnapshot.decode(applicationContext: session.applicationContext)
        Task { @MainActor [weak self] in
            self?.isActivated = activated
            // Re-offer the latest snapshot after (re)activation: a
            // deactivated/switched session may have missed deliveries
            // (e.g. the watch was switched), and application context is
            // latest-wins. Activation failure is not raised here (the
            // phone has no watch UI); the snapshot stays pending and
            // the next successful activation flushes it.
            if activated { self?.didActivate(previous: previous) }
        }
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor [weak self] in
            self?.reofferLatest()
        }
    }

    /// Reachability regained: the watch may have missed the context
    /// while unreachable (foreground not running, connection dropped),
    /// so the latest snapshot — undelivered first — is re-sent with a
    /// fresh `sentAt`. Going unreachable is a no-op (still paired, the
    /// system keeps the last context).
    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor [weak self] in
            guard let self, reachable else { return }
            self.reofferLatest()
        }
    }

    /// Watch command receiver: only known `WatchCommand` payloads are
    /// acted on — everything else is ignored by `WatchCommand.parse`.
    /// A delivered message implies the watch was
    /// reachable at send time, so no extra reachability check applies on
    /// receipt; activation is the sender's existing guarded path (inert
    /// in previews/tests, absent when WCSession is unsupported). The
    /// command is applied on the main actor through `LiveStore`'s
    /// `update` path (see `onWatchCommand`); nothing is logged.
    nonisolated func session(
        _ session: WCSession,
        didReceiveMessage message: [String: Any]
    ) {
        guard let command = WatchCommand.parse(message) else { return }
        Task { @MainActor [weak self] in
            self?.onWatchCommand(command)
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        guard let report = WatchHealthReport.parse(userInfo) else { return }
        WatchHealthMarks.record(report)
    }

    // iOS watch-switching callbacks: re-activate on deactivate so the
    // newly paired watch receives the pending context.
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }
}
