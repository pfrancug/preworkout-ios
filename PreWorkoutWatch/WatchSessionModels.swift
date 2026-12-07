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
    /// 1-based display number of the current set, as sent by the phone.
    var currentSet: Int
    /// Planned number of sets for the current exercise.
    var plannedSets: Int
    /// Target reps of the current set; nil for timed sets.
    var reps: Int?
    /// Target additional weight of the current set, in kilograms.
    var weightKg: Double?
    /// End of the running rest; nil = no running rest.
    var restEnd: Date?
    /// Rest seconds left while paused.
    var restPausedRemaining: Int?
    /// Session is paused on the phone.
    var isPaused: Bool
    /// When the phone produced this snapshot (staleness is shown, not hidden).
    var updatedAt: Date

    var hasRest: Bool { restEnd != nil || restPausedRemaining != nil }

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
        currentSet: 2,
        plannedSets: 4,
        reps: 8,
        weightKg: 60,
        restEnd: Date().addingTimeInterval(45),
        restPausedRemaining: nil,
        isPaused: false,
        updatedAt: Date()
    )
}

/// Watch -> phone command contract (milestone 4): sent as a
/// `[payloadKey: rawValue]` dictionary via `WCSession.sendMessage`.
/// Values are exact wire strings, mirrored 1:1 by `WatchCommand` in
/// `PreWorkout/Features/Live/WatchCommandReceiver.swift` — keep both
/// sides in sync. Commands naming an intent the phone may no-op
/// (pause while paused, resume while running, no session) are valid
/// payloads; the phone guards application, the watch never queues.
enum WatchCommand: String, Sendable {
    static let payloadKey = "watchCommand"

    case pause = "pause"
    case resume = "resume"

    var payload: [String: Any] { [Self.payloadKey: rawValue] }
}
