import Foundation

/// Live workout session. Same JSON shape and rules as the web app's
/// `src/lib/live/session.ts` (`ILiveSession`, version 1). The session is kept
/// only on the phone (`LiveStore`); it is never saved as a server draft.
/// Every clock is stored as epoch milliseconds, never as a running counter, so
/// killing the app or locking the phone never loses or skews time.

struct LiveSession: Codable, Hashable {
    static let defaultRestSeconds = 90
    static let restStep = 15

    var version = 1
    var id: String
    var date: String
    var title: String
    var planId: String?
    /// Reserved for future training plans; iOS has no plan screens yet (kept to mirror the server shape).
    var planDayId: String?
    var startedAt: Double
    var pausedAt: Double?
    var pausedMs: Double
    var exercises: [LiveExercise]
    var current: Int
    var rest: LiveRest?
    var setTimer: LiveSetTimer?
    var notes: String
    var rpe: Double?
    /// Duration set on the finish screen; nil = measured (`trainedMs`).
    var durationMin: Int?
    /// Workout clock (`elapsedMs`) at the last logged set or timer start.
    var lastActivityMs: Double?

    private enum CodingKeys: String, CodingKey {
        case version, id, date, title, planId, planDayId, startedAt, pausedAt, pausedMs
        case exercises, current, rest, setTimer, notes, rpe, durationMin, lastActivityMs
    }

    /// Ad hoc session (exercises are added while training).
    init(date: String, now: Double) {
        id = newId(); self.date = date; title = ""; planId = nil; planDayId = nil
        startedAt = now; pausedAt = nil; pausedMs = 0; exercises = []; current = 0
        rest = nil; setTimer = nil; notes = ""; rpe = nil
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        guard version == 1 else { throw DecodingError.dataCorruptedError(forKey: .version, in: c, debugDescription: "version") }
        id = try c.decode(String.self, forKey: .id)
        date = try c.decode(String.self, forKey: .date)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        planId = try c.decodeIfPresent(String.self, forKey: .planId)
        planDayId = try c.decodeIfPresent(String.self, forKey: .planDayId)
        startedAt = try c.decode(Double.self, forKey: .startedAt)
        pausedAt = try c.decodeIfPresent(Double.self, forKey: .pausedAt)
        pausedMs = try c.decodeIfPresent(Double.self, forKey: .pausedMs) ?? 0
        exercises = try c.decode([LiveExercise].self, forKey: .exercises)
        current = try c.decodeIfPresent(Int.self, forKey: .current) ?? 0
        rest = try c.decodeIfPresent(LiveRest.self, forKey: .rest)
        setTimer = try c.decodeIfPresent(LiveSetTimer.self, forKey: .setTimer)
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        rpe = try c.decodeIfPresent(Double.self, forKey: .rpe)
        durationMin = try c.decodeIfPresent(Int.self, forKey: .durationMin)
        lastActivityMs = try c.decodeIfPresent(Double.self, forKey: .lastActivityMs)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version); try c.encode(id, forKey: .id); try c.encode(date, forKey: .date)
        try c.encode(title, forKey: .title); try c.encode(planId, forKey: .planId); try c.encode(planDayId, forKey: .planDayId)
        try c.encode(startedAt, forKey: .startedAt); try c.encode(pausedAt, forKey: .pausedAt); try c.encode(pausedMs, forKey: .pausedMs)
        try c.encode(exercises, forKey: .exercises); try c.encode(current, forKey: .current)
        try c.encode(rest, forKey: .rest); try c.encode(setTimer, forKey: .setTimer)
        try c.encode(notes, forKey: .notes); try c.encode(rpe, forKey: .rpe)
        try c.encode(durationMin, forKey: .durationMin); try c.encode(lastActivityMs, forKey: .lastActivityMs)
    }

    static var nowMs: Double { Date().timeIntervalSince1970 * 1000 }

    // MARK: Summary and save

    var loggedSetCount: Int { exercises.reduce(0) { $0 + $1.item.sets.count } }

    /// The finished session as a normal workout (exercises without sets dropped;
    /// an empty exercise list is allowed so a session can be saved as a record
    /// that the user trained).
    func workoutInput(_ now: Double) -> WorkoutInput {
        var closed = self
        closed.closeRest(now)
        closed.exercises.removeAll { $0.item.sets.isEmpty }
        // A superset whose other members were never done is a plain exercise.
        closed.collapseSingletons()
        var input = WorkoutInput(date: date, exercises: closed.exercises.map(\.item))
        input.id = id
        input.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        input.planDayId = planDayId
        input.durationMin = min(Int(Limits.sessionMinutes.max), max(1, durationMin ?? trainedMinutes(now)))
        input.rpe = rpe
        input.notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        input.capTexts()
        return input
    }
}
