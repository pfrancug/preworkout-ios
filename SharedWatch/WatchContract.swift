import Foundation

/// Wire contract between the iPhone app and the watch app, compiled into
/// both targets. Foundation only: no app models, no ActivityKit, no UI text.
enum WatchContract {
    /// Rest-end notification id. The same on both devices, so the system shows
    /// one alert when the phone and the watch have both scheduled it.
    static let restNotificationId = "preworkout.rest"
}

/// Live-session state the phone mirrors to the watch, sent JSON-encoded (default
/// strategies) as the WCSession application context. Fields added after the
/// first version are optional, so a payload from an older app still decodes.
struct WatchSessionSnapshot: Codable, Hashable, Sendable {
    /// Application-context key for the JSON-encoded snapshot.
    static let transportKey = "watchSessionSnapshotData"

    var exerciseName: String
    /// Catalog id of the shown exercise.
    var exerciseId: String?
    /// 1-based number of the shown set; the number of logged sets once `isExerciseDone`.
    var currentSet: Int
    var plannedSets: Int
    /// Target reps of the current set; nil for timed sets.
    var reps: Int?
    /// Target weight of the current set, in kilograms.
    var weightKg: Double?
    /// Target time of the current set (duration or hold), in seconds.
    var durationSeconds: Int?
    /// A session-type exercise (one timed block, no sets).
    var isSession: Bool?
    /// End of the running rest; nil = no running rest.
    var restEnd: Date?
    /// Rest seconds left while paused.
    var restPausedRemaining: Int?
    var isPaused: Bool
    /// When the phone produced this state.
    var updatedAt: Date
    /// When the phone last handed this state to the watch; the ordering key.
    var sentAt: Date? = nil
    /// The phone ended the session (finished or discarded).
    var isEnded: Bool? = nil
    /// Id of the exercise inside this workout. The same catalog exercise can
    /// be in a workout twice, so commands name this id.
    var itemId: String? = nil
    /// All planned sets are logged, or the exercise was closed.
    var isExerciseDone: Bool? = nil
    /// The phone runs a set timer for the shown exercise.
    var isSetTimerRunning: Bool? = nil
    /// Last watch command the phone handled (applied or refused as stale).
    var lastCommandId: String? = nil
    /// Id of the workout; the watch labels its Health recording with it.
    var sessionId: String? = nil
    /// The shown set is timed and its timer is not running yet.
    var needsTimerStart: Bool? = nil
    /// Sets logged in the whole workout.
    var loggedSets: Int? = nil
    /// With `isEnded`: the workout was saved, not discarded.
    var isSaved: Bool? = nil
    /// Finish command the phone could not carry out.
    var failedCommandId: String? = nil

    var hasRest: Bool { restEnd != nil || restPausedRemaining != nil }

    /// A concrete target is known for the current set.
    var hasKnownTarget: Bool { reps != nil || weightKg != nil || durationSeconds != nil }

    /// "Finish set" makes sense in this state. The phone checks again.
    var canCompleteSet: Bool {
        isEnded != true && !isPaused && !hasRest && isSession != true && isExerciseDone != true
            && needsTimerStart != true && itemId != nil && (hasKnownTarget || isSetTimerRunning == true)
    }

    /// The set is timed and can be started. The phone checks again.
    var canStartTimer: Bool {
        isEnded != true && !isPaused && !hasRest && isSession != true && isExerciseDone != true
            && needsTimerStart == true && itemId != nil
    }

    /// There is a running (or just ended) rest to close.
    var canSkipRest: Bool {
        isEnded != true && !isPaused && restEnd != nil && itemId != nil
    }

    /// Equal apart from the timestamps: an unchanged state is not sent again.
    func hasSameContent(as other: WatchSessionSnapshot) -> Bool {
        var copy = self
        copy.updatedAt = other.updatedAt
        copy.sentAt = other.sentAt
        return copy == other
    }

    static func decode(applicationContext: [String: Any]) -> WatchSessionSnapshot? {
        guard let data = applicationContext[transportKey] as? Data else { return nil }
        return try? JSONDecoder().decode(WatchSessionSnapshot.self, from: data)
    }
}

