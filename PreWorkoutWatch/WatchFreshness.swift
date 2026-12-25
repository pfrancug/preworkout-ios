import Foundation

/// Data-age contract of the mirrored snapshot (plan risk "dryf stanu"):
/// the watch shows how old the state is instead of pretending to be
/// real-time. Pure value type — the views feed it `snapshot.updatedAt` and
/// the current `Date` from a `TimelineView` tick, so no store field and no
/// polling of WCSession is needed.
enum WatchFreshness: Equatable {
    /// Under `staleAfter`: plain muted timestamp.
    case fresh(seconds: Int)
    /// `staleAfter`..<`oldAfter`: amber "Stale" dot next to the timestamp.
    case stale(seconds: Int)
    /// `oldAfter` and beyond: explicit "the iPhone is not sending the
    /// session" card — the snapshot may be arbitrarily old.
    case old(seconds: Int)

    /// The phone sends only on a change, so silence is normal during a long
    /// rest or set. 5 min without one, and out of reach, is worth a warning.
    static let staleAfter: TimeInterval = 300
    /// 15 min: no plausible live phase lasts this long without an update.
    static let oldAfter: TimeInterval = 900

    var seconds: Int {
        switch self {
        case let .fresh(seconds), let .stale(seconds), let .old(seconds): return seconds
        }
    }

    var isStale: Bool {
        switch self {
        case .fresh: return false
        case .stale, .old: return true
        }
    }

    /// Banding by age. The reference instant is the newest evidence that
    /// the state is current: the watch-local receipt time (immune to
    /// phone/wrist clock skew) first, then the phone's `sentAt` delivery
    /// stamp, then the content `updatedAt`. A running rest is expected to stay
    /// unchanged until its end, so its end counts as evidence too. While the
    /// phone is reachable the last state is the current one. Clamps future-dated input to
    /// zero so a skewed or not-yet-aged snapshot never reads as stale.
    static func of(
        updatedAt: Date,
        sentAt: Date? = nil,
        receivedAt: Date? = nil,
        restEnd: Date? = nil,
        isReachable: Bool = false,
        now: Date
    ) -> WatchFreshness {
        let evidence = receivedAt ?? sentAt ?? updatedAt
        if isReachable { return .fresh(seconds: Int(max(0, now.timeIntervalSince(evidence)))) }
        let reference = max(evidence, restEnd ?? evidence)
        let age = max(0, now.timeIntervalSince(reference))
        let seconds = Int(max(0, now.timeIntervalSince(evidence)))
        if age >= oldAfter { return .old(seconds: seconds) }
        if age >= staleAfter { return .stale(seconds: seconds) }
        return .fresh(seconds: seconds)
    }

    /// Localized "12 sec. ago" text; the catalog key wraps it
    /// (`Updated %@`). `RelativeDateTimeFormatter` is used instead of a
    /// fixed unit table so PL/EN phrasing stays system-correct.
    static func ago(seconds: Int) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(fromTimeInterval: -Double(max(0, seconds)))
    }
}
