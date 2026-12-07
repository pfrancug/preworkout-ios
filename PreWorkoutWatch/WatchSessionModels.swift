import Foundation

/// Watch-local mirror of the live-session state shown on the phone.
/// Deliberately duplicated instead of shared: the phone-side shape
/// (`LiveSession` in `PreWorkout/Features/Live/`) depends on app models,
/// and `Shared/` cannot be linked here because
/// `WorkoutActivityAttributes` imports ActivityKit (iOS only).
/// Field names follow that shared snapshot (`restEnd`,
/// `restPausedRemaining`, `isPaused`) so the phone side can fill this
/// struct 1:1 in the later WCSession milestone.
struct WatchSessionSnapshot: Codable, Hashable, Sendable {
    /// Application-context key for the JSON-encoded snapshot. Stub contract:
    /// the phone sends `Data` under this key (milestone 3 wires the sender).
    static let transportKey = "watchSessionSnapshotData"

    /// Current exercise name.
    var exerciseName: String
    /// Stable identity of the shown exercise (catalog `exerciseId`
    /// on the phone, milestone 5 fix B-W5-2); nil on payloads sent
    /// before this field existed — the synthesized `Codable` decodes
    /// an absent key as nil, so old snapshots stay decodable and the
    /// watch falls back to `exerciseName` for confirmation.
    var exerciseId: String?
    /// 1-based display number of the current set, as sent by the phone.
    var currentSet: Int
    /// Planned number of sets for the current exercise.
    var plannedSets: Int
    /// Target reps of the current set; nil for timed sets.
    var reps: Int?
    /// Target additional weight of the current set, in kilograms.
    var weightKg: Double?
    /// Target duration of the current set, in seconds (milestone 5,
    /// W-2); nil for rep-based sets and on payloads sent before this
    /// field existed — the synthesized `Codable` decodes an absent key
    /// as nil, so old snapshots stay decodable.
    var durationSeconds: Int?
    /// Whether the shown exercise is a session-type exercise
    /// (milestone 5 fix B-W5-4); nil on payloads sent before this
    /// field existed — the synthesized `Codable` decodes an absent
    /// key as nil, so old snapshots stay decodable, and nil means
    /// legacy/not-session for the complete-set offer (`!= true`
    /// gates; the phone receiver guard stays authoritative).
    var isSession: Bool?
    /// End of the running rest; nil = no running rest.
    var restEnd: Date?
    /// Rest seconds left while paused.
    var restPausedRemaining: Int?
    /// Session is paused on the phone.
    var isPaused: Bool
    /// When the phone produced this snapshot (staleness is shown, not hidden).
    var updatedAt: Date

    var hasRest: Bool { restEnd != nil || restPausedRemaining != nil }

    /// A concrete target is known for the current set — the gate for the
    /// milestone 5 complete-set button on the watch (mirrored by the
    /// store's send guard, never by values invented on the watch).
    var hasKnownTarget: Bool { reps != nil || weightKg != nil || durationSeconds != nil }

    /// Decodes the snapshot from a WCSession application context, if present.
    static func decode(applicationContext: [String: Any]) -> WatchSessionSnapshot? {
        guard let data = applicationContext[transportKey] as? Data else { return nil }
        return try? JSONDecoder().decode(WatchSessionSnapshot.self, from: data)
    }
}

extension WatchSessionSnapshot {
    /// Sample state for previews only — never shown as live data at runtime.
    static let placeholder = WatchSessionSnapshot(
        exerciseName: "Wyciskanie leżąc",
        exerciseId: nil,
        currentSet: 2,
        plannedSets: 4,
        reps: 8,
        weightKg: 60,
        durationSeconds: nil,
        isSession: nil,
        restEnd: Date().addingTimeInterval(45),
        restPausedRemaining: nil,
        isPaused: false,
        updatedAt: Date()
    )
}

/// Watch -> phone command contract (milestones 4-5): sent as a
/// `[payloadKey: rawValue]` dictionary via `WCSession.sendMessage`;
/// `completeSet` adds the `setIndexKey` entry carrying the snapshot's
/// 1-based `currentSet` at tap time (the phone applies it only while
/// that is still the shown set). Values are exact wire strings,
/// mirrored 1:1 by `WatchCommand` in
/// `PreWorkout/Features/Live/WatchCommandReceiver.swift` — keep both
/// sides in sync. Commands naming an intent the phone may no-op
/// (pause while paused, resume while running, no session, a stale
/// complete-set) are valid payloads; the phone guards application,
/// the watch never queues.
enum WatchCommand: String, Sendable {
    static let payloadKey = "watchCommand"
    /// Payload key for the complete-set snapshot set number
    /// (milestone 5); identical on the phone side.
    static let setIndexKey = "setIndex"

    case pause = "pause"
    case resume = "resume"
    case completeSet = "completeSet"

    var payload: [String: Any] { [Self.payloadKey: rawValue] }

    /// Complete-set payload: the command plus the snapshot
    /// `currentSet` (1-based) shown when the user tapped.
    func payload(setIndex: Int) -> [String: Any] {
        [Self.payloadKey: rawValue, Self.setIndexKey: setIndex]
    }
}
