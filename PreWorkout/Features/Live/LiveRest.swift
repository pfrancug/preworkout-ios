import Foundation

struct LiveRest: Codable, Hashable {
    var startedAt: Double
    var durationSec: Double
    /// Seconds left when paused (nil = running).
    var pausedRemaining: Double?
    /// The set this rest follows: it gets the actual rest time.
    var itemId: String
    var setIndex: Int
    var alerted: Bool

    func remaining(_ now: Double) -> Double { pausedRemaining ?? durationSec - (now - startedAt) / 1000 }

    private enum CodingKeys: String, CodingKey { case startedAt, durationSec, pausedRemaining, itemId, setIndex, alerted }
    init(startedAt: Double, durationSec: Double, itemId: String, setIndex: Int) {
        self.startedAt = startedAt; self.durationSec = durationSec; self.itemId = itemId; self.setIndex = setIndex
        pausedRemaining = nil; alerted = false
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(startedAt, forKey: .startedAt); try c.encode(durationSec, forKey: .durationSec)
        try c.encode(pausedRemaining, forKey: .pausedRemaining); try c.encode(itemId, forKey: .itemId)
        try c.encode(setIndex, forKey: .setIndex); try c.encode(alerted, forKey: .alerted)
    }
}