/// What the watch can ask for. Commands are intents: the phone owns the
/// session and ignores the ones that no longer fit its state.
enum WatchCommand: String, Sendable {
    static let payloadKey = "watchCommand"
    static let commandIdKey = "commandId"
    static let itemIdKey = "itemId"
    static let setIndexKey = "setIndex"

    case pause
    case resume
    case completeSet
    case skipRest
    case startTimer
    /// Save the workout as it is and end it.
    case finishWorkout

    /// Parses a received WCSession message; nil for anything unknown. Commands
    /// about a set must say which exercise and set they mean.
    static func parse(_ message: [String: Any]) -> WatchCommandRequest? {
        guard let raw = message[payloadKey] as? String,
              let command = WatchCommand(rawValue: raw) else { return nil }
        let id = message[commandIdKey] as? String
        switch command {
        case .pause, .resume, .finishWorkout:
            return WatchCommandRequest(command: command, id: id)
        case .completeSet, .skipRest, .startTimer:
            guard let itemId = message[itemIdKey] as? String,
                  let setIndex = message[setIndexKey] as? Int else { return nil }
            return WatchCommandRequest(command: command, id: id, itemId: itemId, setIndex: setIndex)
        }
    }
}

/// One tap on the watch: the command, its own id, and the exercise and set
/// shown at that moment.
struct WatchCommandRequest: Equatable, Sendable {
    var command: WatchCommand
    var id: String? = nil
    var itemId: String? = nil
    /// `currentSet` of the snapshot at tap time (1-based).
    var setIndex: Int? = nil

    var payload: [String: Any] {
        var message: [String: Any] = [WatchCommand.payloadKey: command.rawValue]
        if let id { message[WatchCommand.commandIdKey] = id }
        if let itemId { message[WatchCommand.itemIdKey] = itemId }
        if let setIndex { message[WatchCommand.setIndexKey] = setIndex }
        return message
    }

    /// The phone handled this command, or the state already shows its result.
    func isConfirmed(by snapshot: WatchSessionSnapshot) -> Bool {
        // Saving takes a while: only the ended workout confirms a finish.
        if command == .finishWorkout { return snapshot.isEnded == true }
        if let id, snapshot.lastCommandId == id { return true }
        switch command {
        case .finishWorkout: return false
        case .startTimer: return snapshot.isSetTimerRunning == true
        case .pause: return snapshot.isPaused
        case .resume: return !snapshot.isPaused
        case .skipRest: return !snapshot.hasRest
        case .completeSet:
            guard let setIndex else { return false }
            return snapshot.itemId != itemId || snapshot.isExerciseDone == true || snapshot.currentSet > setIndex
        }
    }
}

/// When the end of a phone workout also ends the watch's Health recording.
enum WatchRecordingRule {
    /// `recordingId` is the phone workout being recorded, nil when the phone opened the
    /// watch app and the workout is not known yet: then only an end sent after `since`
    /// (when the recording was asked for) can be about it.
    static func ends(_ snapshot: WatchSessionSnapshot, recordingId: String?, since: Date) -> Bool {
        guard snapshot.isEnded == true else { return false }
        if let recordingId { return snapshot.sessionId == recordingId }
        return (snapshot.sentAt ?? snapshot.updatedAt) >= since
    }
}

/// The watch tells the phone about its Health recording of a workout, so the
/// phone does not add a second one.
struct WatchHealthReport: Equatable, Sendable {
    enum State: String, Sendable {
        /// Recording now; a saved workout may follow.
        case recording
        /// The workout is in Apple Health.
        case saved
        /// Nothing was saved.
        case none
    }

    static let sessionKey = "healthSessionId"
    static let stateKey = "healthState"

    var sessionId: String
    var state: State

    var payload: [String: Any] { [Self.sessionKey: sessionId, Self.stateKey: state.rawValue] }

    static func parse(_ message: [String: Any]) -> WatchHealthReport? {
        guard let id = message[sessionKey] as? String, !id.isEmpty,
              let raw = message[stateKey] as? String, let state = State(rawValue: raw) else { return nil }
        return WatchHealthReport(sessionId: id, state: state)
    }
}
