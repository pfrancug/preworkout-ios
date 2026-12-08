import Foundation
import WatchConnectivity

/// Phone-side mirror of the watch live-session snapshot
/// (`WatchSessionSnapshot` in `PreWorkoutWatch/WatchSessionModels.swift`).
/// Deliberately duplicated instead of shared, like the watch struct:
/// the watch target cannot link `Shared/` (ActivityKit is iOS-only) and
/// the phone shape depends on app models (`LiveSession`).
/// Field names and types match the watch struct 1:1 so the JSON payload
/// decodes there unchanged; `transportKey` must stay identical in value.
struct PhoneWatchSessionSnapshot: Codable, Sendable {
    /// Application-context key for the JSON-encoded snapshot.
    /// Value identical to `WatchSessionSnapshot.transportKey` on the watch.
    static let transportKey = "watchSessionSnapshotData"

    var exerciseName: String
    /// Stable identity of the shown exercise (catalog id, milestone 5
    /// fix B-W5-2); optional, so snapshots encoded before this field
    /// existed still decode on the watch (synthesized `Codable`).
    var exerciseId: String?
    var currentSet: Int
    var plannedSets: Int
    var reps: Int?
    var weightKg: Double?
    /// Pending set's target duration in seconds (milestone 5, W-2);
    /// nil for rep-based sets. Optional, so snapshots encoded before
    /// this field existed still decode on the watch.
    var durationSeconds: Int?
    /// Whether the shown exercise is a session-type exercise
    /// (`exercise.item.isSession`, milestone 5 fix B-W5-4); optional,
    /// so snapshots encoded before this field existed still decode on
    /// the watch (nil = legacy/not-session for the offer; the phone
    /// receiver guard stays the apply-side authority).
    var isSession: Bool?
    var restEnd: Date?
    var restPausedRemaining: Int?
    var isPaused: Bool
    var updatedAt: Date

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
        let currentSet = exercise.item.sets.count + 1
        return PhoneWatchSessionSnapshot(
            exerciseName: exerciseName,
            exerciseId: exercise.item.exerciseId,
            currentSet: currentSet,
            plannedSets: max(exercise.plannedSets, currentSet),
            reps: exercise.pending.reps,
            weightKg: exercise.pending.weightKg,
            durationSeconds: exercise.pending.durationSeconds,
            isSession: exercise.item.isSession,
            restEnd: restEnd,
            restPausedRemaining: restPausedRemaining,
            isPaused: session.isPaused,
            updatedAt: Date(timeIntervalSince1970: nowMs / 1000)
        )
    }

    /// Snapshot-relevant equality: every field except `updatedAt`.
    /// Used to hand a snapshot to `updateApplicationContext` only when the
    /// shown content actually changed, never for unchanged re-sends.
    func hasSameContent(as other: PhoneWatchSessionSnapshot) -> Bool {
        exerciseName == other.exerciseName
            && exerciseId == other.exerciseId
            && currentSet == other.currentSet
            && plannedSets == other.plannedSets
            && reps == other.reps
            && weightKg == other.weightKg
            && durationSeconds == other.durationSeconds
            && isSession == other.isSession
            && restEnd == other.restEnd
            && restPausedRemaining == other.restPausedRemaining
            && isPaused == other.isPaused
    }
}

/// Sends live-session snapshots to the paired watch via
/// `WCSession.updateApplicationContext` (latest context wins; the watch
/// keeps the last received snapshot). Called only on live-session state
/// changes (`LiveStore.afterChange`), and only when the snapshot content
/// changed. Activation is guarded: no session in previews/tests, no-op
/// when WCSession is unsupported or no watch is paired (the latest
/// snapshot stays pending and is flushed on activation/pairing change).
/// Nothing about the session is ever logged.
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
    /// Receives parsed watch commands (`pause`/`resume`/`completeSet`,
    /// milestones 4-5). Wired by `LiveStore` to its `update`-based apply
    /// path; the default is inert so receiving never mutates state until
    /// wired.
    var onWatchCommand: @MainActor (WatchCommandRequest) -> Void = { _ in }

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

    /// Queues the latest snapshot for delivery. `nil` (no/finished/discarded
    /// session) sends nothing and drops any pending snapshot: the watch
    /// contract has no phase field, so the watch keeps its last snapshot
    /// and shows its `updatedAt` staleness instead.
    func send(_ snapshot: PhoneWatchSessionSnapshot?) {
        guard let snapshot else {
            pending = nil
            lastSent = nil
            return
        }
        if let lastSent, lastSent.hasSameContent(as: snapshot) { return }
        pending = snapshot
        flushPending()
    }

    private func flushPending() {
        guard let session, isActivated, session.isPaired, let pending else { return }
        // Default JSON strategies on purpose: the watch decodes with a
        // default `JSONDecoder()` (`WatchSessionModels.decode`), so the
        // phone must encode with a default `JSONEncoder()` — setting
        // `.iso8601` on one side only would break the Date fields.
        guard let data = try? JSONEncoder().encode(pending) else {
            self.pending = nil
            return
        }
        do {
            try session.updateApplicationContext([PhoneWatchSessionSnapshot.transportKey: data])
            lastSent = pending
            self.pending = nil
        } catch {
            // Not delivered (e.g. paired state just changed): keep it
            // pending for the next activation/pairing callback. Nothing
            // about the session is logged here.
        }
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
        Task { @MainActor [weak self] in
            self?.isActivated = activated
            if activated { self?.flushPending() }
        }
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor [weak self] in
            self?.flushPending()
        }
    }

    /// Watch command receiver (milestones 4-5): only
    /// `pause`/`resume`/`completeSet` under the `watchCommand` key are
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

    // iOS watch-switching callbacks: re-activate on deactivate so the
    // newly paired watch receives the pending context.
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }
}
