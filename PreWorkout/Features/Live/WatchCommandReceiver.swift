import Foundation

/// Watch -> phone command contract (watchOS plan milestone 4): the watch
/// sends a small `[payloadKey: rawValue]` message via
/// `WCSession.sendMessage`; the phone applies it through `LiveStore`.
/// Values are exact wire strings, mirrored 1:1 by `WatchCommand` in
/// `PreWorkoutWatch/WatchSessionModels.swift` — keep both sides in sync.
enum WatchCommand: String, Sendable {
    static let payloadKey = "watchCommand"

    case pause = "pause"
    case resume = "resume"

    /// Parses a received WCSession message. Unknown keys/values (and a
    /// missing or non-string value) are ignored: they yield `nil`, never
    /// a guessed command. Message content is never logged.
    static func parse(_ message: [String: Any]) -> WatchCommand? {
        guard let raw = message[payloadKey] as? String else { return nil }
        return WatchCommand(rawValue: raw)
    }
}
