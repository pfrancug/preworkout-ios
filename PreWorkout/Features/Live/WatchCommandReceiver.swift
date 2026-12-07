import Foundation

/// Watch -> phone command contract (watchOS plan milestones 4-5): the
/// watch sends a small `[payloadKey: rawValue]` message via
/// `WCSession.sendMessage` (`completeSet` adds the `setIndex` entry);
/// the phone applies it through `LiveStore`. Values are exact wire
/// strings, mirrored 1:1 by `WatchCommand` in
/// `PreWorkoutWatch/WatchSessionModels.swift` — keep both sides in sync.
enum WatchCommand: String, Sendable {
    static let payloadKey = "watchCommand"
    /// Payload key carrying the snapshot `currentSet` (1-based) for
    /// `completeSet` (milestone 5); identical on the watch side.
    static let setIndexKey = "setIndex"

    case pause = "pause"
    case resume = "resume"
    case completeSet = "completeSet"

    /// Parses a received WCSession message. Unknown keys/values (and a
    /// missing or non-string value) are ignored: they yield `nil`,
    /// never a guessed command. A `completeSet` without an integer
    /// `setIndex` is likewise ignored — the phone never completes a
    /// set whose shown-set number it cannot check. Message content is
    /// never logged.
    static func parse(_ message: [String: Any]) -> WatchCommandRequest? {
        guard let raw = message[payloadKey] as? String,
              let command = WatchCommand(rawValue: raw) else { return nil }
        switch command {
        case .pause, .resume:
            return WatchCommandRequest(command: command, setIndex: nil)
        case .completeSet:
            guard let setIndex = message[setIndexKey] as? Int else { return nil }
            return WatchCommandRequest(command: command, setIndex: setIndex)
        }
    }
}

/// A parsed watch command plus its optional complete-set set number
/// (the snapshot `currentSet` at tap time; nil for pause/resume).
struct WatchCommandRequest: Sendable {
    var command: WatchCommand
    var setIndex: Int?
}
