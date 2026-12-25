import SwiftUI

/// Display phase derived from the mirrored snapshot only. Pause outranks
/// rest (B-W4-1); a terminal snapshot (`isEnded`, additive field added by
/// the dev session) outranks everything, so an ended session is never
/// rendered as a paused or resting one.
enum WatchPhase: Equatable {
    /// The phone ended the session (finished or discarded) — terminal.
    case ended
    /// Not paused, no rest: the current set is being worked on.
    case live
    /// Running rest (`restEnd` in the future).
    case rest
    /// Session paused (with or without a paused rest).
    case paused
    /// The rest the store observed running has ended (takeover, B-W4-1).
    case restOver

    static func of(snapshot: WatchSessionSnapshot, isRestOver: Bool) -> WatchPhase {
        if snapshot.isEnded == true { return .ended }
        if snapshot.isPaused { return .paused }
        if isRestOver { return .restOver }
        if snapshot.restEnd != nil { return .rest }
        return .live
    }

    /// Eyebrow label above the exercise name.
    var label: LocalizedStringKey {
        switch self {
        case .ended: return "Session ended"
        case .live: return "Live"
        case .rest: return "Rest"
        case .paused: return "Paused"
        case .restOver: return "Rest is over"
        }
    }

    /// Accent for the eyebrow; never the only state carrier (the label
    /// text always changes together with it).
    var accent: Color {
        switch self {
        case .ended: return WV.lime
        case .live: return WV.ember
        case .rest: return WV.ice
        case .paused: return WV.muted
        case .restOver: return WV.gold
        }
    }

    /// SF Symbol paired with the label, so the state also survives
    /// greyscale and low-vision reading.
    var symbol: String {
        switch self {
        case .ended: return "flag.checkered"
        case .live: return "figure.strengthtraining.traditional"
        case .rest: return "timer"
        case .paused: return "pause.fill"
        case .restOver: return "checkmark.circle.fill"
        }
    }
}
